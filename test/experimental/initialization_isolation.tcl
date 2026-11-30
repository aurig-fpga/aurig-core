# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
if {[llength $argv] == 1} {set core [file normalize [lindex $argv 0]]}

set harness {
    namespace eval ::isolation {
        variable names {kind edition word table lexemes capability capabilities vhdlIndexModule
            labels symbols tables sequentialStarters ownerCapabilities concurrentCapabilities
            sequentialCapabilities sourceSerial readerPath defaultLimits directory
            logical relations declarationFamilies batchLimits projectionLimit families}
    }

    proc ::isolation::sentinels {scope shape} {
        variable names
        if {$shape eq "clean"} {return}
        set index 0
        foreach name $names {
            set indexed [expr {$shape eq "array" ||
                ($shape eq "region-array" && $name in {kind capability capabilities}) ||
                ($shape eq "edition-array" && $name eq "edition") ||
                ($shape eq "mixed" && $index % 2 == 0)}]
            if {$indexed} {
                uplevel $scope [list array set $name [list first "$name two words" last {0 {} value}]]
            } else {
                uplevel $scope [list set $name [list caller $name {original value}]]
            }
            uplevel $scope [list trace add variable $name {write unset} ::isolation::record_write]
            incr index
        }
    }

    proc ::isolation::record_write {name index operation} {
        variable changes
        lappend changes [list $name $index $operation]
    }

    proc ::isolation::variables {scope command ignore} {
        set found {}
        foreach name [lsort [uplevel $scope [list info $command]]] {
            if {$name in $ignore} {continue}
            if {[uplevel $scope [list array exists $name]]} {
                set contents {}
                foreach key [lsort [uplevel $scope [list array names $name]]] {
                    lappend contents $key [uplevel $scope [list set ${name}($key)]]
                }
                dict set found $name [list array $contents]
            } elseif {[uplevel $scope [list info exists $name]]} {
                dict set found $name [list scalar [uplevel $scope [list set $name]]]
            }
        }
        return $found
    }

    proc ::isolation::same_variables {label old new} {
        set changes {}
        foreach name [lsort -unique [concat [dict keys $old] [dict keys $new]]] {
            if {![dict exists $old $name]} {
                lappend changes [list created $name]
            } elseif {![dict exists $new $name]} {
                lappend changes [list removed $name]
            } elseif {[dict get $old $name] ne [dict get $new $name]} {
                lappend changes [list changed $name]
            }
        }
        if {$changes ne {}} {error "$label variables: $changes"}
    }

    proc ::isolation::assert {condition description} {
        if {![uplevel 1 [list expr $condition]]} {error $description}
    }

    proc ::isolation::private_tables {} {
        assert {[lrange $::vhdl_index::lexer::labels 0 8] eq
            {eof identifier extended_identifier number string bit_string character invalid unsupported}} "Initial token IDs differ"
        foreach standard {1993 2002 2008} {
            assert {[dict get $::vhdl_index::lexer::tables($standard) entity] ==
                [dict get $::vhdl_index::lexer::symbols entity]} "Edition table lacks entity"
        }
        assert {![dict exists $::vhdl_index::lexer::tables(1993) context] &&
            [dict exists $::vhdl_index::lexer::tables(2008) context]} "Edition-specific context token differs"
        set starters {}
        foreach token $::vhdl_index::parser::sequentialStarters {
            lappend starters [::vhdl_index::lexer::name $token]
        }
        assert {$starters eq {assert report wait return next exit if case loop while with postponed}} "Sequential membership differs"
        assert {[dict exists $::vhdl_index::regions::ownerCapabilities root object_declarations] &&
            ![dict exists $::vhdl_index::regions::ownerCapabilities root entity_interfaces] &&
            [dict exists $::vhdl_index::regions::sequentialCapabilities wait_statements] &&
            [dict exists $::vhdl_index::regions::concurrentCapabilities process_headers]} "Coverage membership differs"
        foreach temporary {
            ::vhdl_index::lexer::table ::vhdl_index::lexer::lexemes ::vhdl_index::lexer::edition
            ::vhdl_index::parser::word ::vhdl_index::regions::kind
            ::vhdl_index::regions::capability ::vhdl_index::regions::capabilities
            ::vhdl_index::vhdlIndexModule
        } {
            assert {[info vars $temporary] eq {}} "Startup left private temporary $temporary"
        }
    }

    proc ::isolation::stable {value} {
        assert {[regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get $value meta parsed_at]]} "Invalid parsed_at"
        dict unset value meta parsed_at
        return $value
    }

    proc ::isolation::run {root activity shape} {
        set modules [file join $root experimental vhdl]
        # This fixture predates the correction and has an exact legacy dictionary.
        set fixture [file join $root test experimental fixtures compatibility inline_register.vhd.fixture]
        set hasInlineFixture [file isfile $fixture]
        if {!$hasInlineFixture} {
            set fixture [file join $root test experimental fixtures compatibility identical_occurrences.vhd.fixture]
        }
        lappend ::auto_path $root
        package require -exact aurig::core 0.2.0
        assert {[info commands ::vhdl_index::analyze_file] eq {}} "Production package loaded the frontend"
        set legacy ::aurig::core::analyze::vhdlscan
        set original [stable [$legacy -in $fixture]]
        if {$activity in {disabled route}} {
            source [file join $modules compatibility_route.tcl]
            assert {[info commands ::vhdl_index::analyze_file] eq {}} "Route script loaded the frontend"
        }
        if {$activity in {bounded payload payload-after-bounded}} {
            source [file join $modules frontend.tcl]
            if {$activity eq "payload-after-bounded"} {
                source [file join $modules bounded.tcl]
            } else {
                assert {[info commands ::vhdl_index::bounded::parse] eq {}} "Frontend loaded bounded grammar"
            }
        }
        variable changes {}
        if {$shape ne "local-only"} {sentinels #0 $shape}
        sentinels 1 $shape
        # Detect environment mutations without reading environment values.
        trace add variable ::env {write unset} ::isolation::record_write
        # Tcl maintains its own global error state.
        set globalIgnore {env errorCode errorInfo}
        set localIgnore {beforeGlobals beforeLocals output diagnostic}
        set beforeGlobals [variables #0 globals $globalIgnore]
        set beforeLocals [variables 1 locals $localIgnore]
        switch -- $activity {
            global-source {uplevel #0 [list source [file join $modules frontend.tcl]]}
            procedure-source {source [file join $modules frontend.tcl]}
            bounded {uplevel #0 [list source [file join $modules bounded.tcl]]}
            payload {source [file join $modules payload.tcl]}
            payload-after-bounded {uplevel #0 [list source [file join $modules payload.tcl]]}
            production-only {set output [$legacy -in $fixture]}
            disabled {set output [::vhdl_index::compatibility::scan $legacy 0 2008 diagnostic -in $fixture]}
            route {set output [::vhdl_index::compatibility::scan $legacy 1 2008 diagnostic -in $fixture]}
        }
        same_variables global $beforeGlobals [variables #0 globals $globalIgnore]
        same_variables procedure $beforeLocals [variables 1 locals $localIgnore]
        if {$activity in {route disabled production-only}} {
            assert {[stable $output] eq $original} "Scanner dictionary differs"
        }
        switch -- $activity {
            disabled {
                assert {$diagnostic eq {route legacy eligible 0 reason disabled}} "Disabled route disposition differs"
            }
            route {
                assert {[dict get $diagnostic route] eq "experimental"} "Cold route did not admit fixture"
                assert {([info commands ::vhdl_index::bounded::parse] ne {}) == $hasInlineFixture &&
                    [info commands ::vhdl_index::payload::validate] eq {}} "Cold route dependency set differs"
                set output [::vhdl_index::compatibility::scan $legacy 1 2008 diagnostic -in $fixture]
                assert {[dict get $diagnostic route] eq "experimental" && [stable $output] eq $original} "Warm route differs"
                same_variables global-warm $beforeGlobals [variables #0 globals $globalIgnore]
                same_variables procedure-warm $beforeLocals [variables 1 locals $localIgnore]
            }
            bounded {
                assert {[info commands ::vhdl_index::bounded::parse] ne {} &&
                    [info commands ::vhdl_index::payload::validate] eq {}} "Bounded dependency set differs"
            }
            payload - payload-after-bounded {
                assert {[info commands ::vhdl_index::bounded::parse] ne {} &&
                    [info commands ::vhdl_index::payload::validate] ne {}} "Payload dependencies missing"
            }
        }
        if {$activity in {disabled production-only}} {
            assert {[info commands ::vhdl_index::analyze_file] eq {}} "Disabled or production request loaded the frontend"
        } else {
            private_tables
        }
        assert {[stable [$legacy -in $fixture]] eq $original} "Production package behavior changed"
        assert {$changes eq {}} "A caller sentinel was written or unset: $changes"
        return [list $activity $shape]
    }
}

set failures 0
set total 0
foreach activity {route global-source procedure-source bounded payload payload-after-bounded disabled production-only} {
    foreach shape {scalar edition-array array mixed region-array local-only clean} {
        incr total
        set child [interp create]
        interp eval $child $harness
        set failed [catch {interp eval $child [list ::isolation::run $core $activity $shape]} result]
        interp delete $child
        if {$failed} {
            incr failures
            puts [list FAIL $activity $shape $result]
        } else {
            puts [list PASS {*}$result]
        }
    }
}
if {$failures} {error "$failures of $total initialization cases failed"}
puts [list INITIALIZATION-ISOLATION-PASS [info patchlevel] $total]
