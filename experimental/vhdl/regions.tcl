# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::regions {
    # Syntax capabilities depend on owner kind. Evidence can carry additional
    # capabilities and is checked independently of the proved-owner profile.
    variable ownerCapabilities {}
    variable kind
    variable capability
    variable capabilities
    foreach kind {root architecture entity package package_body process function procedure
        protected protected_body configuration block generate for_generate if_generate case_generate generate_alternative if_alternative case_alternative loop_body} {
        set capabilities {}
        foreach capability [::vhdl_index::ownership::profile $kind] {
            if {$capability ne "entity_interfaces"} {dict set capabilities $capability 1}
        }
        dict set ownerCapabilities $kind $capabilities
    }
    variable concurrentCapabilities {}
    foreach capability [::vhdl_index::ownership::concurrent_profile root] {
        dict set concurrentCapabilities $capability 1
    }
    variable sequentialCapabilities {}
    foreach capability [::vhdl_index::ownership::sequential_profile root] {
        dict set sequentialCapabilities $capability 1
    }
    unset kind capability capabilities
}

proc ::vhdl_index::regions::loss_role {kind} {
    switch -- $kind {
        root {return recovery}
        component {return component}
        sequential_control_loss {return control_loss}
        default {return region}
    }
}

# A navigation view is requested explicitly. Source and syntax payloads are
# shared with the result. Local addresses stay compact until returned.
proc ::vhdl_index::regions::view {result} {
    set rows {}
    set losses {}
    set gaps {}
    foreach loss [dict get $result withdrawn_scopes] {
        set kind [dict get $loss scope_kind]
        set parent [dict get $loss parent_id]
        set span [dict get $loss span]
        set at [lindex $span 0]
        set role [loss_role $kind]
        if {$kind eq "root"} {
            set role recovery
            set availability uncertain
        } else {
            set availability withdrawn
            dict set losses [list $role $at] 1
        }
        set sourceParent {}
        if {$parent ne {}} {set sourceParent [list region $parent]}
        dict set rows [list $role $at] [list $kind $span {} $sourceParent $availability $loss]
    }
    foreach unit [dict get $result units] {
        set kind [dict get $unit kind]
        set span [dict get $unit span]
        set at [lindex $span 0]
        set key [list unit $at]
        dict set rows $key [list $kind $span {} {} proved $unit]
        if {[dict exists $result empty_regions $at]} {
            dict set rows [list region $at] [list $kind $span [dict get $result empty_regions $at] $key proved {}]
        } elseif {[dict exists $losses [list region $at]]} {
            set lost [dict get $rows [list region $at]]
            lset lost 3 $key
            dict set rows [list region $at] $lost
        }
    }
    foreach record [dict get $result object_declarations] {
        set at [dict get $record id]
        set key [list region $at]
        if {[dict exists $losses $key]} {continue}
        set parent [dict get $record parent_id]
        if {$parent eq {}} {
            set parent [list unit $at]
        } else {
            set parent [list region $parent]
        }
        set kind [dict get $record kind]
        set inventory [dict get $record declarative_span]
        if {$kind in {if_generate case_generate}} {set inventory {}}
        dict set rows $key [list $kind [dict get $record span] $inventory $parent proved $record]
        if {[dict exists $record subprograms]} {
            foreach spec [dict get $record subprograms] {
                set span [dict get $spec specification_span]
                dict set rows [list specification [lindex $span 0]] [list [dict get $spec category] $span $span $key proved $spec]
            }
        }
        if {[dict exists $record declarations]} {
            foreach row [dict get $record declarations] {
                if {[dict get $row kind] ne "component"} {continue}
                set span [dict get $row span]
                set member [list component [lindex $span 0]]
                if {![dict exists $losses $member]} {
                    dict set rows $member [list component $span $span $key proved $row]
                }
            }
        }
        foreach row [dict get $record types] {
            if {[dict get $row kind] ni {record physical}} {continue}
            set span [dict get $row span]
            dict set rows [list type_members [lindex $span 0]]                 [list [dict get $row kind] $span $span $key proved $row]
        }
    }
    if {[dict exists $result sequential_regions]} {
        foreach record [dict get $result sequential_regions] {
            set key [list region [dict get $record id]]
            set parent [list region [dict get $record parent_id]]
            dict set rows $key [list [dict get $record kind] [dict get $record span] {} $parent proved $record]
        }
    }
    foreach row [dict get $result entity_interfaces] {
        set extent [dict get $row owner_span]
        set anchor [lindex $extent 0]
        dict set rows [list interface $anchor] [list entity $extent $extent [list unit $anchor] proved $row]
    }
    foreach loss [dict get $result withdrawn_scopes] {
        if {![dict exists $loss contributors]} {continue}
        set topRole [loss_role [dict get $loss scope_kind]]
        set top [list $topRole [lindex [dict get $loss span] 0]]
        foreach child [dict get $loss contributors] {
            if {![dict exists $child scope_kind]} {continue}
            set span [dict get $child span]
            set kind [dict get $child scope_kind]
            set role [loss_role $kind]
            set key [list $role [lindex $span 0]]
            if {[dict exists $rows $key]} {continue}
            set parent [dict get $child parent_id]
            set parent [expr {$parent eq {} ? $top : [list region $parent]}]
            dict set rows $key [list $kind $span {} $parent withdrawn $child]
        }
        foreach child [dict get $loss contributors] {
            if {![dict exists $child scope_kind]} {continue}
            set role [loss_role [dict get $child scope_kind]]
            set key [list $role [lindex [dict get $child span] 0]]
            set row [dict get $rows $key]
            if {![dict exists $rows [lindex $row 3]] ||
                ($topRole eq "control_loss" && [lindex $row 3] eq [lindex [dict get $rows $top] 3])} {
                lset row 3 $top
                dict set rows $key $row
            }
        }
    }
    set ordinals {}
    set sequentialOrdinals {}
    foreach gap [dict get $result coverage_gaps] {
        set kind [dict get $gap kind]
        set span [dict get $gap span]
        set owner [dict get $gap owner_id]
        if {$owner eq {}} {set parent {}} else {set parent [list region $owner]}
        set anchor [lindex $span 0]
        set address [list gap $anchor]
        if {$kind in {sequential_control sequential_subtree sequential_statement}} {
            dict incr sequentialOrdinals $anchor
            lappend address sequential[dict get $sequentialOrdinals $anchor]
        } elseif {[dict exists $rows $address]} {
            dict incr ordinals $anchor
            lappend address [dict get $ordinals $anchor]
        }
        set availability [expr {[dict get $gap status] eq "recognized-but-unsupported" ? "unsupported" : "uncertain"}]
        dict set rows $address [list $kind $span {} $parent $availability $gap]
        if {$parent ne {} && $kind ni {sequential_control sequential_subtree}} {
            dict lappend gaps $parent $address
        }
    }
    return [dict create result $result source_id [dict get $result source_id] rows $rows gaps $gaps]
}

proc ::vhdl_index::regions::identity {view address} {
    if {$address eq {}} {return {}}
    return [linsert $address 0 [dict get $view source_id]]
}

proc ::vhdl_index::regions::address {view id} {
    if {[llength $id] ni {3 4} || [lindex $id 0] ne [dict get $view source_id]} {
        return -code error -errorcode {VHDL_INDEX REGION_ID} "Expected occurrence identity from this snapshot"
    }
    return [lrange $id 1 end]
}

proc ::vhdl_index::regions::region {view id} {
    set key [address $view $id]
    if {![dict exists $view rows $key]} {return [dict create id $id availability absent]}
    lassign [dict get $view rows $key] kind span inventory parent availability payload
    set result [dict create id $id kind $kind span $span inventory_span $inventory         parent_id [identity $view $parent] availability $availability]
    if {$availability eq "proved" && [dict exists $payload sequential_span]} {
        dict set result sequential_span [dict get $payload sequential_span]
        if {[dict exists $payload control_start]} {
            dict set result control_occurrence_id [identity $view [list sequential_control_envelope [dict get $payload control_start]]]
        }
    }
    if {$availability eq "proved" && [dict exists $payload syntax]} {
        dict set result syntax [dict get $payload syntax]
    }
    return $result
}

# Applicable profile for direct queries. A scope that fences an opaque child
# never inherits that child's legal declaration kinds for direct queries.
proc ::vhdl_index::regions::applicable {role kind capability} {
    switch -- $role {
        unit {return [expr {$capability in {unit_boundaries context} || ($kind eq "entity" && $capability eq "entity_interfaces") ||
            ($kind eq "package_instantiation" && $capability eq "map_associations")}]}
        interface {return [expr {$capability eq "entity_interfaces"}]}
        specification {return [expr {$capability in {subprogram_specifications formal_parameters}}]}
        component {return [expr {$capability eq "component_interfaces"}]}
        type_members {
            return [expr {($kind eq "record" && $capability eq "record_fields") ||
                ($kind eq "physical" && $capability eq "physical_units")}]
        }
        region {
            variable ownerCapabilities
            if {[dict exists $ownerCapabilities $kind]} {
                return [dict exists $ownerCapabilities $kind $capability]
            }
            return [expr {$capability ne "entity_interfaces" &&
                $capability in [::vhdl_index::ownership::profile $kind]}]
        }
    }
    return 0
}

proc ::vhdl_index::regions::evidence {view address capability row} {
    set proof [dict create owner_id [identity $view $address] kind declaration \
        span [dict get $row span] status [dict get $row status] \
        capabilities [list $capability] diagnostics [dict get $row diagnostics]]
    if {$capability eq "map_associations"} {
        dict set proof kind map_association_list
        dict set proof evidence_id [identity $view [list map [lindex [dict get $row span] 0]]]
    }
    if {[dict exists $row candidate_forms]} {
        dict set proof kind declaration_candidates
        dict set proof forms [dict get $row candidate_forms]
        dict set proof capabilities [dict get $row candidate_capabilities]
    }
    return $proof
}

# Inspect only the requested family's retained records. Compact object runs
# have already passed the entire profile and require no expansion here.
proc ::vhdl_index::regions::coverage {view id capability} {
    set key [address $view $id]
    if {![dict exists $view rows $key]} {
        return [dict create availability absent completeness absent validation unrecognized evidence {}]
    }
    lassign [dict get $view rows $key] kind span inventory parent availability payload
    set role [lindex $key 0]
    set validation parsed
    set proofs {}
    if {$availability ne "proved"} {
        if {([dict exists $payload capabilities] && $capability in [dict get $payload capabilities]) ||
            ($role eq "component" && $capability eq "component_interfaces")} {
            set completeness unavailable
            lappend proofs [dict merge $payload [dict create loss_id $id evidence_role $role]]
            set validation [expr {$availability eq "unsupported" ? "recognized-but-unsupported" : "unrecognized"}]
            if {$role eq "gap"} {set validation [dict get $payload status]}
        } else {
            set completeness not_applicable
            set validation opaque
        }
    } elseif {![applicable $role $kind $capability]} {
        set completeness not_applicable
        set validation opaque
    } else {
        set completeness complete
        if {[dict exists $view gaps $key]} {
            foreach address [dict get $view gaps $key] {
                lassign [dict get $view rows $address] gapKind gapSpan _ _ boundary gap
                if {$capability ni [dict get $gap capabilities] ||
                    ($boundary eq "unsupported" && $gapKind in {package block generate configuration_block configuration_block_item}
                     && $capability ne "configuration_blocks")} {continue}
                set validation [::vhdl_index::grammar::combine $validation [dict get $gap status]]
                lappend proofs [dict merge $gap [dict create owner_id $id evidence_id [identity $view $address]]]
            }
        }
        set checked {}
        if {$capability eq "map_associations"} {
            foreach map [::vhdl_index::maps_at [dict get $view result] $key] {
                set status [dict get $map association_validation]
                if {$status ne "parsed"} {
                    lappend checked [dict create span [dict get $map span] status $status \
                        diagnostics [dict get $map association_diagnostics]]
                }
            }
        } elseif {[dict exists $::vhdl_index::regions::concurrentCapabilities $capability]} {
            set checked [::vhdl_index::concurrent_at [dict get $view result] $key $capability]
        } elseif {$capability ne "instantiations"} {
            set checked [coverage_rows $view $role $capability $payload]
        }
        foreach row $checked {
            if {[dict get $row status] eq "parsed"} {continue}
            set validation [::vhdl_index::grammar::combine $validation [dict get $row status]]
            lappend proofs [evidence $view $key $capability $row]
        }
        if {$validation ne "parsed"} {set completeness partial}
    }
    return [dict create availability $availability completeness $completeness validation $validation evidence $proofs]
}

proc ::vhdl_index::regions::coverage_rows {view role capability payload} {
    if {$payload eq {}} {return {}}
    set rows {}
    switch -- $role {
        unit {
            switch -- $capability {
                unit_boundaries {
                    if {[dict get $payload status] ne "parsed"} {
                        set issues {}
                        set span [dict get $payload span]
                        foreach issue [dict get $view result structural_diagnostics] {
                            if {[lindex [dict get $issue span] 0] >= [lindex $span 0] &&
                                [lindex [dict get $issue span] 1] <= [lindex $span 1]} {lappend issues $issue}
                        }
                        lappend rows [dict merge $payload [dict create diagnostics $issues]]
                    }
                }
                context {
                    foreach clause [concat [dict get $payload context] [dict get $payload context_items]] {
                        if {[dict exists $clause status]} {lappend rows $clause}
                    }
                }
                entity_interfaces {
                    set at [lindex [dict get $payload span] 0]
                    if {[dict exists $view rows [list interface $at]]} {
                        set interface [lindex [dict get $view rows [list interface $at]] 5]
                        lappend rows [dict merge $interface [dict create span [dict get $interface owner_span]]]
                    } elseif {[dict exists $view rows [list region $at]] &&
                        [lindex [dict get $view rows [list region $at]] 4] eq "withdrawn"} {
                        set loss [lindex [dict get $view rows [list region $at]] 5]
                        lappend rows [dict create span [dict get $loss span] status unrecognized diagnostics [list [dict get $loss diagnostic]]]
                    }
                }
            }
        }
        interface {
            lappend rows [dict merge $payload [dict create span [dict get $payload owner_span]]]
        }
        specification - component - type_members {lappend rows $payload}
        region {
            if {[dict exists $::vhdl_index::regions::sequentialCapabilities $capability]} {
                if {$capability eq "sequential_actual_parameter_associations"} {set capability sequential_procedure_calls}
                if {[dict exists $payload sequential $capability]} {
                    return [dict get $payload sequential $capability]
                }
                return {}
            }
            switch -- $capability {
                object_declarations {
                    foreach entry [dict get $payload entries] {
                        if {[llength $entry] > 2} {lappend rows [lindex $entry 2]}
                    }
                }
                generate_parameters {
                    if {[dict exists $payload syntax parameter]} {return [list [dict get $payload syntax parameter]]}
                }
                package_interfaces - block_interfaces {
                    if {[dict exists $payload syntax interfaces]} {return [dict get $payload syntax interfaces]}
                }
                type_declarations {set rows [dict get $payload types]}
                subprogram_specifications - subprogram_bodies {
                    if {![dict exists $payload subprograms]} {return {}}
                    foreach spec [dict get $payload subprograms] {
                        if {$capability eq "subprogram_specifications"} {
                            lappend rows $spec
                        } elseif {[dict get $spec category] eq "body" && [dict exists $spec body_status]} {
                            lappend rows [dict replace $spec status [dict get $spec body_status] diagnostics [dict get $spec body_diagnostics]]
                        }
                    }
                }
                default {
                    if {![dict exists $payload declarations]} {return {}}
                    foreach row [dict get $payload declarations] {
                        if {$capability in [::vhdl_index::declaration_capabilities $row]} {lappend rows $row}
                    }
                }
            }
        }
    }
    return $rows
}
