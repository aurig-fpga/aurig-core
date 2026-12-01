# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
lappend auto_path $core
package require -exact aurig::core 0.2.0
source [file join $core experimental vhdl compatibility_route.tcl]
source [file join [file dirname [info script]] support qualified_reconciliation.tcl]
set scratch [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
file mkdir $scratch

proc same {name actual expected} {
    if {$actual ne $expected} {error [list $name expected $expected observed $actual]}
}
proc fixture {label declarative body {closing {end rtl;}}} {
    set path [file join $::scratch $label.vhd.fixture]
    set file [open $path wb]
    puts $file "entity e is end entity;\narchitecture rtl of e is\n$declarative\nbegin\n$body\n$closing"
    close $file
    return $path
}
proc legacy {args} {
    incr ::invocations
    ::aurig::core::analyze::vhdlscan {*}$args
}
proc paired {path expected {reason {}} {restoredBlockInstance {}} {corrections {}}} {
    set a [catch {::aurig::core::analyze::vhdlscan -in $path} original options]
    set ::invocations 0
    set b [catch {::vhdl_index::compatibility::scan legacy 1 2008 diagnostic -in $path} result revised]
    same [list $path route $diagnostic] [dict get $diagnostic route] $expected
    same calls $::invocations [expr {$expected eq "legacy"}]
    same status $b $a
    if {$a} {
        same errorcode [dict get $revised -errorcode] [dict get $options -errorcode]
    } else {
        foreach var {original result} {
            if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get [set $var] meta parsed_at]]} {
                error "Invalid parsed_at"
            }
            dict unset $var meta parsed_at
        }
    }
    if {$restoredBlockInstance ne {}} {
        set arch [lindex [dict get $original architectures] 0]
        same lost-block-instance [dict get $arch instantiations] {}
        dict set arch instantiations [list $restoredBlockInstance]
        dict set original architectures [list $arch]
    }
    set original [::qualified_reconciliation::apply $original $corrections]
    same $path $result $original
    if {$reason ne {} && [string first $reason [dict get $diagnostic reasons]] < 0} {
        error [list expected-refusal $reason $diagnostic]
    }
    return $result
}
proc assess {path {limits {}}} {
    set m [::vhdl_index::analyze_with_reader $path 2008 [::vhdl_index::limits $limits]]
    ::vhdl_index::compatibility::proof::project $m $path 1
}
proc archfield {proof field} {
    set aid [lindex [dict get $proof fields architectures occurrences] 0]
    return [dict get $proof fields [linsert $field 0 architectures $aid]]
}
proc instances {r} {
    return [dict get [lindex [dict get $r architectures] 0] instantiations]
}

set p [fixture direct {} {-- first label comment
First : entity Work.Child(RTL);
Second :
 entity work.Child
 generic map (2, N => f(3, 4), INIT => (others => '0'))
 port map (A => data(7 downto 4), B => "x,y", Q => OPEN);}]
set result [paired $p experimental]
set first {label First entity Work.Child component {} architecture RTL generics_map {} ports_map {} line 6 comment {first label comment}}
set second {label Second entity work.Child component {} architecture {} generics_map {{pos 1 value 2} {name N value {f(3, 4)}} {name INIT value {(others => '0')}}} ports_map {{formal A actual {data(7 downto 4)}} {formal B actual {"x,y"}} {formal Q actual OPEN}} line 7}
same instance-shape [instances $result] [list $first $second]
set proof [assess $p]
same component-empty [dict get [archfield $proof component_syntax] status] complete-empty
same instances-proved [dict get [archfield $proof instantiations] status] complete-nonempty
lassign [dict get [archfield $proof instantiations] occurrences] f s
same absent-generic [dict get [archfield $proof [list instantiations $f generics_map]] status] complete-empty
same present-port [dict get [archfield $proof [list instantiations $s ports_map]] rows] [dict get $second ports_map]
set limited [assess $p {tokens 16}]
same unavailable [dict get $limited fields architectures status] unavailable

set p [fixture component-forms {} {A : component Child; -- trailing
B : Child port map ('0', Q => q);
C : component Child generic map (N => 10);
D : entity work.Child generic map (N => 2);}]
set first {label A entity {} component Child architecture {} generics_map {} ports_map {} line 5 comment trailing}
set second {label B entity {} component Child architecture {} generics_map {} ports_map {{pos 1 actual '0'} {formal Q actual q}} line 6}
set third {label C entity {} component Child architecture {} generics_map {{name N value 10}} ports_map {} line 7}
set fourth {label D entity work.Child component {} architecture {} generics_map {{name N value 2}} ports_map {} line 8}
same component-instances [instances [paired $p experimental]] [list $first $second $third $fourth]

set p [fixture components {component Empty end component;
component Child is
    generic (WIDTH, DEPTH : natural := 4);
    port (A, B : in bit_vector(3 downto 0); Q : out bit);
end component Child;} {}]
set r [paired $p experimental]
same component-row-omission [dict get [lindex [dict get $r architectures] 0] declarations] {}
set assessed [assess $p]
set components [archfield $assessed component_syntax]
same component-evidence [dict get $components status] complete-nonempty
lassign [dict get $components occurrences] empty child
same empty-component-ports [dict get [archfield $assessed [list components $empty ports]] status] complete-empty
foreach {field names} {generics {WIDTH DEPTH} ports {A B Q}} {
    set members [dict get [archfield $assessed [list components $child $field]] rows]
    set observed {}
    foreach member $members {lappend observed [dict get $member name]}
    same $field $observed $names
}
set p [fixture local-block {} {b: block is begin u: entity work.Child; end block;}]
paired $p experimental {} {label u entity work.Child component {} architecture {} generics_map {} ports_map {} line 5}
set fixtures [file join $core test experimental fixtures compatibility]
paired [file join $fixtures flat_child.vhd.fixture] experimental
set r [paired [file join $fixtures flat_parent.vhd.fixture] experimental]
same mixed-instance-count [llength [instances $r]] 3
same mixed-process-count [llength [dict get [lindex [dict get $r architectures] 0] processes]] 1

foreach {label declaration body reason} {
    explicit-config {} {u: configuration work.bound_unit;} instance-header
    bare-name {} {u: Child;} architecture-instantiations
    call {} {advance(x);} architecture-concurrent_procedure_calls
    generic-only-implicit {} {u: Child generic map (N => 4);} instance-component-spelling
    uppercase {} {u: ENTITY Work.Child port map (I => d);} instance-entity-spelling
    spaced-name {} {u: entity Work . Child port map (I => d);} instance-entity-spelling
    empty-map {} {u: entity work.Child port map ();} architecture-instance-maps
    bad-map {} {u: entity work.Child port map (A => , B => x);} architecture-instance-maps
    inertial {} {u: entity work.Child port map (A => inertial x);} instance-actual-form
    composite-formal {} {u: entity work.Child port map (A(0) => x);} instance-formal-shape
    duplicate-formal {} {u: entity work.Child port map (A => x, A => y);} instance-formal-shape
    positional-arrow {} {u: entity work.Child generic map ((others => '0'));} instance-positional-arrow
    quote-parens {} {u: entity work.Child port map (A => '(');} instance-literal-delimiter
    generic-shadow {} {u: entity work.Child port map (A => "generic map (x)");} instance-literal-delimiter
    process-neighbour {} {p: process
constant A : string := "(";
begin null;
end process;
u: entity work.Child port map (I => d);
r: process
constant A : string := ")";
begin null;
end process;} instance-literal-delimiter
    instance-process-shadow {} {mock_process : entity work.Child;
p : process begin null; end process;} architecture-process-shadow
    lost-component {component Bad generic (package P is new work.g generic map (1)); end component Other;} {safe: entity work.Child port map (A => x);} owner-boundary
    local-generate {} {g: case sel generate when others => u: entity work.Child; end generate;} architecture-generate-alternatives
} {
    paired [fixture $label $declaration $body] legacy $reason
    puts [list REFUSAL $label $reason]
}

# The production association helpers mistake the adjacent qualification
# apostrophe, opening parenthesis and literal opener for a character token.
foreach {name body map previous corrected} {
    qualified-character {u: entity work.Child port map (A => bit'('1'), B => x);}
        ports_map {{formal A actual bit'('1'}} {{formal A actual bit'('1')} {formal B actual x}}
    nested-qualified {u: entity work.Child port map (A => f(bit'('1'),x), B => x);}
        ports_map {{pos 1 actual x} {formal A actual f(bit'('1')}} {{formal A actual f(bit'('1'),x)} {formal B actual x}}
    qualified-final {u: component Child generic map (N => 0, M => character'('A'));}
        generics_map {{name N value 0} {name M value character'('A'}} {{name N value 0} {name M value character'('A')}}
} {
    set delta [list [list [list architectures 0 instantiations 0 $map] $previous $corrected]]
    paired [fixture $name {} $body] experimental {} {} $delta
    puts [list CORRECTED $name RC3DC-A]
}

foreach {name actual} {
    qualified-spaced {bit'( '1')}
    qualified-mark-spaced {bit' ('1')}
    qualified-parenthesized {bit'(('1'))}
    qualified-comment {bit'( -- intervening comment
'1')}
    qualified-ordinary {std_logic_vector'("00")}
} {
    set r [paired [fixture $name {} "u: entity work.Child port map (A => $actual, B => x);"] experimental]
    same $name [llength [dict get [lindex [instances $r] 0] ports_map]] 2
}

set matrix 0
foreach target {{entity Work.Child} {entity work.Child(RTL)} {component Child} Child} {
    foreach label {U0 check_i U_B} {
        foreach generic {{} {generic map (1, T => "a,b")} {generic map (A => f(1,2))}} {
            foreach port {{port map (a,b)} {port map (D => f(a,b), Q => open)} {port map ('0', Q => d(0))}} {
                foreach glue {" " "\n    "} {
                    set input [fixture matrix {} "$label :$glue$target$glue$generic$glue$port;"]
                    same occurrence-count [llength [instances [paired $input experimental]]] 1
                    incr matrix
                }
            }
        }
    }
}
same matrix-size $matrix 216
puts [list INSTANCE-COMPATIBILITY-PASS [info patchlevel] $matrix]
