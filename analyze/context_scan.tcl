# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::aurig::core::analyze {
    variable context_route_file [file normalize [file join [file dirname [info script]] .. experimental vhdl compatibility_route.tcl]]
}

# Experimental contract revision, independent of the Core package version.
proc ::aurig::core::analyze::vhdlscan_context_capability {} {
    return 1
}

proc ::aurig::core::analyze::_context_invalid {message} {
    return -code error -errorcode {AURIG CORE CONTEXT INVALID} $message
}

proc ::aurig::core::analyze::_context_keys {value fields name} {
    if {[catch {dict size $value}]} {
        _context_invalid "$name must be a dictionary"
    }
    foreach key [dict keys $value] {
        if {$key ni $fields} {
            _context_invalid "Unknown $name field '$key'"
        }
    }
}

# Return a refusal reason, or the effective scanner path and bound edition.
proc ::aurig::core::analyze::_context_request {context scannerArgs} {
    variable context_route_file
    _context_keys $context {route source edition} context
    if {[catch {llength $scannerArgs}]} {
        _context_invalid "scannerArgs must be a Tcl list"
    }
    set route legacy
    if {[dict exists $context route]} {set route [dict get $context route]}
    if {$route eq "legacy"} {return disabled}
    if {$route ne "experimental"} {_context_invalid "Unknown context route '$route'"}

    set source {}
    set evidence {}
    if {[dict exists $context source]} {set source [dict get $context source]}
    if {[dict exists $context edition]} {set evidence [dict get $context edition]}
    set sourceFields {path interpretation project library fileset member}
    _context_keys $source $sourceFields source
    _context_keys $evidence {state value kind scope} edition
    if {![dict exists $evidence state]} {return edition-unknown}
    set state [dict get $evidence state]
    switch -- $state {
        unknown - conflicting - unsupported {return edition-$state}
        known {}
        default {_context_invalid "Unknown edition state '$state'"}
    }
    foreach key {value kind scope} {
        if {![dict exists $evidence $key]} {return edition-unknown}
    }

    set scope [dict get $evidence scope]
    _context_keys $scope $sourceFields {edition scope}
    if {[dict size $source] != [dict size $scope]} {return source-unbound}
    dict for {key value} $source {
        if {![dict exists $scope $key] || [dict get $scope $key] ne $value} {
            return source-unbound
        }
    }
    if {![dict exists $source path] || ![dict exists $source interpretation]} {
        return source-unbound
    }
    set expected [dict get $source path]
    set interpretation [dict get $source interpretation]
    if {$expected eq "" || [file pathtype $expected] ne "absolute" ||
        $interpretation ni {file canonical raw command}} {
        return source-unbound
    }
    set fields {}
    switch -- [dict get $evidence kind] {
        explicit-file {}
        fileset {
            if {$interpretation ni {canonical raw}} {return source-unbound}
            set fields {project library fileset}
        }
        command {set fields {library}}
        default {return edition-unsupported}
    }
    foreach field $fields {
        if {![dict exists $source $field] || [dict get $source $field] eq ""} {
            return source-unbound
        }
    }
    set edition [dict get $evidence value]
    if {$edition ni {1993 2002 2008}} {return edition-unsupported}

    # Use the existing predicate, including its interpretation of every
    # original scanner option. Load definitions only on an eligible request.
    if {[info commands ::vhdl_index::compatibility::prerequisites] eq {}} {
        source $context_route_file
    }
    lassign [::vhdl_index::compatibility::prerequisites 1 $edition {*}$scannerArgs] decision path
    if {$decision ne "analyze"} {return $decision}
    if {[catch {file normalize $path} normalized] || $normalized ne $expected} {
        return source-unbound
    }
    return [list analyze $path $edition $expected]
}

proc ::aurig::core::analyze::vhdlscan_with_context {context scannerArgs {diagnosticVar ""}} {
    # Keep a local observation even if no caller requests delivery. Only the
    # existing adapter uses the internal proof and timing details.
    set diagnostic [dict create route legacy eligible 0]
    set stage validation
    set code [catch {
        lassign [_context_request $context $scannerArgs] decision path edition expected
        if {$decision eq "analyze"} {
            set stage attempt
            dict set diagnostic edition $edition
            set result [::vhdl_index::compatibility::attempt $path $edition diagnostic $expected]
        } else {
            dict set diagnostic reason $decision
        }
    } message options]
    if {$code} {
        if {$stage eq "validation" && $code == 1 &&
            [dict get $options -errorcode] eq {AURIG CORE CONTEXT INVALID}} {
            dict set diagnostic route invalid
        } else {
            dict set diagnostic route internal-error
        }
    }
    if {$diagnosticVar ne ""} {
        # Observation delivery is optional and cannot change scan completion.
        catch {
            upvar 1 $diagnosticVar observation
            set summary {}
            foreach key {route eligible reason edition} {
                if {[dict exists $diagnostic $key]} {
                    dict set summary $key [dict get $diagnostic $key]
                }
            }
            set observation $summary
        }
    }
    if {$code} {return -options $options $message}
    if {[dict get $diagnostic eligible]} {return $result}

    # Preserve the legacy call frame, vector and completion. No catch or
    # second parsing pass is needed here.
    return [::aurig::core::analyze::vhdlscan {*}$scannerArgs]
}
