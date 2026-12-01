# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

proc ::vhdl_index::compatibility::architecture::instance_header {source row} {
    set id [dict get $row occurrence_id]
    set label [dict get $row label]
    set category [dict get $row category]
    set target [::vhdl_index::slice $source [dict get $row target_span]]
    set token [dict get $row keyword_span]
    set keyword {}
    if {$token ne {}} {set keyword [::vhdl_index::slice $source $token]}
    if {![proof::basic_name $label] || $category ni {entity component}} {
        return [list {} [proof::issue unsupported instance-header $id]]
    }
    set entity {}
    set component {}
    set architecture {}
    switch -- $category {
        entity {
            set parts [split $target .]
            if {$keyword ne "entity" || [llength $parts] != 2 ||
                ![proof::basic_name [lindex $parts 0]] || ![proof::basic_name [lindex $parts 1]]} {
                return [list {} [proof::issue unproved instance-entity-spelling $id]]
            }
            set entity $target
            set selector [dict get $row architecture_selector]
            if {$selector ne {}} {
                set architecture [::vhdl_index::slice $source [dict get $selector name_span]]
                if {![proof::basic_name $architecture]} {
                    return [list {} [proof::issue unproved instance-architecture $id]]
                }
            }
        }
        component {
            if {![proof::basic_name $target] || $keyword ni {{} component} ||
                ($keyword eq {} && ![dict exists $row maps port])} {
                return [list {} [proof::issue unproved instance-component-spelling $id]]
            }
            set component $target
        }
    }
    return [list [dict create label $label entity $entity component $component architecture $architecture] {}]
}

# Map aspects in the caller and the shared index must account for the same
# intervals. Maps of another site cannot make an instance map look complete.
proc ::vhdl_index::compatibility::architecture::instance_map_index {view owner} {
    set address [::vhdl_index::regions::address $view $owner]
    set index {}
    foreach map [::vhdl_index::maps_at [dict get $view result] $address] {
        if {[proof::get $map site] ne "concurrent_instantiation"} {continue}
        set key [list [dict get $map instantiation_start] [dict get $map kind]]
        if {[dict exists $index $key]} {
            return [list {} [proof::issue unproved instance-map-ownership $map]]
        }
        dict set index $key [dict remove $map instantiation_start]
    }
    return [list $index {}]
}

# Legacy map extraction and comma splitting both mistake adjacent ' ( '
# for one character literal. Confirm the three native tokens and their
# adjacency in the scanner's projected text.
proc ::vhdl_index::compatibility::architecture::qualified_character_issue {source tape code actual {only {}}} {
    lassign [::vhdl_index::bounded::interval $tape $actual] first last
    for {set i $first} {$i + 2 < $last} {incr i} {
        lassign [token $tape $i] kind start
        if {$kind ne "'" || [lindex [token $tape [expr {$i + 1}]] 0] ne "("} {continue}
        lassign [token $tape [expr {$i + 2}]] literal at end
        if {$literal ne "character"} {continue}
        if {$only ne {} && [string index [dict get $source text] [expr {$at + 1}]] ni $only} {continue}
        set span [list $start $end]
        if {[string first {'('} [lexical_text $source $code $span]] == 0} {
            return [proof::issue unproved instance-qualified-character-literal $span]
        }
    }
    return {}
}

proc ::vhdl_index::compatibility::architecture::association_rows {source tape edition code map timingsVar} {
    upvar 1 $timingsVar times
    set items {}
    set ids {}
    set seen {}
    set ordinal 0
    set kind [dict get $map kind]
    set formalKey [expr {$kind eq "generic" ? "name" : "formal"}]
    set actualKey [expr {$kind eq "generic" ? "value" : "actual"}]
    foreach row [dict get $map associations] {
        set span [dict get $row span]
        set actual [dict get $row actual_span]
        set formal [dict get $row formal_span]
        set category [dict get $row actual_kind]
        if {$category ni {opaque open}} {
            return [list {} {} [proof::issue unsupported instance-actual-form $span]]
        }
        if {$category eq "opaque"} {
            set issue [bounded_issue $source $tape $edition $actual expression instance-actual-expression]
            if {$issue ne {}} {return [list {} {} $issue]}
        }
        set started [clock clicks -microseconds]
        set value [lexical_text $source $code $actual]
        if {$value eq {}} {
            return [list {} {} [proof::issue unproved instance-actual-text $span]]
        }
        if {[string first {'('} $value] >= 0} {
            set issue [qualified_character_issue $source $tape $code $actual]
            if {$issue ne {}} {return [list {} {} $issue]}
        }
        if {$formal eq {}} {
            if {[string first => $value] >= 0} {
                return [list {} {} [proof::issue unproved instance-positional-arrow $span]]
            }
            lappend items [dict create pos [incr ordinal] $actualKey $value]
        } else {
            set spelling [::vhdl_index::slice $source $formal]
            set canonical [string tolower $spelling]
            if {![proof::basic_name $spelling] || [dict exists $seen $canonical]} {
                return [list {} {} [proof::issue unproved instance-formal-shape $span]]
            }
            dict set seen $canonical 1
            lappend items [dict create $formalKey $spelling $actualKey $value]
        }
        lappend ids $span
        incr times [expr {[clock clicks -microseconds] - $started}]
    }
    return [list $items $ids {}]
}

# The old scanner counts parentheses inside literals while searching for the
# statement semicolon. Audit only the concurrent extent containing instances.
proc ::vhdl_index::compatibility::architecture::instance_literal_issue {source tape extent} {
    lassign [::vhdl_index::bounded::interval $tape $extent] first last
    for {set i $first} {$i < $last} {incr i} {
        lassign [token $tape $i] lexical start stop
        if {$lexical ni {string character bit_string}} {continue}
        set span [list $start $stop]
        if {[regexp {[()]} [::vhdl_index::slice $source $span]]} {
            return [proof::issue unproved instance-literal-delimiter $span]
        }
    }
    return {}
}

proc ::vhdl_index::compatibility::architecture::instances_plan {model view source records section field owner processes timingsVar} {
    upvar 1 $timingsVar timings
    set started [clock clicks -microseconds]
    set rows {}
    set entries {}
    set ids {}
    set claims {}
    set issue {}
    set projectionTime 0
    set inventory [::vhdl_index::query::direct $view $owner instantiations]
    set maps [::vhdl_index::regions::coverage $view $owner map_associations]
    if {![complete $inventory]} {
        set issue [incomplete_inventory $inventory architecture-instantiations]
    } elseif {![complete $maps]} {
        set issue [incomplete_inventory $maps architecture-instance-maps]
    } else {
        lassign [instance_map_index $view $owner] indexed issue
        set tape [dict get $model tape]
        set edition [dict get $model edition]
        set code [dict get $section code]
        set items [dict get $inventory rows]
        if {$issue eq {} && $items ne {} && [proof::get $section subtree_literals_proved] ne "1"} {
            set issue [instance_literal_issue $source $tape [dict get $section concurrent]]
        }
        foreach row $items {
            if {$issue ne {}} {break}
            set span [dict get $row span]
            set at [lindex $span 0]
            set id [dict get $row occurrence_id]
            if {[dict get $row owner_occurrence_id] ne $owner} {
                set issue [proof::issue unavailable instance-owner $id]
                break
            }
            lassign [instance_header $source $row] item issue
            if {$issue ne {}} {break}
            if {($processes ne {} || [dict get $section bare_end] || [proof::get $section process_shadow] eq "1") &&
                [regexp -nocase {process\M} [lexical_text $source $code $span]]} {
                set issue [proof::issue unproved architecture-process-shadow $span]
                break
            }
            foreach {kind key} {generic generics_map port ports_map} {
                set values {}
                set occurrences {}
                set map [proof::get [dict get $row maps] $kind]
                set index [list $at $kind]
                if {$map ne [proof::get $indexed $index]} {
                    set issue [proof::issue unproved instance-map-ownership $id]
                } elseif {$map ne {}} {
                    dict unset indexed $index
                    lassign [association_rows $source $tape $edition $code $map projectionTime] values slots issue
                    foreach slot $slots {
                        lappend occurrences [::vhdl_index::regions::identity $view [list association [lindex $slot 0]]]
                    }
                }
                if {$issue ne {}} {break}
                dict set item $key $values
                set mapPath [concat $field [list instantiations $id $key]]
                dict set claims $mapPath [proof::claim $values $occurrences {}]
                set geometry {}
                set mapOccurrences {}
                if {$map ne {}} {
                    lappend mapOccurrences [::vhdl_index::regions::identity $view [list map [lindex [dict get $map span] 0]]]
                    set geometry [dict remove $map associations]
                }
                dict set claims [concat $mapPath geometry] [proof::claim $geometry $mapOccurrences {}]
            }
            if {$issue ne {}} {break}
            set line [proof::at $source [dict get $row label_span]]
            dict set item line $line
            set comment [::aurig::core::analyze::_comment_for $records $line]
            if {$comment ne {}} {dict set item comment $comment}
            lappend rows $item
            lappend entries [list {*}$span $row]
            lappend ids $id
        }
        if {$issue eq {} && $indexed ne {}} {
            set issue [proof::issue unproved instance-unaccounted-map $indexed]
        }
    }
    dict set timings association_projection_us $projectionTime
    dict set timings instance_proof_us [expr {[clock clicks -microseconds] - $started - $projectionTime}]
    return [list $rows $entries $ids $claims $issue]
}
