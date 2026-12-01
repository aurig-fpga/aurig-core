# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::qualified_reconciliation {}

# Only the authored occurrence is replaceable. A parent record or any
# neighboring occurrence remains part of the full dictionary comparison.
proc ::qualified_reconciliation::replace {record path old new} {
    if {$path eq {}} {
        if {$record ne $old} {error [list unexpected-legacy-occurrence $record $old]}
        return $new
    }
    set key [lindex $path 0]
    set rest [lrange $path 1 end]
    if {[string is integer -strict $key]} {
        if {$key < 0 || $key >= [llength $record]} {error [list occurrence-index $path]}
        return [lreplace $record $key $key [replace [lindex $record $key] $rest $old $new]]
    }
    dict set record $key [replace [dict get $record $key] $rest $old $new]
    return $record
}

proc ::qualified_reconciliation::apply {record deltas} {
    foreach delta $deltas {
        lassign $delta path old new
        set record [replace $record $path $old $new]
    }
    return $record
}

proc ::qualified_reconciliation::object {scope kind name line init} {
    if {$scope eq "process"} {
        return [dict create kind $kind name $name type character init $init line $line]
    }
    return [dict create kind $kind name $name line $line args [list [dict create type character init $init] {}]]
}
