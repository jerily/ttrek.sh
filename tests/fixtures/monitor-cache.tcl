# Exercise the real monitor middleware and widget with a per-test history.
proc ::site_monitor::binding {} {return ::site_monitor::test_cache}
proc ::site_monitor::test_cache {operation key args} {
    variable history
    if {![info exists history]} {set history {}}
    if {$key ne "events"} {error "Unexpected request detail capture"}
    switch $operation {
        lrange {return [lrange $history {*}$args]}
        lpush_trim {
            lassign $args event limit
            set history [lrange [linsert $history 0 $event] 0 $limit-1]
        }
        default {error "Unexpected monitor operation"}
    }
}
