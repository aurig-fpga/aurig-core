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
proc fixture {name text} {
    set path [file join $::scratch $name.vhd.fixture]
    set out [open $path wb]
    puts $out $text
    close $out
    return $path
}
proc counted {args} {
    lappend ::calls $args
    ::aurig::core::analyze::vhdlscan {*}$args
}
proc stable {record} {
    check timestamp [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get $record meta parsed_at]] 1
    dict unset record meta parsed_at
    return $record
}
proc qualify {name text {route experimental} {edition 2008} {corrections {}}} {
    set path [fixture $name $text]
    set options [list -in $path -verbosity 0 -lint false]
    set old [stable [::aurig::core::analyze::vhdlscan {*}$options]]
    set ::calls {}
    set result [::vhdl_index::compatibility::scan counted 1 $edition audit {*}$options]
    check [list route $name $audit] [dict get $audit route] $route
    if {$route eq "legacy"} {
        check fallback-arguments $::calls [list $options]
    } else {
        check legacy-calls $::calls {}
    }
    check [list complete-dictionary $name] [stable $result] \
        [::qualified_reconciliation::apply $old $corrections]
    return $result
}

set specification {-- literal and scalar public fields
package Example is
    type Mode is (Boot, Active, 'Z');
    type Count is range 0 to 99;
    subtype Byte is integer range 0 to 255;
    type Word is array (0 to 7) of bit;
    -- values for the control interface
    constant A, B : integer := 42; -- count
    constant Default_Val : integer;
    function Fetch return integer;
end package Example;}
set body {package body Example is
    constant Default_Val : integer := 5;

    -- fetch description
    function Fetch return integer is
        constant Fallback : integer := 77;
        variable Scratch : integer := 8;
    begin
        return Fallback;
    end function Fetch;
    procedure Locally is
    begin
        null;
    end procedure Locally;
end package body Example;}
set result [qualify spec $specification]
set package [lindex [dict get $result packages] 0]
check package-name [dict get $package name] Example
check package-line [dict get $package line] 2
check package-declarations [dict get $package declarations] [list \
    [dict create kind constant name A line 8 type integer init 42 comment "values for the control interface\ncount"] \
    [dict create kind constant name B line 8 type integer init 42 comment "values for the control interface\ncount"] \
    {kind constant name Default_Val line 9 type integer init {}} \
    {kind function name Fetch line 10 return integer params {} purity pure} \
    {kind type name Mode line 3 subtype_kind enumerated literals {{name Boot kind identifier line 3} {name Active kind identifier line 3} {name 'Z' kind character line 3}}} \
    {kind type name Count line 4 subtype_kind integer_range} \
    {kind subtype name Byte line 5} \
    {kind type name Word line 6 subtype_kind array}]
foreach name {components generics ports} {check $name [dict get $package $name] {}}

set result [qualify body $body]
set publicBody [lindex [dict get $result package_bodies] 0]
check body-name [dict get $publicBody name] Example
check body-only-specs [dict get $result packages] {}
check body-absence-of-line [dict exists $result line] 0
check body-singular [dict get $result package_body] \
    [dict create name Example file_name [file join $scratch body.vhd.fixture] body [dict get $publicBody body] line 1]
check body-raw [dict get $publicBody body] "constant Default_Val : integer := 5;\n\n\nfunction Fetch return integer is\nconstant Fallback : integer := 77;\nvariable Scratch : integer := 8;\nbegin\nreturn Fallback;\nend function Fetch;\nprocedure Locally is\nbegin\nnull;\nend procedure Locally;\n"
check body-functions [dict get $publicBody functions] {{kind function name Fetch line 5 body {} return integer purity pure comment {fetch description} body_declarations {{kind variable name Scratch type integer init 8 line 7} {kind constant name Fallback type integer init 77 line 6}}}}
check body-procedures [dict get $publicBody procedures] {{kind procedure name Locally line 11 body {}}}

set mixed [qualify combined "$specification\n\n$body"]
check combined-package [dict get [lindex [dict get $mixed packages] 0] name] Example
check combined-body-line [dict get [lindex [dict get $mixed package_bodies] 0] line] 13
set design "entity e is end entity;\narchitecture rtl of e is\nbegin\nend architecture;"
foreach {name text} [list before "$specification\n$design" after "$design\n$specification" \
        mixedbody "$specification\n$body\n$design" contexts "library ieee;\nuse ieee.std_logic_1164.all;\n$specification\n$design" \
        multiple "package x is\nconstant v : integer := 3;\nend x;\npackage y is\nend;"] {
    set result [qualify $name $text]
    check [list bodies $name] [llength [dict get $result package_bodies]] [expr {$name eq "mixedbody"}]
    check [list entities $name] [llength [dict get $result entities]] [expr {$name ne "multiple"}]
    check [list packages $name] [llength [dict get $result packages]] [expr {$name eq "multiple" ? 2 : 1}]
}

set result [qualify signatures {package Signatures is
  impure function Decide(a, b : integer; c : in bit) return bit;
  procedure Set_Levels(signal q : out bit);
end package Signatures;}]
check basic-formals [dict get [lindex [dict get $result packages] 0] declarations] \
    [list {kind function name Decide line 2 return bit params {a, b : integer; c : in bit} purity impure} \
        {kind procedure name Set_Levels line 3 params {signal q : out bit}}]

set prefix "package Context_First is\nend package Context_First;\nentity e is end entity;\narchitecture rtl of e is"
set shortPorts {{formal d actual x} {formal q actual open}}
set blockRow [dict create label U entity work.leaf component {} architecture {} generics_map {} ports_map $shortPorts line 8]
set block {B : block is
begin
    U : entity work.leaf port map (d => x, q => open);
end block B;}
qualify block "$prefix\nbegin\n$block\nend architecture rtl;" experimental 2008 \
    [list [list {architectures 0 instantiations} {} [list $blockRow]]]

set genPorts {{formal A actual x} {formal B actual open}}
set phantom [dict create label G entity {} component if architecture {} generics_map {} ports_map $genPorts line 6]
set generated [dict create label U entity work.leaf component {} architecture {} generics_map {} ports_map $genPorts line 7]
set compact {G : if(EN) generate
   U : entity work.leaf port map (A => x, B => open);
end generate G;}
qualify generate "$prefix\nbegin\n$compact\nend architecture rtl;" experimental 2008 \
    [list [list {architectures 0 instantiations} [list $phantom] [list $generated]]]

set oldValue {character'('}
set fixedValue {character'(';')}
set oldDecl [::qualified_reconciliation::object architecture constant Mark 5 $oldValue]
set fixedDecl [::qualified_reconciliation::object architecture constant Mark 5 $fixedValue]
set oldMap {{formal A actual bit'('1'}}
set fixedMap {{formal A actual bit'('1')} {formal B actual x}}
set statement {U : entity work.leaf port map (A => bit'('1'), B => x);}
qualify qualified "$prefix\nconstant Mark : character := $fixedValue;\nbegin\n$statement\nend architecture rtl;" experimental 2008 \
    [list [list {architectures 0 declarations 0} $oldDecl $fixedDecl] \
          [list {architectures 0 instantiations 0 ports_map} $oldMap $fixedMap]]

foreach edition {1993 2002} {qualify edition-$edition $specification experimental $edition}
foreach {name text} [list \
        greedy "$body\nentity other is\nend;\n" \
        compact {package x is end package; package y is end package;} \
        generic {package x is generic (k : natural); constant b : natural := k; end package;} \
        instantiation {package x is new work.template generic map (2);} \
        protected {package x is type t is protected procedure p; end protected; end package;} \
        nested {package x is package y is end package; end package;} \
        duplicate "package Repeated is\nend package;\npackage repeated is\nend package;" \
        duplicate-field {package x is constant A, a : integer := 0; end package;} \
        procedure-prototype {package x is procedure omitted; end package;} \
        early-textual-end {package schedule is
    type Day is (Weekday, Weekend);
    constant Today : Day := Weekend;
end package schedule;} \
        qualified-value {package x is constant value : character := character'(';'); end package;} \
        malformed {package x is constant broken : integer := ; end package;} \
        truncated {package x is constant v : integer := 0;} \
        unsupported-after "$specification\npackage other is type handle is access integer; end package;"] {
    qualify $name $text legacy
}

rename ::vhdl_index::query::direct ::vhdl_index::query::unmodified_direct
proc ::vhdl_index::query::direct {view owner capability} {
    set result [unmodified_direct $view $owner $capability]
    if {$capability eq $::obscured && [dict get $result rows] ne {}} {
        dict set result rows {}
        if {$::withdraw} {
            dict set result availability withdrawn
            dict set result completeness unknown
        }
    }
    return $result
}
set obscured object_declarations
foreach withdraw {0 1} {qualify missing-objects-$withdraw $specification legacy}
set obscured subprogram_bodies
foreach withdraw {0 1} {qualify missing-bodies-$withdraw $body legacy}
rename ::vhdl_index::query::direct {}
rename ::vhdl_index::query::unmodified_direct ::vhdl_index::query::direct

proc sentinel {args} {
    lappend ::calls $args
    return -code error -errorcode {AURIG FIXTURE FAILURE} -errorinfo original-trace -errorstack {INNER {package sentinel}} failure
}
set path [file join $scratch generic.vhd.fixture]
set ::calls {}
set options [list -in $path -custom {unchanged arguments} -in $path]
set code [catch {::vhdl_index::compatibility::scan sentinel 1 2008 audit {*}$options} msg opts]
check fallback-error $code 1
check fallback-message $msg failure
check fallback-errorcode [dict get $opts -errorcode] {AURIG FIXTURE FAILURE}
check [list fallback-errorinfo $opts] [string match {original-trace*} [dict get $opts -errorinfo]] 1
check fallback-error-arguments $::calls [list $options]
foreach {enabled edition reason} {0 2008 disabled 1 {} edition} {
    set ::calls {}
    stable [::vhdl_index::compatibility::scan counted $enabled $edition audit -in $path]
    check disabled-route [dict get $audit route] legacy
    check disabled-reason [dict get $audit reason] $reason
    check disabled-arguments $::calls [list [list -in $path]]
}
source [file join [file dirname [info script]] support package_parity.tcl]
puts [list PACKAGE-COMPATIBILITY-PASS [info patchlevel]]
