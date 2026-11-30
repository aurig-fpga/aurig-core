# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

proc ::vhdl_index::compatibility::architecture::assignment_plan {model source view records section owner} {
    set tape [dict get $model tape]
    foreach capability {process_headers instantiations concurrent_assertions concurrent_procedure_calls
            component_declarations concurrent_signal_assignments} {
        set outcome [::vhdl_index::query::direct $view $owner $capability]
        if {![complete $outcome]} {
            set status [expr {[dict get $outcome availability] eq "proved" ? "partial" : "unavailable"}]
            return [list {} {} [proof::issue $status architecture-$capability $outcome]]
        }
        if {$capability ne "concurrent_signal_assignments" && [dict get $outcome rows] ne {}} {
            return [list {} {} [proof::issue unsupported architecture-$capability                 [dict get [lindex [dict get $outcome rows] 0] occurrence_id]]]
        }
    }
    set address [::vhdl_index::regions::address $view $owner]
    dict for {child payload} [dict get $view rows] {
        if {[lindex $child 0] ne "region" || [lindex $payload 3] ne $address} {continue}
        lassign $payload kind span
        if {$kind in {generate if_generate for_generate case_generate}} {set kind generate}
        return [list {} {} [proof::issue unsupported architecture-$kind $span]]
    }
    set entries {}
    set occurrences {}
    foreach row [dict get $outcome rows] {
        set span [dict get $row span]
        set id [dict get $row occurrence_id]
        set target [dict get $row target_span]
        set alternatives [dict get $row alternatives]
        set wave [lindex $alternatives 0]
        set elements [proof::get $wave elements]
        set value [lindex $elements 0]
        if {[dict get $row category] ne "simple" || [dict get $row label_span] ne {} ||
            [dict get $row postponed_span] ne {} || [dict get $row guarded_span] ne {} ||
            [dict get $row delay] ne {} || ![proof::basic_name [::vhdl_index::slice $source $target]] ||
            [llength $alternatives] != 1 || [llength $elements] != 1 ||
            [dict get $value kind] ne "value" || [dict get $value after_span] ne {}} {
            return [list {} {} [proof::issue unsupported architecture-assignment-form $id]]
        }
        set expression [dict get $value value_span]
        set problem [bounded_issue $source $tape [dict get $model edition] $expression             expression architecture-assignment-expression]
        if {$problem ne {}} {return [list {} {} $problem]}
        lappend entries [list {*}$span $row]
        lappend occurrences $id
    }
    set problem [partition $source $records $tape [dict get $section concurrent] $entries architecture-body-content]
    if {$problem ne {}} {return [list {} {} $problem]}
    return [list $entries $occurrences {}]
}

proc ::vhdl_index::compatibility::architecture::assignment_rows {source code plan} {
    set rows {}
    foreach entry $plan {
        lassign $entry from to row
        set left [dict get $row target_span]
        set right [dict get [lindex [dict get [lindex [dict get $row alternatives] 0] elements] 0] value_span]
        lappend rows [dict create lhs [lexical_text $source $code $left] rhs [lexical_text $source $code $right]             line [proof::at $source $left]]
    }
    return $rows
}
