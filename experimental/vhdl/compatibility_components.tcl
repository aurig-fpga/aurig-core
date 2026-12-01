# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

# The production architecture scanner has no component emitter. Only a
# proved zero-row contribution can account for an interval in the partition.
proc ::vhdl_index::compatibility::architecture::components_plan {model view source code field owner timingsVar} {
    upvar 1 $timingsVar timings
    set started [clock clicks -microseconds]
    set inventory [::vhdl_index::query::direct $view $owner component_declarations]
    set fields {}
    set ids {}
    set issues {}
    if {![complete $inventory]} {
        lappend issues [incomplete_inventory $inventory architecture-component_declarations]
    }
    set projected {}
    set omitted {}
    set omissionIssues $issues
    set interfaceTime 0
    set components [dict get $inventory rows]
    if {$components ne {}} {set scope [dict get [::vhdl_index::regions::region $view $owner] kind]}
    foreach component $components {
        set span [dict get $component span]
        set id [::vhdl_index::regions::identity $view [list component [lindex $span 0]]]
        set region [::vhdl_index::regions::region $view $id]
        set native [::vhdl_index::query::direct $view $id component_interfaces]
        set local {}
        if {[dict get $region availability] ne "proved" || [dict get $region parent_id] ne $owner ||
            [dict get $region span] ne $span || [dict get $component owner_occurrence_id] ne $owner} {
            lappend local [proof::issue unavailable component-interfaces $native]
        } elseif {![complete $native]} {
            lappend local [incomplete_inventory $native component-interfaces]
        }
        lappend ids $id
        set category [list components $id]
        dict set fields [concat $field $category interfaces] \
            [proof::claim [dict get $native rows] [list $id] $local]
        set publicField [concat $field $category public_declaration_rows]
        if {$local ne {}} {
            dict set fields $publicField [proof::claim {} [list $id] $local]
            lappend omissionIssues {*}$local
            continue
        }

        set clock [clock clicks -microseconds]
        lassign [component_interfaces $model $source $code $component $native] rows occurrences problems
        foreach kind {generics ports} {
            dict set fields [concat $field $category $kind] \
                [proof::claim [dict get $rows $kind] [dict get $occurrences $kind] [dict get $problems $kind]]
            lappend local {*}[dict get $problems $kind]
        }
        incr interfaceTime [expr {[clock clicks -microseconds] - $clock}]
        set name [::vhdl_index::slice $source [dict get $component name_span]]
        lappend projected [dict create name $name line [proof::at $source [dict get $component keyword_span]] span $span]
        if {$local eq {}} {
            set local [component_omission_issues $scope $name $span [dict get $native rows]]
        }
        dict set fields $publicField [proof::claim {} [list $id] $local]
        if {$local eq {}} {
            lappend omitted [list {*}$span $component]
        } else {
            lappend omissionIssues {*}$local
        }
    }
    dict set fields [concat $field component_syntax] [proof::claim $projected $ids $issues]
    dict set fields [concat $field component_compatibility] [proof::claim {} $ids $omissionIssues]
    dict set timings component_interface_projection_us $interfaceTime
    dict set timings component_proof_us [expr {[clock clicks -microseconds] - $started - $interfaceTime}]
    if {$omissionIssues ne {}} {set omitted {}}
    return [list $fields $omissionIssues $omitted]
}

proc ::vhdl_index::compatibility::architecture::component_omission_issues {scope name span clauses} {
    if {$scope ne "architecture"} {
        return [list [proof::issue unproved component-legacy-omission $span]]
    }
    if {![proof::basic_name $name]} {
        return [list [proof::issue unproved component-name-shape $span]]
    }
    # Legacy declaration scanners search for these class keywords inside
    # interface clauses too. A syntactic member can become a public phantom
    # declaration even though the component itself has no public row.
    foreach clause $clauses {
        foreach item [dict get $clause items] {
            if {[dict get $item explicit_class] ne {}} {
                return [list [proof::issue unproved component-explicit-interface-class [dict get $item class_span]]]
            }
        }
    }
    return {}
}

proc ::vhdl_index::compatibility::architecture::component_interfaces {model source code component outcome} {
    lassign [proof::interface_plan $source $component $outcome] plans occurrences issues
    set tape [dict get $model tape]
    set edition [dict get $model edition]
    set rows {generics {} ports {}}
    dict for {field plan} $plans {
        foreach itemPlan $plan {
            lassign $itemPlan item names
            set type [dict get $item subtype_span]
            set problem [interface_text::subtype_issue $source $tape $edition $type]
            set default [dict get $item default_span]
            if {$problem eq {} && $default ne {}} {
                set problem [bounded_issue $source $tape $edition $default expression component-default]
            }
            if {$problem ne {}} {
                dict lappend issues $field $problem
                continue
            }
            set init {}
            if {$default ne {}} {set init [lexical_text $source $code $default]}
            set typeText [lexical_text $source $code $type]
            foreach name $names {
                lassign $name span spelling
                dict lappend rows $field [dict create name $spelling line [proof::at $source $span] \
                    type $typeText default $init class [dict get $item effective_class] \
                    mode [dict get $item effective_mode] name_span $span]
            }
        }
    }
    return [list $rows $occurrences $issues]
}
