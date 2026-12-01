# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
lappend auto_path $core
package require -exact aurig::core 0.2.0
source [file join $core experimental vhdl compatibility_route.tcl]
source [file join [file dirname [info script]] support qualified_reconciliation.tcl]
set scratch [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
file mkdir $scratch

proc check {id actual expected} {
    if {$actual ne $expected} {error [list $id expected $expected observed $actual]}
}

proc fixture {name body} {
    set path [file join $::scratch $name.vhd.fixture]
    set out [open $path wb]
    puts $out "entity e is end entity;\narchitecture rtl of e is\nbegin\n$body\nend architecture rtl;"
    close $out
    return $path
}

proc production {args} {
    incr ::calls
    ::aurig::core::analyze::vhdlscan {*}$args
}

proc compare {path route {refusal {}} {delta {}} {corrections {}}} {
    set ::calls 0
    set a [catch {::aurig::core::analyze::vhdlscan -in $path} old aopt]
    set b [catch {::vhdl_index::compatibility::scan production 1 2008 audit -in $path} new bopt]
    check [list $path $audit] [dict get $audit route] $route
    check legacy-calls $::calls [expr {$route eq "legacy"}]
    check result-code $b $a
    if {$b} {
        check errorcode [dict get $bopt -errorcode] [dict get $aopt -errorcode]
    } else {
        foreach var {old new} {
            check timestamp [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get [set $var] meta parsed_at]] 1
            dict unset $var meta parsed_at
        }
    }
    if {$delta ne {}} {
        lassign $delta prior corrected
        set arch [lindex [dict get $old architectures] 0]
        check legacy-instance-rows [dict get $arch instantiations] $prior
        dict set arch instantiations $corrected
        dict set old architectures [list $arch]
    }
    set old [::qualified_reconciliation::apply $old $corrections]
    check [list dictionary $path] $new $old
    if {$refusal ne {}} {check [list $path $audit] [expr {[string first $refusal [dict get $audit reasons]] >= 0}] 1}
    if {$b} {return {}}
    return [lindex [dict get $new architectures] 0]
}

proc lmap_compat {rows key} {
    set values {}
    foreach row $rows {lappend values [dict get $row $key]}
    return $values
}

set path [fixture private-generate-initializer {G : for I in 0 to 1 generate
    constant C : character := character'(';');
begin
    q <= '1';
end generate;}]
set arch [compare $path experimental]
check omitted-generate-local [dict get $arch declarations] {}
check generate-initializer-text [expr {[string first {character'(';')} \
    [dict get [lindex [dict get $arch generates] 0] body]] >= 0}] 1

set path [fixture nested-process-initializer {B : block is
begin
    p : process
        variable C : character := character'(';');
    begin
        null;
    end process;
end block;}]
set old [::qualified_reconciliation::object process variable C 7 {character'('}]
set new [::qualified_reconciliation::object process variable C 7 {character'(';')}]
compare $path experimental {} {} [list [list {architectures 0 processes 0 declarations 0} $old $new]]

set nested [fixture nested {-- A generate header comment belongs to root comments.
Outer : for I in 0 to 3 generate
    signal tmp : bit;
begin
    -- First flattened instance.
    Repeated : entity work.leaf(RTL) port map (d => x, q => tmp);
    Inner : if (I=0) generate
        Repeated : entity work.leaf port map (tmp, open);
        Copy : process (tmp)
            variable state : bit;
        begin
            state := tmp;
        end process Copy;
    end generate Inner;
end generate Outer;
Finished : entity work.leaf port map (d => x, q => open);}]
set arch [compare $nested experimental]
set generate [lindex [dict get $arch generates] 0]
set expectedBody {signal tmp : bit;
begin

Repeated : entity work.leaf(RTL) port map (d => x, q => tmp);
Inner : if (I=0) generate
Repeated : entity work.leaf port map (tmp, open);
Copy : process (tmp)
variable state : bit;
begin
state := tmp;
end process Copy;
end generate Inner;}
check generate-count [llength [dict get $arch generates]] 1
check generate-shape [dict remove $generate end_offset] [dict create label Outer scheme for condition {I in 0 to 3} \
    body $expectedBody line 5 start_offset 7 header_end_offset 39 loop_var I loop_range {0 to 3}]
check generate-end-offset [string index [dict get $arch body_section] [dict get $generate end_offset]] ";"
check declarations [dict get $arch declarations] {}
check blocks-present [dict exists $arch blocks] 0
set insts [dict get $arch instantiations]
check instance-lines [lmap_compat $insts line] {9 11 19}
check instance-labels [lmap_compat $insts label] {Repeated Repeated Finished}
check instance-comment [dict get [lindex $insts 0] comment] {First flattened instance.}
check process-line [dict get [lindex [dict get $arch processes] 0] line] 12
check process-local [dict get [lindex [dict get $arch processes] 0] declarations] \
    {{kind variable name state type bit init {} line 13}}

set model [::vhdl_index::analyze_with_reader $nested 2008 [::vhdl_index::limits {}]]
set view [::vhdl_index::regions::view $model]
set arcId {}
set forId {}
dict for {addr row} [dict get $view rows] {
    if {[lindex $addr 0] ne "region"} {continue}
    switch -- [lindex $row 0] {
        architecture {set arcId [::vhdl_index::regions::identity $view $addr]}
        for_generate {set forId [::vhdl_index::regions::identity $view $addr]}
    }
}
check direct-instance-count [llength [dict get [::vhdl_index::query::direct $view $arcId instantiations] rows]] 1
set subtree [::vhdl_index::query::subtree $view $arcId instantiations]
check subtree-coverage [dict get $subtree completeness] complete
set owners [lmap_compat [dict get $subtree rows] owner_occurrence_id]
check distinct-owners [llength [lsort -unique $owners]] 3
check native-range [dict get [lindex [dict get [::vhdl_index::query::direct $view $forId generate_parameters] rows] 0] name] I

foreach {name body route issue} {
    empty-gen {g : for i in 0 to 1 generate end generate g;} experimental {}
    nested-blocks {b : block is begin inner : block begin nullsig <= a; end block; end block b;} experimental {}
    block-first {b : block is begin u : entity work.leaf port map (d => x); end block b;} experimental {}
    block-after-decl {b : block is signal t : bit; begin
        u : entity work.leaf port map (d => t);
        process (t) begin z <= t; end process;
        end block b;} experimental {}
    block-generate {b : block is signal t : bit; begin
        g : if EN generate u : entity work.leaf port map (d => t); end generate;
        end block b;} experimental {}
    generate-block {g : if EN generate
        b : block signal t : bit; begin u : entity work.leaf port map (d => t); end block;
        end generate;} experimental {}
    block-guard {b : block (x = '1') is begin end block;} legacy architecture-block-header
    block-header {b : block is generic (K : natural); generic map (1); begin end block;} legacy architecture-block-header
    alternatives {g : if EN generate p : entity work.leaf;
        elsif ALT generate p : entity work.leaf; else generate p : entity work.leaf; end generate;} legacy architecture-generate-alternatives
    case-generate {g : case X generate when 0 => p : entity work.leaf;
        when others => p : entity work.leaf; end generate;} legacy architecture-generate-alternatives
    labelled-alternative {g : if flag: EN generate end generate;} legacy generate-alternative-label
    inner-end {g : if EN generate begin end; end generate;} legacy generate-local-terminator
    compact-scheme {g : if(EN) generate u : entity work.leaf port map (d => x); end generate;} experimental {}
    compact-marker {g : if (EN)generate
        u : entity work.leaf port map (a_very_long_formal_name => a_very_long_actual_name,
            secondary_input_name => secondary_input_value, additional_named_input => additional_input_value,
            further_named_input => further_input_value, q => open);
        end generate;} experimental {}
    literal-semicolon {g : if symbol = ';' generate end generate;} legacy generate-legacy-header-semicolon
    string-semicolon {g : if word = "a;b" generate end generate;} legacy generate-legacy-header-semicolon
    malformed {g : if EN generate u : entity work.leaf; end generate wrong;} legacy owner-boundary
    component {g : if EN generate component comp end component; begin end generate;} legacy component-legacy-omission
    qualified-hazard {g : if EN generate u : entity work.leaf port map (A => bit'('1'), B => d); end generate;} experimental {}
    qualified-safe {g : if EN generate u : entity work.leaf port map (A => bit'( '1'), B => d); end generate;} experimental {}
    block-qualified-hazard {b : block is signal s : bit; begin
        u : entity work.leaf port map (A => bit'('1'), B => d); end block;} experimental {}
    block-qualified-safe {b : block is signal s : bit; begin
        u : entity work.leaf port map (A => bit'( '1'), B => d); end block;} experimental {}
    protected {g : if EN generate p : process begin report "end generate"; end process; end generate;} legacy architecture-protected-text
} {
    set delta {}
    if {$name in {block-first compact-scheme compact-marker}} {
        set line 4
        set ports {{formal d actual x}}
        if {$name eq "compact-marker"} {
            set line 5
            set ports {{formal a_very_long_formal_name actual a_very_long_actual_name}
                {formal secondary_input_name actual secondary_input_value}
                {formal additional_named_input actual additional_input_value}
                {formal further_named_input actual further_input_value} {formal q actual open}}
            set ports [list {*}$ports]
        }
        set previous {}
        if {$name ne "block-first"} {
            set previous [list [dict create label g entity {} component if architecture {} \
                generics_map {} ports_map $ports line 4]]
        }
        set corrected [dict create label u entity work.leaf component {} architecture {} \
            generics_map {} ports_map $ports line $line]
        set delta [list $previous [list $corrected]]
    }
    set corrections {}
    if {$name in {qualified-hazard block-qualified-hazard}} {
        lappend corrections [list {architectures 0 instantiations 0 ports_map} \
            {{formal A actual bit'('1'}} {{formal A actual bit'('1')} {formal B actual d}}]
    }
    compare [fixture $name $body] $route $issue $delta $corrections
    puts [list HIERARCHY-CASE $name $route]
}

set empty [fixture complete-empty {g : if EN generate begin end generate;}]
set model [::vhdl_index::analyze_with_reader $empty 2008 [::vhdl_index::limits {}]]
set result [::vhdl_index::compatibility::proof::project $model $empty 1]
set a [lindex [dict get $result fields architectures occurrences] 0]
check empty-instance-proof [dict get $result fields [list architectures $a instantiations] status] complete-empty
set model [::vhdl_index::analyze_with_reader $nested 2008 [::vhdl_index::limits {tokens 16}]]
set result [::vhdl_index::compatibility::proof::project $model $nested 1]
check unavailable-architecture [dict get $result fields architectures status] unavailable

set count 0
foreach scheme {{for INDEX in 3 downto 0} {if (ENABLE)} {IF ENABLE}} {
    foreach tag {{} {begin}} {
        foreach content {{} {u : entity work.leaf(rtl) port map (x, open);}
            {u : component leaf generic map (W => 3); p : process (x) begin q <= x; end process;}
            {inner : if INDEX = 0 generate u : entity work.leaf port map (A => f(x,2), Q => open); end generate inner;}
            {inner : block is signal s : bit; begin u : entity work.leaf port map (A => s, Q => q); end block inner;}} {
            foreach layout {" " "\n"} {
                foreach sibling {{} {after_g : if ENABLE generate u : entity work.leaf; end generate after_g;
                    sibling_instance : entity work.other;}} {
                    set body "g : $scheme generate${layout}$tag${layout}$content${layout}end generate g;\n$sibling"
                    compare [fixture matrix $body] experimental
                    incr count
                }
            }
        }
    }
}
check matrix-size $count 120
puts [list HIERARCHY-COMPATIBILITY-PASS [info patchlevel] $count]
