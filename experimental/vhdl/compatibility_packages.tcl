# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility::packages {
    namespace path ::vhdl_index::compatibility
}

proc ::vhdl_index::compatibility::packages::has_packages {units} {
    foreach unit $units {
        if {[dict get $unit kind] in {package package_body}} {return 1}
    }
    return 0
}

# Legacy package declarations stop at the first matching textual end, even
# inside a token. The native coordinates select the required match. Searching
# for the closing expression once avoids the legacy reluctant .*? capture
# walking the whole payload repeatedly. Whitespace after IS is consumed by
# the scanner header, leaving the trailing line breaks before END intact.
proc ::vhdl_index::compatibility::packages::declarative_text {source code unit first stop} {
    set name [dict get $unit name]
    if {![proof::basic_name $name]} {return {}}
    set header [lindex [dict get $unit header_span] 1]
    set ending [dict get $unit terminator_span]
    lassign [projection::interval $source $code [list $header [lindex $ending 0]]] headerEnd endStart
    if {$headerEnd eq {} || $endStart eq {}} {return {}}
    set text [dict get $code text]
    set head [string range $text $first [expr {$headerEnd - 1}]]
    if {![regexp -nocase -- "^package\\s+$name\\s+is\$" $head] ||
        ![string is space -strict [string index $text $headerEnd]]} {return {}}
    set remainder [string range $text $headerEnd [expr {$stop - 1}]]
    set closing [format {end(?:\s+package(?:\s+%1$s)?|\s+%1$s)?\s*;} $name]
    if {![regexp -indices -nocase -- $closing $remainder matched] ||
        $matched ne [list [expr {$endStart - $headerEnd}] [expr {$stop - $headerEnd - 1}]]} {
        return {}
    }
    set body [string trimleft [string range $text $headerEnd [expr {$endStart - 1}]]]
    set whole [string range $text $first [expr {$stop - 1}]]
    if {$body ne {} && [string first $body $whole] != $endStart - $first - [string length $body]} {
        return {}
    }
    return [list $body]
}

# The entity, architecture and package body patterns are greedy. Their
# exact matches must agree with the native boundary in the actual suffix.
proc ::vhdl_index::compatibility::packages::framing {source code unit} {
    set kind [dict get $unit kind]
    lassign [projection::interval $source $code [dict get $unit span]] first stop
    if {$first eq {} || $stop eq {}} {return {}}
    if {$kind eq "package"} {return [declarative_text $source $code $unit $first $stop]}
    set text [dict get $code text]
    set tail [string range $text $first end]
    set pattern [set ::aurig::core::util::re::re_$kind]
    if {![regexp -indices -nocase -- $pattern $tail matched envelope name payload]} {
        return {}
    }
    set matchedEnd [expr {[lindex $matched 1] + $first + 1}]
    if {$kind ne "package_body"} {
        if {$matchedEnd != $stop} {return {}}
        return [list {}]
    }

    lassign $name nameStart nameEnd
    lassign $payload payloadStart payloadEnd
    lassign [projection::interval $source $code [dict get $unit terminator_span]] endStart endStop
    if {$matchedEnd > $stop || [string range $tail $nameStart $nameEnd] ne [dict get $unit name] ||
        $payloadStart < 0 || $endStart eq {} || $payloadEnd + $first + 1 != $endStart} {return {}}
    set header [lindex [dict get $unit header_span] 1]
    set headerEnd [lindex [projection::interval $source $code [list $header]] 0]
    if {$headerEnd eq {} ||
        [string trim [string range $tail [expr {$headerEnd - $first}] [expr {$payloadStart - 1}]]] ne {}} {
        return {}
    }
    set body [string range $tail $payloadStart $payloadEnd]
    # Within this profile the legacy raw-body loop advances by reading an
    # LF-terminated line. A nonempty capture without LF can leave res unset.
    if {$body ne {} && [string first "\n" $body] < 0} {return {}}
    # The scanner locates the start of this group by a first-occurrence
    # search. Its physical coordinates must agree when it contains rows.
    if {[string trim $body] ne {} && [string first $body $tail] != $payloadStart} {return {}}
    return [list $body]
}

proc ::vhdl_index::compatibility::packages::unique_names {rows} {
    set seen {}
    foreach row $rows {
        set name [string tolower [dict get $row name]]
        if {[dict exists $seen $name]} {return 0}
        dict set seen $name 1
    }
    return 1
}

# Match the formal query to the native specification and account for every
# item and separator within the source delimiters. An absent clause has a
# proved empty inventory and only trivia between the adjacent tokens.
proc ::vhdl_index::compatibility::packages::formal_extent {source view records row} {
    set spec [dict get $row specification_span]
    set id [dict get $row occurrence_id]
    set expected [::vhdl_index::regions::identity $view [list specification [lindex $spec 0]]]
    if {$id ne $expected} {return {}}
    set owner [::vhdl_index::regions::region $view $id]
    if {[dict get $owner availability] ne "proved" || [dict get $owner span] ne $spec ||
        [dict get $owner inventory_span] ne $spec ||
        [dict get $owner parent_id] ne [dict get $row owner_occurrence_id]} {
        return {}
    }

    set outcome [::vhdl_index::query::direct $view $id formal_parameters]
    foreach key {availability completeness validation evidence rows} {
        if {![dict exists $outcome $key]} {return {}}
    }
    if {![architecture::complete $outcome] || [dict get $outcome evidence] ne {}} {return {}}
    set formals [dict get $outcome rows]

    set before [lindex [dict get $row designator_span] 1]
    set nextToken [expr {[dict get $row subprogram_kind] eq "function" ? "return_keyword_span" : "terminator_span"}]
    set after [lindex [dict get $row $nextToken] 0]
    if {$after eq {} || $before > $after} {return {}}
    if {![dict exists $row parameters]} {
        if {$formals ne {} || ![projection::gap_empty $source $records $before $after]} {return {}}
        return [list {}]
    }
    set form [dict get $row parameters]
    lassign [dict get $form open_span] opening first
    lassign [dict get $form close_span] last closing
    set text [dict get $source text]
    if {[dict get $form status] ne "parsed" || $opening < $before || $closing > $after || $first >= $last ||
        $first != $opening + 1 || $closing != $last + 1 ||
        [string index $text $opening] ne "(" || [string index $text $last] ne ")" ||
        ($before != $opening && ![projection::gap_empty $source $records $before $opening]) ||
        ($closing != $after && ![projection::gap_empty $source $records $closing $after])} {
        return {}
    }
    set items [dict get $form items]
    set separators [dict get $form separator_spans]
    if {$items eq {} || [llength $formals] != [llength $items] ||
        [llength $separators] != [llength $items] - 1} {
        return {}
    }

    set cursor $first
    foreach formal $formals item $items separator [linsert $separators end {}] {
        lassign [dict get $item span] from to
        set occurrence [::vhdl_index::regions::identity $view [list parameter $from]]
        if {[dict get $item status] ne "parsed" ||
            ![dict exists $formal status] || ![dict exists $formal span] ||
            ![dict exists $formal occurrence_id] || ![dict exists $formal owner_occurrence_id] ||
            [dict get $formal status] ne "parsed" || [dict get $formal span] ne [dict get $item span] ||
            [dict get $formal occurrence_id] ne $occurrence || [dict get $formal owner_occurrence_id] ne $id ||
            $from < $cursor || $to <= $from || $to > $last ||
            ($from != $cursor && ![projection::gap_empty $source $records $cursor $from])} {
            return {}
        }
        set cursor $to
        if {$separator ne {}} {
            lassign $separator mark next
            if {$mark < $cursor || $next > $last || $next != $mark + 1 || [string index $text $mark] ne ";" ||
                ($mark != $cursor && ![projection::gap_empty $source $records $cursor $mark])} {
                return {}
            }
            set cursor $next
        }
    }
    if {$cursor != $last && ![projection::gap_empty $source $records $cursor $last]} {
        return {}
    }
    return [list [list $first $last]]
}

proc ::vhdl_index::compatibility::packages::signature {source view records code row isBody} {
    set designator [dict get $row designator_span]
    set name [::vhdl_index::slice $source $designator]
    set kind [dict get $row subprogram_kind]
    set start [proof::at $source [dict get $row specification_span]]
    set loc [proof::at $source $designator]
    set result {}
    if {[dict get $row designator_kind] ne "identifier" || ![proof::basic_name $name] ||
        $start != $loc || [dict exists $row generic_parameters]} {
        return {}
    }
    if {$kind eq "function"} {
        set result [::vhdl_index::slice $source [dict get $row return_type_span]]
        if {![proof::basic_name $result]} {return {}}
    }
    set params {}
    set hasParameters [dict exists $row parameters]
    if {$isBody} {
        if {$hasParameters} {return {}}
    } else {
        # The legacy scanner omits parameterless procedure prototypes.
        if {(!$hasParameters && $kind eq "procedure") ||
            ($hasParameters && [dict get $row parameter_keyword_span] ne {})} {
            return {}
        }
        set proved [formal_extent $source $view $records $row]
        if {$proved eq {}} {return {}}
        lassign $proved span
    }
    if {$hasParameters} {
        set params [architecture::lexical_text $source $code $span]
        # The legacy scanner stores the raw parameter string, ending at
        # the matching parenthesis. Restrict its framing to ordinary
        # formals without nested punctuation or initializer text.
        if {![regexp {^[a-zA-Z0-9_:;,[:space:]]+$} $params]} {return {}}
    }
    return [list $name $loc $result [::aurig::core::analyze::_comment_for $records $start] $params]
}

# Function/procedure bodies are structurally owned by the native frontend.
# Their sequential spans are opaque there. Qualify only a bounded return
# expression or a null statement before promising the complete body row.
proc ::vhdl_index::compatibility::packages::body_row {model source view records code row signature} {
    lassign $signature name line returnType comment
    set kind [dict get $row subprogram_kind]
    set owner [dict get $row occurrence_id]
    set local [::vhdl_index::regions::region $view $owner]
    set declarative [dict get $row declarative_span]
    set tape [dict get $model tape]
    set extent [dict get $row sequential_span]
    set ending [architecture::lexical_text $source $code [dict get $row terminator_span]]
    if {[dict get $row body_status] ne "parsed" || [dict get $local availability] ne "proved" ||
        [dict get $local inventory_span] ne $declarative ||
        [dict get $local parent_id] ne [dict get $row owner_occurrence_id] ||
        [dict get $local span] ne [dict get $row span] ||
        ![projection::whole_lines $source $records [dict get $row span]] ||
        ![regexp -nocase -- "^end\\s+${kind}(?:\\s+$name)?\\s*;\$" $ending]} {
        return {}
    }
    lassign [::vhdl_index::bounded::interval $tape $extent] first last
    if {$last - $first < 2} {return {}}
    lassign [architecture::token $tape $first] head _ from
    lassign [architecture::token $tape [expr {$last-1}]] tail to _
    if {$tail ne ";"} {return {}}
    if {$kind eq "function"} {
        if {$head ne "return" || $from >= $to ||
            [architecture::bounded_issue $source $tape [dict get $model edition] \
                [list $from $to] expression package-return] ne {}} {return {}}
    } elseif {$head ne "null" || $last - $first != 2} {
        return {}
    }
    set section [dict create code $code declarative $declarative]
    lassign [architecture::declarations_plan $model $view $source $records $section $owner package-local] \
        plan ids issue
    if {$issue ne {}} {return {}}
    set declarations [architecture::declaration_rows $source $records $code $plan package-local]
    if {![unique_names $declarations]} {return {}}
    set item [dict create kind $kind name $name line $line body {}]
    if {$kind eq "function"} {
        dict set item return $returnType
        dict set item purity [dict get $row effective_purity]
    }
    if {$comment ne {}} {dict set item comment $comment}
    if {$declarations ne {}} {dict set item body_declarations $declarations}
    return $item
}

proc ::vhdl_index::compatibility::packages::project_unit {model source view records code unit path payload} {
    set span [dict get $unit span]
    set id [dict get $unit occurrence_id]
    set address [list region [lindex $span 0]]
    set kind [dict get $unit kind]
    if {![architecture::complete [::vhdl_index::regions::coverage $view $id unit_boundaries]] ||
        ![dict exists $view rows $address] || ![proof::basic_name [dict get $unit name]]} {
        return [list {} [proof::issue unavailable package-owner $id]]
    }
    set owner [::vhdl_index::regions::identity $view $address]
    set region [::vhdl_index::regions::region $view $owner]
    set extent [list [lindex [dict get $unit header_span] 1] [lindex [dict get $unit terminator_span] 0]]
    if {[dict get $region availability] ne "proved" || [dict get $region parent_id] ne $id ||
        [dict get $region span] ne $span || [dict get $region inventory_span] ne $extent} {
        return [list {} [proof::issue unavailable package-owner $region]]
    }
    set tape [dict get $model tape]
    set issue [architecture::protected_issue $source $tape $span]
    if {$issue ne {}} {return [list {} $issue]}
    if {[string first {'('} $payload] >= 0} {
        return [list {} [proof::issue unproved package-qualified-character $id]]
    }

    set isBody [expr {$kind eq "package_body"}]
    set inventory [expr {$isBody ? "subprogram_bodies" : "subprogram_specifications"}]
    set outcome [::vhdl_index::query::direct $view $owner $inventory]
    if {![architecture::complete $outcome]} {
        return [list {} [proof::issue unavailable package-subprogram-inventory $outcome]]
    }
    set entries {}
    set functions {}
    set procedures {}
    foreach row [dict get $outcome rows] {
        set occurrence [dict get $row occurrence_id]
        set signature [signature $source $view $records $code $row $isBody]
        if {$signature eq {}} {return [list {} [proof::issue unsupported package-signature $occurrence]]}
        lassign $signature name line returnType comment params
        if {$isBody} {
            set item [body_row $model $source $view $records $code $row $signature]
            if {$item eq {}} {return [list {} [proof::issue unproved package-subprogram-body $occurrence]]}
        } else {
            if {[dict get $row category] ne "declaration"} {
                return [list {} [proof::issue unsupported package-subprogram-specification $occurrence]]
            }
            set subkind [dict get $row subprogram_kind]
            set item [dict create kind $subkind name $name line $line]
            if {$subkind eq "function"} {dict set item return $returnType}
            dict set item params $params
            if {$subkind eq "function"} {dict set item purity [dict get $row effective_purity]}
            if {$comment ne {}} {dict set item comment $comment}
        }
        set from [lindex [dict get $row span] 0]
        set to [lindex [dict get $row terminator_span] 1]
        lappend entries [list $from $to $row]
        if {[dict get $item kind] eq "function"} {
            lappend functions $item
        } else {
            lappend procedures $item
        }
    }

    set section [dict create code $code declarative $extent]
    set scope [expr {$isBody ? "package-body" : "package"}]
    lassign [architecture::declarations_plan $model $view $source $records $section $owner $scope $entries] \
        plan ids issue
    if {$issue ne {}} {return [list {} $issue]}
    set objects [architecture::declaration_rows $source $records $code [dict remove $plan type] package]
    set types [architecture::declaration_rows $source $records $code [dict create type [dict get $plan type]] package]
    set declared [concat $objects $functions $types $procedures]
    if {![unique_names $declared]} {
        return [list {} [proof::issue unproved package-member-name $id]]
    }
    set item [dict create name [dict get $unit name] file $path line [proof::at $source $span]]
    if {$isBody} {
        dict set item body $payload
        dict set item procedures $procedures
        dict set item functions $functions
    } else {
        dict set item declarative $payload
        dict set item declarations $declared
        foreach field {components generics ports} {dict set item $field {}}
    }
    return [list $item {}]
}

proc ::vhdl_index::compatibility::packages::project {model source view records units path} {
    set design {}
    set declarations {}
    set bodies {}
    set declarationIds {}
    set bodyIds {}
    set seen {}
    set issues {}
    set code [projection::code_view $source $records [list 0 [dict get $source length]] 0]
    foreach unit $units {
        set kind [dict get $unit kind]
        set id [dict get $unit occurrence_id]
        if {$kind ni {package package_body entity architecture}} {
            lappend issues [proof::issue unsupported package-file-unit $id]
            continue
        }
        if {$kind in {entity architecture}} {lappend design $unit}
        set framed [framing $source $code $unit]
        if {$framed eq {} || ![projection::whole_lines $source $records [dict get $unit span]]} {
            lappend issues [proof::issue unproved package-file-framing $id]
            continue
        }
        if {$kind in {entity architecture}} {continue}
        set key [list $kind [string tolower [dict get $unit name]]]
        if {[dict exists $seen $key] || ($kind eq "package_body" && $bodies ne {})} {
            lappend issues [proof::issue unproved package-unit-inventory $id]
            continue
        }
        dict set seen $key 1
        lassign [project_unit $model $source $view $records $code $unit $path [lindex $framed 0]] item issue
        if {$issue ne {}} {
            lappend issues $issue
            continue
        }
        if {$kind eq "package_body"} {
            lappend bodies $item
            lappend bodyIds $id
        } else {
            lappend declarations $item
            lappend declarationIds $id
        }
    }
    set fields [dict create packages [proof::claim $declarations $declarationIds $issues] \
        package_bodies [proof::claim $bodies $bodyIds $issues]]
    if {$issues eq {} && $bodies ne {}} {
        set body [lindex $bodies 0]
        set singular [dict create name [dict get $body name] file_name $path body [dict get $body body] \
            line [dict get $body line]]
        dict set fields package_body [proof::claim $singular $bodyIds {}]
    }
    return [list $design $fields $issues]
}
