# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

proc ::vhdl_index::compatibility::architecture::incomplete_inventory {outcome reason} {
    set status [expr {[dict get $outcome availability] eq "proved" ? "partial" : "unavailable"}]
    return [proof::issue $status $reason $outcome]
}

# The projected statement claim is private. It records exact native
# occurrences under each already bounded process, alternative or loop.
proc ::vhdl_index::compatibility::architecture::sequence_plan {view source records tape edition owner span} {
    set entries {}
    foreach capability {control_flow_envelopes sequential_signal_assignments variable_assignments null_statements
        sequential_assertions report_statements next_statements exit_statements wait_statements
        return_statements sequential_procedure_calls} {
        set outcome [::vhdl_index::query::direct $view $owner $capability]
        if {![complete $outcome]} {
            return [list {} [incomplete_inventory $outcome process-$capability]]
        }
        foreach row [dict get $outcome rows] {
            if {[dict get $row owner_occurrence_id] ne $owner || [dict get $row label_span] ne {}} {
                return [list {} [proof::issue unsupported process-statement-owner-or-label [dict get $row span]]]
            }
            lassign [statement_plan $view $source $records $tape $edition $owner $capability $row] child problem
            if {$problem ne {}} {return [list {} $problem]}
            lappend entries [list {*}[dict get $row span] [dict create span [dict get $row span] \
                occurrence_id [dict get $row occurrence_id] owner $owner family [proof::get $row kind [dict get $row sequential_kind]] children $child]]
        }
    }
    set ordered [lsort -integer -index 0 $entries]
    set problem [partition $source $records $tape $span $ordered process-sequence-content]
    return [list $ordered $problem]
}

proc ::vhdl_index::compatibility::architecture::statement_plan {view source records tape edition owner capability row} {
    set payloads {}
    set children {}
    set span [dict get $row span]
    switch -- $capability {
        control_flow_envelopes {
            return [control_plan $view $source $records $tape $edition $owner $row]
        }
        sequential_signal_assignments - variable_assignments {
            if {[dict get $row category] ne "simple" || [dict get $row force_span] ne {} ||
                [dict get $row release_span] ne {} || [dict get $row delay] ne {}} {
                return [list {} [proof::issue unsupported process-assignment-form $span]]
            }
            set target [dict get $row target_span]
            if {![proof::basic_name [::vhdl_index::slice $source $target]]} {
                set problem [bounded_issue $source $tape $edition $target name process-assignment-target]
                if {$problem ne {}} {return [list {} $problem]}
            }
            if {$capability eq "variable_assignments"} {
                lappend payloads [dict get $row expression_span]
            } else {
                set elements [proof::get [lindex [dict get $row alternatives] 0] elements]
                set value [lindex $elements 0]
                if {[llength $elements] != 1 || [dict get $value kind] ne "value" ||
                    [dict get $value after_span] ne {}} {
                    return [list {} [proof::issue unsupported process-waveform $span]]
                }
                lappend payloads [dict get $value value_span]
            }
        }
        null_statements {}
        sequential_assertions - report_statements {
            foreach field {condition_span report_span severity_span} {
                lappend payloads [proof::get $row $field]
            }
        }
        next_statements - exit_statements {
            lappend payloads [dict get $row condition_span]
        }
        default {
            return [list {} [proof::issue unsupported process-$capability $span]]
        }
    }
    foreach payload $payloads {
        if {$payload eq {}} {continue}
        set problem [bounded_issue $source $tape $edition $payload expression process-statement-expression]
        if {$problem ne {}} {return [list {} $problem]}
    }
    return [list $children {}]
}

proc ::vhdl_index::compatibility::architecture::control_plan {view source records tape edition owner row} {
    set family [dict get $row kind]
    set span [dict get $row span]
    if {[dict get $row interior_status] ne "structured" || [dict get $row matching_span] ne {}} {
        return [list {} [proof::issue unsupported process-control-form $span]]
    }
    set checks {}
    if {$family eq "case"} {lappend checks [list [dict get $row selector_span] expression]}
    if {$family eq "loop"} {
        set ids [list [dict get $row body_owner_id]]
        switch -- [dict get $row iteration_kind] {
            while {lappend checks [list [dict get $row condition_span] expression]}
            for {lappend checks [list [dict get $row range_span] discrete_range]}
        }
    } else {
        set ids [dict get $row alternative_owner_ids]
    }
    set children {}
    foreach id $ids {
        set child [::vhdl_index::regions::region $view $id]
        if {[dict get $child availability] ne "proved" || [dict get $child parent_id] ne $owner ||
            [dict get $child control_occurrence_id] ne [dict get $row occurrence_id]} {
            return [list {} [proof::issue unavailable process-control-owner $child]]
        }
        set syntax [dict get $child syntax]
        if {$family eq "if" && [dict get $syntax condition_span] ne {}} {
            lappend checks [list [dict get $syntax condition_span] expression]
        } elseif {$family eq "case"} {
            foreach choice [dict get $syntax choices] {
                if {[dict get $choice kind] eq "others"} {continue}
                lappend checks [list [dict get $choice span] expression]
            }
        } elseif {$family eq "loop" && [dict get $row iteration_kind] eq "for"} {
            set parameter [::vhdl_index::regions::coverage $view $id loop_parameters]
            if {![complete $parameter]} {
                return [list {} [incomplete_inventory $parameter process-loop-parameter]]
            }
        }
        set inner [dict get $child sequential_span]
        lassign [sequence_plan $view $source $records $tape $edition $id $inner] statements problem
        if {$problem ne {}} {return [list {} $problem]}
        lappend children [dict create owner $id span $inner statements $statements]
    }
    foreach check $checks {
        lassign $check payload entry
        set problem [bounded_issue $source $tape $edition $payload $entry process-control-expression]
        if {$problem ne {}} {return [list {} $problem]}
    }
    return [list $children {}]
}
