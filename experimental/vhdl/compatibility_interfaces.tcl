# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility::interface_text {
    namespace path ::vhdl_index::compatibility
    variable limits {depth 16 nodes 256}
}

proc ::vhdl_index::compatibility::interface_text::payload_issue {source tape edition span entry field} {
    variable limits
    lassign [::vhdl_index::bounded::interval $tape $span] first last
    set result [::vhdl_index::bounded::parse $source $tape $edition $entry $first $last $limits]
    if {![dict get $result complete]} {
        set status [dict get $result status]
        if {$status eq "malformed"} {set status partial}
        return [proof::issue $status interface-${field}-syntax $result]
    }
    if {$entry eq "discrete_range" &&
        [lindex [dict get $result rows] [dict get $result root] 0] ne "range"} {
        return [proof::issue unsupported interface-type-constraint $span]
    }
    return {}
}

proc ::vhdl_index::compatibility::interface_text::subtype_issue {source tape edition span} {
    set value [::vhdl_index::slice $source $span]
    if {[proof::basic_name $value]} {return {}}
    # Check the scanner's text envelope for a single parenthesized range.
    # The native subtype owns the extent and bounded grammar proves the range.
    if {![regexp {^[A-Za-z][A-Za-z0-9_]*\([A-Za-z0-9_'" *+,./-]+\)$} $value]} {
        return [proof::issue unproved interface-type $span]
    }
    lassign [::vhdl_index::bounded::interval $tape $span] first last
    set significant [dict get $tape significant]
    lassign [::vhdl_index::lexer::token $tape [lindex $significant $first]] mark start end
    lassign [::vhdl_index::lexer::token $tape [lindex $significant [expr {$first + 1}]]] open from to
    lassign [::vhdl_index::lexer::token $tape [lindex $significant [expr {$last - 1}]]] close tail finish
    if {$mark ne "identifier" || $open ne "(" || $close ne ")"} {
        return [proof::issue unproved interface-type $span]
    }
    return [payload_issue $source $tape $edition [list $to $tail] discrete_range type]
}

proc ::vhdl_index::compatibility::interface_text::default_issue {source tape edition span separator} {
    if {$span eq {}} {return {}}
    set value [::vhdl_index::slice $source $span]
    # The scanner class includes ASCII * through /, including comma and dot.
    if {![regexp {^[A-Za-z0-9_'" =><*+,./()-]+$} $value] ||
        ($separator ne {} && [lindex $span 1] != [lindex $separator 0])} {
        return [proof::issue unproved interface-default $span]
    }
    if {[simple_default $source $tape $span]} {return {}}
    return [payload_issue $source $tape $edition $span expression default]
}

# Common single-token values have already been validated by the lexer.
proc ::vhdl_index::compatibility::interface_text::simple_default {source tape span} {
    set index [lsearch -sorted -integer [dict get $tape starts] [lindex $span 0]]
    if {$index < 0} {return 0}
    lassign [::vhdl_index::lexer::token $tape $index] kind start end
    return [expr {$end == [lindex $span 1] && $kind in {identifier number character string bit_string}}]
}

# Ensure every legacy keyword candidate is a native clause opening.
# A keyword in protected text or at the end of another word can shadow it.
proc ::vhdl_index::compatibility::interface_text::keyword_issue {source code clauses} {
    set expected {}
    foreach clause $clauses {
        lappend expected [lindex [projection::interval $source $code [dict get $clause keyword_span]] 0]
    }
    set observed {}
    foreach match [regexp -all -inline -indices -nocase {(?:generic|port)[ \t\n]*\(} [dict get $code text]] {
        lappend observed [lindex $match 0]
    }
    if {$observed ne $expected} {
        return [proof::issue unproved interface-keyword-shadow $observed]
    }
    return {}
}

# Legacy groups nonempty physical lines. A semicolon (or a close
# parenthesis for ports) ends the item at that physical line.
proc ::vhdl_index::compatibility::interface_text::legacy_item {code interval kind separator} {
    if {$interval eq {}} {return 0}
    lassign $interval start end
    set lines [split [string range [dict get $code text] $start [expr {$end - 1}]] "\n"]
    foreach line [lrange $lines 0 end-1] {
        if {$line eq {} || [string first {;} $line] >= 0 ||
            ($kind eq "port" && [string first ) $line] >= 0)} {
            return 0
        }
    }
    set final [lindex $lines end]
    if {$separator ne {}} {set final [string range $final 0 end-1]}
    return [expr {[string first {;} $final] < 0}]
}

proc ::vhdl_index::compatibility::interface_text::clause_issue {source tape edition records clause code textTimeVar} {
    upvar 1 $textTimeVar textTime
    set span [dict get $clause span]
    set id [dict get $clause occurrence_id]
    set kind [dict get $clause kind]
    set open [dict get $clause open_span]
    set close [dict get $clause close_span]
    set semi [dict get $clause semicolon_span]
    set openLine [proof::at $source $open]
    set closeLine [proof::at $source $close]
    if {![projection::whole_lines $source $records $span] || [proof::at $source $span] != $openLine ||
        [lindex $close 1] != [lindex $semi 0]} {
        return [proof::issue unproved interface-layout $id]
    }
    set separators [dict get $clause separator_spans]
    set priorLine 0
    set index 0
    foreach item [dict get $clause items] {
        lassign [dict get $item span] start end
        set line [proof::at $source [list $start]]
        set separator [lindex $separators $index]
        incr index
        if {$separator ne {}} {set end [lindex $separator 1]}
        set endLine [proof::at $source [list $end]]
        if {$line <= $priorLine || $line < $openLine || $endLine > $closeLine ||
            ($endLine == $closeLine && $separator ne {})} {
            return [proof::issue unproved interface-item-layout [list $id [dict get $item span]]]
        }
        set priorLine $endLine
        foreach name [dict get $item names] {
            if {[proof::at $source $name] != $line} {
                return [proof::issue unproved interface-name-anchor [list $id $name]]
            }
        }
        set mode [dict get $item mode_span]
        if {[dict get $item explicit_class] ne {} ||
            ($kind eq "port" &&
                ($mode eq {} || [::vhdl_index::slice $source $mode] ne [dict get $item effective_mode])) ||
            ($kind eq "generic" && [dict get $item effective_mode] ne "in")} {
            return [proof::issue unproved interface-type-or-mode [list $id [dict get $item span]]]
        }
        set issue [subtype_issue $source $tape $edition [dict get $item subtype_span]]
        if {$issue ne {}} {return $issue}
        set issue [default_issue $source $tape $edition [dict get $item default_span] $separator]
        if {$issue ne {}} {return $issue}

        set started [clock clicks -microseconds]
        set interval [projection::interval $source $code [list $start $end]]
        set split [legacy_item $code $interval $kind $separator]
        set anchor [expr {$split && [projection::item_anchor $code $interval $line]}]
        incr textTime [expr {[clock clicks -microseconds] - $started}]
        if {!$split} {return [proof::issue unproved interface-item-layout [list $id [dict get $item span]]]}
        if {!$anchor} {return [proof::issue unproved interface-line-anchor [list $id [dict get $item span]]]}
    }
    return {}
}
