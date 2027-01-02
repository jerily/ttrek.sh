# SPDX-License-Identifier: MIT
# Templates are resolved by name, with one parsed cache per composition.
namespace eval ::views {
    variable templates {}
    variable environments {}
}

proc ::views::init {directory {validate true}} {
    variable template_directory [file normalize $directory]
    variable templates {}
    variable environments
    dict for {key command} $environments {catch {$command destroy}}
    set environments {}
    ::assets::load [file dirname $directory]
    set fields {}
    foreach path [concat [dict keys $::assets::manifest] {/favicon.ico /assets/favicon.svg}] {
        dict set fields $path [list S [::assets::url $path]]
    }
    variable asset_urls [::tjson::typed_to_json [list M $fields]]
    if {$validate} {
        package require jinja2 0.2.0
        foreach path [glob -directory $directory *.html.jinja] {load [file tail $path]}
        dict for {name text} $templates {::jinja2::validate $text -templates [dict merge [::ttrek::web::core::widget_templates] $templates] -path $name}
    }
}

# Both template names and files must remain inside their trusted asset directory.
proc ::views::read_template {directory name} {
    if {![regexp {^[A-Za-z0-9_./-]+\.html\.jinja$} $name] ||
        [file pathtype $name] ne "relative" || [regexp {(^|/)(\.?\.?)(/|$)} $name]} {
        error "Invalid template name: $name"
    }
    set path $directory
    foreach part [split $name /] {
        set path [file join $path $part]
        if {[file type $path] eq "link"} {error "Template symlinks are not supported: $name"}
    }
    set channel [open $path r]
    try {chan configure $channel -encoding utf-8; read $channel} finally {close $channel}
}

proc ::views::load {name} {
    variable template_directory
    variable templates
    variable asset_urls
    if {[dict exists $templates $name]} {return [dict get $templates $name]}
    set text [read_template $template_directory $name]
    foreach {reference asset} [regexp -all -inline {asset_urls\['([^']+)'\]} $text] {::assets::url $asset}
    if {![regexp {\{%[-+]?\s*extends\M} $text]} {set text "{% set asset_urls = $asset_urls %}$text"}
    dict set templates $name $text
    return $text
}

# Return the Tcl package and site layout for a composition.
proc ::views::package_info {kind} {
    switch -- $kind {
        account {return {ttrek-web-user account-master.html.jinja}}
        forum {return {ttrek-web-forum forum-master.html.jinja}}
        wiki {return {ttrek-web-wiki docs-master.html.jinja}}
        blog {return {ttrek-web-blog blog-master.html.jinja}}
        default {error "Unknown template composition: $kind"}
    }
}

# Compose each package through its own template API. Blog and Wiki own
# their rendering, while User and Forum support a cached host renderer.
proc ::views::composition {kind} {
    lassign [package_info $kind] package master
    set templates [dict create master.html.jinja [load master.html.jinja]]
    dict create master_template [load $master] templates $templates
}

proc ::views::package_templates {kind {validate false}} {
    lassign [package_info $kind] package master
    package require $package
    set settings [composition $kind]
    switch -- $kind {
        wiki - blog {
            set available [::ttrek::web::${kind}::page_templates [dict create -config $settings]]
            if {$validate} {
                dict for {name text} $available {::jinja2::validate $text -templates $available -path $name}
            }
            return $available
        }
        account {set provider ::ttrek::web::user::prepare_templates}
        forum {set provider ::ttrek::web::forum::prepare_templates}
    }
    $provider [dict merge $settings [dict create validate_templates $validate]]
}

proc ::views::environment {kind {overrides {}}} {
    variable environments
    set key [list $kind $overrides]
    if {![dict exists $environments $key]} {
        package require jinja2 0.2.0
        if {$kind eq "site"} {
            set env [::jinja2::environment -loader ::views::load -templates $overrides]
        } else {
            set env [::jinja2::environment -templates [dict merge [package_templates $kind] $overrides]]
        }
        dict set environments $key $env
    }
    dict get $environments $key
}

proc ::views::render {name fields} {
    stamp_year [[environment site] render $name [::tjson::typed_to_json [list M $fields]]]
}

proc ::views::render_package {kind name json {overrides {}}} {
    [environment $kind $overrides] render $name $json
}

proc ::views::mount_settings {kind} {
    if {$kind in {wiki blog}} {
        return [dict merge [composition $kind] [dict create ${kind}_allow_create false ${kind}_show_revisions false]]
    }
    dict create validate_templates false template_renderer [list ::views::render_package $kind]
}

proc ::views::names {directory {prefix {}}} {
    set result {}
    foreach path [lsort [glob -nocomplain -directory $directory *]] {
        set name $prefix[file tail $path]
        if {[file type $path] eq "directory"} {
            lappend result {*}[names $path $name/]
        } elseif {[string match *.html.jinja $name]} {lappend result $name}
    }
    return $result
}

# Eager mode uses the same loader/cache; loading does not render or access SQL.
proc ::views::prewarm {} {
    variable template_directory
    set env [environment site]
    foreach name [names $template_directory] {$env load $name}
    set kinds {wiki blog}
    if {[dict exists [::site::config] account]} {lappend kinds account forum}
    foreach kind $kinds {
        if {$kind in {wiki blog}} {
            package_templates $kind
        } else {
            set env [environment $kind]
            foreach name [dict keys [package_templates $kind]] {$env load $name}
        }
    }
}

# Check the host and every package composition without connecting to SQL.
proc ::views::validate_all {{monitorMaster request-monitor-master.html.jinja}} {
    variable templates
    variable template_directory
    package require jinja2 0.2.0
    foreach name [names $template_directory] {load $name}
    set available [dict merge [::ttrek::web::core::widget_templates] $templates]
    dict for {name text} $templates {::jinja2::validate $text -templates $available -path $name}
    foreach kind {account forum wiki blog} {package_templates $kind true}
    ::jinja2::validate [load $monitorMaster] -templates $available -path $monitorMaster
    package require ttrek-web-reqmon
    package require ttrek-web-widgets
    set registry [::ttrek::web::widgets::Registry new]
    try {
        foreach {package name} {ttrek-web-user user/manage_accounts ttrek-web-reqmon reqmon/overview ttrek-sh-registry registry/manage} {
            $registry register $package {}
            $registry collect $name
        }
        set name widgets/registry/manage.jinja
        ::jinja2::validate [dict get [$registry templates] $name] -templates [$registry templates] -path $name
    } finally {$registry destroy}
    return
}

# Content packages render their own JSON contexts. Fill the host layout's
# trusted marker after rendering so every page uses the clock on each request.
proc ::views::stamp_year {html} {
    string map [list {<!-- ttrek-current-year -->} [clock format [clock seconds] -format %Y]] $html
}

# Encode a sequence as explicit JSON strings.
proc ::views::strings {values} {
    return [list L [lmap value $values {list S $value}]]
}

# Encode platform totals as typed JSON table rows.
proc ::views::download_stats {rows} {
    set values {}
    foreach row $rows {
        lassign $row platform downloads
        lappend values [list L [list [list S $platform] [list N $downloads]]]
    }
    return [list L $values]
}

# Encode installation totals as typed JSON table rows.
proc ::views::platform_stats {rows} {
    set values {}
    foreach row $rows {
        lassign $row platform total success failure
        lappend values [list L [list [list S $platform] [list N $total] \
            [list N $success] [list N $failure]]]
    }
    return [list L $values]
}
