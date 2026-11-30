# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility {}
source [file join [file dirname [info script]] compatibility_proof.tcl]
source [file join [file dirname [info script]] compatibility_comments.tcl]
source [file join [file dirname [info script]] compatibility_text.tcl]

proc ::vhdl_index::compatibility::context_issue {source records selections} {
    if {$selections eq {}} {return {}}
    lassign [lindex $selections 0] unit inventory
    foreach row [dict get $inventory rows] {
        set id [dict get $row occurrence_id]
        set span [dict get $row span]
        if {[dict get $row kind] eq "context"} {
            return [proof::issue unsupported context-reference $id]
        }
        if {![projection::whole_lines $source $records $span] ||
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

proc ::vhdl_index::compatibility::interface_issue {source tape records clause code} {
    set span [dict get $clause span]
    set id [dict get $clause occurrence_id]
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
    set index 0
    set priorLine $openLine
    foreach item [dict get $clause items] {
        lassign [dict get $item span] start end
        set line [proof::at $source [list $start]]
        set separator [lindex $separators $index]
        incr index
        if {$separator ne {}} {set end [lindex $separator 1]}
        if {$line <= $priorLine || $line >= $closeLine || $line != [proof::at $source [list $end]]
            || ![projection::whole_lines $source $records [list $start $end]]} {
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
        set interval [projection::interval $source $code [list $start $end]]
        if {![projection::item_anchor $code $interval $line]} {
            return [proof::issue unproved interface-line-anchor [list $id [dict get $item span]]]
        }
    }
    return {}
}

proc ::vhdl_index::compatibility::entity_issue {source tape records unit inventory textTimeVar} {
    set id [dict get $unit occurrence_id]
    set header [dict get $unit header_span]
    set tail [dict get $unit terminator_span]
    set ending [::vhdl_index::slice $source $tail]
    upvar 1 $textTimeVar textTime
    if {![projection::whole_lines $source $records [dict get $unit span]] ||
        [proof::at $source $header] != [proof::at $source [list [lindex $header 1]]] ||
        [string first "\n" $ending] >= 0 ||
        [string equal -nocase [string trim [string trimright $ending {;}]] end] ||
        [string is space [string index $ending end-1]]} {
        return [proof::issue unproved entity-layout $id]
    }
    set cursor [lindex $header 1]
    set previous {}
    set clauses [dict get $inventory rows]
    set code {}
    if {$clauses ne {}} {
        set started [clock clicks -microseconds]
        set code [projection::code_view $source $records [dict get $unit span]]
        incr textTime [expr {[clock clicks -microseconds] - $started}]
    }
    foreach clause $clauses {
        lassign [dict get $clause span] from to
        if {![projection::gap_empty $source $records $cursor $from]} {
            return [proof::issue unproved entity-local-content [list $id $cursor $from]]
        }
        set kind [dict get $clause kind]
        if {$previous ne {} && !($previous eq "generic" && $kind eq "port")} {
            return [proof::issue unproved interface-order $id]
        }
        set previous $kind
        set cursor $to
        set problem [interface_issue $source $tape $records $clause $code]
        if {$problem ne {}} {return $problem}
    }
    if {![projection::gap_empty $source $records $cursor [lindex $tail 0]]} {
        return [proof::issue unproved entity-local-content [list $id $cursor [lindex $tail 0]]]
    }
    return {}
}

proc ::vhdl_index::compatibility::profile {model source units context interfaces} {
    set clock [clock clicks -microseconds]
    set comments [comments::inventory $model]
    set commentProof [dict get $comments proof]
    set records [dict get $comments records]
    set public [dict get $comments public]
    set afterComments [clock clicks -microseconds]
    set fields [dict create comments $commentProof]
    set issues [dict get $commentProof evidence]
    set id [dict get $source id]
    set metadata {}
    if {[proof::valid $commentProof]} {
        set metadata [comments::metadata $public]
    }
    dict set fields metadata [proof::claim $metadata [dict get $commentProof occurrences] $issues]
    set afterMetadata [clock clicks -microseconds]
    if {[dict get $source fallback] || ![comments::ascii_code $source $records]} {
        lappend issues [proof::issue unproved source-encoding-or-geometry $id]
    }
    set tape [dict get $model tape]
    set textTime 0
    if {![proof::valid $commentProof]} {
        # Code extents from a refused inventory cannot prove layout or ownership.
    } elseif {[llength $units] > 1} {
        lappend issues [proof::issue unproved multiple-design-units $id]
    } elseif {$units ne {}} {
        set unit [lindex $units 0]
        set owner [dict get $unit occurrence_id]
        if {[dict get $unit kind] ne "entity"} {
            lappend issues [proof::issue unsupported design-unit $owner]
        } else {
            set problem [entity_issue $source $tape $records $unit [dict get $interfaces $owner] textTime]
            if {$problem ne {}} {lappend issues $problem}
        }
    }
    if {[proof::valid $commentProof]} {
        set problem [context_issue $source $records $context]
        if {$problem ne {}} {lappend issues $problem}
    }
    set afterLayout [clock clicks -microseconds]
    set attachment {}
    set attachmentIds {}
    if {$issues eq {} && $units ne {}} {
        set owner [dict get $unit occurrence_id]
        lappend attachmentIds $owner
        set text [comments::entity $public [proof::at $source [dict get $unit header_span]]]
        if {$text ne {}} {dict set attachment $owner entity $text}
        foreach clause [dict get $interfaces $owner rows] {
            set kind [dict get $clause kind]
            lappend attachmentIds [dict get $clause occurrence_id]
            foreach item [dict get $clause items] {
                set line [proof::at $source [dict get $item span]]
                set text [comments::member $public $line]
                if {$text ne {}} {dict set attachment $owner $kind $line $text}
            }
        }
    }
    dict set fields attachment [proof::claim $attachment $attachmentIds $issues]
    set timing [dict create comment_inventory_us [expr {$afterComments - $clock}]         metadata_us [expr {$afterMetadata - $afterComments}]         source_text_us $textTime scanner_layout_us [expr {$afterLayout - $afterMetadata - $textTime}]         attachment_us [expr {[clock clicks -microseconds] - $afterLayout}]]
    return [dict create contract [proof::claim [list scanner-contract] [list $id] $issues]         fields $fields timings $timing]
}

proc ::vhdl_index::compatibility::assemble {assessment result} {
    if {![dict get $assessment full_legacy_eligible]} {
        error "Cannot assemble a scanner result from an incomplete proof"
    }
    set fields [dict get $assessment fields]
    foreach field {libraries uses architectures packages package_bodies} {
        dict set result $field [dict get $fields $field rows]
    }
    set public [dict get $fields comments rows]
    if {$public ne {}} {dict set result comments line $public}
    set metadata [dict get $fields metadata rows]
    if {$metadata ne {}} {dict set result metadata $metadata}
    set attachment [dict get $fields attachment rows]
    set entities {}
    foreach entity [dict get $fields entities rows] owner [dict get $fields entities occurrences] {
        if {[dict exists $attachment $owner entity]} {
            dict set entity comment [dict get $attachment $owner entity]
        }
        foreach {field kind} {generics generic ports port} {
            set members {}
            foreach member [dict get $fields [list entities $owner $field] rows] {
                set line [dict get $member line]
                if {[dict exists $attachment $owner $kind $line]} {
                    dict set member comment [dict get $attachment $owner $kind $line]
                }
                lappend members $member
            }
            dict set entity $field $members
        }
        lappend entities $entity
    }
    dict set result entities $entities
    return $result
}
