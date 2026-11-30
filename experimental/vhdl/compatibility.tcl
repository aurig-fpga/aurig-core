# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility {}
source [file join [file dirname [info script]] compatibility_proof.tcl]
source [file join [file dirname [info script]] compatibility_comments.tcl]

proc ::vhdl_index::compatibility::first_line_start {source offset} {
    return [lindex [dict get $source line_starts] [expr {[proof::at $source [list $offset]] - 1}]]
}

# Legacy consumes entire physical lines after a root match.
proc ::vhdl_index::compatibility::whole_lines {source span} {
    lassign $span start end
    set text [dict get $source text]
    set lineEnd [string first "\n" $text $end]
    if {$lineEnd < 0} {set lineEnd [dict get $source length]}
    return [expr {[string trim [::vhdl_index::slice $source [list [first_line_start $source $start] $start]]] eq {}
        && [string trim [::vhdl_index::slice $source [list $end $lineEnd]]] eq {}}]
}

proc ::vhdl_index::compatibility::gap_empty {source start end} {
    return [expr {[string trim [::vhdl_index::slice $source [list $start $end]]] eq {}}]
}

proc ::vhdl_index::compatibility::context_issue {source selections} {
    if {$selections eq {}} {return {}}
    lassign [lindex $selections 0] unit inventory
    foreach row [dict get $inventory rows] {
        set id [dict get $row occurrence_id]
        set span [dict get $row span]
        if {[dict get $row kind] eq "context"} {
            return [proof::issue unsupported context-reference $id]
        }
        if {![whole_lines $source $span] ||
            ([llength [dict get $row names]] == 1 && [proof::at $source $span] !=
                [proof::at $source [list [lindex $span 1]]])} {
            return [proof::issue unproved context-layout $id]
        }
    }
    return {}
}

# The frontend leaves the default expression opaque. Require one existing
# lexical token whose spelling fits the legacy default capture.
proc ::vhdl_index::compatibility::simple_default {source tape span} {
    set index [lsearch -sorted -integer [dict get $tape starts] [lindex $span 0]]
    if {$index < 0} {return 0}
    lassign [::vhdl_index::lexer::token $tape $index] kind start end
    if {$end != [lindex $span 1]} {return 0}
    set value [::vhdl_index::slice $source $span]
    switch -- $kind {
        identifier {return [proof::basic_name $value]}
        number {return [expr {[string trim $value 0123456789_] eq {}}]}
        character {return [expr {$value in {'0' '1' 'U' 'X' 'Z' 'W' 'L' 'H' '-'}}]}
    }
    return 0
}

proc ::vhdl_index::compatibility::interface_issue {source tape clause entityStart} {
    set span [dict get $clause span]
    set id [dict get $clause occurrence_id]
    set open [dict get $clause open_span]
    set close [dict get $clause close_span]
    set semi [dict get $clause semicolon_span]
    set openLine [proof::at $source $open]
    set closeLine [proof::at $source $close]
    if {![whole_lines $source $span] || [proof::at $source $span] != $openLine ||
        [lindex $close 1] != [lindex $semi 0]} {
        return [proof::issue unproved interface-layout $id]
    }
    set separators [dict get $clause separator_spans]
    set index 0
    set priorLine $openLine
    set text [dict get $source text]
    foreach item [dict get $clause items] {
        lassign [dict get $item span] start end
        set line [proof::at $source [list $start]]
        set separator [lindex $separators $index]
        incr index
        if {$separator ne {}} {set end [lindex $separator 1]}
        if {$line <= $priorLine || $line >= $closeLine || $line != [proof::at $source [list $end]]
            || ![whole_lines $source [list $start $end]]} {
            return [proof::issue unproved interface-item-layout [list $id [dict get $item span]]]
        }
        set priorLine $line
        set mode [dict get $item mode_span]
        if {[dict get $item explicit_class] ne {} ||
            ![proof::basic_name [::vhdl_index::slice $source [dict get $item subtype_span]]] ||
            ([dict get $clause kind] eq "port" &&
                ($mode eq {} || [::vhdl_index::slice $source $mode] ne [dict get $item effective_mode])) ||
            ([dict get $clause kind] eq "generic" && [dict get $item effective_mode] ne "in")} {
            return [proof::issue unproved interface-type-or-mode [list $id [dict get $item span]]]
        }
        set default [dict get $item default_span]
        if {$default ne {}} {
            if {![simple_default $source $tape $default] ||
                ($separator ne {} && [lindex $default 1] != [lindex $separator 0])} {
                return [proof::issue unproved interface-default [list $id $default]]
            }
        }
        # The legacy line anchor uses the first substring match of this item.
        # A prior match can include the suffix of another identifier.
        set snippet [::vhdl_index::slice $source [list $start $end]]
        if {[string first $snippet $text $entityStart] != $start} {
            return [proof::issue unproved interface-line-anchor [list $id [dict get $item span]]]
        }
    }
    return {}
}

proc ::vhdl_index::compatibility::entity_issue {source tape unit inventory} {
    set id [dict get $unit occurrence_id]
    set header [dict get $unit header_span]
    set tail [dict get $unit terminator_span]
    set ending [::vhdl_index::slice $source $tail]
    set start [lindex $header 0]
    if {![whole_lines $source [dict get $unit span]] ||
        [proof::at $source $header] != [proof::at $source [list [lindex $header 1]]] ||
        [string first "\n" $ending] >= 0 ||
        [string equal -nocase [string trim [string trimright $ending {;}]] end] ||
        [string is space [string index $ending end-1]]} {
        return [proof::issue unproved entity-layout $id]
    }
    set cursor [lindex $header 1]
    set previous {}
    foreach clause [dict get $inventory rows] {
        lassign [dict get $clause span] from to
        if {![gap_empty $source $cursor $from]} {
            return [proof::issue unproved entity-local-content [list $id $cursor $from]]
        }
        set kind [dict get $clause kind]
        if {$previous ne {} && !($previous eq "generic" && $kind eq "port")} {
            return [proof::issue unproved interface-order $id]
        }
        set previous $kind
        set cursor $to
        set problem [interface_issue $source $tape $clause $start]
        if {$problem ne {}} {return $problem}
    }
    if {![gap_empty $source $cursor [lindex $tail 0]]} {
        return [proof::issue unproved entity-local-content [list $id $cursor [lindex $tail 0]]]
    }
    return {}
}

proc ::vhdl_index::compatibility::profile {model source units context interfaces} {
    # Comment-free input proves the optional root, entity and member comment
    # and header fields absent. Accept the shared reader's BOM/line conversion.
    set tape [dict get $model tape]
    set kinds [dict get $tape kinds]
    set id [dict get $source id]
    set issues {}
    set text [dict get $source text]
    if {[dict get $source fallback] || ![string is ascii $text] ||
        [string first "\v" $text] >= 0 || [string first "\f" $text] >= 0} {
        lappend issues [proof::issue unproved source-encoding-or-geometry $id]
    }
    if {-2 in $kinds || -3 in $kinds} {
        lappend issues [proof::issue unproved comments-or-header $id]
    }
    if {[llength $units] > 1} {
        lappend issues [proof::issue unproved multiple-design-units $id]
    } elseif {$units ne {}} {
        set unit [lindex $units 0]
        set owner [dict get $unit occurrence_id]
        if {[dict get $unit kind] ne "entity"} {
            lappend issues [proof::issue unsupported design-unit $owner]
        } else {
            set problem [entity_issue $source $tape $unit [dict get $interfaces $owner]]
            if {$problem ne {}} {lappend issues $problem}
        }
    }
    set problem [context_issue $source $context]
    if {$problem ne {}} {lappend issues $problem}
    return [proof::claim [list scanner-contract] [list $id] $issues]
}

proc ::vhdl_index::compatibility::assemble {assessment result} {
    if {![dict get $assessment full_legacy_eligible]} {
        error "Cannot assemble a scanner result from an incomplete proof"
    }
    set fields [dict get $assessment fields]
    foreach field {libraries uses architectures packages package_bodies} {
        dict set result $field [dict get $fields $field rows]
    }
    set entities {}
    foreach entity [dict get $fields entities rows] owner [dict get $fields entities occurrences] {
        foreach field {generics ports} {
            dict set entity $field [dict get $fields [list entities $owner $field] rows]
        }
        lappend entities $entity
    }
    dict set result entities $entities
    return $result
}
