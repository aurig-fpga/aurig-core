# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
lappend auto_path $core
package require -exact aurig::core 0.2.0
source [file join $core experimental vhdl compatibility_route.tcl]
source [file join [file dirname [info script]] support qualified_reconciliation.tcl]
set scratch [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
file mkdir $scratch

proc equal {label actual expected} {
    if {$actual ne $expected} {error [list $label expected $expected observed $actual]}
}
proc fixture {name text} {
    set path [file join $::scratch $name.vhd.fixture]
    set file [open $path wb]
    puts $file "entity e is end entity;\narchitecture rtl of e is\nbegin\n$text\nend rtl;"
    close $file
    return $path
}
proc authoritative {route args} {
    incr ::legacyCalls
    return [::aurig::core::analyze::vhdlscan {*}$args]
}
proc compare {path route {reason {}} {edition 2008} {corrections {}}} {
    set a [catch {::aurig::core::analyze::vhdlscan -in $path} legacy legacyOptions]
    set ::legacyCalls 0
    set b [catch {::vhdl_index::compatibility::scan {authoritative scanner} 1 $edition diagnostic -in $path} active options]
    equal [list $path route $diagnostic] [dict get $diagnostic route] $route
    equal [list $path code] $b $a
    equal [list $path calls] $::legacyCalls [expr {$route eq "legacy"}]
    if {$reason ne {} && [string first $reason [dict get $diagnostic reasons]] < 0} {error [list $path $diagnostic]}
    if {!$a} {
        foreach var {legacy active} {
            if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get [set $var] meta parsed_at]]} {
                error "Invalid parsed_at"
            }
            dict unset $var meta parsed_at
        }
    } else {
        equal errorcode [dict get $options -errorcode] [dict get $legacyOptions -errorcode]
    }
    set legacy [::qualified_reconciliation::apply $legacy $corrections]
    equal $path $active $legacy
    return [dict get [lindex [dict get $active architectures] 0] processes]
}

set path [fixture siblings {-- first
Alpha : process (
    CLK, Data, CLK) is
    -- variable comment
    variable V,
      W : natural := 0;
    constant C : bit := '1'; -- constant comment
    -- type comment
    type T is (Low, High);
    subtype S is natural range 0 to 7;
begin
    -- inner comment
    if rising_edge(CLK) then
        V := V + 1;
        case V is
            when 0 | 1 => Q <= Data;
            when others =>
                for I in 0 to 3 loop
                    while V > 1 loop
                        V := V - 1;
                    end loop;
                end loop;
        end case;
    end if;
end process alpha;
process (ALL) begin
    null;
end process;
process begin end process;}]
set expectedBody {if rising_edge(CLK) then
V := V + 1;
case V is
when 0 | 1 => Q <= Data;
when others =>
for I in 0 to 3 loop
while V > 1 loop
V := V - 1;
end loop;
end loop;
end case;
end if;}
set expectedDecls [list \
    {kind variable name V type natural init 0 line 8} \
    {kind variable name W type natural init 0 line 8} \
    {kind constant name C type bit init '1' line 10} \
    {kind type name T line 12 subtype_kind enumerated literals {{name Low kind identifier line 12} {name High kind identifier line 12}} comment {type comment}} \
    {kind subtype name S line 13}]
equal siblings [compare $path experimental] [list \
    [dict create label Alpha sensitivity {CLK Data CLK} body $expectedBody classification clocked line 5 comment first declarations $expectedDecls] \
    {label {} sensitivity all body {null;} classification combinational line 29} \
    {label {} sensitivity {} body {} classification unknown line 32}]

foreach kind {constant variable} {
    set localPath [fixture qualified-$kind "p : process\n    $kind C : character := character'(';');\nbegin\n    null;\nend process;"]
    set old [::qualified_reconciliation::object process $kind C 5 {character'('}]
    set new [::qualified_reconciliation::object process $kind C 5 {character'(';')}]
    set deltas [list [list {architectures 0 processes 0 declarations 0} $old $new]]
    set locals [dict get [lindex [compare $localPath experimental {} 2008 $deltas] 0] declarations]
    equal qualified-local $locals [list $new]
}

proc proof {path {limits {}}} {
    set model [::vhdl_index::analyze_with_reader $path 2008 [::vhdl_index::limits $limits]]
    return [::vhdl_index::compatibility::proof::project $model $path 1]
}
set assessment [proof $path]
set fields [dict get $assessment fields]
set archId [lindex [dict get $fields architectures occurrences] 0]
set listField [list architectures $archId processes]
equal inventory [dict get $fields $listField status] complete-nonempty
lassign [dict get $fields $listField occurrences] first second third
equal empty-local [dict get $fields [concat $listField [list $third declarations]] status] complete-empty
equal empty-body [dict get $fields [concat $listField [list $third sequential_syntax]] status] complete-empty
equal nested-body [dict get $fields [concat $listField [list $first sequential_syntax]] status] complete-nonempty
equal no-arch-declarations [dict get $fields [list architectures $archId declarations] status] complete-empty
equal limited [dict get [proof $path {tokens 16}] fields architectures status] unavailable

set fixtures [file join $core test experimental fixtures compatibility]
set synchronous [compare [file join $fixtures synchronous_register.vhd.fixture] experimental]
equal synchronous-header [dict remove [lindex $synchronous 0] declarations body] \
    {label Capture sensitivity {clk_i rst_i} classification clocked line 17 comment {Clocked state update.}}
compare [file join $fixtures wait_process.vhd.fixture] legacy process-wait

foreach {name process reason} {
    postponed {p: postponed process (c) begin null; end postponed process p;} process-postponed
    sensitivity {process (x(2), y) begin null; end process;} process-sensitivity-name
    incomplete {process (a,) begin null; end process;} architecture-sensitivity_lists
    missing-payload {process (a) begin if a then x <= ; end if; end process;} process-sequential_signal_assignments
    bad-close {p: process begin null; end process wrong;} owner-boundary
    dynamic {process (a) begin with a select x <= '1' when '0', '0' when others; end process;} process-assignment-form
    local-deferred {p: process file foo : bit; begin null; end process;} architecture-declaration-content
    fabricated-instance {p: process
        constant tag : string := "port map (x)";
        begin null; end process;} process-legacy-instantiation-shadow
    process-shadow {resultprocess <= x;
        p: process (clk) begin null; end process;} architecture-process-shadow
    unresolved-block {b: block (true) is begin p: process begin null; end process; end block;} architecture-block-header
    unresolved-instance {u: configuration work.child;
        process begin null; end process;} instance-header
    unresolved-generate {g: case sel generate
        when others => process begin null; end process;
        end generate;} architecture-generate-alternatives
} {
    compare [fixture $name $process] legacy $reason
    puts [list FALLBACK $name $reason]
}

# A name suffix alone cannot create a legacy process under a named END.
equal preserved-suffix [compare [fixture suffix-ok {q <= data_process;}] experimental] {}
set quoted [file join $scratch quoted-map-without-process.vhd.fixture]
set fd [open $quoted wb]
puts $fd {entity e is end entity;
architecture rtl of e is
    constant Tag : string := "port map (x)";
begin
    q <= d;
end rtl;}
close $fd
equal preserved-quoted-map [compare $quoted experimental] {}
set bare [file join $scratch bare-end-shadow.vhd.fixture]
set fd [open $bare wb]
puts $fd {entity e is end entity;
architecture rtl of e is begin q <= data_process; end;}
close $fd
compare $bare legacy architecture-process-shadow

set assertions 0
foreach header {{process} {P: process} {P : process} "P\n:\nprocess"} {
    foreach sensitivity {{} {(a)} {(a, B, a)} {(aLl)}} {
        foreach decl {{} {is variable cnt : natural := 1;} {constant c : natural := 2;}} {
            foreach body {{} {null;} {q <= x;} {if x = y then q <= a; elsif a = b then q <= b; else null; end if;}} {
                set text "$header $sensitivity $decl begin $body end process;"
                set observed [compare [fixture generated $text] experimental]
                equal generated-count [llength $observed] 1
                incr assertions
            }
        }
    }
}
equal matrix-count $assertions 192
puts [list PROCESS-COMPATIBILITY-PASS [info patchlevel] $assertions]
