#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
#

namespace eval ::assets {
    variable manifest {}
    variable cdn_origin {}
    variable cdn_prefix {}
}

# Use the installed package versions for both publication and request URLs.
proc ::assets::package_index {} {
    variable packages
    if {![info exists packages]} {
        package require ttrek-web-core 0.3.4
        set pins {}
        foreach name {user forum blog wiki widgets components} {
            set package ttrek-web-$name
            dict set pins $package [package require ${package}::manifest]
        }
        set packages [::ttrek::web::cdn::index $pins]
    }
    return $packages
}

proc ::assets::context {} {
    variable cdn_origin
    variable delivery
    if {$cdn_origin eq {}} {return {}}
    if {![info exists delivery]} {
        set mounts {ttrek-web-user /user ttrek-web-forum /forum ttrek-web-blog /blog ttrek-web-wiki /docs}
        set urls [::ttrek::web::cdn::context {} $mounts [package_index] $cdn_origin]
        # This distribution puts browser files under its configured prefix.
        foreach group {routes package} {
            dict for {key url} [dict get $urls $group] {
                dict set urls $group $key [base_url [string range $url [string length $cdn_origin] end]]
            }
        }
        dict set urls components [base_url [string range [dict get $urls components] [string length $cdn_origin] end]]
        set delivery $urls
    }
    return $delivery
}

proc ::assets::package_files {} {
    set result {}
    dict for {package spec} [package_index] {
        set base /v1/pkg/$package/[dict get $spec version]
        set root [::ttrek::web::core::directory $package]
        foreach path [dict get $spec files] {
            dict set result $base/$path [dict create filename [file join $root $path] \
                type [::ttrek::web::cdn::mime $path] immutable true]
        }
        if {$package eq "ttrek-web-components"} {
            # Publish the editor and just the icons referenced by the account forms.
            set bundle [::ttrek::web::components::resolve markdown-editor]
            set urls [concat [dict get $bundle css] [dict get $bundle module]]
            foreach icon {eye eye-off mail user-round} {
                lappend urls [::ttrek::web::components::icon lucide/$icon]
            }
            foreach url $urls {
                set name [file tail $url]
                dict set result $base/$name [dict create component $name type [::ttrek::web::cdn::mime $name] immutable true]
            }
        }
    }
    return $result
}

# Apply the worker settings and initialize shared site resources.
proc ::assets::configure {settings} {
    variable delivery
    unset -nocomplain delivery
    variable cdn_origin [::content_images::cdn_url $settings]
    variable cdn_prefix {}
    if {$cdn_origin ne {}} {set cdn_prefix [dict get $settings assets_prefix]}
}

# Return bytes for the caller.
proc ::assets::read_bytes {path} {
    set channel [open $path rb]
    try {read $channel} finally {close $channel}
}

# Load the environment-specific application configuration.
proc ::assets::load {root} {
    variable manifest
    set filename [file join $root public asset-manifest.json]
    if {![file isfile $filename]} {
        error "Missing asset manifest; run ttrek run -script build-assets before starting or packaging"
    }
    set manifest [::tjson::json_to_simple [encoding convertfrom utf-8 [read_bytes $filename]]]
    dict for {original versioned} $manifest {
        if {![regexp {^/(css|js)/[a-zA-Z0-9_./-]+\.(css|js)$} $original] ||
            [string first .. $original] >= 0 ||
            ![regexp {^/assets/versioned/(css|js)/[a-zA-Z0-9_./-]+\.([0-9a-f]{16})\.(css|js)$} $versioned -> kind hash ext] ||
            $versioned ne "/assets/versioned[file rootname $original].$hash[file extension $original]"} {
            error "Invalid asset manifest entry: $original"
        }
    }
}

# Resolve an asset directory or stable path for the selected environment.
proc ::assets::base_url {path} {
    variable cdn_origin
    variable cdn_prefix
    if {$cdn_origin ne {}} {return $cdn_origin/$cdn_prefix$path}
    return $path
}

# Resolve a public asset to its configured versioned URL.
proc ::assets::url {path} {
    variable manifest
    if {[dict exists $manifest $path]} {
        set path [dict get $manifest $path]
    } elseif {$path ni {/favicon.ico /assets/favicon.svg}} {
        error "Asset missing from manifest: $path"
    }
    return [base_url $path]
}

# Package layouts carry their own CSP. Add only the configured CDN origin to
# the directives needed by external scripts, stylesheets and favicon images.
proc ::assets::allow_cdn {response} {
    variable cdn_origin
    if {$cdn_origin eq {}} {return $response}
    set policy [::responses::header $response Content-Security-Policy]
    if {$policy eq {}} {return $response}
    set directives {}
    set defaultSources {}
    set hasScriptSource false
    foreach directive [split $policy {;}] {
        set directive [string trim $directive]
        if {$directive eq {}} {continue}
        if {[lindex $directive 0] eq "default-src"} {set defaultSources [lrange $directive 1 end]}
        if {[lindex $directive 0] eq "script-src"} {set hasScriptSource true}
        if {[lindex $directive 0] in {script-src style-src img-src} && $cdn_origin ni $directive} {
            append directive " $cdn_origin"
        }
        lappend directives $directive
    }
    # Account pages inherit script policy from default-src. Permit the CDN
    # script without broadening default-src for other resource types.
    if {!$hasScriptSource && $defaultSources ne {}} {
        lappend directives [join [concat [list script-src] [lsearch -all -inline -not -exact $defaultSources "'none'"] [list $cdn_origin]] { }]
    }
    ::responses::set_header response Content-Security-Policy [join $directives {; }]
    return $response
}

# GET/HEAD use weak comparison, including a list of validators and '*'. Parse
# complete entity tags so a comma inside an opaque tag cannot become a match.
proc ::assets::matches {value etag} {
    set value [string trim $value " \t"]
    if {$value eq "*"} {return 1}
    set matched 0
    while {$value ne {}} {
        if {[string index $value 0] eq ","} {
            set value [string trimleft [string range $value 1 end] " \t"]
            continue
        }
        if {![regexp {^(?:W/)?("[\x21\x23-\x7e\x80-\xff]*")[ \t]*(.*)$} $value -> tag rest]} {return 0}
        if {$tag eq $etag} {set matched 1}
        if {$rest ne {} && [string index $rest 0] ne ","} {return 0}
        set value $rest
    }
    return $matched
}

# Build the response used when this resource is unavailable.
proc ::assets::unavailable {{status 404}} {
    set response [::twebserver::build_response $status text/plain {Asset unavailable}]
    dict set response headers Cache-Control no-store
    return $response
}

# Serve the selected asset with the appropriate response metadata.
proc ::assets::respond {path request type bytes} {
    variable manifest
    set versioned $path
    if {[dict exists $manifest $path]} {set versioned [dict get $manifest $path]}
    set etag {}
    # Trust build-time fingerprints, including retained URLs from older builds.
    if {[string match /assets/versioned/* $versioned] &&
        [regexp {\.([0-9a-f]{16})\.(css|js)$} $versioned -> hash]} {
        set etag "\"sha256-$hash\""
    }
    set policy no-cache
    if {[string match /assets/versioned/* $path] && $etag ne {}} {
        set policy {public, max-age=31536000, immutable}
    } elseif {$path in {/assets/favicon.svg /favicon.ico}} {
        # Three months (90 days).
        set policy {public, max-age=7776000}
    }
    set headers [dict create content-type $type Cache-Control $policy]
    if {$etag ne {}} {dict set headers ETag $etag}
    return [dict create statusCode 200 headers $headers isBase64Encoded true \
        body [binary encode base64 -maxlen 0 $bytes]]
}
