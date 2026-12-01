# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility::hierarchy {
    namespace path {::vhdl_index::compatibility::architecture ::vhdl_index::compatibility}
}

proc ::vhdl_index::compatibility::hierarchy::child_index {view} {
    set children {}
    dict for {address row} [dict get $view rows] {
        if {[lindex $address 0] eq "region" && [lindex $row 3] ne {}} {
            dict lappend children [lindex $row 3] $address
        }
    }
    return $children
}

proc ::vhdl_index::compatibility::hierarchy::has_nested {view children} {
    foreach address $children {
        if {[lindex [dict get $view rows $address] 0] in {block for_generate if_generate case_generate generate}} {
            return 1
        }
    }
    return 0
}

# These rows are consumed in architecture source order. The pairs retain the
# offsets even when several occurrences share a physical line.
proc ::vhdl_index::compatibility::hierarchy::instance_pairs {entries rows} {
    set pairs {}
    foreach entry $entries row $rows {lappend pairs [list [lindex $entry 0] $row]}
    return $pairs
}
proc ::vhdl_index::compatibility::hierarchy::ordered_rows {pairs} {
    set rows {}
    foreach pair [lsort -integer -index 0 $pairs] {lappend rows [lindex $pair 1]}
    return $rows
}

proc ::vhdl_index::compatibility::hierarchy::generate_row {model source code syntax child base visible root} {
    set tape [dict get $model tape]
    set edition [dict get $model edition]
    set form [dict get $syntax form]
    set label [dict get $syntax label]
    set header [dict get $syntax header_span]
    set keyword [dict get $syntax keyword_span]
    set marker [dict get $syntax generate_span]
    set tail [dict get $syntax terminator_span]
    set anchors [list [lindex $header 0] [lindex $keyword 1] {*}$marker {*}$tail]
    lassign [projection::interval $source $code $anchors] at keywordEnd markerStart markerEnd closing finish
    if {$finish eq {} || ![proof::basic_name $label]} {
        return [list {} [proof::issue unproved generate-source-geometry $header]]
    }
    set text [dict get $code text]
    if {$markerEnd - $at > 200 || ![string is space [string index $text $markerEnd]] ||
        ![string equal -nocase [string range $text $closing [expr {$closing + 11}]] {end generate}]} {
        return [list {} [proof::issue unproved generate-legacy-fence $header]]
    }
    set condition [lexical_text $source $code [list [lindex $keyword 1] [lindex $marker 0]]]
    if {[string first ";" $condition] >= 0} {
        return [list {} [proof::issue unproved generate-legacy-header-semicolon $header]]
    }
    set correction {}
    set afterScheme [string index $text $keywordEnd]
    set beforeMarker [string index $text [expr {$markerStart - 1}]]
    if {![string is space $afterScheme] || ![string is space $beforeMarker]} {
        # RC3C-06: IF( cannot enter the legacy instance lookahead. With
        # )GENERATE alone, the closing fence must also be beyond its window.
        if {!$root || $form ne "if" || [dict get $child begin_span] ne {} ||
            ![regexp {^\(\s*[A-Za-z][A-Za-z0-9_]*\s*\)$} $condition] ||
            ($afterScheme ne "(" && ($beforeMarker ne ")" || $closing - $at <= 200))} {
            return [list {} [proof::issue unproved generate-legacy-fence $header]]
        }
        set correction RC3C-06
    }
    set extras {}
    if {$form eq "for"} {
        set parameter [dict get $syntax parameter]
        set name [dict get $parameter name]
        set range [dict get $parameter range span]
        if {![proof::basic_name $name] || ![regexp -nocase {^\w+\s+in\s+} $condition]} {
            return [list {} [proof::issue unproved generate-parameter-text $header]]
        }
        set issue [bounded_issue $source $tape $edition $range discrete_range generate-range]
        set extras [dict create loop_var $name loop_range [lexical_text $source $code $range]]
    } else {
        set issue [bounded_issue $source $tape $edition [dict get $child condition_span] expression generate-condition]
        if {[regexp {^\((.*)\)$} $condition -> inner]} {set condition [string trim $inner]}
    }
    if {$issue ne {}} {return [list {} $issue]}
    if {!$visible} {return [list {} {}]}
    set body [expr {$markerEnd + 1}]
    if {[dict get $child begin_span] ne {}} {
        lassign [projection::interval $source $code [dict get $child begin_span]] first after
        if {$first ne {} && $first >= $body &&
            [string trim [string range $text $body [expr {$first - 1}]]] eq {}} {set body $after}
    }
    return [list [dict merge [dict create label $label scheme $form condition $condition \
        body [string trim [string range $text $body [expr {$closing - 1}]]] \
        line [proof::at $source $header] start_offset [expr {$at - $base}] \
        header_end_offset [expr {$markerEnd - $base}] end_offset [expr {$finish - $base - 1}]] $extras] {} $correction]
}

proc ::vhdl_index::compatibility::hierarchy::walk {model view source records section field owner index depth stateVar timingsVar} {
    upvar 1 $stateVar state $timingsVar timings
    set entries {}
    set address [::vhdl_index::regions::address $view $owner]
    set root [expr {[lindex [dict get $view rows $address] 0] eq "architecture"}]
    foreach child [proof::get $index $address] {
        lassign [dict get $view rows $child] kind span inventory parent status record
        if {$kind ni {block generate for_generate if_generate case_generate}} {continue}
        set id [::vhdl_index::regions::identity $view $child]
        if {$status ne "proved" || ![dict exists $record syntax]} {
            return [list {} [proof::issue unavailable hierarchy-owner $id]]
        }
        if {$kind in {case_generate generate}} {
            return [list {} [proof::issue unsupported architecture-generate-alternatives $id]]
        }
        set syntax [dict get $record syntax]
        set bodyOwner $id
        set bodySyntax $syntax
        set bodyInventory $inventory
        set tailStart [lindex [dict get $syntax terminator_span] 0]
        if {$kind eq "if_generate"} {
            set children [proof::get $index $child]
            if {[llength $children] != 1} {
                return [list {} [proof::issue unsupported architecture-generate-alternatives $id]]
            }
            set alternative [lindex $children 0]
            lassign [dict get $view rows $alternative] aKind aSpan bodyInventory aParent aStatus aRecord
            set bodyOwner [::vhdl_index::regions::identity $view $alternative]
            if {$aKind ne "generate_alternative" || $aStatus ne "proved" || $aParent ne $child ||
                [lindex $aSpan 0] != [lindex [dict get $syntax keyword_span] 0]} {
                return [list {} [proof::issue unavailable generate-alternative-owner $bodyOwner]]
            }
            set bodySyntax [dict get $aRecord syntax]
            if {[dict get $bodySyntax label_span] ne {}} {
                return [list {} [proof::issue unproved generate-alternative-label $bodyOwner]]
            }
        }
        set code [dict get $section code]
        set footprint [concat $field [list hierarchy $id]]
        set header [dict get $syntax header_span]
        set correction {}
        if {[dict get $section process_shadow] &&
            [regexp -nocase {process\M} [lexical_text $source $code $header]]} {
            return [list {} [proof::issue unproved architecture-process-shadow $header]]
        }
        if {$kind eq "block"} {
            set interfaces [::vhdl_index::query::direct $view $id block_interfaces]
            if {![complete $interfaces]} {
                return [list {} [incomplete_inventory $interfaces architecture-block-interfaces]]
            }
            if {[dict get $syntax guard_span] ne {} || [dict get $interfaces rows] ne {} ||
                [dict get $syntax maps] ne {} || ![proof::basic_name [dict get $syntax label]]} {
                return [list {} [proof::issue unsupported architecture-block-header $id]]
            }
            dict lappend state blocks $id
        } else {
            if {[proof::get $bodySyntax local_terminator_span] ne {}} {
                return [list {} [proof::issue unproved generate-local-terminator $id]]
            }
            if {$kind eq "for_generate"} {
                set parameters [::vhdl_index::query::direct $view $id generate_parameters]
                if {![complete $parameters] || [llength [dict get $parameters rows]] != 1} {
                    return [list {} [proof::issue unproved generate-parameter $id]]
                }
                set parameter [lindex [dict get $parameters rows] 0]
                dict set state claims [concat $footprint parameter] \
                    [proof::claim [list $parameter] [list [dict get $parameter occurrence_id]] {}]
            }
            lassign [generate_row $model $source $code $syntax $bodySyntax [dict get $section body_base] \
                [expr {$depth == 0}] $root] row problem correction
            if {$problem ne {}} {return [list {} $problem]}
            if {$depth == 0} {
                dict lappend state generates [list [lindex $span 0] $row]
                dict lappend state generate_ids $id
            }
        }
        set headerEnd [lindex [dict get $bodySyntax header_span] 1]
        set begin [dict get $bodySyntax begin_span]
        set declEnd $headerEnd
        set concurrentStart $headerEnd
        if {$begin ne {}} {lassign $begin declEnd concurrentStart}
        set concurrent [dict get $bodySyntax concurrent_span]
        if {$bodyInventory ne [list $headerEnd $declEnd] || $concurrent ne [list $concurrentStart $tailStart] ||
            [lindex [dict get $syntax terminator_span] 1] != [lindex $span 1]} {
            return [list {} [proof::issue unavailable hierarchy-sections $bodyOwner]]
        }
        dict set state claims [concat $footprint owner] [proof::claim [list $syntax] [list $id $bodyOwner] {}]
        set childSection [dict replace $section declarative $bodyInventory concurrent $concurrent]
        set before [llength [dict get $state instances]]
        lassign [body $model $view $source $records $childSection $field $bodyOwner $index \
            [expr {$depth + ($kind ne "block")}] state timings] first declarationIds problem direct
        if {$problem ne {}} {return [list {} $problem]}
        # A labelled block's leading textual match consumes through the
        # first statement semicolon. A proved earlier local declaration,
        # ordinary assignment or process gives the legacy scanner its fence.
        if {$kind eq "block" && $declarationIds eq {} && $first ni {assignment process} &&
            [llength [dict get $state instances]] != $before} {
            if {!$root || $first ne "instance" || ![dict get $direct flat]} {
                return [list {} [proof::issue unproved block-first-instance-shadow $id]]
            }
            set correction RC3C-03
        }
        if {$correction eq "RC3C-06" && ($declarationIds ne {} || $first ne "instance" ||
            [dict get $direct statement_count] != 1 || ![dict exists $direct first_instance maps port])} {
            return [list {} [proof::issue unproved generate-legacy-fence $header]]
        }
        if {$correction ne {}} {
            set instance [dict get $direct first_instance occurrence_id]
            set delta [dict create defect $correction owner $bodyOwner instance $instance]
            dict set state claims [concat $footprint intentional_instance] \
                [proof::claim [list $delta] [list $instance] {}]
        }
        lappend entries [list {*}$span [dict create span $span]]
    }
    return [list $entries {}]
}

proc ::vhdl_index::compatibility::hierarchy::body {model view source records section field owner index depth stateVar timingsVar} {
    upvar 1 $stateVar state $timingsVar times
    set declarative [dict get $section declarative]
    set concurrent [dict get $section concurrent]
    set code [dict get $section code]
    if {$declarative eq {} || $concurrent eq {} || [lindex $declarative 1] > [lindex $concurrent 0]} {
        return [list {} {} [proof::issue unavailable hierarchy-sections $owner]]
    }
    if {[dict get $section process_shadow] &&
        [regexp -nocase {process\M} [lexical_text $source $code $declarative]]} {
        return [list {} {} [proof::issue unproved architecture-process-shadow $declarative]]
    }
    set footprint [concat $field [list hierarchy $owner]]
    set timings {}
    lassign [components_plan $model $view $source $code $footprint $owner timings] claims issues
    dict for {key value} $claims {dict set state claims $key $value}
    if {$issues ne {}} {return [list {} {} [lindex $issues 0]]}
    set started [clock clicks -microseconds]
    lassign [declarations_plan $model $view $source $records $section $owner hierarchy] decls ids problem
    if {$problem ne {}} {return [list {} {} $problem]}
    dict set timings declaration_proof_us [expr {[clock clicks -microseconds] - $started}]
    set started [clock clicks -microseconds]
    set locals [declaration_rows $source $records $code $decls]
    dict set timings declaration_projection_us [expr {[clock clicks -microseconds] - $started}]
    dict set state claims [concat $footprint declarations] [proof::claim $locals $ids {}]
    lassign [walk $model $view $source $records $section $field $owner $index $depth state times] nested problem
    if {$problem ne {}} {return [list {} {} $problem]}
    lassign [processes_plan $model $view $source $records $owner $code timings] processes processIds problem
    if {$problem ne {}} {return [list {} {} $problem]}
    lassign [instances_plan $model $view $source $records $section $footprint $owner $processes timings] \
        rows instances instanceIds claims problem
    if {$problem ne {}} {return [list {} {} $problem]}
    dict for {key value} $claims {dict set state claims $key $value}
    set children [proof::get $index [::vhdl_index::regions::address $view $owner]]
    lassign [assignment_plan $model $source $view $records $section $owner $processes $instances $children $nested] \
        assignments assignmentIds problem
    if {$problem ne {}} {return [list {} {} $problem]}
    set first {}
    set at [lindex $concurrent 1]
    foreach collection {assignments processes instances nested} category {assignment process instance hierarchy} {
        set item [lindex [set $collection] 0 0]
        if {$item ne {} && $item < $at} {set first $category; set at $item}
    }
    dict lappend state processes {*}$processes
    dict lappend state process_ids {*}$processIds
    dict lappend state instances {*}[instance_pairs $instances $rows]
    dict lappend state instance_ids {*}$instanceIds
    foreach {key values occurrenceIds} [list assignments $assignmentIds $assignmentIds \
        processes $processIds $processIds instantiations $rows $instanceIds] {
        dict set state claims [concat $footprint $key] [proof::claim $values $occurrenceIds {}]
    }
    dict for {key value} $timings {dict incr times nested_$key $value}
    set direct [dict create flat [expr {$nested eq {}}] first_instance [lindex $instances 0 2] \
        statement_count [expr {[llength $assignments] + [llength $processes] + [llength $instances] + [llength $nested]}]]
    return [list $first $ids {} $direct]
}

proc ::vhdl_index::compatibility::hierarchy::plan {model view source records section field owner index timingsVar} {
    upvar 1 $timingsVar timings
    set started [clock clicks -microseconds]
    set state {claims {} processes {} process_ids {} instances {} instance_ids {} generates {} generate_ids {} blocks {}}
    set instances [::vhdl_index::query::subtree $view $owner instantiations]
    set processes [::vhdl_index::query::subtree $view $owner process_headers]
    foreach capability {instantiations process_headers} inventory [list $instances $processes] {
        if {![complete $inventory]} {
            return [list {} $state $section [incomplete_inventory $inventory hierarchy-$capability]]
        }
    }
    set extent [dict get $section concurrent]
    if {[dict get $instances rows] ne {}} {
        set problem [instance_literal_issue $source [dict get $model tape] $extent]
        if {$problem ne {}} {return [list {} $state $section $problem]}
    }
    dict set section process_shadow [expr {[dict get $processes rows] ne {} || [dict get $section bare_end]}]
    dict set section subtree_literals_proved 1
    unset instances processes
    lassign [walk $model $view $source $records $section $field $owner $index 0 state timings] entries problem
    dict set timings hierarchy_proof_us [expr {[clock clicks -microseconds] - $started}]
    return [list $entries $state $section $problem]
}
