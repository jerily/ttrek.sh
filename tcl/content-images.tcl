source [file join [file dirname [info script]] private-config.tcl]
# 
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
# 

# Share image-store clients across the content collections.
namespace eval ::content_images {variable clients {}}

# One production toggle and imported origin for images and browser assets.
proc ::content_images::cdn_url {settings} {
    if {$settings eq {} || [::app_config::mode] ne "PROD" || ![dict get $settings cloudfront_enabled]} {return {}}
    if {![info exists ::env(CONTENT_IMAGES_CLOUDFRONT_URL)] ||
            ![regexp {^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?/?$} $::env(CONTENT_IMAGES_CLOUDFRONT_URL)]} {
        error "CloudFront requires the HTTPS CONTENT_IMAGES_CLOUDFRONT_URL imported by SAM"
    }
    return [string trimright $::env(CONTENT_IMAGES_CLOUDFRONT_URL) /]
}

# The host owns one SDK client per settings dictionary in each worker. Both
# packages borrow it; credentials come from the SDK's refreshing provider chain.
proc ::content_images::options {settings kind {uploadMissing {}}} {
    switch -- $kind {
        wiki {set directoryKey docs_directory; set collection docs}
        blog {set directoryKey blog_directory; set collection blog}
        default {error "Unknown content collection: $kind"}
    }
    if {$settings eq {} || [dict get $settings bucket] eq {}} {return {}}
    if {$uploadMissing eq {}} {set uploadMissing [expr {[::app_config::mode] eq "LOCAL"}]}
    set s3 [dict create client [client $settings] bucket [dict get $settings bucket] \
        prefix [dict get $settings prefix]/$collection url_expiry_seconds [dict get $settings url_expiry_seconds] \
        http_endpoint [dict get $settings endpoint] upload_missing $uploadMissing]
    set cdn [cdn_url $settings]
    if {$cdn ne {}} {dict set s3 cdn_url $cdn}
    return [list -images-directory [dict get $settings $directoryKey] -s3 $s3]
}

proc ::content_images::client {settings} {
    variable clients
    package require pure-tcl-aws-s3 1.0.0
    set clientSettings [dict create region [dict get $settings region]]
    set endpoint [dict get $settings endpoint]
    if {$endpoint ne {}} {
        dict set clientSettings endpoint $endpoint
        dict set clientSettings aws_access_key_id local
        dict set clientSettings aws_secret_access_key local
    }
    if {![dict exists $clients $clientSettings]} {
        dict set clients $clientSettings [::aws::s3::create $clientSettings]
    }
    return [dict get $clients $clientSettings]
}

# Accept only portable, collection-relative keys. The same checks run before
# publishing a file and before asking the SDK to sign a read.
proc ::content_images::image_type {name} {
    dict getdef {.jpg image/jpeg .jpeg image/jpeg .png image/png .gif image/gif .svg image/svg+xml .webp image/webp} \
        [string tolower [file extension $name]] {}
}

proc ::content_images::image_source {source} {
    if {![regexp {^(images/(?:[A-Za-z0-9_-][A-Za-z0-9_.-]*/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*)(#[A-Za-z0-9_.-]+)?$} $source -> name fragment] ||
            [image_type $name] eq {} || [string match *-orig.* $name]} {
        error "Invalid image path: $source"
    }
    list $name $fragment
}

proc ::content_images::references {html} {
    set result {}
    foreach {match source} [regexp -all -inline {<img src="([^"]*)"} $html] {
        dict set result $source [image_source $source]
    }
    return $result
}

proc ::content_images::image_url {settings source} {
    lassign [image_source $source] name fragment
    set key [dict get $settings prefix]/$name
    set origin [dict getdef $settings cdn_url {}]
    if {$origin ne {}} {return $origin/$key$fragment}
    set url [::aws::s3::generate_presigned_url -method GET -expire [dict get $settings url_expiry_seconds] \
        [dict get $settings client] [dict get $settings bucket] $key]
    set endpoint [dict get $settings http_endpoint]
    if {($endpoint eq {} ? ![string match https://* $url] : [string first "$endpoint/" $url] != 0) ||
            [regexp {[\x00-\x20\x7f]} $url] || ![regexp {[?&]X-Amz-Signature=[0-9a-fA-F]{64}(&|$)} $url]} {
        error "S3 did not return a signed image URL"
    }
    return $url$fragment
}

proc ::content_images::render {store markdown} {
    set html [::cmark_gfm::render_gfm_html $markdown]
    set s3 [dict get $store -s3]
    if {$s3 eq {}} {return $html}
    set changes {}
    dict for {source reference} [references $html] {
        set url [string map {& &amp; \" &quot; < &lt; > &gt;} [image_url $s3 $source]]
        lappend changes "<img src=\"$source\"" "<img src=\"$url\""
    }
    string map $changes $html
}

# Stage Markdown only. Neither images nor source archive directories should
# become navigable folders. Discover references in rendered HTML so examples
# inside fenced code never trigger file reads.
proc ::content_images::collect {directory dest imageRoot filesVar} {
    upvar 1 $filesVar files
    if {[file type $directory] ne "directory"} {error "Invalid content directory: $directory"}
    foreach path [glob -nocomplain -directory $directory *] {
        set name [file tail $path]
        switch [file type $path] {
            link {error "Symbolic links are not content sources: $name"}
            directory {
                if {$name ne "images"} {collect $path [file join $dest $name] $imageRoot files}
            }
            file {
                if {[string tolower [file extension $name]] ni {.md .markdown}} continue
                file mkdir $dest
                file copy $path [file join $dest $name]
                set channel [open $path r]
                try {
                    chan configure $channel -encoding utf-8
                    set html [::cmark_gfm::render_gfm_html [read $channel]]
                } finally {close $channel}
                dict for {source reference} [references $html] {
                    set relative [lindex $reference 0]
                    set filename $imageRoot
                    foreach part [file split $relative] {
                        set filename [file join $filename $part]
                        if {[file type $filename] eq "link"} {error "Symbolic links are not images: $relative"}
                    }
                    if {![file isfile $filename]} {error "Missing image: $relative"}
                    dict set files $relative $filename
                }
            }
        }
    }
}

proc ::content_images::publish {settings files} {
    set client [dict get $settings client]
    set bucket [dict get $settings bucket]
    dict for {relative filename} $files {
        set key [dict get $settings prefix]/$relative
        if {$key in [$client ls $bucket $key]} {
            close [file tempfile downloaded]
            try {
                $client get $bucket $key $downloaded
                if {[bytes $downloaded] eq [bytes $filename]} continue
            } finally {file delete $downloaded}
        }
        $client put $bucket $key $filename [image_type $filename]
    }
}

proc ::content_images::bytes {filename} {
    set channel [open $filename rb]
    try {read $channel} finally {close $channel}
}

proc ::content_images::stage {root settings dest {upload true}} {
    package require cmark_gfm 0.1.4
    set uploads {}
    foreach {kind collection} {wiki docs blog blog} {
        set directory [file join $root content $collection]
        set files {}
        collect $directory [file join $dest $collection] [dict getdef $settings ${collection}_directory $directory] files
        if {![file isdirectory [file join $dest $collection]]} {error "No Markdown in $collection"}
        dict set uploads $kind $files
    }
    if {$upload && [dict getdef $settings bucket {}] ne {}} {
        dict for {kind files} $uploads {publish [dict get [options $settings $kind 1] -s3] $files}
    }
}

# Lightweight database handles: no source reads, image hashing, schema changes,
# or content queries until a route requests an item or listing.
proc ::content_images::database_stores {connection settings} {
    set stores {}
    foreach kind {wiki blog} {dict set stores $kind [database_store $kind $connection $settings]}
    return $stores
}

proc ::content_images::database_store {kind connection settings} {
    if {$kind ni {wiki blog}} {error "Unknown content store: $kind"}
    package require ttrek-web-$kind
    set title [dict get {wiki Documentation blog Blog} $kind]
    set store [::ttrek::web::${kind}::create -connection $connection -domain ttrek.sh -title $title]
    dict set store -s3 [dict getdef [options $settings $kind 0] -s3 {}]
    return $store
}

# Open the database connection used by this service.
proc ::content_images::connect {settings args} {
    set settings [::private_config::password $settings {*}$args]
    package require tpersist 0.1.19
    set options {-autobegin false}
    dict for {key value} $settings {lappend options -$key $value}
    if {[catch {::tpersist::db_connect {*}$options} connection]} {
        return -code error -errorcode {CONTENT CONNECT} "Could not connect to the content database"
    }
    return $connection
}

# Mount the latest archive for this invocation. Database rows retain portable
# source paths after the temporary archive has been released.
proc ::content_images::archive_items {root settings {dest {}}} {
    if {[dict get $settings bucket] eq {}} {error "Production image uploads require content_images.bucket"}
    set temporary [expr {$dest eq {}}]
    if {$temporary} {set dest [file tempdir]}
    set channel [file tempfile archive]
    close $channel
    try {
        [client $settings] get [dict get $settings bucket] ttrek/content/latest.zip $archive
        set mount [zipfs mount $archive /[file tail $archive]]
        try {
            foreach key {docs_directory blog_directory} {
                set path [dict get $settings $key]
                if {[string first "$root/content/" "$path/"] != 0} {
                    error "Production content_images.$key must be under content/"
                }
                dict set settings $key [file join $mount [string range $path [string length "$root/"] end]]
            }
            stage $mount [dict replace $settings cloudfront_enabled false] $dest
        } finally {zipfs unmount $mount}
    } finally {
        file delete $archive
        if {$temporary} {file delete -force $dest}
    }
}
