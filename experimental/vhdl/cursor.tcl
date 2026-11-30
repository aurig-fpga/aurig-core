namespace eval ::vhdl_index::parser {
    variable sequentialStarters {}
    variable word
    foreach word {assert report wait return next exit if case loop while with postponed} {
        lappend sequentialStarters [dict get $::vhdl_index::lexer::symbols $word]
    }
    unset word
}

# The cursor is a significant-token ordinal. Only this module accesses the tape
# layout, including the hot delimiter scan through opaque regions.
proc ::vhdl_index::parser::peek {state {ahead 0}} {
    upvar 1 $state c
    set idx [lindex $c(significant) [expr {$c(i) + $ahead}]]
    if {$idx eq {}} {return eof}
    return [lindex $c(labels) [lindex $c(kinds) $idx]]
}

proc ::vhdl_index::parser::span {state {which current}} {
    upvar 1 $state c
    set at $c(i)
    if {$which eq "previous"} {incr at -1}
    set idx [lindex $c(significant) $at]
    set start [lindex $c(starts) $idx]
    set end [lindex $c(starts) [expr {$idx + 1}]]
    if {$end eq {}} {set end $start}
    return [list $start $end]
}

proc ::vhdl_index::parser::take {state} {
    upvar 1 $state c
    set extent [span c]
    incr c(i)
    return $extent
}

proc ::vhdl_index::parser::accept {state kind} {
    upvar 1 $state c
    if {[peek c] ne $kind} {return 0}
    incr c(i)
    return 1
}

proc ::vhdl_index::parser::expect {state kind} {
    upvar 1 $state c
    if {![accept c $kind]} {fail c EXPECTED_TOKEN [list expected $kind found [peek c]]}
}

proc ::vhdl_index::parser::diagnostic {state code details} {
    upvar 1 $state c
    return [dict merge [dict create code $code severity error span [span c]] $details]
}

proc ::vhdl_index::parser::fail {state code {details {}}} {
    upvar 1 $state c
    return -code error -errorcode {VHDL_INDEX STRUCTURE} [diagnostic c $code $details]
}

proc ::vhdl_index::parser::is_name {kind operator} {
    return [expr {$kind in {identifier extended_identifier} || ($operator && $kind eq "string")}]
}

proc ::vhdl_index::parser::read_name {state {designator 0}} {
    upvar 1 $state c
    set kind [peek c]
    if {![is_name $kind $designator]} {
        fail c EXPECTED_NAME [list found $kind]
    }
    set extent [take c]
    set spelling [::vhdl_index::slice $c(snapshot) $extent]
    if {$kind eq "extended_identifier"} {
        set key $spelling
    } elseif {$kind eq "string"} {
        set key [string tolower [string range $spelling 1 end-1]]
    } else {
        set key [string tolower $spelling]
    }
    return [list $spelling $extent $key]
}

# Advance to a stop at delimiter depth zero. Absolute character positions are
# obtained only on a diagnostic or when materializing a completed record.
proc ::vhdl_index::parser::scan {state stops {groupMode {}} {declarationContext {}} {hardStops {}} {concurrent 0} {fenced 0} {sequential {}}} {
    upvar 1 $state c
    set stopIds {0 8}
    foreach stop $stops {lappend stopIds [dict get $c(symbols) $stop]}
    set hardIds {}
    foreach stop $hardStops {lappend hardIds [dict get $c(symbols) $stop]}
    set depthLimit $c(delimiters)
    set stack {}
    set significant $c(significant)
    set kinds $c(kinds)
    set pairs $c(pairs)
    set closers $c(closers)
    set triggers $c(unitTriggers)
    set package [dict get $c(symbols) package]
    set body [dict get $c(symbols) body]
    set pos $c(i)
    if {$concurrent} {
        set scanStart $pos
        set colon [dict get $c(symbols) :]
        set externalClose [dict get $c(symbols) >>]
        set concurrentStops {}
        set starters {entity component configuration generic port for if case assert postponed}
        if {$concurrent == 2} {lappend starters with block process generate}
        foreach word $starters {
            lappend concurrentStops [dict get $c(symbols) $word]
        }
    }
    if {$concurrent == 2} {
        set atoms {1 2 3 4 5 6}
        foreach word {) null} {lappend atoms [dict get $c(symbols) $word]}
    }
    if {$declarationContext ne {}} {
        set c(opaqueBoundary) {}
        set declarationKinds $c(declarationKinds)
        set firstCandidate [expr {$pos + ($declarationContext ni {opaque_tail subprogram_header})}]
    }
    set grouped [expr {$groupMode ne {}}]
    if {$fenced} {set fence $c(grammarFence)}
    if {$sequential ne {}} {
        variable sequentialStarters
        lassign $sequential sequential alternatives
        set checkElse [expr {"else" in $alternatives}]
        set checkWhen [expr {"when" in $alternatives}]
        if {$checkElse || $checkWhen} {set whenId [dict get $c(symbols) when]}
        if {$checkWhen} {
            set arrowId [dict get $c(symbols) =>]
            set lastWhen {}
        }
        if {$checkElse} {
            set elseId [dict get $c(symbols) else]
            set conditional [expr {$sequential in {identifier extended_identifier ( <<}}]
            set pendingElse 0
        }
        set scanStart $pos
        set colon [dict get $c(symbols) :]
        set forId [dict get $c(symbols) for]
        set inId [dict get $c(symbols) in]
        set report [dict get $c(symbols) report]
        set null [dict get $c(symbols) null]
        set atoms [list 1 2 3 4 5 6 $null [dict get $c(symbols) )] \
            [dict get $c(symbols) >>] [dict get $c(symbols) unaffected]]
        set variableOperator [dict get $c(symbols) :=]
    }
    if {$grouped} {
        set k [lindex $kinds [lindex $significant $pos]]
        set stack [list [dict get $pairs $k]]
        set fence $c(grammarFence)
        set strict [expr {$groupMode eq "strict"}]
        set hard [list 0 [dict get $c(symbols) end] [dict get $c(symbols) begin]]
        set invalid [list 7 8 [dict get $c(symbols) {;}]]
        incr pos
        if {$strict && $concurrent != 2 && $pos < $fence && [lindex $c(labels) $k] eq "(" &&
            [lindex $kinds [lindex $significant $pos]] == [lindex $stack 0]} {
            set c(i) $pos
            ::vhdl_index::grammar::reject c EMPTY_GROUP
        }
    }
    while {1} {
        set k [lindex $kinds [lindex $significant $pos]]
        if {$grouped} {
            if {$pos >= $fence || $k in $hard} {
                set c(i) $pos
                ::vhdl_index::grammar::reject c UNCLOSED_GROUP
            }
            if {$strict && $k in $invalid} {
                set c(i) $pos
                ::vhdl_index::grammar::reject c INVALID_GROUP_TOKEN [list found [lindex $c(labels) $k]]
            }
        } elseif {$fenced && $pos >= $fence} {
            set c(i) $pos
            if {$stack ne {}} {fail c UNCLOSED_DELIMITER}
            return eof
        } elseif {$k == 0 || $k == 8 || ($stack eq {} && $k in $stopIds) || $k in $hardIds} {
            set c(i) $pos
            if {$stack ne {}} {fail c UNCLOSED_DELIMITER}
            if {$k == 8} {fail c UNSUPPORTED_TOKEN}
            if {$sequential ne {} && $checkWhen && $k == $arrowId && $lastWhen ne {}} {
                set c(i) $lastWhen
                return when
            }
            return [lindex $c(labels) $k]
        }
        if {$concurrent && ($pos > $scanStart || $concurrent == 2) &&
            (($stack eq {} && $k in $concurrentStops) ||
             ($k in {1 2} && [lindex $kinds [lindex $significant [expr {$pos + 1}]]] == $colon &&
              $externalClose ni $stack))} {
            set c(i) $pos
            if {$grouped} {::vhdl_index::grammar::reject c EXPECTED_ASSOCIATION_CLOSE}
            if {$stack ne {}} {fail c UNCLOSED_DELIMITER}
            return concurrent_candidate
        }
        if {$concurrent == 2 && !$grouped && $stack eq {} && $pos > $scanStart &&
            $k in $atoms && $k != [dict get $c(symbols) )]} {
            set previous [lindex $kinds [lindex $significant [expr {$pos - 1}]]]
            if {$previous in $atoms && !($previous == 3 && $k in {1 2})} {
                set c(i) $pos
                return adjacent_payload
            }
        }
        if {$sequential ne {} && $stack eq {} && $pos > $scanStart} {
            if {$checkWhen && $k == $whenId} {set lastWhen $pos}
            if {$checkElse} {
                if {$k == $elseId} {
                    if {!$pendingElse} {
                        set c(i) $pos
                        return else
                    }
                    set pendingElse 0
                } elseif {$k == $whenId && $conditional} {
                    set pendingElse 1
                }
            }
            set next [lindex $kinds [lindex $significant [expr {$pos + 1}]]]
            if {($k in $sequentialStarters && !($k == $report && $sequential eq "assert")) ||
                ($k == $forId && $next in {1 2} &&
                    [lindex $kinds [lindex $significant [expr {$pos + 2}]]] == $inId) ||
                ($k in {1 2} && $next == $colon) ||
                (($k == $null || ($k in {1 2} && $next == $variableOperator)) &&
                    [lindex $kinds [lindex $significant [expr {$pos - 1}]]] in $atoms)} {
                set c(i) $pos
                return sequential_sibling
            }
        }
        if {[dict exists $pairs $k]} {
            if {[llength $stack] >= $depthLimit} {
                set c(i) $pos
                if {$grouped} {::vhdl_index::grammar::reject c DELIMITER_LIMIT}
                fail c DELIMITER_LIMIT
            }
            lappend stack [dict get $pairs $k]
        } elseif {$k in $closers} {
            if {$stack eq {} || $k != [lindex $stack end]} {
                set c(i) $pos
                if {$grouped} {::vhdl_index::grammar::reject c MISMATCHED_DELIMITER}
                fail c UNMATCHED_DELIMITER
            }
            set stack [lreplace $stack end end]
            if {$grouped && $stack eq {}} {
                set c(i) [expr {$pos + 1}]
                return
            }
        } elseif {$stack eq {} && [dict exists $triggers $k]} {
            set next [expr {$pos + 1}]
            set name [lindex $kinds [lindex $significant $next]]
            if {$k == $package && $name == $body} {
                incr next
                set name [lindex $kinds [lindex $significant $next]]
            }
            if {$name in {1 2} &&
                [lindex $kinds [lindex $significant [expr {$next + 1}]]] eq [dict get $triggers $k]} {
                set c(i) $pos
                fail c UNSAFE_UNIT_BOUNDARY [list found [lindex $c(labels) $k]]
            }
        } elseif {$declarationContext ne {} && $stack eq {} && [dict exists $declarationKinds $k] &&
            $pos >= $firstCandidate && $c(opaqueBoundary) eq {}} {
            set c(i) $pos
            set certainty [::vhdl_index::grammar::declaration_start c $declarationContext]
            if {$certainty eq "safe" && ($declarationContext in {object indexed_item attribute_item configuration_specification} ||
                ($declarationContext eq "subprogram_header" && [dict get $declarationKinds $k] eq "subprogram"))} {
                return declaration
            }
            if {$certainty eq "safe" || ($certainty eq "uncertain" && $declarationContext in {object indexed_item attribute_item configuration_specification})} {
                set c(opaqueBoundary) [span c]
            }
        }
        incr pos
    }
}
