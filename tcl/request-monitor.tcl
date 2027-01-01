# The monitor and package tracker share this worker's private Valkey client.
# The adapter restricts the monitor to its own keys and atomic operations.
namespace eval ::site_monitor {}

proc ::site_monitor::binding {} {
    ::ttrek::web::adapters::cache_binding ::package_tracker::cache 0 m ttrek.sh
}

proc ::site_monitor::mount {router} {
    package require ttrek-web-reqmon 0.4.0
    variable service [::ttrek::web::reqmon::mount $router -prefix /request-monitor \
        -cache [binding] -settings {capture_params false capture_bodies false private_prefixes {/user /admin}}]
}

# The site middleware checks request_monitor.view before this handler runs.
# The widget registry also enforces the package's declared access rule.
proc ::site_monitor::overview {context request} {
    variable service
    set overview [::accounts::widget ttrek-web-reqmon $service reqmon/overview $request $context]
    set template [dict getdef [::site::config] request_monitor master_template request-monitor-master.html.jinja]
    set html [::views::render $template [dict create title {S {Request Monitor}} overview $overview]]
    ::ttrek::web::core::response 200 $html
}
