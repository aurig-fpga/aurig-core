# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
lappend auto_path $core
package require -exact aurig::core 0.2.0
source [file join $core experimental vhdl compatibility_route.tcl]
source [file join [file dirname [info script]] support qualified_reconciliation.tcl]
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
proc scan {path {route experimental} {reason {}} {corrections {}}} {
    set old ::aurig::core::analyze::vhdlscan
    set a [catch {$old -in $path} baseline bo]
    set b [catch {::vhdl_index::compatibility::scan $old 1 2008 diagnostic -in $path} active ao]
    if {[dict get $diagnostic route] ne $route} {puts stderr [list OBSERVED $diagnostic]}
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
    set baseline [::qualified_reconciliation::apply $baseline $corrections]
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

set path [fixture qualified-semicolon {entity e is end entity;
architecture rtl of e is
    signal before_c : character := ';';
    constant C, D : character := character'(';');
    signal after_c : character := character'( ';');
begin
end architecture;}]
set deltas {}
foreach index {2 3} name {C D} {
    set old [::qualified_reconciliation::object architecture constant $name 4 {character'('}]
    set new [::qualified_reconciliation::object architecture constant $name 4 {character'(';')}]
    lappend deltas [list [list architectures 0 declarations $index] $old $new]
}
set arch [lindex [dict get [scan $path experimental {} $deltas] architectures] 0]
set members [dict get $arch declarations]
check grouped-corrected-names [lmap_test $members name] {before_c after_c C D}
check grouped-qualified-init [dict get [lindex [dict get [lindex $members 2] args] 0] init] {character'(';')}

set path [fixture nested-qualified-semicolon {entity e is end entity;
architecture rtl of e is
    constant C : character := f(character'(';'), 2);
begin
end architecture;}]
set arch [lindex [dict get [scan $path] architectures] 0]
check nested-qualified-init [dict get [lindex [dict get [lindex [dict get $arch declarations] 0] args] 0] init] \
    {f(character'(';'), 2)}

set path [fixture repeated-qualification {entity e is end entity;
architecture rtl of e is
    constant C : character := f(character'('a'), character'(';'));
begin
end architecture;}]
set old [::qualified_reconciliation::object architecture constant C 3 {f(character'('a'), character'('}]
set new [::qualified_reconciliation::object architecture constant C 3 {f(character'('a'), character'(';'))}]
scan $path experimental {} [list [list {architectures 0 declarations 0} $old $new]]

set fixtures [file join $core test experimental fixtures compatibility]
set supported [file join $fixtures combinational.vhd.fixture]
set result [scan $supported]
set arch [lindex [dict get $result architectures] 0]
check associated-name [dict get $arch entity] SELECTOR
check body-text [dict get $arch body_section] {begin

MIXED_SIGNAL <= (a_i and select_i) or (b_i and not select_i);
result_o <= MIXED_SIGNAL and FIXED_VALUE;
end rtl;}
check assignment-placeholder [dict get $arch assignments] {}
check blocks-absent [dict exists $arch blocks] 0

proc project {path {limits {}}} {
    set model [::vhdl_index::analyze_with_reader $path 2008 [::vhdl_index::limits $limits]]
    return [::vhdl_index::compatibility::proof::project $model $path 1]
}
proc field {assessment name} {
    set owner [lindex [dict get $assessment fields architectures occurrences] 0]
    return [dict get $assessment fields [list architectures $owner $name]]
}
set assessment [project $supported]
check public-assignment-proof [dict get [field $assessment assignments] status] complete-empty
check native-assignment-proof [dict get [field $assessment assignment_syntax] status] complete-nonempty
check exact-assignment [dict get [field $assessment assignment_syntax] rows] [list \
    {lhs MIXED_SIGNAL rhs {(a_i and select_i) or (b_i and not select_i)} line 24} \
    {lhs result_o rhs {MIXED_SIGNAL and FIXED_VALUE} line 25}]
set path [file join $scratch arch-empty.vhd.fixture]
set assessment [project $path]
check no-concurrent-statements [dict get [field $assessment assignment_syntax] status] complete-empty
check no-process-inventory [dict get [field $assessment processes] status] complete-empty
check incomplete-tape [dict get [project $supported {tokens 16}] fields architectures status] unavailable
set deferred [file join $fixtures wait_process.vhd.fixture]
scan $deferred legacy process-wait
set assessment [project $deferred]
check deferred-process-proof [dict get $assessment fields architectures status] unsupported
check deferred-no-comment-projection [dict exists $assessment timings comment_inventory_us] 0

foreach {label body reason} {
    one-line {architecture rtl of e is begin x <= '1'; end rtl;} {}
    multiline {architecture
  rtl
  of E is
  constant COUNT : natural :=
    2 + 4;
begin
  x <=
    (y and z);
end architecture RTL;} {}
    enum {architecture rtl of e is
  type t is (Idle, ')');
  type limits is range 1 to 10;
  type data is array (0 to 3) of bit;
begin end rtl;} {}
    ordinary-literal {architecture rtl of e is
  constant Msg : string := "data -- keep ""quoted""";
begin end rtl;} {}
    wrong-target {architecture rtl of other is begin end rtl;} architecture-association
    wrong-end {architecture rtl of e is begin end architecture other;} owner-boundary
    architecture-context {context work.other;
architecture rtl of e is begin end rtl;} context-reference
    extra-terminator-gap {architecture rtl of e is
begin
end architecture rtl   ;} architecture-sections
    protected-shadow {architecture rtl of e is
  constant Msg : string := "process begin end";
begin end rtl;} architecture-protected-text
    component {architecture rtl of e is
  component child is end component;
begin end rtl;} {}
    subprogram {architecture rtl of e is
  function f return bit;
begin end rtl;} architecture-declaration-content
    instantiation {architecture rtl of e is
begin
  U : configuration work.child;
end rtl;} instance-header
    generate {architecture rtl of e is
begin
  g : case sel generate
     when others =>
  end generate;
end rtl;} architecture-generate-alternatives
    block {architecture rtl of e is
begin
  b : block (true) is
  begin
  end block;
end rtl;} architecture-block-header
    conditional {architecture rtl of e is begin d <= a when c else b; end rtl;} architecture-assignment-form
    selected {architecture rtl of e is begin with s select d <= a when '0', b when others; end rtl;} architecture-assignment-form
    delayed {architecture rtl of e is begin d <= a after 1 ns; end rtl;} architecture-assignment-form
    labelled {architecture rtl of e is begin l : d <= a; end rtl;} architecture-assignment-form
    postponed {architecture rtl of e is begin postponed d <= a; end rtl;} architecture-assignment-form
    missing-semicolon {architecture rtl of e is
begin
  d <= a
end rtl;} architecture-concurrent_signal_assignments
} {
    set path [fixture $label "entity e is end entity;\n$body"]
    if {$reason eq {}} {
        scan $path
    } else {
        set output [scan $path legacy $reason]
        puts [list FALLBACK $label $reason]
    }
}
set saved [pwd]
cd $scratch
set result [scan ./arch-empty.vhd.fixture]
cd $saved
check incoming-path [dict get [lindex [dict get $result architectures] 0] file] ./arch-empty.vhd.fixture
check normalized-path [dict get $result meta file] [file normalize [file join $scratch arch-empty.vhd.fixture]]

set count 0
foreach ending {{end rtl;} {end architecture RTL;} {end;}} {
    foreach polarity {inverted passthrough} {
        foreach label {signal constant} {
            foreach names {{A} {A, B}} {
                foreach layout {same next} {
                    foreach note {{} {-- item description}} {
                        set decl "${label} $names : bit := '0';"
                        if {$layout eq "same"} {
                            set initial "architecture rtl of E is $decl $note"
                            set line 2
                        } else {
                            set initial "architecture rtl of E is\n  $decl $note"
                            set line 3
                        }
                        set expression [expr {$polarity eq "inverted" ? "not A" : "A"}]
                        set result [scan [fixture combination "entity e is end entity;\n$initial\nbegin\n  q <= $expression;\n$ending"]]
                        set decls [dict get [lindex [dict get $result architectures] 0] declarations]
                        check combination-line [lmap_test $decls line] [lrepeat [llength [split $names ,]] $line]
                        check combination-name [lmap_test $decls name] [split [string map {" " {}} $names] ,]
                        incr count
                    }
                }
            }
        }
    }
}
check generated-count $count 96
puts [list ARCHITECTURE-COMPATIBILITY-PASS [info patchlevel] $count]
