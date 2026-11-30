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
proc lmap_test {items key} {
    set values {}
    foreach item $items {lappend values [dict get $item $key]}
    return $values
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

set path [fixture arch-declarations {library ieee;
use ieee.std_logic_1164.all;
entity e is end entity;

library work;
use work.pkg.all;
-- Architecture prose
architecture RTL of E is -- unit note
  -- width text
  constant WIDTH, HEIGHT : natural := (2 + 2); -- retained
  signal DATA_A, DATA_B : std_logic_vector(WIDTH-1 downto 0) := X"00";

  type State is (Idle,
    Run, ')', ',');
  subtype Bits is natural range 0 to WIDTH-1;
  type Array_Type is array (natural range <>) of bit;
  signal
    Late : Bits;
begin
  -- empty
end RTL;}]
set result [scan $path]
set arch [lindex [dict get $result architectures] 0]
check ordered-context [lmap_test [dict get $result libraries] name] {ieee work}
check arch-context-line [dict get [lindex [dict get $result uses] 1] line] 6
check declaration-order [lmap_test [dict get $arch declarations] name]     {DATA_A DATA_B Late WIDTH HEIGHT State Bits Array_Type}
set decls [dict get $arch declarations]
check declarations [lmap_test $decls line] {11 11 18 10 10 13 15 16}
check grouped-init [dict get [lindex [dict get [lindex $decls 1] args] 0] init] {X"00"}
check declared-vector [dict get [lindex [dict get [lindex $decls 1] args] 0] type] {std_logic_vector(WIDTH-1 downto 0)}
check empty-init [dict get [lindex [dict get [lindex $decls 2] args] 0] init] {}
check comment [dict get [lindex $decls 3] comment] "width text\nretained"
check enum [lmap_test [dict get [lindex $decls 5] literals] line] {13 14 14 14}
check enum-punctuation [lmap_test [dict get [lindex $decls 5] literals] name] {Idle Run ')' ','}
check subtype-args [dict get [lindex $decls 6] args] {{} {}}
check array-kind [dict get [lindex $decls 7] subtype_kind] array
check no-unit-comment [dict exists $arch comment] 0
check body [dict get $arch body_section] "begin\n\nend RTL;"
check decl-section [dict get $arch decl_section] {architecture RTL of E is

constant WIDTH, HEIGHT : natural := (2 + 2);
signal DATA_A, DATA_B : std_logic_vector(WIDTH-1 downto 0) := X"00";

type State is (Idle,
Run, ')', ',');
subtype Bits is natural range 0 to WIDTH-1;
type Array_Type is array (natural range <>) of bit;
signal
Late : Bits;}
