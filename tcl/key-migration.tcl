#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-License-Identifier: MIT.
#

namespace eval ::site_keys {}

# Read the same definitions the package initializers apply. Only the retired
# tables need site-owned definitions so they can still be backed up.
proc ::site_keys::definitions {} {
    package require tsession::sql
    package require pure-tcl-oauth2-core
    set tables [::telemetry::table_definitions]
    foreach root [list $::tsession::sql::root $::oauth2::store::root \
                       $::ttrek::web::user::root $::ttrek::web::forum::root] {
        set schema [::tpersist::db_read_schema [file join $root sql schema.json]]
        foreach definition [dict get $schema tables] {
            dict set tables [dict get $definition name] $definition
        }
    }
    dict set tables web_user_migrations [::tpersist::db_define_table web_user_migrations {
        name {type varchar length 255 not_null true}
        applied_at {type bigint not_null true}
    } -primary_key name]
    set columns {
        domain      {type varchar length 253 not_null true}
        path        {type varchar length 480 not_null true}
        parent_path {type varchar length 480 not_null true}
        item_type   {type varchar length 24 not_null true}
    }
    foreach column {title source_path published_at markdown markdown_html image_references image_bucket image_prefix} {
        dict set columns $column {type text not_null true}
    }
    foreach table {web_static_blog_items web_static_wiki_items} {
        dict set tables $table [::tpersist::db_define_table $table $columns -primary_key {domain path}]
    }
    return $tables
}

# The type change is the completion marker. Missing tables and columns are
# handled by normal initialization after the migration.
proc ::site_keys::migrate {db dialect} {
    set tables [definitions]
    # Restrict replacement to tables created by the original site. Future
    # packages can add tables without making them part of this migration.
    foreach table {
        environments environment_keys package_names packages platforms
        tsession_sessions oauth2_records web_user_users web_user_profiles
        web_user_limits web_user_registrations web_user_migrations web_user_groups
        web_user_group_members web_user_group_permissions web_user_identities
        web_forum_topics web_forum_replies web_forum_moderation
        web_static_blog_items web_static_wiki_items
    } {
        set definition [dict get $tables $table]
        set keys {}
        dict for {column spec} [dict get $definition columns] {
            if {[dict get $spec type] eq "varchar"} {dict set keys $column [dict get $spec length]}
        }
        if {![dict size $keys]} continue
        set metadata [::tpersist::_schemaTableColumns $db $definition $dialect]
        if {$metadata eq {}} continue
        set changes {}
        dict for {column width} $keys {
            set type [string tolower [dict getdef $metadata types $column {}]]
            if {$type in [list {} "varchar($width)" "character varying($width)"]} continue
            if {$column eq "hash" && $table in {environments environment_keys}} {
                if {$type ni {blob bytea}} {error "Unexpected storage for $table.$column"}
            } elseif {$type ne "text" && !($column eq "path" && $type in {varchar(1024) {character varying(1024)}})} {
                error "Unexpected storage for $table.$column"
            }
            dict set changes $column $width
        }
        if {![dict size $changes]} continue
        if {$dialect eq "postgresql"} {
            ::tpersist::_raw $db "LOCK TABLE \"$table\" IN ACCESS EXCLUSIVE MODE"
        }
        validate $db $dialect $table $changes
        if {$dialect eq "postgresql" && $table in {environments environment_keys package_names packages platforms}} {
            # Alter these in place to keep the event foreign keys and sequences
            # attached to the original tables.
            set clauses {}
            dict for {column width} $changes {
                set clause "ALTER COLUMN \"$column\" TYPE VARCHAR($width)"
                if {$column eq "hash"} {append clause { USING encode("hash", 'hex')}}
                lappend clauses $clause
            }
            ::tpersist::_raw $db "ALTER TABLE \"$table\" [join $clauses {, }]"
        } else {
            rebuild $db $dialect $definition [dict get $metadata columns] $changes
        }
    }
}

# Check before conversion, including on SQLite where VARCHAR(n) alone does
# not enforce a length limit. Never log the contents of a failing key.
proc ::site_keys::validate {db dialect table changes} {
    dict for {column width} $changes {
        if {$column eq "hash"} {
            if {$dialect eq "postgresql"} {
                set invalid {"hash" IS NULL OR octet_length("hash") <> 32}
            } else {
                set invalid {typeof("hash") <> 'blob' OR length("hash") <> 32}
            }
        } else {
            set invalid "length(\"$column\") > $width"
        }
        if {[llength [::tpersist::_raw $db "SELECT 1 FROM \"$table\" WHERE $invalid LIMIT 1"]]} {
            error "Invalid legacy key in $table.$column"
        }
    }
}

# Copy all old columns by name. New columns take the package defaults.
# A failed copy or later initializer rolls the entire schema stage back.
proc ::site_keys::rebuild {db dialect definition columns changes} {
    set table [dict get $definition name]
    set tmp __site_keys_$table
    set names {}
    set expressions {}
    set sequence {}
    foreach column $columns {
        if {![dict exists $definition columns $column]} {error "Unmapped legacy column in $table"}
        set quoted [::tpersist::_quote $column $dialect]
        lappend names $quoted
        if {$column eq "hash" && [dict exists $changes hash]} {
            lappend expressions {lower(hex("hash"))}
        } else {
            lappend expressions $quoted
        }
        if {$dialect eq "sqlite" && [dict getdef $definition columns $column auto_increment false]} {
            set sequence [::tpersist::_raw $db {SELECT seq FROM sqlite_sequence WHERE name = :name} [dict create name $table]]
        }
    }
    if {$dialect eq "postgresql"} {
        ::tpersist::_raw $db "ALTER TABLE \"$table\" RENAME TO \"$tmp\""
        set source $tmp
    } else {
        # SQLite rewrites foreign key targets when renaming the old table.
        # Build the replacement first and rename it only after the copy.
        set source $table
        dict set definition name $tmp
    }
    ::tpersist::db_create_table $db $definition
    set target [dict get $definition name]
    ::tpersist::_raw $db "INSERT INTO \"$target\" ([join $names ,]) SELECT [join $expressions ,] FROM \"$source\""
    ::tpersist::db_drop_table $db $source
    if {$dialect eq "sqlite"} {
        ::tpersist::_raw $db "ALTER TABLE \"$tmp\" RENAME TO \"$table\""
        # Preserve the high water mark even if the latest rows were deleted.
        if {[llength $sequence]} {
            ::tpersist::_raw $db {UPDATE sqlite_sequence SET seq = max(seq, CAST(:previous AS INTEGER)) WHERE name = :name} \
                [dict create name $table previous [dict get [lindex $sequence 0] seq]]
        }
    }
    # The installed packages recreate their own indexes after the old
    # tables release the names. The static content packages are retired.
    if {$table in {web_static_blog_items web_static_wiki_items}} {
        set prefix [string map {_items {}} $table]
        ::tpersist::db_create_index $db ${prefix}_children $table {domain parent_path}
        ::tpersist::db_create_index $db ${prefix}_types $table {domain item_type}
    }
}
