# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::context_order {
    variable calls {}
    variable observed {}
    variable cfg {}
}

proc ::context_order::check {actual expected label} {
    if {$actual ne $expected} {error [list DIAGNOSTIC_ORDER $label expected $expected got $actual]}
}

proc ::context_order::write_source {path text} {
    set channel [open $path wb]
    puts -nonewline $channel $text
    close $channel
}

proc ::context_order::trace_scan {command operation} {
    variable calls
    lappend calls [lrange $command 1 end]
}

proc ::context_order::observe {action argument fail name1 name2 op} {
    variable observed
    upvar 1 $name1 target
    if {$name2 eq ""} {
        set observed $target
    } else {
        set observed $target($name2)
    }
    switch -- $action {
        cd {cd $argument}
        edit {write_source $argument "entity edited is end entity edited;\n"}
    }
    if {$fail} {return -code error -errorcode {TEST RECEIPT DENIED} "receipt rejected"}
}

proc ::context_order::known {path} {
    set scope [dict create path [file normalize $path] interpretation file]
    return [dict create route experimental source $scope \
        edition [dict create state known value 2008 kind explicit-file scope $scope]]
}

proc ::context_order::outcome {command} {
    set code [catch {uplevel 1 $command} result options]
    return [list $code $result $options]
}

proc ::context_order::expect_error {actual baseline label} {
    lassign $actual code message options
    lassign $baseline oldCode oldMessage oldOptions
    check [list $code $message] [list $oldCode $oldMessage] "$label completion"
    foreach key {-code -level -errorcode} {
        check [dict get $options $key] [dict get $oldOptions $key] "$label $key"
    }
    set cause [lindex [split [dict get $oldOptions -errorinfo] "\n"] 0]
    check [lindex [split [dict get $options -errorinfo] "\n"] 0] $cause "$label cause"
    puts [list PRESERVED_ERROR $label $message $options]
}

proc ::context_order::run {scratch} {
    variable calls
    variable observed
    variable cfg
    set legacy ::aurig::core::analyze::vhdlscan
    set scan ::aurig::core::analyze::vhdlscan_with_context
    set project ::aurig::core::schema::scan_project_with_context
    set origin [pwd]
    set a [file join $scratch origin]
    set b [file join $scratch observer]
    file mkdir $a $b
    set input [file join $a {same unit.vhd}]
    set text "entity original is end entity original;\n"
    write_source $input $text
    write_source [file join $b {same unit.vhd}] "entity other is end entity other;\n"
    write_source [file join $b alone.vhd] "entity other is end entity other;\n"
    set compact [file join $a compact.vhd]
    write_source $compact "package body Tiny is constant Pin : integer := 1; end package body Tiny;\n"
    write_source [file join $b compact.vhd] "entity other is end entity other;\n"
    set args [list -in unused -ignored data -in {same unit.vhd}]
    set missing [list -in alone.vhd]
    set late [list -in compact.vhd]
    cd $a
    set missingBaseline [outcome [linsert $missing 0 $legacy]]
    set compactBaseline [outcome [linsert $late 0 $legacy]]
    check [lindex $missingBaseline 0] 1 "baseline missing source"
    check [dict get [lindex $compactBaseline 2] -errorcode] \
        {AURIG CORE PARSE PARSE_INTERNAL} "baseline compact source"
    set known [known $input]
    set compactKnown [known $compact]
    trace add execution $legacy enter ::context_order::trace_scan

    foreach fail {0 1} {
        write_source $input $text
        foreach {request label} [list {route legacy} disabled {route experimental} edition-unknown] {
            cd $a
            set receipt previous
            set observer [list ::context_order::observe cd $b $fail]
            trace add variable receipt write $observer
            set calls {}
            set result [$scan $request $args receipt]
            trace remove variable receipt write $observer
            check [::aurig::core::analyze::q_entity_names $result] original "relative fallback uses original source"
            check $calls [list $args] "relative fallback vector"
            check $observed [dict create route legacy eligible 0 reason $label] "fallback receipt"
            check [file normalize [pwd]] [file normalize $b] "trace side effect occurs after scan"
        }

        foreach {request words baseline reason} [list \
            {route experimental} $missing $missingBaseline edition-unknown \
            $compactKnown $late $compactBaseline field-proof] {
            cd $a
            set observer [list ::context_order::observe cd $b $fail]
            trace add variable receipt write $observer
            set calls {}
            set sampled [outcome [list $scan $request $words receipt]]
            trace remove variable receipt write $observer
            expect_error $sampled $baseline $reason
            check $calls [list $words] "$reason fallback vector"
            check [dict get $observed reason] $reason "$reason receipt"
        }

        foreach {request expectedCalls expectedRoute} [list \
            {route legacy} [list $args] legacy $known {} experimental] {
            cd $a
            write_source $input $text
            set observer [list ::context_order::observe edit $input $fail]
            # An array element in this caller's frame is also a valid output.
            trace add variable output(route) write $observer
            set calls {}
            set result [$scan $request $args output(route)]
            trace remove variable output(route) write $observer
            check [::aurig::core::analyze::q_entity_names $result] original "source edit follows completion"
            check $calls $expectedCalls "source edit call count"
            check [dict get $observed route] $expectedRoute "source edit route"
        }
    }

    set calls {}
    check [::aurig::core::analyze::q_entity_names [$scan $known $args]] edited "next acquisition without receipt"
    check $calls {} "no receipt admission call count"
    set observer [list ::context_order::observe cd $b 1]
    trace add variable receipt write $observer
    set invalid [outcome [list $scan {route invalid} $args receipt]]
    trace remove variable receipt write $observer
    check [lindex $invalid 0] 1 "validation error completion"
    check [dict get [lindex $invalid 2] -errorcode] {AURIG CORE CONTEXT INVALID} "validation error code"
    check [dict get $observed route] invalid "validation receipt"
    check $calls {} "invalid invocation does not call legacy"

    # Isolate canonical top lookup from Tcllib in the experimental workflow.
    # The locked replay exercises real manifest read and overlay semantics.
    cd $a
    write_source $input $text
    rename ::aurig::core::schema::load_manifest ::context_order::saved_manifest
    proc ::aurig::core::schema::load_manifest {path} {
        return [list $::context_order::cfg {}]
    }
    set manifest [file join $a project.yaml]
    set cfg [dict create top original file_sets [dict create rtl \
        [list [dict create lib work src [list [file tail $input]] vhdl_std 2008]]]]
    foreach fail {0 1} {
        write_source $input $text
        set observer [list ::context_order::observe edit $input $fail]
        trace add variable receipt write $observer
        set calls {}
        set summary [$project $manifest receipt]
        trace remove variable receipt write $observer
        check [file normalize [dict get $summary top_file]] [file normalize $input] "project result captured"
        check $calls {} "project admission call count"
        check [dict get [lindex $observed 0] route] experimental "project observation"
    }
    rename ::aurig::core::schema::load_manifest {}
    rename ::context_order::saved_manifest ::aurig::core::schema::load_manifest
    trace remove execution $legacy enter ::context_order::trace_scan
    cd $origin
}

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
lappend auto_path $root
package require -exact aurig::core 0.2.0
::context_order::run [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
puts "CONTEXT-DIAGNOSTIC-ORDER-PASS [info patchlevel]"
