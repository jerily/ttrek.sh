#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
#

# Editorial configuration is loaded once per worker. Published metadata is read
# on each homepage request so syncs reach warm workers without invalidation.
namespace eval ::homepage {
    variable config {autoplay false slides {}}
}

# Apply the worker settings and initialize shared site resources.
proc ::homepage::configure {root} {
    variable config
    set config {autoplay false slides {}}
    if {[catch {
        set json [encoding convertfrom utf-8 [::assets::read_bytes [file join $root etc homepage.json]]]
        set node [::tjson::json_to_typed $json]
        if {[lindex $node 0] ne "M"} {error "expected an object"}
        set fields [lindex $node 1]
        if {[dict get $fields version] ne {N 1} ||
            [lindex [dict get $fields slides] 0] ne "L" ||
            [lindex [dict get $fields autoplay] 0] ne "BOOL"} {
            error "expected version 1, slides array and autoplay boolean"
        }
        set config [::tjson::json_to_simple $json]
    } message]} {
        puts stderr "Homepage showcase disabled: $message"
    }
}

# Encode ordinary fields as explicit JSON strings.
proc ::homepage::text_fields {values} {
    set result {}
    dict for {key value} $values {dict set result $key [list S $value]}
    return $result
}

# Build the database-backed content stores for the homepage.
proc ::homepage::stores {} {
    set settings [::site::config]
    if {![dict exists $settings content_connection]} {
        if {[catch {::site::database}]} {return {}}
        set settings [::site::config]
    }
    set images {}
    if {[dict exists $settings content_images]} {set images [dict get $settings content_images]}
    ::content_images::database_stores [dict get $settings content_connection] $images
}

# Reuse the content package's published image references and URL resolver.
# Signed URLs are generated for this response, never kept in a metadata cache.
proc ::homepage::image {entry store item} {
    set source [dict get $entry image]
    lassign [::content_images::image_source $source] normalized fragment
    if {$normalized ne $source || $fragment ne {}} {error "invalid showcase image"}
    foreach key {image_width image_height} {
        if {![string is integer -strict [dict get $entry $key]] || [dict get $entry $key] < 1} {
            error "invalid image dimensions"
        }
    }
    set image [dict create src /homepage/images/[dict get $entry id] \
        alt [dict get $entry image_alt] width [dict get $entry image_width] height [dict get $entry image_height]]
    if {[dict get $store -s3] ne {}} {
        set references [::content_images::references [::cmark_gfm::render_gfm_html [dict get $item markdown]]]
        if {![dict exists $references $source]} {error "Showcase image is not in the published page"}
        dict set image src [::content_images::image_url [dict get $store -s3] $source]
    } else {
        set filename [file join [::site::root] content docs $source]
        if {![file isfile $filename] || [::content_images::image_type $filename] eq {}} {
            error "showcase image is unavailable: $source"
        }
    }
    ::views::render homepage-image.html.jinja [text_fields $image]
}

proc ::homepage::page_summaries {store paths} {
    if {![llength $paths]} {return {}}
    set query [::tpersist::db_select web_wiki_items -columns {path markdown}]
    set query [::tpersist::db_where $query -expr {active = TRUE AND item_type = 'page'}]
    set query [::tpersist::db_where $query [::tpersist::db_in [::tpersist::db_col path] \
        [lmap path $paths {::tpersist::db_value $path -type text}]]]
    set pages {}
    foreach row [dict get [::ttrek::web::wiki::execute $store $query] rows] {
        dict set pages [dict get $row path] $row
    }
    return $pages
}

proc ::homepage::latest_post {store} {
    set query [::ttrek::web::blog::posts_query $store -columns {path title published_at}]
    lindex [dict get [::tpersist::db_execute [dict get $store -connection] [::tpersist::db_limit $query 1]] rows] 0
}

# Resolve the configured resource using its validated settings.
proc ::homepage::resolve {entries stores} {
    set slides {}
    set seen {}
    set pages {}
    set paths {}
    set names {}
    foreach entry $entries {
        if {![dict exists $entry type]} continue
        if {[dict get $entry type] in {example doc} && [dict exists $entry path] &&
            ![catch {::ttrek::web::wiki::canonical_path [dict get $entry path]} path]} {lappend paths $path}
        if {[dict get $entry type] eq "packages" && [dict exists $entry packages]} {
            lappend names {*}[lrange [dict get $entry packages] 0 2]
        }
    }
    # Either collection may be unavailable independently during provisioning.
    catch {set pages [page_summaries [dict get $stores wiki] $paths]}
    set catalog {}
    if {[llength $names]} {
        catch {set catalog [::recipe_search::catalog_entries [::recipe_search::database registry_catalog [lsort -unique $names]]]}
    }
    foreach entry $entries {
        try {
            set id [dict get $entry id]
            if {![regexp {^[a-z][a-z0-9-]*$} $id] || $id in $seen} {continue}
            set type [dict get $entry type]
            set fields [text_fields [dict create id $id type $type \
                label [dict get $entry label] kicker [dict get $entry kicker] \
                link_text [dict get $entry link_text]]]
            switch -- $type {
                example - doc {
                    set path [dict get $entry path]
                    ::ttrek::web::wiki::canonical_path $path
                    if {![dict exists $pages $path]} {continue}
                    foreach key {title description} {dict set fields $key [list S [dict get $entry $key]]}
                    dict set fields url [list S /docs$path]
                    if {$type eq "example"} {
                        set item [dict get $pages $path]
                        dict set fields image_html [list S [image $entry [dict get $stores wiki] $item]]
                        dict set fields preview_label [list S [dict get $entry preview_label]]
                    } else {
                        dict set fields commands [list S [dict get $entry commands]]
                    }
                }
                latest_blog {
                    set store [dict get $stores blog]
                    if {[dict exists $entry path]} {
                        set post [::ttrek::web::blog::load $store [dict get $entry path]]
                    } else {
                        set post [latest_post $store]
                    }
                    if {$post eq {}} {continue}
                    set path [dict get $post path]
                    ::ttrek::web::blog::canonical_path $path
                    dict set fields title [list S [dict get $post title]]
                    dict set fields date [list S [dict get $post published_at]]
                    dict set fields url [list S /blog$path]
                    dict set fields description {S {Release notes, practical guides, and news from ttrek.}}
                    dict set fields note {S {Ideas for your next Tcl project.}}
                    dict set fields version {S {}}
                    if {[dict exists $entry path]} {
                        foreach key {description version note} {
                            dict set fields $key [list S [dict get $entry $key]]
                        }
                    }
                }
                packages {
                    set names [lrange [dict get $entry packages] 0 2]
                    if {![llength $names]} {continue}
                    set cards {}
                    foreach name $names {
                        if {![dict exists $catalog $name]} {continue}
                        lappend cards [list M [text_fields [dict create name $name \
                            description [dict get $catalog $name description] url /package/$name]]]
                    }
                    if {![llength $cards]} {continue}
                    foreach key {title description} {dict set fields $key [list S [dict get $entry $key]]}
                    dict set fields url {S /packages}
                    dict set fields packages [list L $cards]
                }
                default {continue}
            }
            lappend slides [list M $fields]
            lappend seen $id
        } on error {message options} {
            puts stderr "Skipping unavailable homepage entry: $message"
        }
        if {[llength $slides] == 5} {break}
    }
    return [list L $slides]
}

# Assemble the homepage content and presentation fields.
proc ::homepage::data {} {
    variable config
    set stores {}
    catch {set stores [stores]}
    dict create slides [resolve [dict get $config slides] $stores] \
        autoplay [list BOOL [dict get $config autoplay]]
}

# With image storage disabled, serve only images explicitly selected in the
# trusted configuration. No request-supplied path is used to read a file.
proc get_homepage_image_handler {ctx req} {
    set id [::twebserver::get_path_param $req id]
    foreach entry [dict get $::homepage::config slides] {
        if {[dict get $entry id] ne $id || [dict get $entry type] ne "example"} {continue}
        set source [dict get $entry image]
        lassign [::content_images::image_source $source] normalized fragment
        if {$normalized ne $source || $fragment ne {}} {break}
        set filename [file join [::site::root] content docs $source]
        set type [::content_images::image_type $filename]
        if {$type eq {} || ![file isfile $filename]} {break}
        return [::assets::respond /homepage/images/$id $req $type [::assets::read_bytes $filename]]
    }
    return [::assets::unavailable]
}
