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

# Resolve recipe script files into the registry metadata.
proc ::registry_metadata::resolve_scripts {scripts_typed directory} {
    lassign $scripts_typed type scripts
    if {$type ne "M"} {error "recipe scripts must be an object"}
    set result {}
    dict for {name script} $scripts {
        if {$name eq {}} {error "recipe script names must not be empty"}
        lassign $script type value
        if {$type eq "S"} {
            lappend result $name $script
            continue
        }
        if {$type ne "M" || ![dict exists $value file] ||
            [dict size $value] != 1 + [dict exists $value args] + [dict exists $value package] ||
            [lindex [dict get $value file] 0] ne "S"} {
            error "recipe scripts must have string bodies or a file reference with optional package and args"
        }
        set presets {}
        if {[dict exists $value args]} {
            lassign [dict get $value args] args_type args
            if {$args_type ne "L"} {error "recipe script args must be an array of strings"}
            foreach arg $args {
                lassign $arg arg_type arg_value
                if {$arg_type ne "S"} {error "recipe script args must be an array of strings"}
                append presets " '" [string map [list ' {'"'"'}] $arg_value] "'"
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
            lappend result $name $script
            continue
        }
        if {![regexp {^[A-Za-z0-9._+-]+$} $filename] || $filename in {. ..}} {
            error "Invalid recipe script filename"
        }
        set path [file join $directory $filename]
        if {![file exists $path] || [file type $path] ne "file"} {
            error "Recipe script must be a regular file in its recipe directory: $path"
        }
        set fp [open $path rb]
        try {
            set body [encoding convertfrom utf-8 [read $fp]]
        } finally {
            close $fp
        }
        if {[string first \u0000 $body] >= 0} {error "Recipe script must not contain NUL bytes"}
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
        lappend result $name [list S $body]
    }
    return [list M $result]
}

# Store a complete, self-contained recipe. HTTP handlers never open source files.
proc ::registry_metadata::payload {spec path} {
    set recipe [lindex [::tjson::to_typed $spec] 1]
    foreach field {dependencies build scripts} {
        if {![dict exists $recipe $field]} {dict set recipe $field {M {}}}
        if {[lindex [dict get $recipe $field] 0] ne "M"} {
            error "$field must be an object in $path"
        }
    }
    dict set recipe scripts [resolve_scripts [dict get $recipe scripts] [file dirname $path]]
    set patches {}
    foreach patch [lsort -ascii [glob -nocomplain -types f -directory [file dirname $path] *.diff]] {
        if {[file type $patch] ne "file"} {error "Patch must be a regular file: $patch"}
        set channel [open $patch rb]
        try {set bytes [read $channel]} finally {close $channel}
        dict set patches [file tail $patch] [list S [binary encode base64 -maxlen 0 $bytes]]
    }
    return [dict create recipe [::tjson::typed_to_json [list M $recipe]] \
        patches [::tjson::typed_to_json [list M $patches]]]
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
