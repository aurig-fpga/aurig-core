# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

# Sourced by package_compatibility.tcl after the base package controls.
proc parity_error {name text} {
    set path [fixture $name $text]
    set options [list -in missing -unused {two words} -in $path -verbosity 0 -lint false]
    set oldCode [catch {::aurig::core::analyze::vhdlscan {*}$options} old oldOptions]
    check [list legacy-status $name] $oldCode 1
    check [list legacy-error $name] [dict get $oldOptions -errorcode] {AURIG CORE PARSE PARSE_INTERNAL}
    check [list legacy-message $name] [string match {*can't read "res": no such variable} $old] 1

    set ::calls {}
    set code [catch {::vhdl_index::compatibility::scan counted 1 2008 audit {*}$options} result resultOptions]
    check [list compact-body-route $name] [dict get $audit route] legacy
    check [list compact-body-calls $name] $::calls [list $options]
    check [list compact-body-status $name] $code $oldCode
    check [list compact-body-result $name] $result $old
    foreach option {-code -level -errorcode} {
        check [list error-option $name $option] [dict get $resultOptions $option] [dict get $oldOptions $option]
    }
    # The invocation frames differ. Compare the original scanner frames.
    set boundary [string first "
    (procedure \"::aurig::core::analyze::vhdlscan\"" [dict get $oldOptions -errorinfo]]
    check [list error-origin $name] [expr {$boundary >= 0}] 1
    check [list error-info $name] [string range [dict get $resultOptions -errorinfo] 0 $boundary] \
        [string range [dict get $oldOptions -errorinfo] 0 $boundary]
    if {[dict exists $oldOptions -errorstack]} {
        set origin [lrange [dict get $oldOptions -errorstack] 0 7]
        check [list error-stack $name] [lrange [dict get $resultOptions -errorstack] 0 7] $origin
    }
}

set failures {}
set compactPrefix "package Pkg is constant Pin : integer; end package;\n"
set interleaved "entity Top is end entity;\n${compactPrefix}architecture Rtl of Top is begin end architecture;\n"
foreach {name input} [list \
    compact-named "${compactPrefix}package body Pkg is constant Pin : integer := 1; end package body Pkg;" \
    compact-unnamed "${compactPrefix}package body Pkg is constant Pin : integer := 1; end package body;" \
    compact-mixed "${interleaved}package body Pkg is constant Pin : integer := 1; end package body;" \
    compact-padding "${compactPrefix}package body Pkg is\t  constant Pin : integer := 1;\t end package body;  " \
    compact-comment "${compactPrefix}package body Pkg is -- preceding comment\n\nconstant Pin : integer := 1; end package body; -- closing comment"] {
    if {[catch {parity_error $name $input} issue]} {
        lappend failures $issue
    }
}

qualify compact-empty "package Empty is end package;\npackage body Empty is   end package body Empty;"
qualify compact-only-trivia "package Empty is end package;\npackage body Empty is -- only a comment\n\t   end package body;"
qualify body-multiline-control "${compactPrefix}package body Pkg is\nconstant Pin : integer := 1; -- completion\nend package body;"
qualify body-newline-control "${compactPrefix}package body Pkg is constant Pin : integer := 1;\n-- retained line\nend package body;"

set parameters {package Formal_Inventory is
    function Readback return integer;
    function Sibling(Flag : bit) return integer;
    procedure Inspect(Left, Right : integer;
         -- single occurrence for the second group
         Enable : in bit;
         Count : natural);
end package;}
set valid [qualify formal-multiline $parameters]
set rows [dict get [lindex [dict get $valid packages] 0] declarations]
check absent-parameter-clause [dict get [lindex $rows 0] params] {}
check untouched-sibling [dict get [lindex $rows 1] params] {Flag : bit}
check grouped-and-multiline [dict get [lindex $rows 2] params] "Left, Right : integer;\n\nEnable : in bit;\nCount : natural"
# An empty formal inventory is legal for an absent list. A written () is
# malformed VHDL and must retain the legacy outcome.
qualify empty-parameter-list {package Empty_List is
    function Readback( -- empty
    ) return integer;
end package;} legacy

# Alter only one known signature's query result, leaving all other native
# evidence and sibling signatures intact.
rename ::vhdl_index::query::direct ::vhdl_index::query::before_parity_injection
proc ::vhdl_index::query::direct {view owner capability} {
    set result [before_parity_injection $view $owner $capability]
    if {$capability ne "formal_parameters" || [lindex $owner 1] ne "specification"} {return $result}

    set address [lrange $owner 1 end]
    set ownerRecord [lindex [dict get $view rows $address] 5]
    set source [dict get $view result snapshot]
    set name [::vhdl_index::slice $source [dict get $ownerRecord designator_span]]
    if {$name ni {Inspect Readback}} {return $result}
    if {($::injection eq "absent-withdrawn") != ($name eq "Readback")} {return $result}
    incr ::injected
    set rows [dict get $result rows]
    set first [lindex $rows 0]
    switch -- $::injection {
        missing-all {dict set result rows {}}
        missing-row {dict set result rows [lreplace $rows 1 1]}
        missing-key {dict unset result rows}
        wrong-owner {
            set package [dict get [::vhdl_index::regions::region $view $owner] parent_id]
            dict set first owner_occurrence_id $package
            dict set result rows [lreplace $rows 0 0 $first]
        }
        wrong-occurrence {
            dict set first occurrence_id [dict get [lindex $rows 1] occurrence_id]
            dict set result rows [lreplace $rows 0 0 $first]
        }
        duplicate {dict set result rows [linsert $rows 0 $first]}
        reordered {dict set result rows [lreverse $rows]}
        span {
            lassign [dict get $first span] start stop
            dict set first span [list $start [expr {$stop - 1}]]
            dict set result rows [lreplace $rows 0 0 $first]
        }
        malformed-row {
            dict set first status malformed
            dict set result rows [lreplace $rows 0 0 $first]
        }
        withdrawn - absent-withdrawn {
            dict set result availability withdrawn
            dict set result completeness unknown
            dict set result rows {}
        }
        contradictory {
            dict set result validation malformed
        }
        contradictory-evidence {
            dict set result evidence [list [dict create reason withdrawn]]
        }
    }
    return $result
}
foreach injection {missing-all missing-row missing-key wrong-owner wrong-occurrence duplicate reordered span
        malformed-row withdrawn absent-withdrawn contradictory contradictory-evidence} {
    set injected 0
    if {[catch {
        qualify formal-$injection $parameters legacy
        check [list reached $injection] $injected 1
    } issue]} {
        lappend failures $issue
    }
}
rename ::vhdl_index::query::direct {}
rename ::vhdl_index::query::before_parity_injection ::vhdl_index::query::direct
qualify formal-restored $parameters

if {$failures ne {}} {error [list PACKAGE-PARITY-FAIL {*}$failures]}
puts [list PACKAGE-PARITY-PASS [info patchlevel]]
