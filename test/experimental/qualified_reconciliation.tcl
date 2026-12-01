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
    if {$actual ne $expected} {error [list $label observed $actual expected $expected]}
}
proc fixture {name declaration body} {
    set path [file join $::scratch $name.vhd.fixture]
    set out [open $path wb]
    puts $out "entity e is end entity;\narchitecture rtl of e is\n$declaration\nbegin\n$body\nend architecture;"
    close $out
    return $path
}
proc counted {args} {
    incr ::calls
    ::aurig::core::analyze::vhdlscan {*}$args
}
proc stable {record} {
    check timestamp [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get $record meta parsed_at]] 1
    dict unset record meta parsed_at
    return $record
}
proc qualify {path corrections {route experimental} {reason {}}} {
    set callsBefore $::calls
    set old [::aurig::core::analyze::vhdlscan -in $path]
    set result [::vhdl_index::compatibility::scan counted 1 2008 audit -in $path]
    check [list route $path $audit] [dict get $audit route] $route
    check legacy-calls [expr {$::calls - $callsBefore}] [expr {$route eq "legacy"}]
    if {$reason ne {}} {
        check [list fallback-reason $audit] [expr {[string first $reason [dict get $audit reasons]] >= 0}] 1
    }
    check [list complete-dictionary $path] [stable $result] \
        [::qualified_reconciliation::apply [stable $old] $corrections]
    return $result
}
set calls 0
set oldInit {character'('}
set init {character'(';')}
set oldPorts {{formal A actual bit'('1'}}
set ports {{formal A actual bit'('1')} {formal B actual x}}
set oldGenerics {{name N value bit'('0'}}
set generics {{name N value bit'('0')} {name M value 1}}
set body {p : process
    variable Local : character := character'(';');
begin
    null;
end process;
U : entity work.child generic map (N => bit'('0'), M => 1)
    port map (A => bit'('1'), B => x);
V : entity work.child port map (A => bit'( '1'), B => x);}
set object [::qualified_reconciliation::object architecture constant C 3 $init]
set local [::qualified_reconciliation::object process variable Local 7 $init]
set corrections [list \
    [list {architectures 0 declarations 0} [::qualified_reconciliation::object architecture constant C 3 $oldInit] $object] \
    [list {architectures 0 processes 0 declarations 0} [::qualified_reconciliation::object process variable Local 7 $oldInit] $local] \
    [list {architectures 0 instantiations 0 ports_map} $oldPorts $ports] \
    [list {architectures 0 instantiations 0 generics_map} $oldGenerics $generics]]
set path [fixture combined "constant C : character := $init;\ncomponent child end component;" $body]
set result [qualify $path $corrections]
check architecture-object [::aurig::core::analyze::q_arch_decls_by_kind $result rtl constant] [list $object]
check component-omission [::aurig::core::analyze::q_arch_decls_by_kind $result rtl component] {}
set instances [::aurig::core::analyze::q_arch_instantiations $result rtl]
check instance-order [list [dict get [lindex $instances 0] label] [dict get [lindex $instances 1] label]] {U V}
check public-ports [dict get [lindex $instances 0] ports_map] $ports
check public-generics [dict get [lindex $instances 0] generics_map] $generics
set model [::vhdl_index::analyze_with_reader $path 2008 [::vhdl_index::limits {}]]
set view [::vhdl_index::regions::view $model]
foreach unit [::vhdl_index::query::units $view] {
    if {[dict get $unit kind] eq "architecture"} {
        set owner [::vhdl_index::regions::identity $view [list region [lindex [dict get $unit span] 0]]]
    }
}
foreach {capability count} {instantiations 2 map_associations 6 object_declarations 2} {
    set inventory [::vhdl_index::query::subtree $view $owner $capability]
    check [list complete $capability] [dict get $inventory completeness] complete
    check [list count $capability] [llength [dict get $inventory rows]] $count
}

set cases 0
foreach {type literal} {bit '1' character 'a' character ',' character ';' character '''} {
    set actual "$type'($literal)"
    set truncated "$type'($literal"
    foreach {map mapText legacyMap correctedMap} [list \
        ports_map "port map (D => $actual, Q => q)" \
        [list [dict create formal D actual $truncated]] [list [dict create formal D actual $actual] {formal Q actual q}] \
        generics_map "generic map (N => $actual, M => 1) port map (Q => q)" \
        [list [dict create name N value $truncated]] [list [dict create name N value $actual] {name M value 1}]] {
        if {$literal eq "','"} {
            if {$map eq "ports_map"} {
                set legacyMap {{pos 1 actual '} {formal D actual character'('}}
            } else {
                set legacyMap {{pos 1 value '} {name N value character'('}}
            }
        }
        foreach scope {architecture process} {
            incr cases
            set decl {}
            set statements "U : entity work.child $mapText;"
            if {$scope eq "architecture"} {
                set decl "signal Value : character := $init;"
                set kind signal
                set line 3
                set at {architectures 0 declarations 0}
            } else {
                set statements "p : process\n    variable Value : character := $init;\nbegin\n    null;\nend process;\n$statements"
                set kind variable
                set line 6
                set at {architectures 0 processes 0 declarations 0}
            }
            set old [::qualified_reconciliation::object $scope $kind Value $line $oldInit]
            set new [::qualified_reconciliation::object $scope $kind Value $line $init]
            qualify [fixture composition-$cases $decl $statements] [list [list $at $old $new] \
                [list [list architectures 0 instantiations 0 $map] $legacyMap $correctedMap]]
        }
    }
}

# A separate quote collision hides an entire declaration in legacy.
# That public change exceeds the initializer authorization.
set path [fixture composed-delimiter {constant C : character := f(character'('"'), character'(';'));
constant E : character := 'a';} {}]
set fallback [qualify $path {} legacy legacy-comment-boundary]
check surviving-declaration [::aurig::core::analyze::q_arch_decls $fallback rtl] \
    [list [::qualified_reconciliation::object architecture constant E 4 'a']]
qualify [fixture composed-parenthesis {constant C : character := f(character'('('), character'(';'));} {}] \
    {} legacy declaration-composed-literal-framing
qualify [fixture literal-parens {} {U : entity work.child port map (D => bit'('1'), Q => '(');}] \
    {} legacy instance-literal-delimiter
qualify [fixture duplicate-formal {} {U : entity work.child port map (D => bit'('1'), D => x);}] \
    {} legacy instance-formal-shape
puts [list QUALIFIED-RECONCILIATION-PASS [info patchlevel] $cases]
