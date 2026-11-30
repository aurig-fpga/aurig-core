# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
lappend auto_path $core
package require -exact aurig::core 0.2.0
source [file join $core experimental vhdl compatibility_route.tcl]
set scratch [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
file mkdir $scratch

proc check {label actual expected} {
    if {$actual ne $expected} {error "$label expected <$expected>, observed <$actual>"}
}
proc fixture {label contents} {
    set file [file join $::scratch $label.vhd.fixture]
    set io [open $file wb]
    puts $io $contents
    close $io
    return $file
}
proc scan {path {route experimental} {reason {}}} {
    set old ::aurig::core::analyze::vhdlscan
    set a [catch {$old -in $path} baseline bo]
    set b [catch {::vhdl_index::compatibility::scan $old 1 2008 diagnostic -in $path} active ao]
    check $path/route [dict get $diagnostic route] $route
    if {$reason ne {}} {
        if {[string first $reason [dict get $diagnostic reasons]] < 0} {error [list $path $diagnostic]}
    }
    check $path/result-code $b $a
    if {$a} {
        check $path/code [dict get $ao -errorcode] [dict get $bo -errorcode]
    } else {
        foreach var {active baseline} {
            if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get [set $var] meta parsed_at]]} {
                error "Invalid parsed_at in $var"
            }
            dict unset $var meta parsed_at
        }
    }
    check $path/result $active $baseline
    return $active
}

set path [fixture arch-empty {entity e is end entity;
architecture rtl of E is
begin
end architecture rtl;}]
set result [scan $path]
check empty [dict get $result architectures] [list [dict create name rtl entity E file $path line 2 \
    decl_section {architecture rtl of E is} body_section "begin\nend architecture rtl;" \
    declarations {} processes {} instantiations {} assignments {} generates {}]]
