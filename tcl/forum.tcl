# The forum borrows this worker's account store, connection and site layout.
namespace eval ::site_forum {}
proc ::site_forum::prepare {settings} {
    package require ttrek-web-forum 2.0.2
    set config {}
    if {[dict exists $settings forum]} {set config [dict get $settings forum]}
    set config [dict merge $config [::views::mount_settings forum]]
    dict set config widgets profile [list ::ttrek::web::user::widget $::accounts::mount profile]
    ::ttrek::web::forum::prepare_mount -store $::accounts::store -user $::accounts::mount -config $config
}
