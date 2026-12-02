# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

# R-A field proofs over the native occurrence and coverage queries.
namespace eval ::vhdl_index::compatibility::proof {
    variable rootFields {meta libraries uses entities architectures packages package_bodies scope}
}

proc ::vhdl_index::compatibility::proof::get {record key {fallback {}}} {
    if {[dict exists $record $key]} {return [dict get $record $key]}
    return $fallback
}

proc ::vhdl_index::compatibility::proof::basic_name {spelling} {
    set letters ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz
    return [expr {$spelling ne {} && [string first [string index $spelling 0] $letters] >= 0 &&
        [string trim $spelling ${letters}0123456789_] eq {}}]
}

proc ::vhdl_index::compatibility::proof::at {source span} {
    return [lindex [::vhdl_index::position $source [lindex $span 0]] 0]
}

proc ::vhdl_index::compatibility::proof::issue {status reason {native {}}} {
    return [dict create status $status reason $reason native $native]
}

proc ::vhdl_index::compatibility::proof::claim {rows occurrences issues} {
    set status [expr {$rows eq {} ? "complete-empty" : "complete-nonempty"}]
    set statuses {}
    foreach item $issues {lappend statuses [dict get $item status]}
    foreach candidate {unavailable unsupported unproved partial} {
        if {$candidate in $statuses} {
            set status $candidate
            break
        }
    }
    set proof [dict create status $status occurrences $occurrences evidence $issues]
    if {$issues eq {}} {dict set proof rows $rows}
    return $proof
}

proc ::vhdl_index::compatibility::proof::valid {proof} {
    return [expr {[dict get $proof status] in {complete-empty complete-nonempty}}]
}

proc ::vhdl_index::compatibility::proof::context_field {kind} {
    switch -- $kind {
        library {return libraries}
        use {return uses}
        default {return {}}
    }
}

proc ::vhdl_index::compatibility::proof::context_inventory {view units} {
    set selections {}
    foreach unit $units {
        set id [dict get $unit occurrence_id]
        set outcome [::vhdl_index::query::direct $view $id context]
        set boundary {}
        if {[dict get $unit status] ne "parsed"} {
            set boundary [::vhdl_index::regions::coverage $view $id unit_boundaries]
        }
        lappend selections [list $unit $outcome $boundary]
    }
    return $selections
}

proc ::vhdl_index::compatibility::proof::context_recipes {source row} {
    set kind [dict get $row kind]
    set recipes {}
    foreach selected [dict get $row names] {
        set parts {}
        foreach span [dict get $selected components] {
            set spelling [::vhdl_index::slice $source $span]
            if {![basic_name $spelling]} {return {}}
            lappend parts $spelling
        }
        if {($kind eq "library" && [llength $parts] != 1) ||
            ($kind eq "use" && [llength $parts] ni {2 3})} {
            return {}
        }
        lappend recipes $parts
    }
    return $recipes
}

# Consume both the row inventory and its negative evidence. Paths may revisit
# one occurrence. Distinct spans are never collapsed by spelling.
proc ::vhdl_index::compatibility::proof::context_plan {source selections} {
    set seen {}
    set fileRecipes {libraries {} uses {}}
    set fileOccurrences {libraries {} uses {}}
    set fileIssues {libraries {} uses {}}
    set ownerPlans {}
    foreach selection $selections {
        lassign $selection unit outcome boundary
        set id [dict get $unit occurrence_id]
        set ownerOccurrences {libraries {} uses {}}
        set ownerIssues {libraries {} uses {}}
        set blocked {}
        if {[dict get $unit status] ne "parsed"} {
            set status [expr {[dict get $unit status] eq "recognized-but-unsupported" ? "unsupported" : "partial"}]
            lappend blocked [issue $status owner-boundary [dict create id $id span [dict get $unit span] coverage $boundary]]
        }
        if {[dict get $outcome availability] ne "proved" ||
            [dict get $outcome completeness] ni {complete partial}} {
            lappend blocked [issue unavailable owner-context $outcome]
        }
        set invalidSpans {}
        foreach row [dict get $outcome rows] {
            set rowId [dict get $row occurrence_id]
            set span [dict get $row span]
            set kind [dict get $row kind]
            set field [context_field $kind]
            set status [get $row status parsed]
            if {$status ne "parsed"} {dict set invalidSpans $span 1}
            if {[dict exists $seen $rowId]} {continue}
            dict set seen $rowId 1
            if {$field ne {}} {
                dict lappend ownerOccurrences $field $rowId
                dict lappend fileOccurrences $field $rowId
            }
            if {$status ne "parsed"} {
                set defect [issue partial context-syntax $row]
            } elseif {$kind eq "context"} {
                continue
            } elseif {$field eq {}} {
                set defect [issue unsupported context-kind $row]
            } else {
                set recipes [context_recipes $source $row]
                if {$recipes ne {}} {
                    set plan [list [lindex $span 0] $span $recipes]
                    dict lappend fileRecipes $field $plan
                    continue
                }
                set defect [issue unproved context-name-shape $row]
            }
            if {$field eq {}} {
                lappend blocked $defect
            } else {
                dict lappend ownerIssues $field $defect
                dict lappend fileIssues $field $defect
            }
        }
        if {[dict get $outcome completeness] eq "partial"} {
            # Release unrelated fields only for issues attributable to a
            # retained invalid clause. Unknown loss stays relevant to both.
            set native [dict get $outcome evidence]
            if {$native eq {}} {lappend blocked [issue partial context-coverage $outcome]}
            foreach proof $native {
                if {![dict exists $invalidSpans [get $proof span]]} {
                    lappend blocked [issue partial context-coverage $proof]
                }
            }
        }
        foreach field {libraries uses} {
            dict lappend ownerIssues $field {*}$blocked
            dict lappend fileIssues $field {*}$blocked
            if {![dict exists $ownerPlans $id $field]} {
                set proof [claim [dict get $ownerOccurrences $field] \
                    [dict get $ownerOccurrences $field] [dict get $ownerIssues $field]]
                dict unset proof rows
                dict set ownerPlans $id $field $proof
            }
        }
    }
    return [list $fileRecipes $fileOccurrences $fileIssues $ownerPlans]
}

proc ::vhdl_index::compatibility::proof::context_rows {source field plan} {
    set rows {}
    foreach item [lsort -integer -index 0 $plan] {
        lassign $item at span members
        set line [at $source $span]
        set decl [::vhdl_index::slice $source $span]
        foreach parts $members {
            if {$field eq "libraries"} {
                set row [dict create name [lindex $parts 0] line $line]
            } else {
                lassign $parts lib pkg selector
                if {[llength $parts] == 2 && [string equal -nocase $pkg all]} {
                    set selector $pkg
                    set pkg {}
                }
                set row [dict create lib $lib selector $selector line $line]
                if {$pkg ne {}} {dict set row pkg $pkg}
            }
            dict set row decl $decl
            lappend rows $row
        }
    }
    return $rows
}

proc ::vhdl_index::compatibility::proof::interface_plan {source unit outcome} {
    set issues {generics {} ports {}}
    set members {generics {} ports {}}
    set occurrences {generics {} ports {}}
    set common {}
    if {[dict get $unit status] ne "parsed" || [dict get $outcome availability] ne "proved" ||
        [dict get $outcome completeness] ni {complete partial}} {
        lappend common [issue unavailable interface-owner $outcome]
    }
    set knownDiagnostics {}
    foreach clause [dict get $outcome rows] {
        set field [expr {[dict get $clause kind] eq "generic" ? "generics" : "ports"}]
        if {[dict get $clause kind] ni {generic port}} {
            lappend common [issue partial interface-category $clause]
            continue
        }
        dict lappend occurrences $field [dict get $clause occurrence_id]
        set status [dict get $clause status]
        if {$status ne "parsed"} {
            foreach item [dict get $clause diagnostics] {dict set knownDiagnostics $item 1}
            set reason [expr {$status eq "recognized-but-unsupported" ? "unsupported" : "partial"}]
            dict lappend issues $field [issue $reason interface-syntax $clause]
            continue
        }
        foreach item [dict get $clause items] {
            if {[dict get $item category] ne "object"} {
                dict lappend issues $field [issue unsupported interface-form $item]
                continue
            }
            if {[dict get $item status] ne "parsed" || [dict get $item names] eq {} ||
                [dict get $item subtype_span] eq {}} {
                dict lappend issues $field [issue partial interface-item $item]
                continue
            }
            if {[dict get $item bus_span] ne {} || [dict get $item effective_mode] eq "linkage"} {
                dict lappend issues $field [issue unproved interface-object-shape $item]
                continue
            }
            set names {}
            foreach span [dict get $item names] {
                set spelling [::vhdl_index::slice $source $span]
                if {![basic_name $spelling]} {
                    dict lappend issues $field [issue unproved interface-name-shape $item]
                    break
                }
                lappend names [list $span $spelling]
            }
            if {[llength $names] == [llength [dict get $item names]]} {
                dict lappend members $field [list $item $names]
            }
        }
    }
    if {[dict get $outcome completeness] eq "partial" && $common eq {}} {
        set proofs [dict get $outcome evidence]
        if {$proofs eq {}} {lappend common [issue partial interface-coverage $outcome]}
        foreach proof $proofs {
            set diagnostics [get $proof diagnostics]
            if {$diagnostics eq {}} {lappend common [issue partial interface-coverage $proof]}
            foreach item $diagnostics {
                if {![dict exists $knownDiagnostics $item]} {
                    lappend common [issue partial interface-coverage $proof]
                    break
                }
            }
        }
    }
    foreach field {generics ports} {dict lappend issues $field {*}$common}
    return [list $members $occurrences $issues]
}

proc ::vhdl_index::compatibility::proof::interface_rows {source field plan} {
    set rows {}
    foreach entry $plan {
        lassign $entry item names
        set type [::vhdl_index::slice $source [dict get $item subtype_span]]
        set default [dict get $item default_span]
        foreach name $names {
            lassign $name span spelling
            set row [dict create name $spelling]
            if {$field eq "ports"} {dict set row mode [dict get $item effective_mode]}
            dict set row type $type
            dict set row line [at $source $span]
            if {$default ne {}} {dict set row init [::vhdl_index::slice $source $default]}
            lappend rows $row
        }
    }
    return $rows
}

proc ::vhdl_index::compatibility::proof::file_scope {model} {
    set issues {}
    set caps [dict get $model capabilities]
    foreach prerequisite {source accounting} {
        if {[dict get $caps $prerequisite] ne "parsed"} {
            lappend issues [issue unavailable source-accounting [dict create capability $prerequisite status [dict get $caps $prerequisite]]]
        }
    }
    if {[dict get $model recovery] ne {}} {
        lappend issues [issue unavailable root-recovery [dict create span [dict get $model recovery] \
                losses [dict get $model withdrawn_scopes] diagnostics [dict get $model structural_diagnostics]]]
    }
    foreach diagnostic [dict get $model lexical_diagnostics] {
        set status [expr {[dict get $diagnostic code] eq "UNSUPPORTED_DIRECTIVE" ? "unsupported" : "unavailable"}]
        lappend issues [issue $status lexical-scope $diagnostic]
    }
    return $issues
}

proc ::vhdl_index::compatibility::proof::plan {model view units selections} {
    set source [dict get $model snapshot]
    set rootIssues [file_scope $model]
    lassign [context_plan $source $selections] contextRecipes contextIds contextIssues ownerPlans

    foreach clause [dict get $model unowned_context] {
        set problem [issue partial unowned-context [dict merge $clause [dict create diagnostics [dict get $model structural_diagnostics]]]]
        set field [context_field [dict get $clause kind]]
        if {$field eq {}} {
            foreach field {libraries uses} {dict lappend contextIssues $field $problem}
        } else {
            dict lappend contextIssues $field $problem
        }
    }
    set fields {}
    foreach field {libraries uses} {
        dict set fields $field [list context [dict get $contextRecipes $field] \
                [dict get $contextIds $field] [concat [dict get $contextIssues $field] $rootIssues]]
    }
    set entities {}
    set names {}
    set extras {architectures {} packages {} package_bodies {} scope {}}
    set entityProblems $rootIssues
    set interfaces {}
    foreach unit $units {
        set id [dict get $unit occurrence_id]
        set kind [dict get $unit kind]
        if {$kind eq "context"} {continue}
        if {$kind ne "entity"} {
            set field [dict get {architecture architectures package packages package_body package_bodies \
                package_instantiation packages configuration scope} $kind]
            dict lappend extras $field $unit
            continue
        }
        lappend entities $unit
        set boundary [::vhdl_index::regions::coverage $view $id unit_boundaries]
        if {[dict get $boundary availability] ne "proved" || [dict get $boundary completeness] ne "complete"} {
            lappend entityProblems [issue partial entity-boundary $boundary]
        }
        set key [string tolower [dict get $unit name]]
        if {[dict exists $names $key] || ![basic_name $key]} {
            lappend entityProblems [issue unproved entity-name-shape [dict remove $unit context context_items]]
        }
        dict set names $key 1
        set inventory [::vhdl_index::query::direct $view $id entity_interfaces]
        dict set interfaces $id $inventory
        lassign [interface_plan $source $unit $inventory] rows occurrences issues
        foreach field {generics ports} {
            dict set fields [list entities $id $field] [list interface [dict get $rows $field] \
                [dict get $occurrences $field] [dict get $issues $field]]
        }
    }
    set entityIds {}
    foreach unit $entities {lappend entityIds [dict get $unit occurrence_id]}
    dict set fields entities [list entities $entities $entityIds $entityProblems]
    dict for {field occupied} $extras {
        set ids {}
        set issues $rootIssues
        foreach unit $occupied {
            set id [dict get $unit occurrence_id]
            lappend ids $id
            set boundary [::vhdl_index::regions::coverage $view $id unit_boundaries]
            set reason [expr {[dict get $unit status] eq "parsed" ? "unproved" : "unavailable"}]
            lappend issues [issue $reason outside-profile [dict create kind [dict get $unit kind] id $id \
                span [dict get $unit span] coverage $boundary]]
        }
        dict set fields $field [list empty {} $ids $issues]
    }
    return [list $fields $ownerPlans $interfaces]
}

proc ::vhdl_index::compatibility::proof::materialize {source path fields} {
    set claims {}
    dict for {pathKey plan} $fields {
        lassign $plan form recipe occurrences issues
        if {$issues ne {}} {
            dict set claims $pathKey [claim {} $occurrences $issues]
            continue
        }
        set field [lindex $pathKey end]
        switch -- $form {
            context {set rows [context_rows $source $field $recipe]}
            interface {set rows [interface_rows $source $field $recipe]}
            entities {
                set rows {}
                foreach unit $recipe {
                    lappend rows [dict create name [dict get $unit name] file $path \
                        line [at $source [dict get $unit name_span]]]
                }
            }
            empty {set rows {}}
        }
        dict set claims $pathKey [claim $rows $occurrences {}]
    }
    dict set claims meta [claim [list [dict create file [lindex [dict get $source id] 0] sha1 {}]] [list [dict get $source id]] {}]
    return $claims
}

proc ::vhdl_index::compatibility::proof::gate {claims} {
    variable rootFields
    set refused {}
    foreach field $rootFields {
        if {![valid [dict get $claims $field]]} {lappend refused $field}
    }
    dict for {field proof} $claims {
        if {[llength $field] > 1 && ![valid $proof]} {lappend refused $field}
    }
    return $refused
}

proc ::vhdl_index::compatibility::proof::project {model path {full 0}} {
    set source [dict get $model snapshot]
    if {[lindex [dict get $source id] 0] ne [file normalize $path]} {
        return -code error -errorcode {AURIG COMPATIBILITY SOURCE_ID} "Projection path differs from the snapshot"
    }
    set start [clock clicks -microseconds]
    set view [::vhdl_index::regions::view $model]
    set stamp [clock clicks -microseconds]
    set timing [dict create view_us [expr {$stamp-$start}]]
    set units [::vhdl_index::query::units $view]
    set inventory [context_inventory $view $units]
    set end [clock clicks -microseconds]
    dict set timing inventory_us [expr {$end-$stamp}]
    lassign [plan $model $view $units $inventory] fields owners interfaces
    set stamp [clock clicks -microseconds]
    dict set timing proof_us [expr {$stamp-$end}]
    set claims [materialize $source $path $fields]
    set end [clock clicks -microseconds]
    dict set timing projection_elapsed_us [expr {$end-$stamp}]
    set reasons [gate $claims]
    set narrowEligible [expr {$reasons eq {}}]
    set fullEligible 0
    set pair [expr {$full && $reasons eq "architectures" &&
        [::vhdl_index::compatibility::architecture::pair $units]}]
    set packageProfile [expr {$full && $reasons in {
        packages package_bodies {packages package_bodies} {architectures packages}
        {architectures package_bodies} {architectures packages package_bodies}
    } && [::vhdl_index::compatibility::packages::has_packages $units]}]
    if {$pair} {
        set arch [lindex $units 1]
        set process [::vhdl_index::compatibility::architecture::deferred_process $view $arch]
    }
    if {$pair && $process ne {}} {
        dict set claims architectures [claim {} [list [dict get $arch occurrence_id]] [list $process]]
    } elseif {$full && ($narrowEligible || $pair || $packageProfile)} {
        set profile [::vhdl_index::compatibility::profile $model $source $view $units $inventory $interfaces $path]
        set claims [dict merge $claims [dict get $profile fields]]
        set timing [dict merge $timing [dict get $profile timings]]
        dict set claims scanner_contract [dict get $profile contract]
        set reasons [gate $claims]
        foreach field {scanner_contract comments metadata attachment source_text interface_text} {
            if {![valid [dict get $claims $field]]} {lappend reasons $field}
        }
        set fullEligible [expr {$reasons eq {}}]
    }
    dict set timing eligibility_us [expr {[clock clicks -microseconds]-$end}]
    return [dict create source_id [dict get $source id] fields $claims owner_context $owners \
                eligible $narrowEligible refused $reasons full_legacy_eligible $fullEligible timings $timing]
}
