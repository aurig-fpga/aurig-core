# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility::architecture {
    namespace path ::vhdl_index::compatibility
}
source [file join [file dirname [info script]] compatibility_declarations.tcl]
source [file join [file dirname [info script]] compatibility_assignments.tcl]

proc ::vhdl_index::compatibility::architecture::pair {units} {
    return [expr {[llength $units] == 2 &&
        [dict get [lindex $units 0] kind] eq "entity" &&
        [dict get [lindex $units 1] kind] eq "architecture"}]
}

proc ::vhdl_index::compatibility::architecture::token {tape ordinal} {
    return [::vhdl_index::lexer::token $tape [lindex [dict get $tape significant] $ordinal]]
}

proc ::vhdl_index::compatibility::architecture::complete {inventory} {
    return [expr {[dict get $inventory availability] eq "proved" &&
        [dict get $inventory completeness] eq "complete" && [dict get $inventory validation] eq "parsed"}]
}

# A positively identified process excludes the file. Leave any uncertain
# process inventory to the regular field proofs.
proc ::vhdl_index::compatibility::architecture::deferred_process {view unit} {
    set id [dict get $unit occurrence_id]
    set address [list region [lindex [dict get $unit span] 0]]
    if {![complete [::vhdl_index::regions::coverage $view $id unit_boundaries]] ||
        ![dict exists $view rows $address]} {return {}}
    set owner [::vhdl_index::regions::identity $view $address]
    set region [::vhdl_index::regions::region $view $owner]
    if {[dict get $region availability] ne "proved" ||
        [dict get $region span] ne [dict get $unit span] ||
        [dict get $region parent_id] ne $id} {return {}}
    set processes [::vhdl_index::query::direct $view $owner process_headers]
    if {![complete $processes] || [dict get $processes rows] eq {}} {return {}}
    set process [lindex [dict get $processes rows] 0]
    return [proof::issue unsupported architecture-process_headers [dict get $process occurrence_id]]
}

# The end of the native declarative inventory is the start of BEGIN.
# The legacy buffer has kept the architecture header and every physical LF.
proc ::vhdl_index::compatibility::architecture::sections {source tape records unit region} {
    set begin [lindex [dict get $region inventory_span] 1]
    set tail [dict get $unit terminator_span]
    set end [lindex $tail 0]
    lassign [::vhdl_index::bounded::interval $tape [list $begin $end]] first last
    lassign [token $tape $first] kind start bodyStart
    if {$kind ne "begin" || $start != $begin || $bodyStart >= $end} {return {}}

    set code [projection::code_view $source $records [dict get $unit span] 0]
    lassign [projection::interval $source $code [list $begin $end]] beginOffset endOffset
    if {$beginOffset eq {} || $endOffset eq {}} {return {}}
    set text [dict get $code text]
    if {![string is space [string index $text [expr {$endOffset - 1}]]]} {return {}}
    lassign [::vhdl_index::bounded::interval $tape $tail] endFirst endLast
    lassign [token $tape [expr {$endLast - 2}]] _ _ lastWordEnd
    lassign [projection::interval $source $code [list $lastWordEnd [lindex $tail 1]]] wordStop stop
    if {$wordStop eq {} || $stop - $wordStop > 2} {return {}}

    return [dict create code $code declarative [list [lindex [dict get $unit header_span] 1] $begin]         concurrent [list $bodyStart $end] begin_line [proof::at $source [list $begin]]         decl_section [string trim [string range $text 0 [expr {$beginOffset - 1}]]]         body_section [string trim [string range $text $beginOffset [expr {$stop - 1}]]]]
}

proc ::vhdl_index::compatibility::architecture::project {model source view records entity unit path} {
    set id [dict get $unit occurrence_id]
    set name [dict get $unit name]
    set target [dict get $unit target]
    set span [dict get $unit span]
    set field [list architectures $id]
    set issues {}
    set result {}
    set timings {}
    set boundary [::vhdl_index::regions::coverage $view $id unit_boundaries]
    set at [lindex $span 0]
    set address [list region $at]
    if {![complete $boundary] || ![dict exists $view rows $address]} {
        lappend issues [proof::issue unavailable architecture-owner $boundary]
    } elseif {![proof::basic_name $name] || ![proof::basic_name $target] ||
        ![string equal -nocase $target [dict get $entity name]]} {
        lappend issues [proof::issue unproved architecture-association $id]
    } elseif {![projection::whole_lines $source $records $span]} {
        lappend issues [proof::issue unproved architecture-layout $id]
    }

    if {$issues eq {}} {
        set owner [::vhdl_index::regions::identity $view $address]
        set region [::vhdl_index::regions::region $view $owner]
        if {[dict get $region availability] ne "proved" || [dict get $region inventory_span] eq {} ||
            [dict get $region span] ne $span || [dict get $region parent_id] ne $id} {
            lappend issues [proof::issue unavailable architecture-owner $region]
        }
    }
    set section {}
    if {$issues eq {}} {
        set start [clock clicks -microseconds]
        set section [sections $source [dict get $model tape] $records $unit $region]
        dict set timings architecture_sections_us [expr {[clock clicks -microseconds] - $start}]
        if {$section eq {}} {
            lappend issues [proof::issue unproved architecture-sections $span]
        } else {
            set problem [protected_issue $source [dict get $model tape] $span]
            if {$problem ne {}} {lappend issues $problem}
        }
    }
    set claims {}
    set sectionsClaim {}
    if {$section ne {}} {set sectionsClaim [dict remove $section code]}
    dict set claims [concat $field sections] [proof::claim $sectionsClaim [list $id] $issues]
    set declarations {}
    set declarationIds {}
    set declarationIssues $issues
    set bodyIssues $issues
    set assignments {}
    set assignmentIds {}
    if {$issues eq {}} {
        set start [clock clicks -microseconds]
        lassign [declarations_plan $model $view $source $records $section $owner] plan declarationIds problem
        dict set timings architecture_declaration_proof_us [expr {[clock clicks -microseconds] - $start}]
        if {$problem ne {}} {
            lappend declarationIssues $problem
        } else {
            set start [clock clicks -microseconds]
            set declarations [declaration_rows $source $records [dict get $section code] $plan]
            dict set timings architecture_declaration_projection_us [expr {[clock clicks -microseconds] - $start}]
        }
        set start [clock clicks -microseconds]
        lassign [assignment_plan $model $source $view $records $section $owner] plan assignmentIds problem
        dict set timings architecture_assignment_proof_us [expr {[clock clicks -microseconds] - $start}]
        if {$problem ne {}} {
            lappend bodyIssues $problem
        } else {
            set start [clock clicks -microseconds]
            set assignments [assignment_rows $source [dict get $section code] $plan]
            dict set timings architecture_assignment_projection_us [expr {[clock clicks -microseconds] - $start}]
        }
    }
    dict set claims [concat $field declarations] [proof::claim $declarations $declarationIds $declarationIssues]
    dict set claims [concat $field assignment_syntax] [proof::claim $assignments $assignmentIds $bodyIssues]
    # The production scanner never writes assignment rows. A separately
    # proved body and assignment inventory are required before that shape.
    foreach key {processes instantiations assignments generates blocks} {
        dict set claims [concat $field $key] [proof::claim {} [list $id] $bodyIssues]
    }
    set issues [concat $declarationIssues $bodyIssues]
    if {$issues eq {}} {
        set item [dict create name $name entity $target file $path line [proof::at $source $span]             decl_section [dict get $section decl_section] body_section [dict get $section body_section]             declarations $declarations processes {} instantiations {} assignments {} generates {}]
        set result [list $item]
    }
    dict set claims architectures [proof::claim $result [list $id] $issues]
    return [list $claims $timings]
}
