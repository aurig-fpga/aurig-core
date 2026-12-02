# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
lappend auto_path $core
package require aurig::core
set legacy ::aurig::core::analyze::vhdlscan
set path [file join $core test experimental fixtures compatibility consumer_entity.vhd.fixture]
set old [$legacy -in $path]
set grouped [lindex [dict get $old entities] 0]
proc names {rows} {
    set result {}
    foreach row $rows {lappend result [dict get $row name]}
    return $result
}
proc equal {label actual expected} {
    if {$actual ne $expected} {error "$label expected <$expected>, observed <$actual>"}
}
equal legacy-grouped-generics [names [dict get $grouped generics]] DEPTH_WIDTH
equal legacy-grouped-ports [names [dict get $grouped ports]] {CLOCK_B RESULT_Q}
puts "BASELINE legacy omits DATA_WIDTH and CLOCK_A"
source [file join $core experimental vhdl compatibility_route.tcl]
set scratch [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
file mkdir $scratch
set fixture [file dirname $path]
proc stable {value} {
    set when [dict get $value meta parsed_at]
    if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} $when]} {error "Invalid parsed_at $when"}
    return [dict remove $value meta]/[dict remove [dict get $value meta] parsed_at]
}
proc counted_legacy {args} {
    incr ::legacyCalls
    set ::legacyArgs $args
    return [$::legacy {*}$args]
}
proc route {enabled edition args} {
    set ::legacyCalls 0
    set ::legacyArgs {}
    return [::vhdl_index::compatibility::scan counted_legacy $enabled $edition ::evidence {*}$args]
}
proc observed_route {name desired calls} {
    equal $name/route [dict get $::evidence route] $desired
    equal $name/legacy-calls $::legacyCalls $calls
    equal $name/eligible [dict get $::evidence eligible] [expr {$desired eq "experimental"}]
    foreach key {model tape snapshot fields result} {
        equal $name/no-private-payload [dict exists $::evidence $key] 0
    }
    puts [list ROUTE $name [dict remove $::evidence analysis_us proof_us assembly_us]]
}
proc exact {name desired enabled edition args} {
    set code [catch {$::legacy {*}$args} old opt]
    set other [catch {route $enabled $edition {*}$args} actual aopt]
    equal $name/result-code $other $code
    if {$code} {
        equal $name/errorcode [dict get $aopt -errorcode] [dict get $opt -errorcode]
        equal $name/message $actual $old
        puts [list ERROR $name [dict get $aopt -errorcode] $actual]
    } else {
        equal $name/dictionary [stable $actual] [stable $old]
    }
    set calls [expr {$desired eq "legacy"}]
    observed_route $name $desired $calls
    if {$calls} {equal $name/original-options $::legacyArgs $args}
    return $actual
}
proc fixture {name bytes} {
    set path [file join $::scratch $name.vhd.fixture]
    set out [open $path wb]
    puts -nonewline $out $bytes
    close $out
    return $path
}
equal package-did-not-load-frontend [info commands ::vhdl_index::analyze_file] {}
exact disabled legacy 0 2008 -in $path
exact unknown-edition legacy 1 {} -in $path
exact unsupported-edition legacy 1 2019 -in $path
exact lint-opt-out legacy 1 2008 -in $path -lint { YeS }
exact verbosity-opt-out legacy 1 2008 -in $path -v 1
exact verbose-notation-opt-out legacy 1 2008 -in $path -v 00
exact missing-argument legacy 1 2008
exact dangling-in legacy 1 2008 -in $path -in
exact dangling-verbosity legacy 1 2008 -in $path -v
exact dangling-other legacy 1 2008 -in $path -other
exact missing-file legacy 1 2008 -in [file join $scratch missing.vhd.fixture]
exact directory legacy 1 2008 -in $scratch
exact invalid-path legacy 1 2008 -in ~a_nonexistent_aurig_user/source
equal early-routes-do-not-load [info commands ::vhdl_index::analyze_file] {}

set routed [route 1 2008 -in missing -in $path -verbosity 1 -v 0 -lint true -lint no -other value]
observed_route grouped experimental 0
set entity [lindex [dict get $routed entities] 0]
equal restored-generics [dict get $entity generics] \
    {{name DATA_WIDTH type natural line 3 init 4} {name DEPTH_WIDTH type natural line 3 init 4}}
equal restored-ports [dict get $entity ports] \
    {{name CLOCK_A mode in type bit line 6} {name CLOCK_B mode in type bit line 6} {name RESULT_Q mode out type bit line 7}}
dict set entity generics [lrange [dict get $entity generics] 1 end]
dict set entity ports [lrange [dict get $entity ports] 1 end]
dict set routed entities [list $entity]
equal only-grouped-additions [stable $routed] [stable $old]

set multi [file join $fixture multiple_names.vhd.fixture]
set routed [route 1 2008 -in $multi]
observed_route multi-name-context experimental 0
set libraryDecl "library Alpha,\n  Beta;"
set useDecl "use Alpha.Mix.ALL,\n  Beta.Helpers.item;"
equal expanded-libraries [dict get $routed libraries] [list \
    [dict create name Alpha line 1 decl $libraryDecl] [dict create name Beta line 1 decl $libraryDecl]]
equal expanded-uses [dict get $routed uses] [list \
    [dict create lib Alpha selector ALL line 3 pkg Mix decl $useDecl] \
    [dict create lib Beta selector item line 3 pkg Helpers decl $useDecl]]
dict set routed libraries {}
dict set routed uses {}
equal only-context-additions [stable $routed] [stable [$legacy -in $multi]]
exact duplicate-lexical-context experimental 1 1993 -in [file join $fixture identical_occurrences.vhd.fixture]
exact empty-file experimental 1 2002 -in [fixture empty {}]
exact whitespace-only experimental 1 2008 -in [fixture whitespace " \t\n\n"]
set plain [fixture normalization "\xef\xbb\xbf\r\n\tentity Mixed_Plain is end entity;\r\n"]
set tmp [pwd]
cd $scratch
set result [exact decoded-relative experimental 1 2008 -in ./normalization.vhd.fixture]
cd $tmp
equal path-incoming [dict get [lindex [dict get $result entities] 0] file] ./normalization.vhd.fixture
equal path-normalized [dict get $result meta file] [file normalize $plain]
equal source-normalized-line [dict get [lindex [dict get $result entities] 0] line] 2
exact use-shapes experimental 1 2008 -in [fixture use-shapes {
use Std.ALL;
use Work.Pkg;
use Work.Pkg.Kind;
entity empty is end entity;
}]
exact interface-scalars experimental 1 2008 -in [fixture interface-scalars {
entity plain is
  generic (
    N : IN natural := 4;
    M : positive := N
  );
  port (
    A : in bit := '0';
    B : buffer bit
  );
end plain;
}]
exact package experimental 1 2008 -in [fixture package {package p is end package;}]
exact package_body experimental 1 2008 -in [fixture package_body {package body p is end package body;}]
foreach {name reason code} {
    multiple multiple-design-units {entity e is end entity;
entity f is end entity;}
    duplicate entity-name-shape {entity e is end entity;
entity e is end entity;}
    casefold entity-name-shape {entity e is end entity;
entity E is end entity;}
    context-declaration design-unit {context c is library ieee; end context;}
    context-reference context-reference {context work.other;
entity q is end entity;}
    dangling unowned-context {library extra;}
    contextual-layout context-layout {library L; use L.P.all;
entity e is end entity;}
    block-comments block-comment {/* no legacy representation */
entity e is end entity;}
    locals entity-local-content {entity e is signal local : bit; end entity;}
    local-use entity-local-content {entity e is use work.pkg.all; end entity;}
    statements entity-local-content {entity e is begin assert false; end entity;}
    architecture process-wait {entity e is end entity;
architecture rtl of e is begin process begin wait; end process; end architecture;}
    package-unsupported outside-profile {package p is new work.other generic map (1);}
    package-body-unsupported package-signature {package body p is
procedure drive(signal q : out bit) is
begin
null;
end procedure drive;
end package body p;}
    configuration outside-profile {configuration c of e is for rtl end for; end configuration;}
    malformed context-syntax {use work.pkg.;
entity e is end entity;}
    unsupported-interface interface-form {entity e is generic (type T); end entity;}
    no-end-name entity-layout {entity e is end;}
    implicit-mode interface-type-or-mode {entity e is
  port (
    p : bit
  );
end entity;}
    uppercase-mode interface-type-or-mode {entity e is
  port (
    p : IN bit
  );
end entity;}
    interface-layout interface-item-layout {entity e is
  port (a : in bit; b : out bit);
end entity;}
    early-anchor interface-line-anchor {entity e is
  port (
    BA : in bit;
    A : in bit
  );
end entity;}
} {
    exact $name legacy 1 2008 -in [fixture $name $code]
    if {[string first $reason [dict get $evidence reasons]] < 0} {
        error "$name lacks $reason in $evidence"
    }
}
exact cp1252 legacy 1 2008 -in [fixture cp1252 "entity e is end entity;\n-- \xe9\n"]
exact nul legacy 1 2008 -in [fixture nul [binary format H* 610062]]
equal nul-reader-code [dict get $evidence reader_code] {AURIG CORE SOURCE NUL 1}
exact parse legacy 1 2008 -in [file join $core test parser fixtures invalid_syntax synthetic_unbalanced_end.vhd]

# Failed projection must never pass data to the fallback. A new read can see
# new content, even after a local analysis finished on the earlier snapshot.
proc replace_then_scan {args} {
    fixture changed {entity new_snapshot is end entity;}
    return [counted_legacy {*}$args]
}
set change [fixture changed "/* unsupported comment */\nentity old_snapshot is end entity;"]
set legacyCalls 0
set updated [::vhdl_index::compatibility::scan replace_then_scan 1 2008 evidence -in $change]
observed_route replacement legacy 1
equal fallback-fresh-read [::aurig::core::analyze::q_entity_names $updated] new_snapshot

# An implementation error retains Tcl evidence and never invokes the scanner.
set command ::vhdl_index::compatibility::profile
proc inject_failure {args} {return -code error -errorcode {TEST RB INTERNAL} "injected adapter error"}
trace add execution $command enter inject_failure
set code [catch {route 1 2008 -in $plain} issue opt]
trace remove execution $command enter inject_failure
equal internal-error $code 1
equal internal-error-code [dict get $opt -errorcode] {TEST RB INTERNAL}
observed_route internal-error internal-error 0

# No model or proof is retained across requests or installed in the consumer.
proc argument_ids {command op} {
    lappend ::snapshots [dict get [lindex $command 1] source_id]
}
set snapshots {}
set command ::vhdl_index::compatibility::proof::project
trace add execution $command enter argument_ids
foreach filename [list $plain $path $plain $multi] {
    set result [route 1 2008 -in $filename]
    observed_route sequential experimental 0
    equal result-root [dict keys $result] {meta libraries uses entities architectures packages package_bodies}
}
trace remove execution $command enter argument_ids
equal unique-snapshot-ids [llength [lsort -unique $snapshots]] 4
exact immediate-disable legacy 0 2008 -in $path
puts [list COMPATIBILITY-PASS [info patchlevel]]
