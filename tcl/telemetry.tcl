source [file join [file dirname [info script]] private-config.tcl]
#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
#

# Drivers are loaded by tpersist only when the selected backend connects.
package require tpersist 0.1.19
source [file join [file dirname [info script]] registry-metadata.tcl]

namespace eval ::telemetry {
    variable schema_dir [file normalize [file join [file dirname [info script]] .. sql]]
    namespace import ::tpersist::db_*
    variable connection {}
    variable dialect {}
    variable event_list {
        register_environment  {-env -description}
        req_dist_get          {-env -os -arch}
        req_pkg_get           {-env -pkg_name}
        req_pkg_version_get   {-env -pkg_name -pkg_version}
        req_pkg_install_event {-env -pkg_name -pkg_version -install_outcome -install_is_toplevel -os -arch}
        req_reg_get_pkg_spec  {-env -pkg_name -pkg_version -os -arch}
        req_reg_get_pkg       {-env -pkg_name}
        req_logo_get          {-env}
    }

    variable known_os {
        {Linux}       {Linux}
        {Darwin}      {MacOS}
        {CYGWIN_NT-*} {Cygwin}
    }

    variable known_arch {
        aarch64 alpha arc arm arm64 i386 i486 i686 ia64
        m68k mips mips64 parisc ppc ppc64 ppc64le
        ppcle riscv64 s390 s390x sh sparc sparc64
        x86_64
    }

}

# Runtime startup opens the connection only. Provisioning is explicit.
proc ::telemetry::connect {settings args} {
    set settings [::private_config::password $settings {*}$args]
    variable connection
    variable dialect
    variable event_list
    close
    set dialect [dict get $settings dialect]
    dict for {name parameters} $event_list {
        dict set event_list $name [lsort $parameters]
    }
    set options {-autobegin false}
    dict for {key value} $settings {lappend options -$key $value}
    if {[catch {db_connect {*}$options} opened]} {
        # Driver diagnostics can contain connection options. Do not propagate
        # those details into Lambda logs or direct-server startup traces.
        return -code error -errorcode {TELEMETRY CONNECT} "Could not connect to the telemetry database"
    }
    set connection $opened
}

# Explicit fixture/provisioning helper. Runtime startup always uses connect.
proc ::telemetry::init_local {settings {registryDirectories {}} args} {
    connect $settings {*}$args
    try {
        initdb
        transaction {
            lock_search_snapshot
            if {[llength $registryDirectories]} {sync_registry_metadata {*}$registryDirectories}
            publish_search_snapshot
        }
    } on error {message opts} {
        close
        return -options $opts $message
    }
}

# Retry an entire rolled-back transaction, never just its last statement.
# TDBC's SQLite adapter reports native lock failures without an SQLSTATE.
proc ::telemetry::transaction {script {schema false}} {
    variable connection
    variable dialect
    for {set attempt 0} {1} {incr attempt} {
        try {
            return [uplevel 1 [list ::tpersist::db_transaction $connection $script]]
        } on error {message opts} {
            set state [lindex [dict get $opts -errorcode] 2]
            set retry [expr {($dialect eq "sqlite" && $message in {"database is locked" "database table is locked"}) ||
                $state in {40001 40P01} || ($schema && $state in {55P03 23505 42P07 42710 42701})}]
            if {!$retry || $attempt >= 4} {return -options $opts $message}
            after [expr {50 * ($attempt + 1)}]
        }
    }
}

# Close the database connection owned by this service.
proc ::telemetry::close {} {
    variable connection
    if {$connection ne {}} {
        db_disconnect $connection
        set connection {}
    }
}

# Expose the declared telemetry tables for backups and restores.
proc ::telemetry::table_definitions {} {
    variable schema_dir
    set definitions {}
    foreach definition [dict get [db_read_schema [file join $schema_dir telemetry.json]] tables] {
        dict set definitions [dict get $definition name] $definition
    }
    return $definitions
}

# Apply schema changes inside the existing retryable transaction.
proc ::telemetry::initdb {} {
    variable connection
    variable schema_dir
    transaction {
        # Defaults preserve legacy IDs and keep unpublished recipes unlisted.
        db_apply_schema $connection [file join $schema_dir telemetry.json] -additive true
        # Kept outside the fixed table list used by legacy v1 telemetry restores.
        db_apply_schema $connection [file join $schema_dir registry-files.json] -additive true
        init_search_snapshot
        lock_search_snapshot
        # Store the initial legacy publication estimate directly in the dates;
        # telemetry-only rows must never become public merely through migration.
        set bootstrap [clock scan 2026-11-15 -format %Y-%m-%d -gmt true]
        ::tpersist::_raw $connection {
            UPDATE packages SET published_at = :bootstrap
            WHERE listed = 1 AND published_at = 0
        } [dict create bootstrap $bootstrap]
        ::tpersist::_raw $connection {
            UPDATE package_names SET first_published_at = (
                SELECT MIN(published_at) FROM packages p
                WHERE p.pkg_name_id = package_names.pkg_name_id AND p.published_at > 0
            )
            WHERE first_published_at = 0 AND EXISTS (
                SELECT 1 FROM packages p
                WHERE p.pkg_name_id = package_names.pkg_name_id AND p.published_at > 0
            )
        }
        # Seed cumulative counters from existing identified recipe requests.
        # Once a counter exists, initialization must never reset or add to it.
        ::tpersist::_raw $connection {
            INSERT INTO package_download_counts (pkg_id, platform_id, downloads)
            SELECT ev.pkg_id, ev.platform_id, COUNT(*)
            FROM req_reg_get_pkg_spec ev JOIN packages p ON p.pkg_id = ev.pkg_id
            WHERE p.published_at > 0
            GROUP BY ev.pkg_id, ev.platform_id
            ON CONFLICT (pkg_id, platform_id) DO NOTHING
        }
    } true
}

# Read tenant-scoped rows and normalize nullable profile fields.
proc ::telemetry::rows {statement} {
    variable connection
    dict get [db_execute $connection $statement] rows
}

# Resolve shared dimensions using unique constraints. A savepoint keeps a
# concurrent insert conflict from aborting the enclosing PostgreSQL transaction.
proc ::telemetry::ensure_row {table key values {extra {}}} {
    variable connection
    set query [db_select $table -columns [list $key]]
    dict for {column value} $values {
        set query [db_where $query [db_eq [db_col $column] $value]]
    }
    set found [rows $query]
    if {[llength $found]} {return [dict get [lindex $found 0] $key]}
    try {
        set found [db_transaction $connection {
            rows [db_returning [db_values [db_insert $table] [dict merge $values $extra] -expressions] $key]
        }]
    } on error {message opts} {
        if {[lindex [dict get $opts -errorcode] 2] ni {23000 23505}} {
            return -options $opts $message
        }
        set found [rows $query]
        if {![llength $found]} {return -options $opts $message}
    }
    return [dict get [lindex $found 0] $key]
}

# Read and validate every recipe before writing. Registry paths are explicit so
# private registries can be imported locally without being bundled on the site.
proc ::telemetry::sync_registry_metadata {args} {
    package require tjson
    set catalog {}
    foreach directory $args {
        if {![file isdirectory $directory]} {error "Registry directory does not exist: $directory"}
        foreach path [lsort -ascii [glob -nocomplain -directory $directory -types f */*/ttrek.json]] {
            set channel [open $path r]
            try {
                fconfigure $channel -encoding utf-8
                ::tjson::parse [read $channel] spec
            } finally {::close $channel}
            set version [file tail [file dirname $path]]
            set name [file tail [file dirname [file dirname $path]]]
            set key [list $name $version]
            if {[dict exists $catalog $key]} {error "Duplicate registry package: $name@$version"}
            set patches [glob -nocomplain -types f -directory [file dirname $path] *.diff]
            dict set catalog $key [::registry_metadata::recipe $spec $path ::registry_metadata::local_file $patches]
        }
    }
    apply_registry_metadata $catalog
}

# A script or patch can change independently of its ttrek.json.
proc ::telemetry::sync_package_files {pkg_id previous files} {
    variable connection
    set id [db_value $pkg_id -type integer]
    dict for {filename bytes} $previous {
        if {[dict exists $files $filename] && [dict get $files $filename] eq $bytes} {
            dict unset files $filename
            continue
        }
        db_execute $connection [db_where [db_delete package_files] [db_and \
            [db_eq [db_col pkg_id] $id] [db_eq [db_col filename] [db_value $filename -type text]]]]
    }
    dict for {filename bytes} $files {
        set values [dict create pkg_id $id filename [db_value $filename -type text] content [db_value $bytes -type binary]]
        db_execute $connection [db_values [db_insert package_files] $values -expressions]
    }
}

# Reconcile a complete, validated publication from either Git or local directories.
proc ::telemetry::apply_registry_metadata {catalog} {
    variable connection
    transaction {
        # Avoid rewriting unchanged catalog rows during repeated syncs.
        lock_search_snapshot
        set published_names {}
        foreach row [rows [db_select package_names]] {
            dict set published_names [dict get $row name] [dict get $row first_published_at]
        }
        set published_at [clock seconds]
        set existing {}
        set query [db_join [db_select packages -expr {name, version, pkg_id, description, url, license, tags, languages, listed, recipe, patches, published_at}] \
            package_names -expr {packages.pkg_name_id = package_names.pkg_name_id}]
        foreach row [rows $query] {
            dict set existing [list [dict get $row name] [dict get $row version]] $row
        }
        set previous {}
        foreach row [rows [db_select package_files]] {
            dict set previous [dict get $row pkg_id] [dict get $row filename] [dict get $row content]
        }
        dict for {key metadata} $catalog {
            lassign $key name version
            set files [dict get $metadata files]
            dict unset metadata files
            if {[dict exists $existing $key]} {
                set row [dict get $existing $key]
                set changes {}
                if {![dict get $row listed]} {dict set changes listed [db_value 1 -type integer]}
                if {![dict get $row published_at]} {
                    dict set changes published_at [db_value $published_at -type bigint]
                    dict set changes publication_is_update [db_value [expr {
                        [dict exists $published_names $name] && [dict get $published_names $name] > 0
                    }] -type integer]
                }
                dict for {field value} $metadata {
                    if {[dict get $row $field] ne $value} {
                        dict set changes $field [db_value $value -type text]
                    }
                }
                set pkg_id [dict get $row pkg_id]
            } else {
                set name_id [ensure_row package_names pkg_name_id [dict create name [db_value $name -type text]]]
                set pkg_id [ensure_row packages pkg_id [dict create \
                    pkg_name_id [db_value $name_id -type integer] version [db_value $version -type text]]]
                set changes [dict create listed [db_value 1 -type integer] \
                    published_at [db_value $published_at -type bigint] \
                    publication_is_update [db_value [expr {
                        [dict exists $published_names $name] && [dict get $published_names $name] > 0
                    }] -type integer]]
                dict for {field value} $metadata {dict set changes $field [db_value $value -type text]}
            }
            sync_package_files $pkg_id [dict getdef $previous $pkg_id {}] $files
            if {![dict size $changes]} continue
            db_execute $connection [db_where [db_values [db_update packages] $changes -expressions] \
                [db_eq [db_col pkg_id] [db_value $pkg_id -type integer]]]
            ::tpersist::_raw $connection {
                UPDATE package_names SET first_published_at = :published_at
                WHERE name = :name AND first_published_at = 0
            } [dict create name $name published_at $published_at]
        }
        # Keep telemetry history while removing withdrawn versions from discovery.
        dict for {key row} $existing {
            if {[dict get $row listed] && ![dict exists $catalog $key]} {
                db_execute $connection [db_where [db_values [db_update packages] {listed 0}] \
                    [db_eq [db_col pkg_id] [db_value [dict get $row pkg_id] -type integer]]]
            }
        }
    }
    return [dict size $catalog]
}

# The website reads this catalog, never recipe metadata or a build-time file.
# Telemetry-only package names and withdrawn versions remain outside discovery.
proc ::telemetry::registry_catalog {args} {
    package require tjson
    if {[llength $args] > 1} {error "Expected an optional list of package names"}
    set query [db_join [db_select packages -expr {name, version, description, url, license, tags, languages,
        published_at, first_published_at, publication_is_update}] \
        package_names -expr {packages.pkg_name_id = package_names.pkg_name_id}]
    set predicate [db_eq [db_col listed] [db_value 1 -type integer]]
    if {[llength $args]} {
        set names [lindex $args 0]
        set predicate [db_and $predicate [db_in [db_col name] [lmap name $names {db_value $name -type text}]]]
    }
    set query [db_order_by [db_where $query $predicate] -expr {name, version}]
    set result {}
    foreach row [rows $query] {
        dict set row tags [::registry_metadata::tags [::tjson::json_to_typed [dict get $row tags]] database]
        dict set row languages [::registry_metadata::languages [::tjson::json_to_typed [dict get $row languages]] database]
        lappend result $row
    }
    return $result
}

# Listed rows are the published registry; telemetry-only and withdrawn rows stay hidden.
proc ::telemetry::registry_query {columns name {version {}}} {
    set query [db_join [db_select packages -columns $columns] package_names \
        -expr {packages.pkg_name_id = package_names.pkg_name_id}]
    set query [db_where $query [db_and [db_eq [db_col name] [db_value $name -type text]] \
        [db_eq [db_col listed] [db_value 1 -type integer]]]]
    if {$version ne {}} {
        set query [db_where $query [db_eq [db_col version] [db_value $version -type text]]]
    }
    return $query
}

# Read available registry versions from the SQL catalog.
proc ::telemetry::registry_versions {name} {
    set result {}
    foreach row [rows [registry_query {version recipe} $name]] {
        set recipe [lindex [::tjson::json_to_typed [dict get $row recipe]] 1]
        if {![dict exists $recipe dependencies]} {
            error "Registry recipes need task_sync_website after schema migration"
        }
        dict set result [dict get $row version] [dict get $recipe dependencies]
    }
    return $result
}

# Read one version’s registry recipe from SQL.
proc ::telemetry::registry_recipe {name version} {
    if {$version eq {}} {return {}}
    set row [lindex [registry_batch_rows {recipe patches} {} [list [list $name $version]]] 0]
    if {$row ne {} && [dict get $row recipe] eq {{}}} {
        error "Registry recipes need task_sync_website after schema migration"
    }
    return [dict remove $row pkg_id]
}

# Validate and normalize the shared OS/architecture dimension.
proc ::telemetry::platform {os arch} {
    variable known_arch
    variable known_os
    if {$arch ni $known_arch} {error "unknown telemetry architecture: $arch"}
    dict for {pattern name} $known_os {
        if {[string match $pattern $os]} {return [list $name $arch]}
    }
    error "unknown telemetry OS: $os"
}

# Count a served recipe, including dependencies and clients without telemetry.
# Identified clients retain the existing request event for windowed uniqueness.
proc ::telemetry::recipe_download {name version os arch {environment {}}} {
    set package [lindex [rows [registry_query {pkg_id} $name $version]] 0]
    if {$package ne {}} {count_recipe_ids [list [dict get $package pkg_id]] $os $arch $environment}
}

proc ::telemetry::count_recipe_ids {ids os arch environment} {
    variable connection
    lassign [platform $os $arch] os arch
    transaction {
        set platform_id [ensure_row platforms platform_id [dict create \
            os [db_value $os -type text] arch [db_value $arch -type text]]]
        set params [dict create platform_id $platform_id]
        set counters {}
        set events {}
        foreach pkg_id $ids {
            set key pkg[llength $counters]
            dict set params $key $pkg_id
            lappend counters "(:$key, :platform_id, 1)"
            lappend events "(:timestamp, :env_id, :$key, :platform_id)"
        }
        ::tpersist::_raw $connection "
            INSERT INTO package_download_counts (pkg_id, platform_id, downloads)
            VALUES [join $counters ,]
            ON CONFLICT (pkg_id, platform_id)
            DO UPDATE SET downloads = package_download_counts.downloads + 1
        " $params
        if {[regexp -nocase {^[0-9a-f]{64}$} $environment]} {
            set found [::tpersist::_raw $connection {
                SELECT env_id FROM environments WHERE hash = :hash
                ORDER BY last_seen DESC, env_id DESC LIMIT 1
            } [dict create hash [string tolower $environment]]]
            if {[llength $found]} {
                dict set params env_id [dict get [lindex $found 0] env_id]
                dict set params timestamp [clock seconds]
                ::tpersist::_raw $connection "
                    INSERT INTO req_reg_get_pkg_spec (timestamp, env_id, pkg_id, platform_id)
                    VALUES [join $events ,]
                " $params
            }
        }
    }
}

# Cumulative recipe downloads, separate from reported installation outcomes.
proc ::telemetry::download_stats {name {version {}}} {
    variable connection
    set predicate {}
    set params [dict create name $name]
    if {$version ne {}} {set predicate {AND p.version = :version}; dict set params version $version}
    set result [::tpersist::_raw $connection "
        SELECT pl.os, pl.arch, SUM(c.downloads) AS downloads
        FROM package_download_counts c
        JOIN packages p ON p.pkg_id = c.pkg_id
        JOIN package_names n ON n.pkg_name_id = p.pkg_name_id
        JOIN platforms pl ON pl.platform_id = c.platform_id
        WHERE n.name = :name $predicate
        GROUP BY pl.os, pl.arch ORDER BY pl.os, pl.arch
    " $params]
    lmap row $result {list "[dict get $row os] [dict get $row arch]" [dict get $row downloads]}
}

# Persist the normalized telemetry event.
proc ::telemetry::event {event_type args} {
    variable connection
    variable event_list
    if {![dict exists $event_list $event_type]} {error "unknown telemetry event: $event_type"}
    if {[catch {dict size $args}] || [lsort [dict keys $args]] ne [dict get $event_list $event_type]} {
        error "wrong arguments for telemetry event: $event_type"
    }
    dict for {key value} $args {set [string range $key 1 end] $value}
    if {![regexp -nocase {^[0-9a-f]{64}$} $env]} {error "invalid telemetry environment ID"}
    set hash [db_value [string tolower $env] -type text]
    set now [db_value [clock seconds] -type bigint]
    # Validate before writing any dimensions.
    if {[info exists os]} {
        lassign [platform $os $arch] os arch
    }
    foreach key {install_outcome install_is_toplevel} {
        if {[info exists $key] && [set $key] ni {0 1}} {error "$key must be 0 or 1"}
    }
    transaction {
        if {$event_type eq "register_environment"} {
            set key_id [ensure_row environment_keys key_id [dict create hash $hash] [dict create touched $now]]
            db_execute $connection [db_where [db_values [db_update environment_keys] \
                [dict create touched $now] -expressions] [db_eq [db_col key_id] [db_value $key_id -type integer]]]
            set env_id [ensure_row environments env_id [dict create hash $hash \
                description [db_value $description -type text]] [dict create last_seen $now]]
            db_execute $connection [db_where [db_values [db_update environments] \
                [dict create last_seen $now] -expressions] [db_eq [db_col env_id] [db_value $env_id -type integer]]]
        } else {
            set query [db_where [db_select environments -columns env_id] [db_eq [db_col hash] $hash]]
            set found [rows [db_limit [db_order_by $query -expr {last_seen DESC, env_id DESC}] 1]]
            if {![llength $found]} {error "unknown telemetry environment: $env"}
            set values [dict create env_id [db_value [dict get [lindex $found 0] env_id] -type integer] timestamp $now]
            if {[info exists pkg_name]} {
                set pkg_name_id [ensure_row package_names pkg_name_id [dict create name [db_value $pkg_name -type text]]]
                if {[info exists pkg_version]} {
                    set pkg_id [ensure_row packages pkg_id [dict create \
                        pkg_name_id [db_value $pkg_name_id -type integer] version [db_value $pkg_version -type text]]]
                    dict set values pkg_id [db_value $pkg_id -type integer]
                } else {dict set values pkg_name_id [db_value $pkg_name_id -type integer]}
            }
            if {[info exists os]} {
                set platform_id [ensure_row platforms platform_id [dict create \
                    os [db_value $os -type text] arch [db_value $arch -type text]]]
                dict set values platform_id [db_value $platform_id -type integer]
            }
            foreach key {install_outcome install_is_toplevel} {
                if {[info exists $key]} {dict set values $key [db_value [set $key] -type integer]}
            }
            db_execute $connection [db_values [db_insert $event_type] $values -expressions]
        }
    }
    return
}

# Read the requested aggregate telemetry statistics.
proc ::telemetry::stats {package_name {package_version {}}} {
    set query [db_select [db_table req_pkg_install_event -as ev] -expr {
        pl.os AS os, pl.arch AS arch, COUNT(*) AS total,
        SUM(ev.install_outcome) AS success, COUNT(*) - SUM(ev.install_outcome) AS failure
    }]
    set query [db_join $query [db_table packages -as p] -expr {ev.pkg_id = p.pkg_id}]
    set query [db_join $query [db_table package_names -as n] -expr {p.pkg_name_id = n.pkg_name_id}]
    set query [db_join $query [db_table platforms -as pl] -expr {ev.platform_id = pl.platform_id}]
    set query [db_where $query [db_eq [db_col name -table n] [db_value $package_name -type text]]]
    if {$package_version ne {}} {
        set query [db_where $query [db_eq [db_col version -table p] [db_value $package_version -type text]]]
    }
    set query [db_order_by [db_group_by $query -expr {pl.os, pl.arch}] -expr {pl.os, pl.arch}]
    lmap row [rows $query] {
        list "[dict get $row os] [dict get $row arch]" [dict get $row total] \
            [dict get $row success] [dict get $row failure]
    }
}

source [file join [file dirname [info script]] search-store.tcl]

# Query only published rows and match the exact requested name/version pairs.
proc ::telemetry::registry_batch_rows {columns names {pairs {}}} {
    # Fetch full recipes and their files in one consistent read. Metadata,
    # checksum and dependency queries need only the compact recipe.
    set withFiles [expr {"patches" in $columns}]
    if {$withFiles} {
        set columns [lsearch -all -inline -not -exact $columns pkg_id]
        lappend columns [db_col pkg_id -table packages] filename content
    }
    set query [db_join [db_select packages -columns $columns] package_names \
        -expr {packages.pkg_name_id = package_names.pkg_name_id}]
    if {$withFiles} {
        set query [db_join $query package_files -expr {packages.pkg_id = package_files.pkg_id} -type left]
    }
    if {[llength $pairs]} {
        set predicates {}
        foreach pair $pairs {
            lassign $pair name version
            lappend predicates [db_and [db_eq [db_col name] [db_value $name -type text]] \
                [db_eq [db_col version] [db_value $version -type text]]]
        }
        set filter [db_or {*}$predicates]
    } else {
        set filter [db_in [db_col name] [lmap name $names {db_value $name -type text}]]
    }
    set result [rows [db_where $query [db_and $filter [db_eq [db_col listed] [db_value 1 -type integer]]]]]
    if {!$withFiles} {return $result}
    set packages {}
    set files {}
    foreach row $result {
        set id [dict get $row pkg_id]
        dict set packages $id [dict remove $row filename content]
        if {[dict exists $row filename]} {
            dict set files $id [dict get $row filename] [dict get $row content]
        }
    }
    dict for {id entries} $files {
        dict set packages $id [::registry_metadata::expand [dict get $packages $id] $entries]
    }
    return [dict values $packages]
}
