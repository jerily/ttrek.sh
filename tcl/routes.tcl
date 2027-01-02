#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
#

# Shared by the direct HTTP server and the Lambda HTTP-event adapter.
set routes {
    GET /admin ::accounts::dashboard get_admin_dashboard
    GET /admin/widgets/user/manage_accounts ::accounts::dashboard get_manage_accounts
    GET /request-monitor ::site_monitor::overview get_request_monitor
    GET /request-monitor/ ::site_monitor::overview get_request_monitor
    GET /request-monitor/recent ::site_monitor::overview get_request_monitor
    GET / get_index_page_handler get_index
    GET /homepage/images/:id get_homepage_image_handler get_homepage_image
    GET /init get_ttrek_init_handler get_ttrek_init
    GET /packages get_packages_page_handler get_packages
    GET /packages/tracker get_package_tracker_page_handler get_package_tracker
    GET /package-tracker get_package_tracker_redirect_handler get_package_tracker_redirect
    GET /search get_search_page_handler get_search_page
    GET /favicon.ico get_assets_handler get_assets
    GET /:type(css|js|assets)/:path(.*) get_assets_handler get_assets
    GET /download/:artifact get_source_download_handler get_source_download
    GET /dist/:arch/ttrek:ext? get_dist_handler get_dist
    GET /releases/latest/:target get_release_handler get_release
    GET /package/:package_name get_package_page_handler get_package
    GET /package/:package_name/:package_version get_package_version_page_handler get_package_version
    GET /registry/:package_name/:package_version/:os/:machine get_package_spec_handler get_package_spec
    GET /registry/:package_name/:package_version/languages get_package_languages_handler get_package_languages
    GET /registry/batch/capabilities registry_capabilities_handler registry_capabilities
    POST /registry/batch/packages registry_packages_handler registry_packages
    POST /registry/batch/plan registry_plan_handler registry_plan
    POST /telemetry/collect/batch telemetry_batch_handler telemetry_batch
    GET /registry/search get_search_handler get_search
    GET /registry/autocomplete get_autocomplete_handler get_autocomplete
    GET /registry/:package_name get_package_versions_handler get_package_versions
    POST /telemetry/register/:environment_id post_telemetry_register_handler post_telemetry_register
    POST /telemetry/collect/:package_name/:package_version post_telemetry_collect_handler post_telemetry_collect
    GET /logo get_logo_handler get_logo
}
if {[info exists ::env(ENV)] && $::env(ENV) eq "LOCAL"} {
    lappend routes GET /debug get_debug_handler get_debug
}
return [concat $routes {GET /:path(.*) get_catchall_handler get_catchall}]
