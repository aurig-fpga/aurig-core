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
