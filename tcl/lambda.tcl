#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
#

# Application policy for the shared tdevops Lambda runtime.
package require http
if {![llength [info commands ::site_profile::begin]]} {
    source [file join [file dirname [info script]] profile.tcl]
}

namespace eval ::site_lambda {}

# Initialize the application services for this Lambda worker.
proc ::site_lambda::initialize {root} {
    set started [clock clicks -microseconds]
    variable router
    variable maintenanceSettings
    variable maintenanceSecrets
    source [file join $root tcl config.tcl]
    set loading [::app_config::loading]
    package require ttrek-web-git 0.3.0
    ::ttrek::web::git::limits
    source [file join $root tcl site.tcl]
    source [file join $root tcl patch.tcl]
    if {[::app_config::mode] eq "LOCAL"} {
        source [file join $root tcl local-ratelimit.tcl]
    }
    set config [::app_config::lambda_config $root]
    set dataDirectory /tmp/ttrek-local
    if {[info exists ::env(TTREK_LOCAL_RUNTIME_DATA)]} {
        set dataDirectory $::env(TTREK_LOCAL_RUNTIME_DATA)
    }
    set settings [dict merge [dict create rootdir $root \
        loading $loading \
        releases [::app_config::releases $config $root] \
        content_images [::app_config::content_images $config $root]] [::app_config::lambda_middleware $config]]
    if {[info exists ::env(TTREK_LOCAL_S3_ENDPOINT)]} {
        if {[::app_config::mode] ne "LOCAL"} {error "TTREK_LOCAL_S3_ENDPOINT requires ENV=LOCAL"}
        source [file join $root tcl local-assets.tcl]
        set release {}
        if {[info exists ::env(TTREK_LOCAL_RELEASES)]} {set release $::env(TTREK_LOCAL_RELEASES)}
        dict set release bucket ttrek-local
        dict set release region us-east-1
        dict set release endpoint $::env(TTREK_LOCAL_S3_ENDPOINT)
        dict set settings releases [::app_config::releases [dict create releases $release]]
        set images [dict get $settings content_images]
        dict set images bucket ttrek-local
        dict set images region us-east-1
        dict set images endpoint $::env(TTREK_LOCAL_S3_ENDPOINT)
        dict set settings content_images [::app_config::content_images [dict create content_images $images] $root]
        dict set settings assets_endpoint $::env(TTREK_LOCAL_S3_ENDPOINT)
    }
    dict set settings account [::app_config::account $config $root $dataDirectory]
    dict set settings registry_refresh_async [expr {[::app_config::mode] eq "PROD"}]
    dict set settings forum [::app_config::forum $config]
    dict set settings package_tracker [::app_config::package_tracker $config]
    set maintenanceSettings [::app_config::telemetry $config $root $dataDirectory]
    dict set settings content_database $maintenanceSettings
    set separated [::private_config::partition $settings]
    set settings [dict get $separated config]
    set secret [dict get $separated secret_config]
    set maintenanceSettings [dict get $settings content_database]
    set maintenanceSecrets [dict get $secret postgres]
    set router [::site::prepare_worker $settings -secret_config $secret]
    puts stderr [format {site_init loading=%s duration_ms=%.3f} $loading \
        [expr {([clock clicks -microseconds] - $started) / 1000.0}]]
}

# Dispatch a Lambda HTTP envelope or an explicitly private maintenance event.
proc ::site_lambda::handle {payload context} {
    set profiling [::site_profile::begin $context]
    set code [catch {handle_request $payload $context} result options]
    if {$profiling} {::site_profile::finish $code}
    return -options $options $result
}

proc ::site_lambda::handle_request {payload context} {
    variable router
    set event [::tjson::json_to_simple [encoding convertfrom utf-8 $payload]]
    # Scheduler invokes Lambda directly under IAM. API Gateway supplies an HTTP
    # envelope; request paths, headers and bodies never select this entry point.
    if {[lsort [dict keys $event]] eq {source task} && [dict get $event source] eq "ttrek.patch"} {
        if {[dict get $event task] eq "site.setup" && [::app_config::mode] eq "PROD" &&
                ![string match *:function:*:DEFAULT [dict getdef $context lambda-runtime-invoked-function-arn {}]]} {
            error "site.setup requires the DEFAULT Lambda alias"
        }
        return [::site_patch::run [dict get $event task] $context]
    }
    if {[dict exists $event version] && [dict get $event version] eq "2.0"} {
        dict set event method [dict get $event requestContext http method]
        dict set event path [dict get $event rawPath]
    } elseif {[dict exists $event httpMethod] && [dict exists $event path]} {
        dict set event method [dict get $event httpMethod]
    } else {error "expected a Function URL or API Gateway HTTP event (payload 1.0 or 2.0)"}
    set headers {}
    if {[dict exists $event headers] && [dict get $event headers] ne "null"} {
        dict for {key value} [dict get $event headers] {dict set headers [string tolower $key] $value}
    }
    if {[dict exists $event cookies]} {
        if {[dict get $event cookies] ne "null"} {dict set headers cookie [join [dict get $event cookies] {; }]}
        # Lambda's cookie array is now represented by the ordinary Cookie header.
        # The native request adapter uses "cookies" for a dictionary instead.
        dict unset event cookies
    }
    dict set event headers $headers
    foreach key {pathParameters queryStringParameters multiValueQueryStringParameters multiValueHeaders} {
        if {[dict exists $event $key] && [dict get $event $key] eq "null"} {
            dict unset event $key
        }
    }
    if {[dict exists $event rawQueryString]} {
        dict set event queryString [dict get $event rawQueryString]
    } else {
        # Payload 1.0 provides decoded maps. Reconstruct raw query text for the
        # shared middleware and retain duplicate values for request validation.
        set parameters {}
        if {[dict exists $event queryStringParameters]} {
            dict for {key value} [dict get $event queryStringParameters] {
                dict set parameters $key [list $value]
            }
        }
        if {[dict exists $event multiValueQueryStringParameters]} {
            set parameters [dict merge $parameters [dict get $event multiValueQueryStringParameters]]
        }
        set pairs {}
        dict for {key values} $parameters {
            foreach value $values {lappend pairs $key $value}
        }
        dict set event queryString [::http::formatQuery {*}$pairs]
    }
    if {[dict exists $event body] && [dict exists $event isBase64Encoded] && [dict get $event isBase64Encoded]} {
        dict set event body [binary decode base64 -strict [dict get $event body]]
        dict set event isBase64Encoded false
    }
    if {[dict exists $event requestContext http sourceIp]} {
        dict set context addr [dict get $event requestContext http sourceIp]
    } elseif {[dict exists $event requestContext identity sourceIp]} {
        dict set context addr [dict get $event requestContext identity sourceIp]
    }
    set response [::site::dispatch $router $event $context]
    set headers {}
    dict for {key value} [dict get $response headers] {dict set headers $key [list S $value]}
    set body [dict get $response body]
    set base64 0
    if {[dict exists $response isBase64Encoded]} {set base64 [dict get $response isBase64Encoded]}
    # Carry response bytes safely through JSON and the local Runtime API's HTTP
    # parser, including JavaScript containing unmatched braces and backslashes.
    if {!$base64} {set body [binary encode base64 -maxlen 0 [encoding convertto utf-8 $body]]}
    return [::tjson::typed_to_json [list M [dict create \
        statusCode [list N [dict get $response statusCode]] headers [list M $headers] \
        body [list S $body] isBase64Encoded {BOOL 1}]]]
}
