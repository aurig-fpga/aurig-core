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
    if {$actual ne $expected} {error [list $label expected $expected observed $actual]}
}

proc fixture {name declarations {body {}}} {
    set path [file join $::scratch $name.vhd.fixture]
    set out [open $path wb]
    puts $out "entity top is end entity;\narchitecture rtl of top is\n${declarations}\nbegin\n${body}\nend architecture;"
    close $out
    return $path
}

proc counted_legacy {args} {
    incr ::calls
    ::aurig::core::analyze::vhdlscan {*}$args
}

proc paired {path route {reason {}} {corrections {}}} {
    set a [catch {::aurig::core::analyze::vhdlscan -in $path} expected options]
    set ::calls 0
    set b [catch {::vhdl_index::compatibility::scan counted_legacy 1 2008 diagnostic -in $path} result revised]
    check [list $path status] $b $a
    check [list $path route [dict get $diagnostic route]] [dict get $diagnostic route] $route
    check [list $path calls] $::calls [expr {$route eq "legacy"}]
    if {$a} {
        check errorcode [dict get $revised -errorcode] [dict get $options -errorcode]
    } else {
        foreach var {expected result} {
            if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get [set $var] meta parsed_at]]} {
                error "Invalid parsed_at"
            }
            dict unset $var meta parsed_at
        }
    }
    set expected [::qualified_reconciliation::apply $expected $corrections]
    check $path $result $expected
    if {$reason ne {} && [string first $reason [dict get $diagnostic reasons]] < 0} {
        error [list $path expected-refusal $reason $diagnostic]
    }
    return [lindex [dict get $result architectures] 0]
}

proc assess {path {limits {}}} {
    set m [::vhdl_index::analyze_with_reader $path 2008 [::vhdl_index::limits $limits]]
    return [::vhdl_index::compatibility::proof::project $m $path 1]
}

proc field {proof path} {
    set id [lindex [dict get $proof fields architectures occurrences] 0]
    return [dict get $proof fields [concat [list architectures $id] $path]]
}

set decl {component Empty end component;
-- documented constant
constant N : natural := 2;
component GenericOnly generic (WIDTH, DEPTH : natural := 4); end component;
signal state : bit := '0'; -- state comment
component Child is
    generic (WIDTH : natural := N + 1);
    port (A, B : in bit_vector(WIDTH-1 downto 0); Q : out bit);
end component Child;
type states is (idle, busy);
component PortOnly port (d : in bit := '0'); end component;
subtype word_t is bit_vector(2 downto 0);}
set body {u1 : component Child generic map (WIDTH => 3) port map (A => data, B => data, Q => open);
u2 : Child generic map (3) port map (data, data, open);
u3 : entity work.Child port map (A => bit'( '1'), B => data, Q => open);}
set path [fixture neighbors $decl $body]
set result [paired $path experimental]
set declarations {}
foreach row [dict get $result declarations] {
    lappend declarations [list [dict get $row kind] [dict get $row name] [dict get $row line]]
}
check category-order $declarations {{signal state 7} {constant N 5} {type states 12} {subtype word_t 14}}
check signal-comment [dict get [lindex [dict get $result declarations] 0] comment] {state comment}
check constant-comment [dict get [lindex [dict get $result declarations] 1] comment] {documented constant}
check signal-args [dict get [lindex [dict get $result declarations] 0] args] {{type bit init '0'} {}}
check instance-count [llength [dict get $result instantiations]] 3
check positional-map [dict get [lindex [dict get $result instantiations] 1] ports_map] \
    {{pos 1 actual data} {pos 2 actual data} {pos 3 actual open}}
check named-map [dict get [lindex [dict get $result instantiations] 2] ports_map] \
    {{formal A actual {bit'( '1')}} {formal B actual data} {formal Q actual open}}
set model [::vhdl_index::analyze_with_reader $path 2008 [::vhdl_index::limits {}]]
set proof [::vhdl_index::compatibility::proof::project $model $path 1]
set syntax [field $proof component_syntax]
check native-inventory [dict get $syntax status] complete-nonempty
lassign [dict get $syntax occurrences] empty generic child port
check native-count [llength [dict get $syntax rows]] 4
check omitted-public-rows [dict get [field $proof component_compatibility] status] complete-empty
check omitted-identities [dict get [field $proof component_compatibility] occurrences] \
    [dict get $syntax occurrences]
foreach {id member names} [list $empty generics {} $empty ports {} $generic generics {WIDTH DEPTH} \
    $generic ports {} $child generics WIDTH $child ports {A B Q} $port generics {} $port ports d] {
    set coverage [field $proof [list components $id $member]]
    set observed {}
    foreach row [dict get $coverage rows] {lappend observed [dict get $row name]}
    check [list $member $id] $observed $names
    check [list omitted $id] [dict get [field $proof [list components $id public_declaration_rows]] rows] {}
}
set view [::vhdl_index::regions::view $model]
set childRegion [::vhdl_index::regions::region $view $child]
set owner [dict get $childRegion parent_id]
check component-owner-kind [dict get [::vhdl_index::regions::region $view $owner] kind] architecture
check component-span [string match {component Child is*end component Child;} \
    [::vhdl_index::slice [dict get $model snapshot] [dict get $childRegion span]]] 1
check limit [dict get [assess $path {tokens 16}] fields architectures status] unavailable

set delimiters {component Child generic (D : character := character'(';')); end component;
constant Exact : character := character'( ';');}
set a [paired [fixture safe-delimiters $delimiters] experimental]
check safe-semicolon [dict get [lindex [dict get [lindex [dict get $a declarations] 0] args] 0] init] \
    {character'( ';')}

foreach {name declarations statements why} {
    explicit-constant {component child generic (constant WIDTH : natural := 4); end component;} {} component-explicit-interface-class
    explicit-signal {component child port (signal D : in bit); end component;} {} component-explicit-interface-class
    protected-keyword {component child generic (TEXT : string := "signal phantom"); end component;} {} architecture-protected-text
    bad-default {component child generic (WIDTH : natural := 1 +); end component;} {} component-interfaces
    selected-type {component child port (D : in work.chip.bit_type); end component;} {} interface-type
    unsupported-generic {component child generic (type T); end component;} {} interface-form
    withdrawn {component bad generic (package P is new work.g generic map (1)); end component other;} {} owner-boundary
    unrelated-decl {component child end component;
attribute mark : string;} {} architecture-declaration-content
    nested {} {g : if EN generate component child end component; begin end generate;} component-legacy-omission
} {
    set path [fixture $name $declarations $statements]
    set result [paired $path legacy $why]
    if {$name in {explicit-constant explicit-signal}} {
        set row [lindex [dict get $result declarations] 0]
        check [list $name phantom-name] [dict get $row name] [expr {$name eq "explicit-signal" ? "D" : "WIDTH"}]
        set proof [assess $path]
        check [list $name native] [dict get [field $proof component_syntax] status] complete-nonempty
        check [list $name public] [dict get [field $proof component_compatibility] status] unproved
    }
}

set path [fixture neighbour-delimiter {component child end component;
constant Truncated : character := character'(';');}]
set old [::qualified_reconciliation::object architecture constant Truncated 4 {character'('}]
set new [::qualified_reconciliation::object architecture constant Truncated 4 {character'(';')}]
paired $path experimental {} [list [list {architectures 0 declarations 0} $old $new]]

set path [fixture process-delimiter {component child end component;} {p : process
    variable C : character := character'(';');
begin
    null;
end process;}]
set old [::qualified_reconciliation::object process variable C 6 {character'('}]
set new [::qualified_reconciliation::object process variable C 6 {character'(';')}]
paired $path experimental {} [list [list {architectures 0 processes 0 declarations 0} $old $new]]

set path [fixture qualified-ambiguity {component child port (A, B : in bit); end component;} {
u : Child port map (A => bit'('1'), B => d);}]
paired $path experimental {} [list [list {architectures 0 instantiations 0 ports_map} \
    {{formal A actual bit'('1'}} {{formal A actual bit'('1')} {formal B actual d}}]]

set cases 0
foreach component {
    {component Child end component;}
    {component Child generic (N : integer := 4); end component;}
    {component Child port (D : in bit; Q : out bit := '0'); end component Child;}
    {COMPONENT Child IS port (D, E : in bit_vector(3 downto 0)); END COMPONENT CHILD;}
} {
    foreach decls {
        {%s}
        {signal before_i : bit;
%s
constant after_i : bit := '0';}
        {constant before_i : bit := '0';
%s
signal after_i : bit;}
        {type phases is (a, b); %s signal middle_i : bit;}
    } {
        foreach body {{ } {u : component Child;} {u : Child port map (D => d, Q => open);}
            {u : entity work.Child generic map (N => F(2, 3)) port map (D => d);}} {
            paired [fixture matrix [format $decls $component] $body] experimental
            incr cases
        }
    }
}
check matrix-count $cases 64
puts [list COMPONENT-OMISSION-PASS [info patchlevel] $cases]
