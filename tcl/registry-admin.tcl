# SPDX-License-Identifier: MIT
namespace eval ::registry_admin {}
::ttrek::web::core::register ttrek-sh-registry [file join [file dirname [info script]] registry]

proc ::registry_admin::mount {router} {
    set manifest [::ttrek::web::core::manifest ttrek-sh-registry]
    set plan [::ttrek::web::core::route_plan $manifest [dict get $manifest mount prefix default] {}]
    ::ttrek::web::core::install $router $plan
}

proc ::registry_admin::prepare {mount properties request context} {
    dict create csrf [list S [::ttrek::web::user::csrf $mount issue $request $context {}]]
}

proc ::registry_admin::refresh {request context params} {
    set mount [::accounts::ensure]
    set user [::ttrek::web::user::current_user $mount $request $context]
    if {$user eq {}} {return [::ttrek::web::core::response 403 Forbidden text/plain]}
    set grants [::ttrek::web::user::permissions [dict get $mount -store] [dict get $user id]]
    foreach permission {admin_dashboard.manage git.sync} {
        if {![::ttrek::web::user::permission_granted $grants $permission]} {
            return [::ttrek::web::core::response 403 Forbidden text/plain]
        }
    }
    try {
        set form [::ttrek::web::core::form $request 1024]
    } trap {WEB CORE} {message options} {
        return [::ttrek::web::core::response [lindex [dict get $options -errorcode] 2] $message text/plain]
    }
    if {[dict keys $form] ne "csrf" || ![::ttrek::web::user::csrf $mount verify $request $context [dict get $form csrf]]} {
        return [::ttrek::web::core::response 403 {Reload the dashboard and try again.} text/plain]
    }

    # Only the deployed Lambda has an asynchronous invocation target.
    try {
        if {[dict getdef [::site::config] registry_refresh_async false]} {
            ::site_patch::enqueue task_refresh_registry
            set location /admin#registry-queued
        } else {
            ::site_patch::run task_refresh_registry $context
            set location /admin#registry-refreshed
        }
    } on error {message options} {
        return [::ttrek::web::core::response 503 {Registry refresh failed. Please try again.} text/plain]
    }
    set response [::ttrek::web::core::response 303 {}]
    dict set response headers Location $location
    return $response
}
