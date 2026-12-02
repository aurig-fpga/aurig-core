# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility {}
source [file join [file dirname [info script]] compatibility_proof.tcl]
source [file join [file dirname [info script]] compatibility_comments.tcl]
source [file join [file dirname [info script]] compatibility_text.tcl]
source [file join [file dirname [info script]] compatibility_interfaces.tcl]
source [file join [file dirname [info script]] compatibility_architecture.tcl]
source [file join [file dirname [info script]] compatibility_packages.tcl]
if {[info commands ::vhdl_index::bounded::parse] eq {}} {
    source [file join [file dirname [info script]] bounded.tcl]
}

proc ::vhdl_index::compatibility::context_issue {source records selections} {
    foreach selection $selections {
        lassign $selection unit inventory
        foreach row [dict get $inventory rows] {
            set id [dict get $row occurrence_id]
            set span [dict get $row span]
            if {[dict get $row kind] eq "context"} {
                return [proof::issue unsupported context-reference $id]
            }
            set first [proof::at $source $span]
            set last [proof::at $source [list [lindex $span 1]]]
            if {![projection::whole_lines $source $records $span] ||
                ([llength [dict get $row names]] == 1 && $first != $last)} {
                return [proof::issue unproved context-layout $id]
            }
            # R-B qualified the declaration text of multi-name clauses without
            # embedded comments. Trailing comments after the semicolon are safe.
            for {set line $first} {$line < $last} {incr line} {
                if {[dict exists $records $line]} {
                    return [proof::issue unproved context-comment-layout $id]
                }
            }
        }
    }
    return {}
}

proc ::vhdl_index::compatibility::entity_issue {source tape edition records unit inventory textTimeVar} {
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
        set problem [interface_text::keyword_issue $source $code $clauses]
        incr textTime [expr {[clock clicks -microseconds] - $started}]
        if {$problem ne {}} {return $problem}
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
        set problem [interface_text::clause_issue $source $tape $edition $records $clause $code textTime]
        if {$problem ne {}} {return $problem}
    }
    if {![projection::gap_empty $source $records $cursor [lindex $tail 0]]} {
        return [proof::issue unproved entity-local-content [list $id $cursor [lindex $tail 0]]]
    }
    return {}
}

proc ::vhdl_index::compatibility::profile {model source view units context interfaces path} {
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
    set interfaceIds {}
    set designUnits $units
    set packageFields {}
    if {[proof::valid $commentProof] && [packages::has_packages $units]} {
        lassign [packages::project $model $source $view $records $units $path] designUnits packageFields packageIssues
        lappend issues {*}$packageIssues
    }
    set pair [architecture::pair $designUnits]
    if {![proof::valid $commentProof]} {
        # Code extents from a refused inventory cannot prove layout or ownership.
    } elseif {[llength $designUnits] > 1 && !$pair} {
        lappend issues [proof::issue unproved multiple-design-units $id]
    } elseif {$designUnits ne {}} {
        set unit [lindex $designUnits 0]
        set owner [dict get $unit occurrence_id]
        if {[dict get $unit kind] ne "entity"} {
            lappend issues [proof::issue unsupported design-unit $owner]
        } else {
            set entityInterfaces [dict get $interfaces $owner]
            foreach clause [dict get $entityInterfaces rows] {
                lappend interfaceIds [dict get $clause occurrence_id]
            }
            set problem [entity_issue $source $tape [dict get $model edition] $records $unit $entityInterfaces textTime]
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
    if {$issues eq {} && $designUnits ne {}} {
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
    # Empty evidence follows the proved owner inventory. A missing row and
    # a proved absence are distinct because profile runs after the root gate.
    foreach field {interface_text source_text} {
        dict set fields $field [proof::claim $interfaceIds $interfaceIds $issues]
    }
    set timing [dict create comment_inventory_us [expr {$afterComments - $clock}] \
        metadata_us [expr {$afterMetadata - $afterComments}] source_text_us $textTime \
        interface_proof_us [expr {$afterLayout - $afterMetadata - $textTime}] \
        attachment_us [expr {[clock clicks -microseconds] - $afterLayout}]]
    set fields [dict merge $fields $packageFields]
    if {$pair && $issues eq {}} {
        lassign $designUnits entity arch
        lassign [architecture::project $model $source $view $records $entity $arch $path] archFields archTiming
        set fields [dict merge $fields $archFields]
        set timing [dict merge $timing $archTiming]
    }
    return [dict create contract [proof::claim [list scanner-contract] [list $id] $issues] \
        fields $fields timings $timing]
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
    if {[dict exists $fields package_body]} {
        dict set result package_body [dict get $fields package_body rows]
    }
    return $result
}
