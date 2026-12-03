# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::context_lifetime {
    variable calls 0
    variable marker R1_PRIVATE_SOURCE_MARKER
    variable tapeMarker R1_PRIVATE_TAPE_MARKER
}

proc ::context_lifetime::check {actual expected label} {
    if {$actual ne $expected} {error [list MODEL_LIFETIME $label expected $expected got $actual]}
}

proc ::context_lifetime::no_payload {value label} {
    variable marker
    variable tapeMarker
    foreach word [list $marker $tapeMarker] {
        check [expr {[string first $word $value] < 0}] 1 $label
    }
}

proc ::context_lifetime::trace_scan {command op} {
    variable calls
    incr calls
}

proc ::context_lifetime::write_source {file content} {
    set channel [open $file wb]
    puts -nonewline $channel $content
    close $channel
}

proc ::context_lifetime::proof_fault {privateProjection} {
    return -code error -errorcode {TEST EXPERIMENT PROOF} \
        -errorinfo {independent proof-origin detail} {injected proof fault}
}

proc ::context_lifetime::broken_delivery {name1 name2 op} {
    return -code error -errorcode {TEST RECEIPT DENIED} "receipt rejected"
}

proc ::context_lifetime::run {scratch} {
    variable calls
    variable marker
    set legacy ::aurig::core::analyze::vhdlscan
    set scan ::aurig::core::analyze::vhdlscan_with_context
    set proof ::vhdl_index::compatibility::proof::project
    file mkdir $scratch
    set files {}
    foreach {file size} {small.vhd 1 larger.vhd 1800} {
        set path [file join $scratch $file]
        write_source $path "[string repeat "-- $marker data for snapshot retention\n" $size]entity verified is end entity verified;\n"
        lappend files $path
    }

    set first [lindex $files 0]
    set occurrence [dict create path $first interpretation file]
    set request [dict create route experimental source $occurrence \
        edition [dict create state known kind explicit-file scope $occurrence value 2008]]
    $scan $request [list -in $first]
    trace add execution $legacy enter ::context_lifetime::trace_scan

    foreach path $files {
        set occurrence [dict create path $path interpretation file]
        set request [dict merge $request [dict create source $occurrence]]
        dict set request edition scope $occurrence
        foreach fault {explicit inner} {
            rename $proof ::context_lifetime::saved_proof
            if {$fault eq "explicit"} {
                proc ::vhdl_index::compatibility::proof::project {model path full} {
                    dict set model tape independent_marker $::context_lifetime::tapeMarker
                    ::context_lifetime::proof_fault [dict create view $model]
                }
                set expectedCode {TEST EXPERIMENT PROOF}
                set expectedMessage {injected proof fault}
            } else {
                proc ::vhdl_index::compatibility::proof::project {model path full} {
                    dict set model tape independent_marker $::context_lifetime::tapeMarker
                    set view [dict create model $model]
                    dict get $view missing_proof_input
                }
                # Tcl 8.5 reports this dictionary error as NONE.
                set expectedCode NONE
                if {[package vcompare [info patchlevel] 8.6] >= 0} {
                    set expectedCode {TCL LOOKUP DICT missing_proof_input}
                }
                set expectedMessage {key "missing_proof_input" not known in dictionary}
            }
            set calls 0
            set observer ::context_lifetime::broken_delivery
            trace add variable receipt write $observer
            set code [catch {$scan $request [list -in $path] receipt} message options]
            trace remove variable receipt write $observer
            check $code 1 "fault completion"
            check $message $expectedMessage "fault message"
            check [dict get $options -errorcode] $expectedCode "fault code"
            check [dict get $options -level] 0 "fault return level"
            check [dict get $receipt route] internal-error "fault receipt"
            check [dict get $receipt eligible] 0 "fault eligibility"
            check $calls 0 "fault did not enter legacy"
            no_payload $receipt "private data in routing receipt"
            set info [dict get $options -errorinfo]
            no_payload $info "private data in errorinfo"
            check [expr {[string first proof::project $info] >= 0}] 1 "proof origin in errorinfo"
            if {$fault eq "explicit"} {
                check [expr {[string first {independent proof-origin detail} $info] == 0}] 1 "original proof cause"
            }
            if {[info exists ::errorInfo]} {no_payload $::errorInfo "private data in Tcl errorInfo"}
            no_payload $options "private data in returned options"
            set hasStack [dict exists $options -errorstack]
            if {$hasStack} {
                set stack [dict get $options -errorstack]
                check [expr {[string first proof::project $stack] >= 0}] 1 "proof origin in errorstack"
                no_payload [info errorstack] "private data in recent Tcl errorstack"
                unset stack
            }
            puts [list FAULT [file tail $path] $fault $options]
            unset options
            if {$hasStack} {no_payload [info errorstack] "private data after discarding options"}
            rename $proof {}
            rename ::context_lifetime::saved_proof $proof
            set result [$scan $request [list -in $path] receipt]
            check [::aurig::core::analyze::q_entity_names $result] verified "next success"
            check [dict get $receipt route] experimental "next success route"
            check $calls 0 "next success did not enter legacy"
            if {$hasStack} {no_payload [info errorstack] "private data after later success"}
        }
    }
    trace remove execution $legacy enter ::context_lifetime::trace_scan
}

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
lappend auto_path $root
package require -exact aurig::core 0.2.0
::context_lifetime::run [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
puts "CONTEXT-MODEL-LIFETIME-PASS [info patchlevel]"
