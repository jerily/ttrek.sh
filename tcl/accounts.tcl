# 
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
# 

namespace eval ::accounts {
    variable store {}
    variable mount {}
}

# Create persistent development keys atomically so local workers share one identity.
proc ::accounts::local_keys {directory} {
    package require tink
    package require tjson
    package require twebserver
    file mkdir $directory
    set path [file join $directory account-keys.json]
    if {![file exists $path]} {
        set values [dict create aead_keyset [list S [::tink::aead::create_keyset AES256_GCM]] \
            mac_keyset [list S [::tink::mac::create_keyset HMAC_SHA256]] \
            email_hash_salt [list S [binary encode hex [::twebserver::random_bytes 32]]]]
        set channel [file tempfile temporary [file join $directory .account-keys-]]
        try {
            file attributes $temporary -permissions 0600
            chan configure $channel -encoding utf-8
            puts $channel [::tjson::typed_to_json [list M $values]]
            close $channel
            set channel {}
            # Hard linking publishes a complete file without replacing a winner.
            if {[catch {file link -hard $path $temporary} message opts] && ![file exists $path]} {
                return -options $opts $message
            }
        } finally {
            if {$channel ne {}} {close $channel}
            file delete $temporary
        }
    }
    set channel [open $path r]
    try {return [::tjson::json_to_simple [read $channel]]} finally {close $channel}
}

# Prepare account resources when a registered route or hook needs them.
proc ::accounts::prepare {settings args} {
    variable store
    variable mount
    package require ttrek-web-user 3.0.11
    if {$mount ne {}} {::ttrek::web::user::release $mount}
    set mount {}; set store {}
    set config [dict get $settings account]
    ::app_config::load_session_backend [dict get $config policy]
    set display [dict merge [dict get $config display] [::views::mount_settings account]]
    dict set display email_queue_callback ::accounts::email_queued
    set mount [::ttrek::web::user::prepare_mount -connection [dict get $settings content_connection] \
        -policy [dict get $config policy] -config $display -secret_config [::private_config::option {*}$args]]
    set store [dict get $mount -store]
    return $mount
}

proc ::accounts::ensure {} {
    variable mount
    if {$mount eq {}} {::site::service account}
    return $mount
}

proc ::accounts::has_cookie {request} {
    set names {}
    foreach pair [split [::responses::header $request Cookie] {;}] {
        lappend names [string trim [lindex [split $pair =] 0]]
    }
    if {[dict exists $request cookies]} {lappend names {*}[dict keys [dict get $request cookies]]}
    foreach name $names {
        if {[string match web_user_* $name] || [string match __Host-web_user_* $name]} {return true}
    }
    return false
}

# Wake the deployed Lambda alias asynchronously after SQS has accepted an email.
proc ::accounts::email_queued {queueUrl} {
    ::site_patch::enqueue task_process_email_queue
}

# Check the live grant for protected monitor routes.
proc ::accounts::can_view_monitor {request context} {
    variable mount
    if {![dict exists [::site::config] account] || ![has_cookie $request]} {return 0}
    ensure
    ::ttrek::web::user::authorize_permission $mount request_monitor.view $request $context view /request-monitor
}

proc ::accounts::monitor_authorize {context request} {
    set path [dict get $request path]
    if {($path eq "/request-monitor" || [string match /request-monitor/* $path]) &&
        ![can_view_monitor $request $context]} {
        return -code error -options [dict create statusCode 403 body Forbidden \
            headers {Content-Type text/plain Cache-Control no-store}]
    }
    return $request
}

# Render through the same permission-aware registry for all admin tools.
proc ::accounts::widget {package service name request context} {
    package require ttrek-web-widgets 0.2.1
    set registry [::ttrek::web::widgets::Registry new [list ::ttrek::web::user::widget_access [ensure]]]
    try {
        $registry register $package $service
        set widgets [$registry fragments [$registry collect $name] $request $context]
        return [dict get [lindex [dict get $widgets widget_fragments] 1] $name]
    } finally {$registry destroy}
}

proc ::accounts::dashboard {context request} {
    if {![dict exists [::site::config] account]} {return [get_catchall_handler $context $request]}
    set mount [ensure]
    set user [::ttrek::web::user::current_user $mount $request $context]
    if {$user eq {}} {return [::ttrek::web::user::sign_in_redirect $mount $request]}

    set store [dict get $mount -store]
    set uid [dict get $user id]
    set grants [::ttrek::web::user::permissions $store $uid]
    if {![::ttrek::web::user::permission_granted $grants admin_dashboard.manage]} {
        return [::ttrek::web::core::response 403 Forbidden text/plain]
    }
    set manage [::ttrek::web::user::permission_granted $grants users.manage]
    if {[dict get $context route_name] eq "get_manage_accounts"} {
        if {!$manage} {return [::ttrek::web::core::response 403 Forbidden text/plain]}
        return [manage_accounts $mount $request $context]
    }

    set refresh [::ttrek::web::user::permission_granted $grants git.sync]
    set fields [dict create title {S {Admin dashboard}} prefix [list S [dict get $mount -prefix]] \
        can_view_monitor [list BOOL [::ttrek::web::user::permission_granted $grants request_monitor.view]] \
        can_manage_users [list BOOL $manage] can_refresh_registry [list BOOL $refresh]]
    if {$refresh} {
        dict set fields registry [widget ttrek-sh-registry $mount registry/manage $request $context]
    }
    return [::ttrek::web::core::response 200 [::views::render admin-dashboard.html.jinja $fields]]
}

# The detail page owns the title and keeps sort and pagination links on this URL.
proc ::accounts::manage_accounts {mount request context} {
    dict set context placement_href [dict get $request path]
    try {
        set directory [widget ttrek-web-user $mount user/manage_accounts $request $context]
    } trap {WEB USER} {message options} - trap {WEB CORE} {message options} {
        return [::ttrek::web::core::response [lindex [dict get $options -errorcode] 2] $message text/plain]
    }
    set fields [dict create title {S {Manage Users}} directory $directory]
    return [::ttrek::web::core::response 200 [::views::render admin-users.html.jinja $fields]]
}

# Fill the shared layout from this request's session, including a newly rotated cookie.
proc ::accounts::navigation {request response context} {
    variable mount
    set marker {<!-- ttrek-account-navigation -->}
    if {[string first $marker [dict get $response body]] < 0} {return $response}
    set html {}
    if {[dict exists [::site::config] account]} {
        package require ttrek-web-user::config 2.3
        set prefix [dict get [::site::config] account display prefix]
        set cookie [::responses::header $response Set-Cookie]
        if {$mount ne {} && [string match [dict get $mount -cookie]=* $cookie]} {
            ::responses::set_header request Cookie [lindex [split $cookie {;}] 0]
        }
        set user {}
        if {[has_cookie $request]} {
            ensure
            set user [::ttrek::web::user::current_user $mount $request $context]
        }
        set selected [expr {[dict get $request path] eq $prefix || [string match $prefix/* [dict get $request path]]}]
        set dashboardMarker {<!-- ttrek-admin-dashboard-link -->}
        if {$selected && [string first $dashboardMarker [dict get $response body]] >= 0} {
            set link {}
            if {$user ne {} && [::ttrek::web::user::has_permission [dict get $mount -store] [dict get $user id] admin_dashboard.manage]} {
                set link {<p class="account-dashboard-link"><a href="/admin">Admin dashboard</a></p>}
            }
            dict set response body [string map [list $dashboardMarker $link] [dict get $response body]]
        }
        set target [expr {$selected ? [::ttrek::web::user::requested_return_to $request] : [::ttrek::web::user::request_target $request]}]
        set html [::views::render account-navigation.html.jinja [dict create \
            signed_in [list BOOL [expr {$user ne {}}]] selected [list BOOL $selected] prefix [list S $prefix] \
            return_query [list S [::ttrek::web::user::return_query $target]]]]
        ::responses::set_header response Cache-Control no-store
        ::responses::set_header response ETag {}
    }
    dict set response body [string map [list $marker $html] [dict get $response body]]
    return $response
}

# Run a bounded account cleanup pass from a private scheduled maintenance task.
proc ::accounts::prune {{batch 500}} {
    variable store
    if {$store eq {}} {error "Accounts are not configured in this worker"}
    ::ttrek::web::user::prune $store $batch
}

# Called only by the explicit private maintenance task, never by a request or
# worker startup. Configuration is the source of truth for tenant permissions.
proc ::accounts::sync_access {} {
    variable store
    if {$store eq {}} {error "Accounts are not configured in this worker"}
    set access [dict get [::site::config] account access]
    ::ttrek::web::user::sync_access $store [dict get $access groups] [dict get $access permissions]
}

# Explicit maintenance uses this tenant's existing encryption and MAC keys.
proc ::accounts::migrate_user_ids {} {
    variable store
    if {$store eq {}} {error "Accounts are not initialized"}
    ::ttrek::web::user::migrate_user_ids $store
}

# Temporary upgrade: encrypt bare bcrypt hashes through November 16, 2026
# (America/New_York). Repeated initialization never re-encrypts ciphertext.
proc ::accounts::migrate_password_hashes {} {
    set deadline [clock scan {2026-11-17 00:00:00} -format {%Y-%m-%d %H:%M:%S} -timezone :America/New_York]
    if {[clock seconds] >= $deadline} {return {}}
    variable store
    if {$store eq {}} {error "Accounts are not configured in this worker"}
    set connection [dict get $store -connection]
    set counts {web_user_users 0 web_user_registrations 0}
    ::tpersist::db_transaction $connection {
        foreach table [dict keys $counts] {
            set query [::tpersist::db_where [::tpersist::db_select $table] [::ttrek::web::user::predicate $store {}]]
            ::tpersist::db_foreach_row $connection row $query {
                set hash [dict get $row password]
                if {![regexp {^\$2[aby]\$(0[4-9]|[12][0-9]|3[01])\$[./A-Za-z0-9]{53}$} $hash]} continue
                set uid [dict get $row id]
                set encrypted [::ttrek::web::user::seal $store $hash [list password-hash $uid]]
                # Do not overwrite a password changed since this row was read.
                if {[::ttrek::web::user::update $store $table [dict create id $uid password $hash] \
                        [dict create password $encrypted]] != 1} {
                    error "Account credentials changed during initialization; retry"
                }
                dict incr counts $table
            }
        }
    }
    return $counts
}
