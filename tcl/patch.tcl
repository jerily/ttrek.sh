# 
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
# 

# Private tasks invoked directly through the Lambda Invoke API. API Gateway
# requests retain their HTTP envelope and cannot select this dispatch path.
namespace eval ::site_patch {}
source [file join [file dirname [info script]] key-migration.tcl]

# Only server-selected tasks are sent to the deployed alias. Never forward a
# request body or a user-supplied task name.
proc ::site_patch::enqueue {task} {
    package require pure-tcl-aws-lambda 1.0.0
    set payload [::tjson::typed_to_json [list M [dict create source {S ttrek.patch} task [list S $task]]]]
    set client [::aws::lambda::create [dict create region $::env(AWS_REGION)]]
    try {
        $client invoke_function "$::env(AWS_LAMBDA_FUNCTION_NAME):DEFAULT" $payload Event
    } finally {$client destroy}
}

# Execute the selected maintenance operation with validated settings.
proc ::site_patch::run {task context} {
    if {$task ni {site.setup task_initdb_website task_sync_website task_refresh_registry task_publish_search task_prune_accounts task_sync_access task_migrate_user_ids task_refresh_package_tracker task_backup_website task_process_email_queue}} {error "Unknown patch task"}
    set started [clock clicks -milliseconds]
    set status error
    log patch_task_start $task
    try {
        switch -- $task {
            task_process_email_queue {}
            task_prune_accounts - task_sync_access - task_migrate_user_ids {::accounts::ensure}
            task_backup_website {
                if {![llength [info commands ::telemetry_maintenance::run]]} {
                    source [file join [::site::root] tcl telemetry-maintenance.tcl]
                }
            }
            default {::site::database}
        }
        if {$task eq "site.setup"} {
            set result [site.setup $context]
            set status ok
            return $result
        }
        set completed {}
        foreach name [::site_patch::$task $context] {lappend completed [list S $name]}
        set result [::tjson::typed_to_json [list M [dict create ok {BOOL 1} task [list S $task] completed [list L $completed]]]]
        set status ok
        return $result
    } finally {
        log patch_task_end $task $status [expr {[clock clicks -milliseconds] - $started}]
    }
}

# Log lifecycle metadata only; task errors can contain credentials or row data.
proc ::site_patch::log {event task {status {}} {elapsed 0}} {
    set fields [dict create event [list S $event] task [list S $task] \
        timestamp [list S [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%SZ} -gmt true]]]
    if {$status ne {}} {
        dict set fields status [list S $status]
        dict set fields duration_ms [list N $elapsed]
    }
    puts stderr [::tjson::typed_to_json [list M $fields]]
}

# The schema transaction is the only setup stage that holds the DDL lock.
# No user ID conversions, imports or remote calls belong in this transaction.
proc ::site_patch::task_initdb_website {context} {
    set db $::telemetry::connection
    set policy [dict get [::site::config] account policy]
    ::app_config::load_session_backend $policy
    foreach package {ttrek-web-user ttrek-web-forum ttrek-web-wiki ttrek-web-blog} {package require $package}
    set dialect [::tpersist::db_dialect $db]
    # SQLite requires changing enforcement outside the transaction when
    # rebuilding referenced tables. The migration checks all links before commit.
    set restoreFK [expr {$dialect eq "sqlite" &&
        [dict get [lindex [::tpersist::_raw $db {PRAGMA foreign_keys}] 0] foreign_keys]}]
    if {$restoreFK} {::tpersist::_raw $db {PRAGMA foreign_keys = OFF}}
    try {
        ::telemetry::transaction {
            if {$dialect eq "postgresql"} {
                ::tpersist::_raw $db {SET LOCAL lock_timeout='2s'}
                ::tpersist::_raw $db {SELECT pg_advisory_xact_lock(749370022)}
            }
            ::site_keys::migrate $db $dialect
            ::telemetry::initdb
            ::ttrek::web::user::initdb $db $policy
            ::ttrek::web::forum::initdb $db
            ::ttrek::web::wiki::initdb $db
            ::ttrek::web::blog::initdb $db
            if {$dialect eq "sqlite" && [llength [::tpersist::_raw $db {PRAGMA foreign_key_check}]]} {
                error "Foreign key check failed after website schema setup"
            }
        } true
    } finally {
        if {$restoreFK} {::tpersist::_raw $db {PRAGMA foreign_keys = ON}}
    }
    return {::telemetry::initdb ::ttrek::web::user::initdb ::ttrek::web::forum::initdb ::ttrek::web::wiki::initdb ::ttrek::web::blog::initdb}
}

# Log stage names and timings, never credentials, messages or row data.
proc ::site_patch::step {name script {task site.setup}} {
    upvar 1 steps steps
    set started [clock milliseconds]
    set status ok
    try {
        uplevel 1 $script
    } on error {message options} {
        set status failed
        return -options $options $message
    } finally {
        set elapsed [expr {[clock milliseconds] - $started}]
        log patch_stage $task.$name $status $elapsed
        dict set steps $name [list M [dict create status [list S $status] duration_ms [list N $elapsed]]]
    }
}

proc ::site_patch::site.setup {context} {
    set steps {}
    set result [dict create ok {BOOL 1} task {S site.setup}]
    step schema {task_initdb_website $context}
    step access {
        ::accounts::ensure
        set counts [::accounts::sync_access]
        dict set result access [list M [dict map {key count} $counts {list N $count}]]
    }
    step cdn {
        set images [dict get [::site::config] content_images]
        if {[::app_config::mode] eq "PROD" && [dict getdef $images cloudfront_enabled false]} {
            set files [::assets::package_files]
            set uploaded [::browser_assets::publish $files $images]
            dict set result cdn [list M [dict create uploaded [list N $uploaded] reused [list N [expr {[dict size $files]-$uploaded}]]]]
        } else {
            dict set result cdn {M {delivery {S bundled}}}
        }
    }
    set counts [sync_website steps]
    dict set result content [list M [dict map {kind values} $counts {
        list M [dict map {key count} $values {list N $count}]
    }]]
    step tracker {dict set result tracker [list S [task_refresh_package_tracker $context]]}
    dict set result steps [list M $steps]
    ::tjson::typed_to_json [list M $result]
}

proc ::site_patch::task_sync_website {context} {
    sync_website
    return {wiki blog registry}
}

# Prepare remote inputs before acquiring the search lock. The package syncs,
# registry and search snapshot still publish as one atomic database change.
proc ::site_patch::sync_website {{stepsVar {}}} {
    if {$stepsVar ne {}} {
        upvar 1 $stepsVar steps
        set task site.setup
    } else {
        set task task_sync_website
    }
    set settings [::site::config]
    set root [dict get $settings rootdir]
    set images [dict get $settings content_images]
    set stores [::content_images::database_stores $::telemetry::connection $images]
    set work [file tempdir]
    try {
        step content {
            if {[::app_config::mode] eq "PROD"} {
                ::content_images::archive_items $root $images $work
            } else {
                ::content_images::stage $root $images $work
            }
        } $task
        step registry {set counts [sync_registry $stores $work]} $task
        return $counts
    } finally {file delete -force $work}
}

proc ::site_patch::task_refresh_registry {context} {
    sync_registry
    return {registry search}
}

# Full website sync includes staged content in the same publication. A dashboard
# refresh only needs the public catalog and its corresponding search snapshot.
proc ::site_patch::sync_registry {{stores {}} {work {}}} {
    set catalog [::registry_metadata::public_catalog]
    set counts {}
    ::telemetry::transaction {
        ::telemetry::lock_search_snapshot
        if {$stores ne {}} {
            foreach {kind directory} {wiki docs blog blog} {
                dict set counts $kind [::ttrek::web::${kind}::sync [dict get $stores $kind] [file join $work $directory]]
            }
        }
        ::telemetry::apply_registry_metadata $catalog
        ::telemetry::publish_search_snapshot
    }
    return $counts
}

# Publish database edits or restored metadata without reimporting recipe files.
proc ::site_patch::task_publish_search {context} {
    ::telemetry::publish_search_snapshot true
    return {search}
}

# Expose bounded account maintenance only through the private task dispatcher.
proc ::site_patch::task_prune_accounts {context} {
    set counts [::accounts::prune]
    set result {}
    dict for {name count} $counts {lappend result "$name:$count"}
    return $result
}

# Bounded draining also runs on its own schedule, so retries do not depend on
# another registration. Failed messages stay queued until visibility expires.
proc ::site_patch::task_process_email_queue {context} {
    set settings [::site::config]
    if {![dict exists $settings account display]} {return {}}
    set config [dict get $settings account display]
    if {![dict get $config email_enabled] || ![dict get $config email_queue_enabled]} {return {}}
    package require pure-tcl-aws-sqs 1.0.0
    package require pure-tcl-aws-ses 1.0.0
    set deadline [expr {[clock milliseconds] + 240000}]
    if {[dict exists $context lambda-runtime-deadline-ms]} {
        set runtimeEnd [dict get $context lambda-runtime-deadline-ms]
        set reserve [expr {min(30000, max(1000, ($runtimeEnd - [clock milliseconds]) / 4))}]
        set deadline [expr {min($deadline, $runtimeEnd - $reserve)}]
    }
    set sqs [::aws::sqs::create [dict create region [dict get $config email_region]]]
    set ses {}
    set sent 0
    set expired 0
    set failed 0
    try {
        set queue [dict get $config email_queue_url]
        for {set batch 0} {$batch < 10 && [clock milliseconds] < $deadline} {incr batch} {
            set messages [$sqs receive_messages $queue 10]
            if {![llength $messages]} {break}
            foreach message $messages {
                if {[clock milliseconds] >= $deadline} {break}
                if {[catch {
                    set body [::tjson::json_to_simple [dict get $message Body]]
                    set expires [dict get $body expires_at]
                    if {[dict get $body version] ne "1" || ![string is entier -strict $expires] || $expires < 0} {
                        error "Invalid queued email"
                    }
                    if {$expires && $expires <= [clock seconds]} {
                        incr expired
                    } else {
                        if {$ses eq {}} {set ses [::aws::ses::create [dict create region [dict get $config email_region]]]}
                        $ses send_email [dict get $body message]
                        incr sent
                    }
                    # Acknowledge only a successful send or an expired code.
                    $sqs delete_message $queue [dict get $message ReceiptHandle]
                }]} {incr failed}
            }
        }
    } finally {
        try {if {$ses ne {}} {$ses destroy}} finally {$sqs destroy}
    }
    # Do not expose message bodies, recipients, codes, or SDK errors in logs.
    if {$failed} {error "Queued email delivery failed for $failed message(s)"}
    return [list sent:$sent expired:$expired]
}

proc ::site_patch::task_sync_access {context} {
    set counts [::accounts::sync_access]
    set result {}
    dict for {name count} $counts {lappend result "$name:$count"}
    return $result
}

proc ::site_patch::task_migrate_user_ids {context} {
    set result {}
    dict for {name count} [::accounts::migrate_user_ids] {lappend result "$name:$count"}
    return $result
}

# Aggregation is only reachable through the IAM-authorized private task path.
proc ::site_patch::task_refresh_package_tracker {context} {
    list [::package_tracker::refresh]
}

# Reuse the production backup, upload and vacuum with patch lifecycle logging.
proc ::site_patch::task_backup_website {context} {
    set result [::telemetry_maintenance::run $::site_lambda::maintenanceSettings $context -secret_config $::site_lambda::maintenanceSecrets]
    set completed {}
    dict for {name value} $result {lappend completed "$name:$value"}
    return $completed
}
