# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::vhdl_index::compatibility {
    variable directory [file dirname [file normalize [info script]]]
}

proc ::vhdl_index::compatibility::prerequisites {enabled edition args} {
    if {$enabled ne "1"} {return disabled}
    if {$edition ni {1993 2002 2008}} {return edition}
    if {[llength $args] % 2} {return malformed-options}
    set path {}
    set verbose 0
    set lint false
    # The scanner accepts unknown pairs and gives the last recognized value
    # priority, including across the two verbosity aliases.
    foreach {option value} $args {
        switch -- $option {
            -in {set path $value}
            -v -
            -verbosity {set verbose $value}
            -lint {set lint $value}
        }
    }
    if {$verbose ne "0"} {return verbosity}
    if {[::aurig::core::analyze::_lint_enabled $lint]} {return lint}
    if {$path eq {} || ![file isfile $path]} {return input}
    return [list analyze $path]
}

proc ::vhdl_index::compatibility::reasons {assessment} {
    set result {}
    foreach field [dict get $assessment refused] {
        set claim [dict get $assessment fields $field]
        foreach evidence [dict get $claim evidence] {
            set key [list [lindex $field end] [dict get $evidence status] [dict get $evidence reason]]
            dict incr result $key
        }
    }
    return $result
}

proc ::vhdl_index::compatibility::attempt {path edition diagnosticVar {expectedPath ""}} {
    upvar 1 $diagnosticVar diagnostic
    variable directory
    if {[info commands ::vhdl_index::analyze_with_reader] eq {}} {
        source [file join $directory frontend.tcl]
    }
    if {[info commands ::vhdl_index::compatibility::assemble] eq {}} {
        source [file join $directory compatibility.tcl]
    }

    set root [::aurig::core::analyze::init $path]
    if {$expectedPath ne "" && [dict get $root meta file] ne $expectedPath} {
        dict set diagnostic reason source-path-changed
        return {}
    }
    set started [clock clicks -microseconds]
    set code [catch {
        ::vhdl_index::analyze_with_reader $path $edition [::vhdl_index::limits {}]
    } model options]
    if {$code == 1 && [lrange [dict get $options -errorcode] 0 2] eq {AURIG CORE SOURCE}} {
        dict set diagnostic reason reader
        dict set diagnostic reader_code [dict get $options -errorcode]
        return {}
    }
    if {$code} {return -options $options $model}
    set analyzed [clock clicks -microseconds]
    dict set diagnostic analysis_us [expr {$analyzed - $started}]
    if {[lindex [dict get $model source_id] 0] ne [dict get $root meta file]} {
        dict set diagnostic reason source-path-changed
        return {}
    }
    dict set diagnostic analysis_stages_us [dict get $model timing_us]
    set assessment [proof::project $model $path 1]
    unset model
    dict set diagnostic projection_stages_us [dict get $assessment timings]
    dict set diagnostic projection_mode scanner-contract
    dict set diagnostic proof_us [expr {[clock clicks -microseconds] - $analyzed}]
    if {![dict get $assessment full_legacy_eligible]} {
        dict set diagnostic reason field-proof
        dict set diagnostic reasons [reasons $assessment]
        return {}
    }

    set assembling [clock clicks -microseconds]
    set result [assemble $assessment $root]
    dict set diagnostic assembly_us [expr {[clock clicks -microseconds] - $assembling}]
    dict set diagnostic route experimental
    dict set diagnostic eligible 1
    return $result
}

# Private caller seam. legacy is the original scanner command prefix, even
# when a disposable consumer harness has temporarily renamed that command.
proc ::vhdl_index::compatibility::scan {legacy enabled edition diagnosticVar args} {
    upvar 1 $diagnosticVar diagnostic
    set diagnostic [dict create route legacy eligible 0]
    lassign [prerequisites $enabled $edition {*}$args] decision path
    if {$decision eq "analyze"} {
        set code [catch {attempt $path $edition diagnostic} result options]
        if {$code} {
            dict set diagnostic route internal-error
            if {$code == 1} {dict set diagnostic error_code [dict get $options -errorcode]}
            return -options $options $result
        }
        if {[dict get $diagnostic eligible]} {return $result}
    } else {
        dict set diagnostic reason $decision
    }
    # No experimental model, field sidecar or partial result survives this
    # call boundary. Legacy opens the path again on a refused request.
    return [{*}$legacy {*}$args]
}
