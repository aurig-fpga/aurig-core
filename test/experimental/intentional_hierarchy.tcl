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
proc fixture {name body {decl {}}} {
    set path [file join $::scratch $name.vhd.fixture]
    set out [open $path wb]
    set head "entity e is end entity;\narchitecture rtl of e is\n"
    if {$decl ne {}} {append head "$decl\n"}
    puts $out "${head}begin\n$body\nend architecture rtl;"
    close $out
    return $path
}
proc legacy {args} {
    incr ::calls
    ::aurig::core::analyze::vhdlscan {*}$args
}
proc stable {dict} {
    check timestamp [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get $dict meta parsed_at]] 1
    dict unset dict meta parsed_at
    return $dict
}
proc entity_row {label line ports {target work.leaf}} {
    dict create label $label entity $target component {} architecture {} generics_map {} ports_map $ports line $line
}
proc phantom_row {label line ports {component if}} {
    dict create label $label entity {} component $component architecture {} generics_map {} ports_map $ports line $line
}
proc generate_row {label header statement closing} {
    set leading [string length "begin\n"]
    dict create label $label scheme if condition EN body $statement line 4 start_offset $leading \
        header_end_offset [expr {$leading + [string length $header]}] \
        end_offset [expr {$leading + [string length "$header\n$statement\n$closing"] - 1}]
}
proc compare {path route {reason {}} {defect {}} {oldRows {}} {newRows {}} {generates none} {corrections {}}} {
    set a [catch {::aurig::core::analyze::vhdlscan -in $path} old aopt]
    set ::calls 0
    set b [catch {::vhdl_index::compatibility::scan legacy 1 2008 audit -in $path} new bopt]
    check [list route [file tail $path]] [dict get $audit route] $route
    check legacy-calls $::calls [expr {$route eq "legacy"}]
    check result-code $b $a
    if {$reason ne {}} {
        check refusal [expr {[string first $reason [dict get $audit reasons]] >= 0}] 1
    }
    if {$a} {
        check intentional-on-error $defect {}
        check errorcode [dict get $bopt -errorcode] [dict get $aopt -errorcode]
        check error $new $old
        return {}
    }
    set old [stable $old]
    set new [stable $new]
    set arch [lindex [dict get $old architectures] 0]
    if {$defect ne {}} {
        check prior-instance-rows [dict get $arch instantiations] $oldRows
        dict set arch instantiations $newRows
        dict set old architectures [list $arch]
        if {$generates ne "none"} {check independently-expected-generate [dict get $arch generates] $generates}
    }
    set old [::qualified_reconciliation::apply $old $corrections]
    check [list dictionary [file tail $path]] $new $old
    if {$defect ne {}} {
        check blocks-key [dict exists $arch blocks] 0
        puts [list INTENTIONAL [file tail $path] $defect legacy $oldRows corrected $newRows]
    }
    return $arch
}

set shortPorts {{formal d actual x} {formal q actual open}}
set block [fixture block-first {B : block is
begin
    U : entity work.leaf port map (d => x, q => open);
end block B;}]
compare $block experimental {} RC3C-03 {} [list [entity_row U 6 $shortPorts]]

set compactPorts {{formal A actual x} {formal B actual open}}
set compact [fixture compact-scheme {G : if(EN) generate
   U : entity work.leaf port map (A => x, B => open);
end generate G;}]
set expected [list [generate_row G {G : if(EN) generate} \
    {U : entity work.leaf port map (A => x, B => open);} {end generate G;}]]
compare $compact experimental {} RC3C-06 [list [phantom_row G 4 $compactPorts]] \
    [list [entity_row U 5 $compactPorts]] $expected

set fields {}
set text {}
for {set i 0} {$i < 12} {incr i} {
    lappend fields [dict create formal [format PORT_%04d $i] actual [format VALUE_%04d $i]]
    lappend text [format {PORT_%04d => VALUE_%04d} $i $i]
}
set long [format {U : entity work.leaf port map (%s);} [join $text {, }]]
set header {G : if (EN)generate}
set closing {end generate G;}
set longPath [fixture compact-marker "$header\n   $long\n$closing"]
compare $longPath experimental {} RC3C-06 [list [phantom_row G 4 $fields]] \
    [list [entity_row U 5 $fields]] [list [generate_row G $header $long $closing]]

foreach {path defect ownerKind label} [list $block RC3C-03 block U $compact RC3C-06 generate_alternative U \
    $longPath RC3C-06 generate_alternative U] {
    set model [::vhdl_index::analyze_with_reader $path 2008 [::vhdl_index::limits {}]]
    set view [::vhdl_index::regions::view $model]
    set proof [::vhdl_index::compatibility::proof::project $model $path 1]
    set corrected {}
    dict for {key claim} [dict get $proof fields] {
        if {[lindex $key end] eq "intentional_instance"} {lappend corrected {*}[dict get $claim rows]}
    }
    check one-correction [llength $corrected] 1
    set delta [lindex $corrected 0]
    check private-defect [dict get $delta defect] $defect
    set owner [dict get $delta owner]
    check native-owner [dict get [::vhdl_index::regions::region $view $owner] kind] $ownerKind
    set instances [::vhdl_index::query::direct $view $owner instantiations]
    check complete-native-instances [dict get $instances completeness] complete
    set row [lindex [dict get $instances rows] 0]
    check native-instance [dict get $row occurrence_id] [dict get $delta instance]
    check native-label [dict get $row label] $label
}

foreach {name start} {
    preceding-declaration {B : block is signal local : bit; begin}
    preceding-assignment {B : block is begin q <= x;}
    preceding-process {B : block is begin p : process begin null; end process;}
} {
    compare [fixture $name "$start\nU : entity work.leaf port map (d => x, q => open);\nend block;"] experimental
}
set sibling [fixture sibling-blocks {B : block is
begin
    U : entity work.leaf port map (d => x, q => open);
    V : entity work.leaf port map (x, open);
end block;
C : block
begin
    U : entity work.leaf port map (d => y, q => open);
end block;}]
set v [entity_row V 7 {{pos 1 actual x} {pos 2 actual open}}]
compare $sibling experimental {} RC3C-03 [list $v] \
    [list [entity_row U 6 $shortPorts] $v [entity_row U 11 {{formal d actual y} {formal q actual open}}]]
set component [fixture block-component {B : block is begin
    U : component child port map (D => x);
end block;} {component child port (D : in bit); end component;}]
compare $component experimental {} RC3C-03 {} \
    {{label U entity {} component child architecture {} generics_map {} ports_map {{formal D actual x}} line 6}}

set positional {{pos 1 actual x} {pos 2 actual open}}
set multiline [fixture compact-comment {G : IF ( -- conditions are evaluated elsewhere
    EN
)generate
   U : entity work.leaf port map (PORT_0000 => VALUE_0000, PORT_0001 => VALUE_0001, PORT_0002 => VALUE_0002, PORT_0003 => VALUE_0003, PORT_0004 => VALUE_0004, PORT_0005 => VALUE_0005, PORT_0006 => VALUE_0006, PORT_0007 => VALUE_0007, PORT_0008 => VALUE_0008, PORT_0009 => VALUE_0009, PORT_0010 => VALUE_0010, PORT_0011 => VALUE_0011);
end generate G;}]
set phantom [dict merge [phantom_row G 4 $fields IF] [dict create comment {conditions are evaluated elsewhere}]]
compare $multiline experimental {} RC3C-06 [list $phantom] [list [entity_row U 7 $fields]]
set siblings [fixture sibling-generates {G : if(EN) generate
    U : entity work.leaf port map (x, open);
end generate;
H : if (EN) generate
    U : entity work.leaf port map (A => x, B => open);
end generate;}]
set stable [entity_row U 8 $compactPorts]
compare $siblings experimental {} RC3C-06 [list [phantom_row G 4 $positional] $stable] \
    [list [entity_row U 5 $positional] $stable]
foreach header {{G : if (EN) generate} "G : if\t(EN) -- note\ngenerate"} {
    compare [fixture spaced "$header\n    U : entity work.leaf port map (x, open);\nend generate;"] experimental
}

set qualifiedPorts {{formal a actual bit'('1')}}
set truncatedPorts {{formal a actual bit'('1'}}
compare [fixture compact-qualified {G : if(EN) generate U : entity work.leaf port map (a => bit'('1')); end generate;}] \
    experimental {} RC3C-06 [list [phantom_row G 4 $truncatedPorts]] [list [entity_row U 4 $qualifiedPorts]]
compare [fixture block-qualified {B : block is begin U : entity work.leaf port map (a => bit'('1')); end block;}] \
    experimental {} RC3C-03 {} [list [entity_row U 4 $qualifiedPorts]]
set path [fixture initializer {B : block is begin
    U : entity work.leaf;
    p : process variable T : character := character'(';'); begin null; end process;
    end block;}]
set old [::qualified_reconciliation::object process variable T 6 {character'('}]
set new [::qualified_reconciliation::object process variable T 6 {character'(';')}]
set deltas [list [list {architectures 0 processes 0 declarations 0} $old $new]]
compare $path experimental {} RC3C-03 {} [list [entity_row U 5 {}]] none $deltas

foreach {name decl body reason} {
    short-marker {} {G : if (EN)generate U : entity work.leaf port map (a => x); end generate;} generate-legacy-fence
    complex-header {} {G : if(EN = '1') generate U : entity work.leaf port map (a => x); end generate;} generate-legacy-fence
    multiple-statements {} {G : if(EN) generate U : entity work.leaf port map (a => x); V : entity work.leaf; end generate;} generate-legacy-fence
    map-absent {} {G : if(EN) generate U : entity work.leaf; end generate;} generate-legacy-fence
    begin-marker {} {G : if(EN) generate begin U : entity work.leaf port map (a => x); end generate;} generate-legacy-fence
    nested-block {} {B : block is begin C : block is begin U : entity work.leaf; end block; end block;} block-first-instance-shadow
    block-under-generate {} {G : if EN generate B : block is begin U : entity work.leaf; end block; end generate;} block-first-instance-shadow
    nested-compact {} {G : if EN generate H : if(EN) generate U : entity work.leaf port map (a => x); end generate; end generate;} generate-legacy-fence
    protected {constant S : string := "G : if(EN) generate";} {B : block is begin U : entity work.leaf; end block;} architecture-protected-text
    case-generate {} {G : case sel generate when others => U : entity work.leaf; end generate;} architecture-generate-alternatives
    if-alternatives {} {G : if EN generate U : entity work.leaf; else generate V : entity work.leaf; end generate;} architecture-generate-alternatives
    bad-ending {} {B : block is begin U : entity work.leaf; end block other;} owner-boundary
    unsupported-map {} {B : block is begin U : entity work.leaf port map (a => inertial x); end block;} instance-actual-form
    unsupported-decl {} {B : block is attribute mark : string; begin U : entity work.leaf; end block;} architecture-declaration-content
} {
    compare [fixture $name $body $decl] legacy $reason
}
puts [list INTENTIONAL-HIERARCHY-PASS [info patchlevel]]
