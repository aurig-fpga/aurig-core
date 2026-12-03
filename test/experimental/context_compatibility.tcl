# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

namespace eval ::context_test {
    variable calls {}
}

proc ::context_test::equal {actual expected message} {
    if {$actual ne $expected} {error "$message: expected <$expected>, got <$actual>"}
}

proc ::context_test::stable {result} {
    dict unset result meta parsed_at
    return $result
}

proc ::context_test::observe_legacy {command operation} {
    variable calls
    lappend calls [lrange $command 1 end]
}

proc ::context_test::write {path content} {
    set channel [open $path wb]
    puts -nonewline $channel $content
    close $channel
    return $path
}

proc ::context_test::request {source edition {kind explicit-file}} {
    return [dict create route experimental source $source edition \
        [dict create state known value $edition kind $kind scope $source]]
}

proc ::context_test::check_route {context argv route expectedCalls expected reason} {
    variable calls
    set calls {}
    set observation prior
    set result [::aurig::core::analyze::vhdlscan_with_context $context $argv observation]
    equal [dict get $observation route] $route route
    equal $calls $expectedCalls legacy-vector
    equal [stable $result] $expected stable-dictionary
    if {$reason ne ""} {equal [dict get $observation reason] $reason reason}
}

proc ::context_test::run {root scratch} {
    variable calls
    lappend ::auto_path $root
    equal [package require -exact aurig::core 0.2.0] 0.2.0 version
    equal [info args ::aurig::core::analyze::vhdlscan] args direct-signature
    equal [llength [info commands ::vhdl_index::analyze_with_reader]] 0 native-unloaded
    equal [llength [info commands ::aurig::core::analyze::vhdlscan_context_capability]] 1 capability-available
    equal [::aurig::core::analyze::vhdlscan_context_capability] 1 capability-revision

    file mkdir [file join $scratch a] [file join $scratch b]
    set path [write [file join $scratch a {same name.vhd}] "entity leaf is end entity leaf;\n"]
    set other [write [file join $scratch b {same name.vhd}] "entity twig is end entity twig;\n"]
    set fileArgs [list -in $path]
    set otherArgs [list -in $other]
    set regular [stable [::aurig::core::analyze::vhdlscan {*}$fileArgs]]
    set otherResult [stable [::aurig::core::analyze::vhdlscan {*}$otherArgs]]
    set source [dict create path [file normalize $path] interpretation canonical project p library A fileset rtl]
    set sibling [dict merge $source [dict create path [file normalize $other] library B]]
    set established [request $source 2008 fileset]
    set old [request $sibling 1993 fileset]
    set explicit [request [dict create path [file normalize $path] interpretation file] 2008]
    set command [request [dict create path [file normalize $path] interpretation command library work] 2008 command]
    trace add execution ::aurig::core::analyze::vhdlscan enter ::context_test::observe_legacy

    check_route {} $fileArgs legacy [list $fileArgs] $regular disabled
    check_route {route legacy source malformed} $fileArgs legacy [list $fileArgs] $regular disabled
    check_route {route experimental} $fileArgs legacy [list $fileArgs] $regular edition-unknown
    check_route [dict merge $established {edition {state conflicting}}] $fileArgs legacy [list $fileArgs] $regular edition-conflicting
    check_route [request $source 2019 fileset] $fileArgs legacy [list $fileArgs] $regular edition-unsupported
    check_route $established $otherArgs legacy [list $otherArgs] $otherResult source-unbound
    set invalid $established
    dict set invalid source library B
    check_route $invalid $fileArgs legacy [list $fileArgs] $regular source-unbound
    equal [llength [info commands ::vhdl_index::analyze_with_reader]] 0 early-routes-did-not-load-frontend

    set repeat [list -in unused -in $path -v 1 -verbosity 0 -ignored unused]
    equal [stable [::aurig::core::analyze::vhdlscan {*}$repeat]] $regular direct-last-options
    check_route $established $repeat experimental {} $regular {}
    set odd [concat $repeat {-unknown}]
    equal [stable [::aurig::core::analyze::vhdlscan {*}$odd]] $regular direct-odd-options
    check_route $established $odd legacy [list $odd] $regular malformed-options
    check_route $explicit $fileArgs experimental {} $regular {}
    set reordered $established
    dict set reordered edition scope [dict create fileset rtl library A project p interpretation canonical path [file normalize $path]]
    check_route $reordered $fileArgs experimental {} $regular {}
    check_route $command $fileArgs experimental {} $regular {}
    check_route $old $otherArgs experimental {} $otherResult {}
    check_route [request [dict merge $source {project q library B}] 2002 fileset] $fileArgs experimental {} $regular {}
    check_route $invalid $fileArgs legacy [list $fileArgs] $regular source-unbound
    check_route $established $fileArgs experimental {} $regular {}
    set calls {}
    equal [stable [::aurig::core::analyze::vhdlscan {*}$fileArgs]] $regular direct-after-opt-in
    equal $calls [list $fileArgs] direct-after-opt-in-vector
    set first untouched
    ::aurig::core::analyze::vhdlscan_with_context $established $fileArgs second
    equal $first untouched unrelated-observation
    equal [dict get $second route] experimental opt-in-observation

    foreach {bad argv} [list {route unexpected} $fileArgs {route experimental edition odd} $fileArgs {} "\{"] {
        set calls {}
        equal [catch {::aurig::core::analyze::vhdlscan_with_context $bad $argv} message options] 1 invalid-completion
        equal [dict get $options -errorcode] {AURIG CORE CONTEXT INVALID} invalid-errorcode
        equal $calls {} invalid-legacy-count
    }

    set compact [write [file join $scratch compact.vhd] \
        "package body Compact_Pkg is constant Pin : integer := 1; end package body Compact_Pkg;\n"]
    set compactArgs [list -in $compact]
    set compactContext [request [dict merge $source [dict create path [file normalize $compact]]] 2008 fileset]
    equal [catch {::aurig::core::analyze::vhdlscan {*}$compactArgs} plain plainOptions] 1 compact-baseline
    set calls {}
    equal [catch {::aurig::core::analyze::vhdlscan_with_context $compactContext $compactArgs observation} wrapped wrappedOptions] 1 compact-routed
    equal $wrapped $plain compact-message
    equal [dict get $plainOptions -errorcode] {AURIG CORE PARSE PARSE_INTERNAL} compact-origin
    foreach k {-errorcode -code -level} {
        equal [dict get $wrappedOptions $k] [dict get $plainOptions $k] "compact $k"
    }
    equal [expr {[string first {parse_package_body_content} [dict get $wrappedOptions -errorinfo]] >= 0}] 1 compact-cause
    equal $calls [list $compactArgs] compact-legacy-count
    equal [dict get $observation route] legacy compact-route

    set badSource [write [file join $scratch invalid.vhd] "entity bad is\x00 end entity bad;\n"]
    set badArgs [list -in $badSource]
    set badContext [request [dict create path [file normalize $badSource] interpretation file] 2008]
    equal [catch {::aurig::core::analyze::vhdlscan {*}$badArgs} plain plainOptions] 1 source-baseline
    set calls {}
    equal [catch {::aurig::core::analyze::vhdlscan_with_context $badContext $badArgs observation} wrapped wrappedOptions] 1 source-routed
    equal $wrapped $plain source-message
    equal [lrange [dict get $wrappedOptions -errorcode] 0 2] {AURIG CORE SOURCE} source-prefix
    equal [dict get $wrappedOptions -errorcode] [dict get $plainOptions -errorcode] source-code
    equal $calls [list $badArgs] source-fallback-vector
    equal [dict get $observation reason] reader source-fallback-reason

    rename ::vhdl_index::compatibility::attempt ::vhdl_index::compatibility::test_attempt
    proc ::vhdl_index::compatibility::attempt {args} {
        return -code error -errorcode {TEST CONTEXT INTERNAL} {injected internal fault}
    }
    set calls {}
    equal [catch {::aurig::core::analyze::vhdlscan_with_context $established $fileArgs observation} message options] 1 internal-status
    equal [dict get $options -errorcode] {TEST CONTEXT INTERNAL} internal-code
    equal $message {injected internal fault} internal-message
    equal $calls {} internal-no-fallback
    equal [dict get $observation route] internal-error internal-observation
    rename ::vhdl_index::compatibility::attempt {}
    rename ::vhdl_index::compatibility::test_attempt ::vhdl_index::compatibility::attempt

    write $path "entity changed is end entity changed;\n"
    set calls {}
    set parsed [::aurig::core::analyze::vhdlscan_with_context $established $fileArgs observation]
    equal [::aurig::core::analyze::q_entity_names $parsed] changed changed-snapshot
    equal [dict get $observation route] experimental after-error-route
    equal $calls {} after-error-no-fallback

    # Exercise Core's real inventory expansion and top resolution with a
    # canonical configuration value. YAML/overlay parsing is checked by the
    # locked manifest and independent project replays.
    rename ::aurig::core::schema::load_manifest ::aurig::core::schema::test_load_manifest
    proc ::aurig::core::schema::load_manifest {path} {
        return [list $::context_test::configuration {}]
    }
    set setA [dict create lib A src [list $path] vhdl_std 2008]
    set setB [dict create lib B src [list $other] vhdl_std 1993]
    set manifest [file join $scratch project.yaml]
    set ::context_test::configuration [dict create top changed file_sets [dict create rtl [list $setA $setB]]]
    set baseline [::aurig::core::schema::scan_project $manifest]
    set calls {}
    equal [::aurig::core::schema::scan_project_with_context $manifest projectTrace] $baseline canonical-view
    equal [llength $projectTrace] 2 canonical-observation-count
    equal [dict get [lindex $projectTrace 0] edition] 2008 canonical-first-edition
    equal [dict get [lindex $projectTrace 1] edition] 1993 canonical-other-edition
    equal $calls {} canonical-no-fallback
    rename ::vhdl_index::compatibility::attempt ::vhdl_index::compatibility::test_attempt
    proc ::vhdl_index::compatibility::attempt {args} {
        return -code error -errorcode {TEST PROJECT INTERNAL} {injected project fault}
    }
    equal [catch {::aurig::core::schema::scan_project_with_context $manifest projectTrace} message options] 1 project-internal-status
    equal [dict get $options -errorcode] {TEST PROJECT INTERNAL} project-internal-code
    equal $message {injected project fault} project-internal-message
    equal $calls {} project-internal-no-fallback
    equal [dict get [lindex $projectTrace 0] route] internal-error project-internal-observation
    rename ::vhdl_index::compatibility::attempt {}
    rename ::vhdl_index::compatibility::test_attempt ::vhdl_index::compatibility::attempt
    dict set ::context_test::configuration file_sets rtl [list $setA [dict merge $setA {vhdl_std 1993}]]
    set calls {}
    ::aurig::core::schema::scan_project_with_context $manifest projectTrace
    equal $calls [list $fileArgs $fileArgs] canonical-conflict-before-path-uniqueness
    equal [dict get [lindex $projectTrace 0] reason] edition-conflicting canonical-conflict
    dict set ::context_test::configuration top_file $path
    dict set ::context_test::configuration file_sets rtl [list $setB]
    set calls {}
    ::aurig::core::schema::scan_project_with_context $manifest projectTrace
    equal $calls [list $fileArgs] canonical-outside-inventory
    equal [dict get [lindex $projectTrace 0] reason] edition-unknown canonical-outside-edition
    rename ::aurig::core::schema::load_manifest {}
    rename ::aurig::core::schema::test_load_manifest ::aurig::core::schema::load_manifest
    trace remove execution ::aurig::core::analyze::vhdlscan enter ::context_test::observe_legacy
}

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
if {![info exists ::env(AURIG_EXPERIMENTAL_SCRATCH)]} {error "Set AURIG_EXPERIMENTAL_SCRATCH to a scratch directory"}
set scratch [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
file mkdir $scratch
::context_test::run $root $scratch
puts "PASS context-aware compatibility on Tcl [info patchlevel]"
