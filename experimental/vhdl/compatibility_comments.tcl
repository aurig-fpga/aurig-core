# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility::comments {
    namespace path ::vhdl_index::compatibility::proof
}

proc ::vhdl_index::compatibility::comments::inventory {model} {
    set source [dict get $model snapshot]
    set tape [dict get $model tape]
    set provenance [list [dict get $source id] [dict get $model edition] [dict get $model limits tokens]]
    set issues {}
    foreach diagnostic [dict get $tape diagnostics] {
        set status [expr {[dict get $diagnostic code] eq "UNSUPPORTED_DIRECTIVE" ? "unsupported" : "unavailable"}]
        lappend issues [issue $status comment-lexical-coverage $diagnostic]
    }
    if {[dict get $tape provenance] ne $provenance || [dict get $model capabilities lexical] ne "parsed"} {
        if {$issues eq {} || [dict get $tape provenance] ne $provenance} {
            lappend issues [issue unavailable comment-lexical-coverage $provenance]
        }
    }
    set text [dict get $source text]
    if {[string first "\v" $text] >= 0 || [string first "\f" $text] >= 0} {
        lappend issues [issue unproved comment-line-geometry [dict get $source id]]
    }
    set records {}
    set public {}
    set occurrences {}
    set lineCursor 0
    set index 0
    set kinds [dict get $tape kinds]
    set starts [dict get $tape starts]
    # The lexer distinguishes all protected spellings. Some are invisible
    # to the legacy line reader and can change what it treats as a comment.
    foreach kind $kinds start $starts {
        if {$kind in {-3 -2 2 4 6}} {
            set span [list $start [lindex $starts [expr {$index + 1}]]]
            switch -- $kind {
                -3 {lappend issues [issue unsupported block-comment $span]}
                -2 {
                    lappend occurrences $index
                    lassign [::vhdl_index::next_position $source $start lineCursor] line column
                    set original [::vhdl_index::slice $source $span]
                    set comment [string trim [string range $original 2 end]]
                    regexp {^[*+!]\s*(.*)$} $comment -> comment
                    set lineStart [expr {$start - $column}]
                    set trailing [expr {[string trim [::vhdl_index::slice $source [list $lineStart $start]]] ne {}}]
                    dict set records $line [dict create token $index span $span line $line original $original \
                        comment $comment trailing $trailing]
                    dict set public $line comment $comment
                }
                2 - 4 - 6 {
                    set spelling [::vhdl_index::slice $source $span]
                    if {($kind != 4 || [string index $spelling 0] ne "\"") &&
                        ([string first -- $spelling] >= 0 || [string first "\"" $spelling] >= 0)} {
                        lappend issues [issue unproved legacy-comment-boundary $span]
                    }
                }
            }
        }
        incr index
    }
    return [dict create proof [claim $public $occurrences $issues] records $records public $public]
}

proc ::vhdl_index::compatibility::comments::metadata {public} {
    set result {}
    if {$public ne {}} {
        dict set result comments line $public
        ::aurig::core::analyze::parse_header_metadata result
    }
    return [get $result metadata]
}

proc ::vhdl_index::compatibility::comments::entity {public line} {
    set ordered {}
    for {set i 1} {$i <= 10} {incr i} {
        set previous [expr {$line - $i}]
        if {![dict exists $public $previous]} {break}
        set text [dict get $public $previous comment]
        if {[regexp {^[-=*]{5,}} $text]} {continue}
        if {![regexp {^[*@]} $text] && [string length [string trim $text]] <= 5} {break}
        lappend ordered $text
    }
    return [join [lreverse $ordered] " "]
}

proc ::vhdl_index::compatibility::comments::member {public line} {
    for {set i 0} {$i <= 2} {incr i} {
        set previous [expr {$line - $i}]
        if {![dict exists $public $previous]} {continue}
        set text [string trim [dict get $public $previous comment]]
        if {$text eq {} || [regexp {^[-=*]{5,}} $text]} {continue}
        regexp {^\*?\s*(.*)$} $text -> text
        return $text
    }
    return {}
}

# Source before a proved line comment is the scanner's code prefix.
proc ::vhdl_index::compatibility::comments::code_end {records line end} {
    if {[dict exists $records $line]} {
        return [expr {min($end, [lindex [dict get $records $line span] 0])}]
    }
    return $end
}

proc ::vhdl_index::compatibility::comments::ascii_code {source records} {
    if {[string is ascii [dict get $source text]]} {return 1}
    set previous 0
    dict for {line record} $records {
        lassign [dict get $record span] start end
        if {![string is ascii [::vhdl_index::slice $source [list $previous $start]]]} {return 0}
        set previous $end
    }
    return [string is ascii [::vhdl_index::slice $source [list $previous [dict get $source length]]]]
}
