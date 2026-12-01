# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

# These checks consume native intervals. A gap is evidence of a declaration
# or statement that the current compatibility profile does not understand.
proc ::vhdl_index::compatibility::architecture::partition {source records tape extent entries reason} {
    lassign $extent at stop
    foreach entry $entries {
        lassign $entry from to row
        if {$from < $at || $to <= $from || $to > $stop} {
            return [proof::issue unproved $reason [dict get $row span]]
        }
        if {![projection::gap_empty $source $records $at $from]} {
            return [gap_issue $tape $at $from $reason]
        }
        set at $to
    }
    if {![projection::gap_empty $source $records $at $stop]} {
        return [gap_issue $tape $at $stop $reason]
    }
    return {}
}

proc ::vhdl_index::compatibility::architecture::gap_issue {tape from to reason} {
    lassign [::vhdl_index::bounded::interval $tape [list $from $to]] first last
    return [proof::issue unsupported $reason [dict create span [list $from $to] first_token [token $tape $first]]]
}

# Opaque text can match older scanner keywords or separators even when it
# cannot change a native boundary. Qualify the protected token before using it.
proc ::vhdl_index::compatibility::architecture::protected_issue {source tape extent} {
    lassign [::vhdl_index::bounded::interval $tape $extent] first last
    set kinds [dict get $tape kinds]
    set significant [dict get $tape significant]
    set labels $::vhdl_index::lexer::labels
    for {set i $first} {$i < $last} {incr i} {
        set at [lindex $significant $i]
        set lexical [lindex $labels [lindex $kinds $at]]
        if {$lexical ni {extended_identifier string bit_string << >>}} {continue}
        lassign [::vhdl_index::lexer::token $tape $at] _ start stop
        set span [list $start $stop]
        set spelling [::vhdl_index::slice $source $span]
        if {$lexical in {extended_identifier << >>} || [string first : $spelling] >= 0 ||
            [regexp -nocase {\m(architecture|entity|package|begin|end|signal|constant|variable|type|subtype|function|procedure|block|process|generate|if|for|component|configuration)\M}                 $spelling]} {
            return [proof::issue unproved architecture-protected-text $span]
        }
    }
    return {}
}

proc ::vhdl_index::compatibility::architecture::lexical_text {source code span} {
    lassign [projection::interval $source $code $span] first last
    if {$first eq {} || $last eq {}} {return {}}
    return [string trim [string range [dict get $code text] $first [expr {$last - 1}]]]
}

proc ::vhdl_index::compatibility::architecture::bounded_issue {source tape edition span entry reason} {
    if {$entry eq "expression" && [interface_text::simple_default $source $tape $span]} {return {}}
    set problem [interface_text::payload_issue $source $tape $edition $span $entry default]
    if {$problem eq {}} {return {}}
    return [dict replace $problem reason $reason]
}

# A basic mark plus zero or one explicit range. The object grammar supplies
# the exact boundary and the bounded grammar checks opaque range expressions.
proc ::vhdl_index::compatibility::architecture::subtype_issue {source tape edition subtype constraint} {
    if {$constraint eq {}} {
        if {[proof::basic_name [::vhdl_index::slice $source $subtype]]} {return {}}
        return [proof::issue unproved architecture-type-mark $subtype]
    }
    set mark [list [lindex $subtype 0] [lindex $constraint 0]]
    if {![proof::basic_name [string trim [::vhdl_index::slice $source $mark]]]} {
        return [proof::issue unproved architecture-type-mark $mark]
    }
    lassign [::vhdl_index::bounded::interval $tape $constraint] first last
    lassign [token $tape $first] opening start from
    set to [lindex $constraint 1]
    if {$opening eq "("} {
        lassign [token $tape [expr {$last - 1}]] close to end
        if {$close ne ")"} {return [proof::issue unsupported architecture-type-constraint $constraint]}
    } elseif {$opening ne "range"} {
        return [proof::issue unsupported architecture-type-constraint $constraint]
    }
    return [bounded_issue $source $tape $edition [list $from $to] discrete_range architecture-type-constraint]
}

proc ::vhdl_index::compatibility::architecture::object_issue {source tape edition row kinds} {
    set span [dict get $row span]
    if {[dict get $row kind] ni $kinds || [dict get $row qualifier] ne {}} {
        return [proof::issue unsupported architecture-object-family $row]
    }
    foreach name [dict get $row names] {
        if {![proof::basic_name [::vhdl_index::slice $source $name]]} {
            return [proof::issue unproved architecture-object-name $name]
        }
    }
    set type [dict get $row subtype_span]
    if {[string first ":=" [::vhdl_index::slice $source $type]] >= 0} {
        return [proof::issue unproved architecture-type-marker $type]
    }
    set issue [subtype_issue $source $tape $edition $type [dict get $row constraint_span]]
    if {$issue ne {}} {return $issue}
    set span [dict get $row init_span]
    if {$span eq {}} {return {}}
    return [bounded_issue $source $tape $edition $span expression architecture-initializer]
}

# Look only inside a proved initializer. The code view preserves newlines
# and interior spacing, so it cannot join the four characters in this
# prefilter. A simple literal or ordinary expression needs no token walk.
proc ::vhdl_index::compatibility::architecture::initializer_semicolon {source tape code init} {
    if {$init eq {} || [string first {'(';} [::vhdl_index::slice $source $init]] < 0} {return {}}
    lassign [::vhdl_index::bounded::interval $tape $init] first last
    set text [dict get $source text]
    set depth 0
    set enclosed {}
    set uncertain 0
    for {set i $first} {$i < $last} {incr i} {
        lassign [token $tape $i] kind start
        if {$kind eq "("} {
            incr depth
        } elseif {$kind eq ")" && $depth > 0} {
            incr depth -1
        } elseif {$kind eq "'"} {
            set adjacent {}
            if {$i + 2 < $last} {
                set adjacent [projection::qualified_character_span $source $tape $code $i $start]
            }
            if {$adjacent eq {}} {
                if {[string index $text [expr {$start + 2}]] eq "'"} {set uncertain 1}
                continue
            }
            set end [lindex $adjacent 1]
            set value [string index $text [expr {$end - 2}]]
            if {$value eq ";"} {
                if {$depth == 0 || $uncertain} {return [list exposed $adjacent]}
                set enclosed $adjacent
            } elseif {$value in {"(" ")" "'" "\""}} {
                set uncertain 1
            }
            # The legacy helper consumes the opening parenthesis with the
            # two ticks. The closing parenthesis still reduces its depth.
            if {[string index $text [expr {$end + 1}]] eq "'"} {set uncertain 1}
            incr i 2
        }
    }
    if {$enclosed eq {}} {return {}}
    if {$depth != 0 || $uncertain} {return [list exposed $enclosed]}
    return [list enclosed $enclosed]
}

proc ::vhdl_index::compatibility::architecture::type_issue {source tape edition row} {
    set span [dict get $row span]
    if {![proof::basic_name [::vhdl_index::slice $source [dict get $row name_span]]]} {
        return [proof::issue unproved architecture-type-name $span]
    }
    switch -- [dict get $row kind] {
        enumeration {return {}}
        scalar_range {
            return [bounded_issue $source $tape $edition [dict get $row range_payload_span] discrete_range architecture-type-range]
        }
        array {
            foreach dim [dict get $row dimensions] {
                if {[dict get $dim kind] eq "index_subtype" &&
                    [proof::basic_name [::vhdl_index::slice $source [dict get $dim type_mark_span]]]} {continue}
                set problem [bounded_issue $source $tape $edition [dict get $dim span] discrete_range architecture-array-range]
                if {$problem ne {}} {return $problem}
            }
        }
        subtype {}
        default {return [proof::issue unsupported architecture-type-family $row]}
    }
    if {[dict get $row resolution_span] ne {}} {
        return [proof::issue unsupported architecture-resolution $span]
    }
    return [subtype_issue $source $tape $edition [dict get $row subtype_span] [dict get $row constraint_span]]
}

# The section carries the native declarative extent and the containing
# architecture's comment-free code view. Hierarchy-local rows are private.
proc ::vhdl_index::compatibility::architecture::declarations_plan {model view source records section owner {scope architecture} {omittedComponents {}}} {
    set entries $omittedComponents
    set occurrences {}
    set tape [dict get $model tape]
    set edition [dict get $model edition]
    set code [dict get $section code]
    foreach family {object type} {
        set outcome [::vhdl_index::query::direct $view $owner ${family}_declarations]
        if {![complete $outcome]} {
            set status [expr {[dict get $outcome availability] eq "proved" ? "partial" : "unavailable"}]
            return [list {} {} [proof::issue $status architecture-declarations $outcome]]
        }
        foreach row [dict get $outcome rows] {
            set span [dict get $row span]
            lappend entries [list {*}$span $row]
        }
    }
    set entries [lsort -integer -index 0 $entries]
    set problem [partition $source $records $tape [dict get $section declarative] $entries architecture-declaration-content]
    if {$problem ne {}} {return [list {} {} $problem]}
    set kinds [expr {$scope eq "process" ? {variable constant} : {signal constant}}]
    set projection {}
    foreach kind [concat $kinds type] {dict set projection $kind {}}
    foreach entry $entries {
        lassign $entry from to row
        set family [dict get $row kind]
        if {$family eq "component"} {continue}
        if {$family in {signal constant variable shared_variable}} {
            set problem [object_issue $source $tape $edition $row $kinds]
            if {$problem eq {} && $scope ne "hierarchy"} {
                lassign [initializer_semicolon $source $tape $code [dict get $row init_span]] framing hazard
                if {$framing eq "exposed"} {
                    set problem [proof::issue unproved declaration-qualified-semicolon $hazard]
                } elseif {$framing eq "enclosed" && $omittedComponents ne {}} {
                    # Preserve the reviewed component omission profile's
                    # existing refusal for enclosed collisions.
                    set problem [proof::issue unproved component-neighbour-qualified-semicolon $hazard]
                }
            }
        } else {
            set problem [type_issue $source $tape $edition $row]
            set family type
        }
        if {$problem ne {}} {return [list {} {} $problem]}
        dict lappend projection $family $row
        lappend occurrences [dict get $row occurrence_id]
    }
    return [list $projection $occurrences {}]
}

proc ::vhdl_index::compatibility::architecture::declaration_rows {source records code projection {scope architecture}} {
    set rows {}
    dict for {family members} $projection {
        foreach row $members {
            set kind [dict get $row kind]
            set args {}
            set top {}
            if {$family eq "type"} {
                set names [list [dict get $row name_span]]
                switch -- $kind {
                    enumeration {
                        set literals {}
                        foreach literal [dict get $row literals] {
                            lassign $literal label span
                            lappend literals [dict create name [::vhdl_index::slice $source $span]                                 kind $label line [proof::at $source $span]]
                        }
                        set args [dict create subtype_kind enumerated literals $literals]
                    }
                    array {set args [dict create subtype_kind array]}
                    scalar_range {set args [dict create subtype_kind integer_range]}
                }
                set top $args
                set kind [expr {$kind eq "subtype" ? "subtype" : "type"}]
            } else {
                set names [dict get $row names]
                set type [lexical_text $source $code [dict get $row subtype_span]]
                set init {}
                if {[dict get $row init_span] ne {}} {
                    set init [lexical_text $source $code [dict get $row init_span]]
                }
                set args [dict create type $type init $init]
            }
            set line [proof::at $source [lindex $names 0]]
            set keyword [proof::at $source [dict get $row keyword_span]]
            set comment [::aurig::core::analyze::_comment_for $records $keyword]
            foreach span $names {
                set name [::vhdl_index::slice $source $span]
                if {$scope eq "architecture"} {
                    set item [dict create kind $kind name $name line $line args [list $args {}]]
                    set item [dict merge $item $top]
                } elseif {$family eq "type"} {
                    set item [dict merge [dict create kind $kind name $name line $line] $top]
                } else {
                    set item [dict create kind $kind name $name type $type init $init line $line]
                    set comment {}
                }
                if {$comment ne {}} {dict set item comment $comment}
                lappend rows $item
            }
        }
    }
    return $rows
}
