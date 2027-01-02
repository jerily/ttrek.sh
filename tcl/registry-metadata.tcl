#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
#

namespace eval ::registry_metadata {}

# Tags are optional metadata; callers use an empty list when the field is absent.
proc ::registry_metadata::tags {typed {path recipe}} {
    string_list tags $typed $path
}

proc ::registry_metadata::languages {typed {path recipe}} {
    string_list languages $typed $path
}

proc ::registry_metadata::string_list {field typed path} {
    if {[lindex $typed 0] ne "L"} {error "$field must be an array of strings in $path"}
    set result {}
    foreach item [lindex $typed 1] {
        lassign $item type text
        if {$type ne "S"} {error "$field must be an array of strings in $path"}
        if {$text eq {} || [string length [encoding convertto utf-8 $text]] > 255 ||
            [regexp {[\x00-\x1f\x7f]} $text]} {
            error "$field must contain nonempty single-line strings of at most 255 bytes in $path"
        }
        lappend result $text
    }
    return [lsort -ascii -unique $result]
}

proc ::registry_metadata::local_file {path} {
    if {![file exists $path] || [file type $path] ne "file"} {
        if {[string match *.diff $path]} {error "Patch must be a regular file: $path"}
        error "Recipe script must be a regular file in its recipe directory: $path"
    }
    set fp [open $path rb]
    try {read $fp} finally {close $fp}
}

# Use the same commit for the manifest, file-backed scripts and binary patches.
proc ::registry_metadata::git_file {git revision path} {
    {*}$git read-file registry $path -ref $revision -binary
}

# Read the public registry before taking a database lock. No working tree or
# saved Git snapshot is needed to reconcile against the published catalog.
proc ::registry_metadata::public_catalog {} {
    package require ttrek-web-git 0.3.0
    set work [file tempdir]
    try {
        set service [::ttrek::web::git::create -directory $work -scope public \
            -repositories {registry https://github.com/jerily/ttrek-registry.git}]
        set git [dict get [$service bindings {clone read-dir read-file}] git]
        set revision [dict get [{*}$git clone registry -depth 1] current]
        set recipes {}
        set patches {}
        foreach entry [{*}$git read-dir registry -recursive -ref $revision] {
            set path [dict get $entry path]
            if {![regexp {^([^/]+)/([^/]+)/(ttrek\.json|[^/]+\.diff)$} $path -> name version file]} continue
            if {[dict get $entry type] ne "file"} {error "Expected a regular registry file: $path"}
            set key [list $name $version]
            if {$file eq "ttrek.json"} {
                dict set recipes $key $path
            } else {
                dict lappend patches $key $path
            }
        }
        if {![dict size $recipes]} {error "The public registry contains no recipes"}
        set reader [list ::registry_metadata::git_file $git $revision]
        set catalog {}
        dict for {key path} $recipes {
            ::tjson::parse [{*}$git read-file registry $path -ref $revision] spec
            dict set catalog $key [recipe $spec $path $reader [dict getdef $patches $key {}]]
        }
        return $catalog
    } finally {
        if {[info exists service]} {$service destroy}
        file delete -force $work
    }
}

# Validate every command but read each referenced file only once per version.
proc ::registry_metadata::script_files {scripts_typed directory {reader ::registry_metadata::local_file}} {
    lassign $scripts_typed type scripts
    if {$type ne "M"} {error "recipe scripts must be an object"}
    set files {}
    dict for {name script} $scripts {
        if {$name eq {}} {error "recipe script names must not be empty"}
        lassign $script type value
        if {$type eq "S"} continue
        if {$type ne "M" || ![dict exists $value file] ||
            [dict size $value] != 1 + [dict exists $value args] + [dict exists $value package] ||
            [lindex [dict get $value file] 0] ne "S"} {
            error "recipe scripts must have string bodies or a file reference with optional package and args"
        }
        if {[dict exists $value args]} {
            lassign [dict get $value args] args_type args
            if {$args_type ne "L"} {error "recipe script args must be an array of strings"}
            foreach arg $args {
                if {[lindex $arg 0] ne "S"} {error "recipe script args must be an array of strings"}
            }
        }
        set filename [lindex [dict get $value file] 1]
        if {[dict exists $value package]} {
            lassign [dict get $value package] kind package
            if {$kind ne "S" || ($package ne "<self>" && ($package in {. ..} || ![regexp {^[A-Za-z0-9._+-]+$} $package]))} {
                error "script package must be a package name or <self>"
            }
            if {$filename eq {} || [string first \x00 $filename] >= 0 ||
                [file pathtype $filename] ne "relative" || ".." in [file split $filename]} {
                error "script file must be a nonempty relative path without '..'"
            }
            continue
        }
        if {![regexp {^[A-Za-z0-9._+-]+$} $filename] || $filename in {. ..}} {
            error "Invalid recipe script filename"
        }
        if {[dict exists $files $filename]} continue
        set bytes [{*}$reader [file join $directory $filename]]
        set body [encoding convertfrom -profile strict utf-8 $bytes]
        if {[string first \u0000 $body] >= 0} {error "Recipe script must not contain NUL bytes"}
        dict set files $filename $bytes
    }
    return $files
}

# Expand local references from the published bytes. Inline scripts and
# installed-package references pass through exactly as supplied.
proc ::registry_metadata::resolve_scripts {scripts_typed files} {
    set scripts [lindex $scripts_typed 1]
    dict for {name script} $scripts {
        lassign $script type value
        if {$type eq "S" || [dict exists $value package]} continue
        set filename [lindex [dict get $value file] 1]
        set body [encoding convertfrom -profile strict utf-8 [dict get $files $filename]]
        set presets {}
        foreach arg [lindex [dict getdef $value args {L {}}] 1] {
            append presets " '" [string map [list ' {'"'"'}] [lindex $arg 1]] "'"
        }
        if {$presets ne {}} {
            # Return a self-contained shell body with literal presets before runtime arguments.
            set position 0
            if {[string range $body 0 1] eq "#!"} {
                set position [string first \n $body]
                if {$position < 0} {
                    append body \n
                    set position [string length $body]
                } else {incr position}
            }
            set body "[string range $body 0 $position-1]set --$presets \"\$@\"\n[string range $body $position end]"
        }
        dict set scripts $name [list S $body]
    }
    return [list M $scripts]
}

# Keep the recipe's original references. Store scripts and binary patches once.
proc ::registry_metadata::recipe {spec path reader patchPaths} {
    if {![::tjson::is_object $spec]} {error "Expected a recipe object in $path"}
    set recipe [lindex [::tjson::to_typed $spec] 1]
    foreach field {dependencies build scripts} {
        if {![dict exists $recipe $field]} {dict set recipe $field {M {}}}
        if {[lindex [dict get $recipe $field] 0] ne "M"} {
            error "$field must be an object in $path"
        }
    }
    set files [script_files [dict get $recipe scripts] [file dirname $path] $reader]
    foreach patch $patchPaths {
        set filename [file tail $patch]
        if {![dict exists $files $filename]} {dict set files $filename [{*}$reader $patch]}
    }
    # Clear the legacy inline patch payload when a version is republished.
    set metadata [dict create recipe [::tjson::typed_to_json [list M $recipe]] patches {{}} files $files]
    foreach field {tags languages} {
        set values {}
        if {[::tjson::has_object_item $spec $field]} {
            set values [::registry_metadata::$field [::tjson::to_typed [::tjson::get_object_item $spec $field]] $path]
        }
        dict set metadata $field [::tjson::typed_to_json [list L [lmap value $values {list S $value}]]]
    }
    foreach field {description url license} {
        if {![::tjson::has_object_item $spec $field]} continue
        set item [::tjson::get_object_item $spec $field]
        if {![::tjson::is_string $item]} {error "$field must be a string in $path"}
        dict set metadata $field [::tjson::get_valuestring $item]
    }
    return $metadata
}

# Reconstruct the public response without reading the repository at request time.
proc ::registry_metadata::expand {row files} {
    set recipe [lindex [::tjson::json_to_typed [dict get $row recipe]] 1]
    dict set recipe scripts [resolve_scripts [dict get $recipe scripts] $files]
    dict set row recipe [::tjson::typed_to_json [list M $recipe]]
    set patches {}
    foreach filename [lsort -ascii [dict keys $files *.diff]] {
        dict set patches $filename [list S [binary encode base64 -maxlen 0 [dict get $files $filename]]]
    }
    dict set row patches [::tjson::typed_to_json [list M $patches]]
    return $row
}

# Compare semantic versions numerically; stable releases follow prereleases.
proc ::registry_metadata::compare_versions {a b} {
    set pattern {^([0-9]+)\.([0-9]+)\.([0-9]+)(?:-([^+]+))?(?:\+.*)?$}
    if {![regexp $pattern $a -> ax ay az ap] || ![regexp $pattern $b -> bx by bz bp]} {
        return [string compare $a $b]
    }
    foreach x [list $ax $ay $az] y [list $bx $by $bz] {
        if {$x != $y} {return [expr {$x < $y ? -1 : 1}]}
    }
    if {$ap eq $bp} {return 0}
    if {$ap eq {}} {return 1}
    if {$bp eq {}} {return -1}
    set aa [split $ap .]
    set bb [split $bp .]
    foreach x $aa y $bb {
        if {$x eq $y} continue
        if {$x eq {}} {return -1}
        if {$y eq {}} {return 1}
        set xn [string is digit -strict $x]
        set yn [string is digit -strict $y]
        if {$xn && $yn} {return [expr {$x < $y ? -1 : 1}]}
        if {$xn != $yn} {return [expr {$xn ? -1 : 1}]}
        return [string compare $x $y]
    }
    return 0
}
