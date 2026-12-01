# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

source [file join [file dirname [info script]] compatibility_sequential.tcl]

# A positive scoped occurrence can stop known ineligible files before the
# shared comment and text work. Uncertain inventories need the full proof.
proc ::vhdl_index::compatibility::architecture::process_exclusion {view row} {
    set id [dict get $row occurrence_id]
    if {[dict get $row postponed_span] ne {} || [dict get $row end_postponed_span] ne {}} {
        return [proof::issue unsupported process-postponed $id]
    }
    set waits [::vhdl_index::query::direct $view $id wait_statements]
    if {[complete $waits] && [dict get $waits rows] ne {}} {
        return [proof::issue unsupported process-wait [dict get [lindex [dict get $waits rows] 0] occurrence_id]]
    }
    return {}
}

proc ::vhdl_index::compatibility::architecture::process_header {source row} {
    set label [dict get $row label]
    if {$label ne {} && ![proof::basic_name $label]} {
        return [list {} [proof::issue unproved process-label [dict get $row label_span]]]
    }
    set clause [dict get $row sensitivity]
    set sensitivity {}
    if {[dict get $row postponed_span] ne {} || [dict get $row end_postponed_span] ne {}} {
        return [list {} [proof::issue unsupported process-postponed [dict get $row span]]]
    }
    if {$clause ne {}} {
        if {[dict get $clause kind] eq "all"} {
            set sensitivity {all}
        } else {
            foreach span [dict get $clause name_spans] {
                set name [::vhdl_index::slice $source $span]
                if {![proof::basic_name $name]} {
                    return [list {} [proof::issue unproved process-sensitivity-name $span]]
                }
                lappend sensitivity $name
            }
        }
    }
    return [list [dict create label $label sensitivity $sensitivity] {}]
}

proc ::vhdl_index::compatibility::architecture::processes_plan {model view source records owner code timingsVar} {
    upvar 1 $timingsVar timings
    set proofClock [clock clicks -microseconds]
    foreach capability {process_headers sensitivity_lists} {
        set outcome [::vhdl_index::query::direct $view $owner $capability]
        if {![complete $outcome]} {
            return [list {} {} [incomplete_inventory $outcome architecture-$capability]]
        }
        dict set inventories $capability [dict get $outcome rows]
    }
    set tape [dict get $model tape]
    set edition [dict get $model edition]
    set clauses {}
    foreach clause [dict get $inventories sensitivity_lists] {
        dict set clauses [dict get $clause process_occurrence_id] [dict get $clause span]
    }
    if {[dict size $clauses] != [llength [dict get $inventories sensitivity_lists]]} {
        return [list {} {} [proof::issue unproved process-sensitivity-owner $owner]]
    }
    set entries {}
    set occurrences {}
    foreach row [dict get $inventories process_headers] {
        set id [dict get $row occurrence_id]
        set span [dict get $row span]
        set region [::vhdl_index::regions::region $view $id]
        set declaration [dict get $row declarative_span]
        set body [dict get $row sequential_span]
        set headerSpan [dict get $row header_span]
        set begin [dict get $row begin_span]
        set end [dict get $row terminator_span]
        if {[dict get $region availability] ne "proved" || [dict get $region kind] ne "process" ||
            [dict get $region parent_id] ne $owner || [dict get $row owner_occurrence_id] ne $owner ||
            [dict get $region span] ne $span || [dict get $region inventory_span] ne $declaration ||
            [proof::get $region sequential_span] ne $body || $begin eq {} ||
            $headerSpan ne [list [lindex $span 0] [lindex $declaration 0]] ||
            $declaration ne [list [lindex $headerSpan 1] [lindex $begin 0]] ||
            $body ne [list [lindex $begin 1] [lindex $end 0]] ||
            [lindex $end 1] != [lindex $span 1]} {
            return [list {} {} [proof::issue unavailable process-owner $region]]
        }
        set portMap $::aurig::core::util::re::re_port_map
        if {[regexp -nocase $portMap [::vhdl_index::slice $source $span]] &&
            [regexp -nocase $portMap [lexical_text $source $code $span]]} {
            return [list {} {} [proof::issue unproved process-legacy-instantiation-shadow $span]]
        }
        set clause [dict get $row sensitivity]
        if {[proof::get $clause span] ne [proof::get $clauses $id]} {
            return [list {} {} [proof::issue unproved process-sensitivity-owner $id]]
        }
        dict unset clauses $id
        lassign [process_header $source $row] header problem
        if {$problem ne {}} {return [list {} {} $problem]}
        lassign [declarations_plan $model $view $source $records [dict create declarative $declaration code $code] \
            $id process] declarations declarationIds problem
        if {$problem ne {}} {return [list {} {} $problem]}
        lassign [sequence_plan $view $source $records $tape $edition $id $body] statements problem
        if {$problem ne {}} {return [list {} {} $problem]}
        lappend occurrences $id
        lappend entries [list {*}$span [dict create native $row header $header declarations $declarations \
            declaration_ids $declarationIds statements $statements owner $id]]
    }
    if {$clauses ne {}} {
        return [list {} {} [proof::issue unproved process-sensitivity-owner $clauses]]
    }
    dict set timings process_proof_us [expr {[clock clicks -microseconds] - $proofClock}]
    return [list $entries $occurrences {}]
}

proc ::vhdl_index::compatibility::architecture::process_rows {source records code plan timingsVar} {
    upvar 1 $timingsVar timings
    set bodyTime 0
    set declarationTime 0
    set rows {}
    foreach entry $plan {
        lassign $entry from to recipe
        set row [dict get $recipe native]
        set started [clock clicks -microseconds]
        set chunk [lexical_text $source $code [list $from $to]]
        set body [lexical_text $source $code [dict get $row sequential_span]]
        set item [dict get $recipe header]
        set classification unknown
        if {[regexp -nocase {(rising_edge|falling_edge)\s*\(} $chunk]} {
            set classification clocked
        } elseif {[dict get $item sensitivity] ne {}} {
            set classification combinational
        }
        set line [proof::at $source [list $from]]
        dict set item body $body
        dict set item classification $classification
        dict set item line $line
        set comment [::aurig::core::analyze::_comment_for $records $line]
        if {$comment ne {}} {dict set item comment $comment}
        incr bodyTime [expr {[clock clicks -microseconds] - $started}]
        set started [clock clicks -microseconds]
        set locals [declaration_rows $source $records $code [dict get $recipe declarations] process]
        if {$locals ne {}} {dict set item declarations $locals}
        incr declarationTime [expr {[clock clicks -microseconds] - $started}]
        lappend rows $item
    }
    dict set timings process_body_projection_us $bodyTime
    dict set timings process_declaration_projection_us $declarationTime
    return $rows
}
