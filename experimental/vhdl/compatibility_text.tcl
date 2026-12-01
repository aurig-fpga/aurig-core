# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility::projection {
    namespace path ::vhdl_index::compatibility
}

# Source before a proved line comment is the scanner's code prefix.
proc ::vhdl_index::compatibility::projection::code_end {records line end} {
    if {[dict exists $records $line]} {
        return [expr {min($end, [lindex [dict get $records $line span] 0])}]
    }
    return $end
}

proc ::vhdl_index::compatibility::projection::first_line_start {source offset} {
    return [lindex [dict get $source line_starts] [expr {[proof::at $source [list $offset]] - 1}]]
}

# Legacy consumes entire physical lines after a root match.
proc ::vhdl_index::compatibility::projection::whole_lines {source records span} {
    lassign $span start end
    set text [dict get $source text]
    set lineEnd [string first "\n" $text $end]
    if {$lineEnd < 0} {set lineEnd [dict get $source length]}
    set lineEnd [code_end $records [proof::at $source [list $end]] $lineEnd]
    return [expr {[string trim [::vhdl_index::slice $source [list [first_line_start $source $start] $start]]] eq {}
        && [string trim [::vhdl_index::slice $source [list $end $lineEnd]]] eq {}}]
}

proc ::vhdl_index::compatibility::projection::gap_empty {source records start end} {
    if {$records eq {}} {
        return [expr {[string trim [::vhdl_index::slice $source [list $start $end]]] eq {}}]
    }
    set starts [dict get $source line_starts]
    set line [proof::at $source [list $start]]
    while {$start < $end} {
        set next [lindex $starts $line]
        if {$next eq {}} {set next $end}
        set tail [code_end $records $line [expr {min($end, $next)}]]
        if {$start < $tail && [string trim [::vhdl_index::slice $source [list $start $tail]]] ne {}} {
            return 0
        }
        set start $next
        incr line
    }
    return 1
}

# Reproduce the scanner's line buffer for one qualified extent. Rows retain
# both coordinate systems, including blank and comment-only physical lines.
proc ::vhdl_index::compatibility::projection::code_view {source records span {indexAnchors 1}} {
    lassign $span from to
    set first [proof::at $source [list $from]]
    set last [proof::at $source [list $to]]
    set starts [dict get $source line_starts]
    set rows {}
    set lines {}
    set offset 0
    for {set line $first} {$line <= $last} {incr line} {
        set start [expr {max($from, [lindex $starts [expr {$line - 1}]])}]
        set end $to
        if {$line < $last} {set end [expr {[lindex $starts $line] - 1}]}
        set end [expr {max($start, [code_end $records $line $end])}]
        set original [::vhdl_index::slice $source [list $start $end]]
        set left [string trimleft $original]
        set text [string trimright $left]
        incr start [expr {[string length $original] - [string length $left]}]
        lappend rows [list $start [expr {$start + [string length $text]}] $offset]
        lappend lines $text
        incr offset [expr {[string length $text] + 1}]
    }
    set text [join $lines "\n"]
    set result [dict create first $first rows $rows text $text]
    if {!$indexAnchors} {return $result}
    set hits {}
    # Every legacy item contains the colon from its name list. Index the
    # preceding tail once, including colons in text protected by the lexer.
    for {set i [string first : $text]} {$i >= 0} {set i [string first : $text [expr {$i + 1}]]} {
        set key [anchor_key $text $i]
        dict lappend hits $key $i
    }
    return [dict merge $result [dict create hits $hits keys [lsort -ascii [dict keys $hits]]]]
}

proc ::vhdl_index::compatibility::projection::anchor_key {text colon} {
    return [string reverse [string range $text [expr {$colon - 16}] [expr {$colon - 1}]]]
}

proc ::vhdl_index::compatibility::projection::interval {source view span} {
    set result {}
    foreach offset $span {
        set line [proof::at $source [list $offset]]
        set index [expr {$line - [dict get $view first]}]
        lassign [lindex [dict get $view rows] $index] start end projected
        if {$start eq {} || $offset < $start || $offset > $end} {return {}}
        lappend result [expr {$projected + $offset - $start}]
    }
    return $result
}

# The caller has seen a qualification tick and has two more tokens in its
# proved interval. The legacy framing ambiguity requires all three tokens
# to be adjacent in the projected text.
proc ::vhdl_index::compatibility::projection::qualified_character_span {source tape view ordinal start} {
    set significant [dict get $tape significant]
    set open [::vhdl_index::lexer::token $tape [lindex $significant [expr {$ordinal + 1}]]]
    if {[lindex $open 0] ne "("} {return {}}
    lassign [::vhdl_index::lexer::token $tape [lindex $significant [expr {$ordinal + 2}]]] kind _ end
    if {$kind ne "character"} {return {}}
    set span [list $start $end]
    lassign [interval $source $view $span] first last
    if {$first ne {} && [string range [dict get $view text] $first [expr {$first + 2}]] eq {'('}} {
        return $span
    }
    return {}
}

proc ::vhdl_index::compatibility::projection::lower_bound {keys prefix} {
    set low 0
    set high [llength $keys]
    while {$low < $high} {
        set mid [expr {($low + $high) / 2}]
        if {[string compare [lindex $keys $mid] $prefix] < 0} {
            set low [expr {$mid + 1}]
        } else {
            set high $mid
        }
    }
    return $low
}

# Compare only plausible earlier matches in the normalized unit. A
# bounded collision budget prevents repeated or adversarial anchor searches
# from rescanning a whole entity for each occurrence.
proc ::vhdl_index::compatibility::projection::item_anchor {view interval line} {
    if {$interval eq {}} {return 0}
    lassign $interval start end
    set text [dict get $view text]
    set snippet [string range $text $start [expr {$end - 1}]]
    set colon [string first : $snippet]
    if {$colon <= 0} {return 0}
    set prefix [anchor_key $snippet $colon]
    set keys [dict get $view keys]
    set hits [dict get $view hits]
    set index [lower_bound $keys $prefix]
    set lineStart [lindex [dict get $view rows] [expr {$line - [dict get $view first]}] 2]
    set budget 64
    for {} {$index < [llength $keys]} {incr index} {
        set key [lindex $keys $index]
        if {[string first $prefix $key] != 0} {break}
        if {[incr budget -1] < 0} {return 0}
        foreach at [dict get $hits $key] {
            set candidate [expr {$at - $colon}]
            if {$candidate >= $lineStart} {break}
            if {$candidate < 0} {continue}
            if {[incr budget -1] < 0} {return 0}
            if {[string range $text $candidate [expr {$candidate + $end - $start - 1}]] eq $snippet} {
                return 0
            }
        }
    }
    return 1
}
