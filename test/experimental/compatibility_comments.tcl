# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

set core [file normalize [file join [file dirname [info script]] ../..]]
lappend auto_path $core
package require aurig::core
source [file join $core experimental vhdl frontend.tcl]
source [file join $core experimental vhdl compatibility.tcl]
source [file join $core experimental vhdl compatibility_route.tcl]
set scratch [file normalize $::env(AURIG_EXPERIMENTAL_SCRATCH)]
file mkdir $scratch

proc equal {label actual expected} {
    if {$actual ne $expected} {error "$label expected <$expected>, observed <$actual>"}
}

proc fixture {name bytes} {
    set path [file join $::scratch $name.vhd.fixture]
    set out [open $path wb]
    puts -nonewline $out $bytes
    close $out
    return $path
}

proc model {path {edition 2008} {limits {}}} {
    return [::vhdl_index::analyze_with_reader $path $edition [::vhdl_index::limits $limits]]
}

proc comments {model} {
    return [::vhdl_index::compatibility::comments::inventory $model]
}

set commentFile [fixture comments "\xef\xbb\xbf  --! @brief \"Quoted -- text\"\r\n--\r\n--+ repeat\r\n--* repeat\r\n-- ---\r\n--\xc3\xa9\r\n"]
set inventory [comments [model $commentFile]]
set expected [dict create 1 [dict create comment {@brief "Quoted -- text"}] 2 {comment {}} \
    3 {comment repeat} 4 {comment repeat} 5 {comment ---} 6 [dict create comment "\u00e9"]]
equal root-comments [dict get $inventory public] $expected
set entries [dict get $inventory records]
equal first-line [dict get $entries 1 line] 1
equal first-token [dict get $entries 1 original] {--! @brief "Quoted -- text"}
equal first-extent [dict get $entries 1 span] {2 29}
equal repeated-token-distinct [expr {[dict get $entries 3 token] != [dict get $entries 4 token]}] 1
equal legacy-comments [dict get [::aurig::core::analyze::vhdlscan -in $commentFile] comments line] $expected
set empty [comments [model [fixture empty {}]]]
equal empty-proof [dict get $empty proof status] complete-empty
set block [comments [model [fixture block {/* direct block */}]]]
equal block-proof [dict get $block proof status] unsupported
set limited [comments [model $commentFile 2008 {tokens 1}]]
equal limit-is-not-empty [dict get $limited proof status] unavailable
set quoted [comments [model [fixture quoted {entity top is
  generic (
    Msg : string := "-- kept "" here" -- "actual"
  );
end entity;
}]]]
equal quoted-trailing [dict get $quoted records 3 trailing] 1
equal quoted-string [dict get $quoted public] {3 {comment {"actual"}}}
set extended [comments [model [fixture extended {entity \name--inside\ is end entity;}]]]
equal extended-legacy-mismatch [dict get $extended proof status] unproved
set alternate [comments [model [fixture percent {entity top is
  generic (Msg : string := %one--two%);
end entity;
}] 1993]]
equal alternate-legacy-mismatch [dict get $alternate proof status] unproved
set directive [comments [model [fixture directive {`protect
-- only line comment
}]]]
equal directive-proof [dict get $directive proof status] unsupported
proc member_comments {items} {
    set result {}
    foreach row $items {
        set comment {}
        if {[dict exists $row comment]} {set comment [dict get $row comment]}
        lappend result $comment
    }
    return $result
}

proc exact_route {name path {edition 2008}} {
    set old [::aurig::core::analyze::vhdlscan -in $path]
    set routed [::vhdl_index::compatibility::scan ::aurig::core::analyze::vhdlscan 1 $edition evidence -in $path]
    equal $name/route [dict get $evidence route] experimental
    foreach value [list $old $routed] {
        if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [dict get $value meta parsed_at]]} {
            error "Invalid parsed_at in $name"
        }
    }
    dict unset old meta parsed_at
    dict unset routed meta parsed_at
    equal $name/dictionary $routed $old
    return $routed
}

set only [exact_route comments-only $commentFile]
equal absent-header [dict exists $only metadata] 0
equal absent-comments [dict exists [exact_route empty [fixture empty-route {}]] comments] 0
set file [fixture attached {-- Author: Ada
-- Description: Synchronous "pipeline"
-- Notes: first note
-- another note
-- ----------
-- Company: ignored

library work; -- ordinary context note
-- ====-----
--! @brief Entity documentation
entity ctrl is -- inline entity
  generic (
    Count : natural := 3; --* number of cycles
    Buf : bit := '0'
  );
  port (

    Clk : in bit; --
    -- @param Data data input
    Data : in bit
  );
end ctrl; -- last
}]
set result [exact_route documented $file]
equal metadata [dict get $result metadata] {author Ada description {Synchronous "pipeline". first note another note}}
set entity [lindex [dict get $result entities] 0]
equal entity-comment [dict get $entity comment] {ordinary context note @brief Entity documentation}
equal generic-comments [member_comments [dict get $entity generics]] {{number of cycles} {number of cycles}}
equal port-comments [member_comments [dict get $entity ports]] {{} {@param Data data input}}
set file [fixture lines "[string repeat \n 49]-- Company: boundary\n-- Project: too late\n"]
equal first-50 [dict get [exact_route first-50 $file] metadata] {company boundary}
set file [fixture documented-rb {-- Author: Example Person
-- Description: Example header
entity e is
  port (
    A : in bit -- Example member
  );
end entity;}]
exact_route documented-rb $file
set file [fixture lookback "[string repeat "-- first documentation\n" 11]entity bounds is end entity;"]
set result [exact_route lookback $file]
equal ten-previous-lines [dict get [lindex [dict get $result entities] 0] comment] \
    [join [lrepeat 10 {first documentation}] " "]
set file [fixture empty-before {-- longer documentation
--
entity boundaries is
  port (
    -- member documentation

    A : in bit; --
    B : out bit
  );
end entity;
}]
set result [exact_route empty-and-blank $file]
set entity [lindex [dict get $result entities] 0]
equal empty-breaks-entity [dict exists $entity comment] 0
equal blank-transparent-to-item [member_comments [dict get $entity ports]] {{member documentation} {}}
set file [fixture code-projection {-- Author: Ada
entity code_view is
  port (
    -- Signal spelled Sample : in bit
    Sample : in bit -- samples stay attached
  );
end entity;
}]
set result [exact_route code-projection $file]
set entity [lindex [dict get $result entities] 0]
equal exact-line-and-comment [dict get $entity ports] \
    {{name Sample mode in type bit line 5 comment {samples stay attached}}}
set native [model $file]
set source [dict get $native snapshot]
set records [dict get [comments $native] records]
set view [::vhdl_index::compatibility::projection::code_view $source $records \
    [list 0 [dict get $source length]]]
equal scanner-physical-lines [dict get $view text] "\nentity code_view is\nport (\n\nSample : in bit\n);\nend entity;\n"
set payload [comments [model [fixture psl {-- psl assert always ready;
entity code_view is end entity;
}]]]
equal psl-directive [dict get $payload proof status] unsupported
set fixtures [file join $core test experimental fixtures compatibility]
set file [file join $fixtures vector_pipeline.vhd.fixture]
set legacy ::aurig::core::analyze::vhdlscan
set old [$legacy -in $file]
set result [::vhdl_index::compatibility::scan $legacy 1 2008 evidence -in $file]
equal vector-route [dict get $evidence route] experimental
set entity [lindex [dict get $result entities] 0]
equal expected-generics [dict get $entity generics] [list \
    {name WIDTH type positive line 11 init {(2 + 2) * 4} comment {number of input bits}} \
    {name LABEL_TEXT type string line 12 init {"-- protected ""quote"""} comment {number of input bits}} \
    [dict create name RESET_WORD type {bit_vector(7 downto 0)} line 13 init {X"00"} comment {number of input bits}] \
    {name EXTRA type natural line 14 init WIDTH-1}]
equal expected-ports [dict get $entity ports] [list \
    {name CLK mode in type std_logic line 17 init '0' comment clocks} \
    {name CLK_B mode in type std_logic line 17 init '0' comment clocks} \
    {name DATA_X mode in type {std_logic_vector(WIDTH-1 downto 0)} line 18 comment clocks} \
    {name DATA_S mode in type {signed(WIDTH - 1 downto 0)} line 19 comment clocks} \
    {name DATA_U mode out type {unsigned(WIDTH - 1 downto 0)} line 20} \
    {name DATA_CUSTOM mode out type {lane_array(0 to WIDTH-1)} line 21}]
dict set entity ports [lrange [dict get $entity ports] 1 end]
dict set result entities [list $entity]
dict unset old meta parsed_at
dict unset result meta parsed_at
equal exact-other-than-grouped-port $result $old

set inline [exact_route inline [file join $fixtures inline_register.vhd.fixture]]
set entity [lindex [dict get $inline entities] 0]
equal inline-generic [dict get $entity generics] \
    {{name LIMIT type natural line 6 init {(2 + (3 * 4))} comment {arithmetic depth}}}
equal inline-port [dict get $entity ports] \
    {{name Enable mode in type bit line 7 init '1' comment {active level}}}

set file [fixture selected-default {entity constants_demo is
  generic (
    WIDTH : natural := work.constants.WIDTH;
    FACTOR : real := 1.25;
    TAG : string := "data,control.txt"
  );
  port (DATA_IN : in std_logic_vector(work.constants.WIDTH-1 downto 0));
end entity;
}]
set result [exact_route selected-default $file]
set entity [lindex [dict get $result entities] 0]
equal exact-selected-default [dict get [lindex [dict get $entity generics] 0] init] work.constants.WIDTH
equal exact-real-default [dict get [lindex [dict get $entity generics] 1] init] 1.25
equal exact-quoted-punctuation [dict get [lindex [dict get $entity generics] 2] init] {"data,control.txt"}
equal exact-selected-bound [dict get [lindex [dict get $entity ports] 0] type] \
    {std_logic_vector(work.constants.WIDTH-1 downto 0)}

proc compare_refusal {label code reason} {
    set path [fixture $label $code]
    set baseline [$::legacy -in $path]
    set result [::vhdl_index::compatibility::scan $::legacy 1 2008 diagnostic -in $path]
    equal $label/route [dict get $diagnostic route] legacy
    if {[string first $reason [dict get $diagnostic reasons]] < 0} {error [list $label $diagnostic]}
    dict unset baseline meta parsed_at
    dict unset result meta parsed_at
    equal $label/fallback $result $baseline
    puts [list REFUSED $label [dict get $diagnostic reasons]]
}

foreach {label reason body} {
    scalar-range interface-type {generic (A : integer range 0 to 9);}
    multiline-constraint interface-type {port (A : in bit_vector(7
      downto 0));}
    truncated-quoted interface-default {generic (Msg : string := "a&b");}
    shadow-keyword interface-keyword-shadow {generic (Msg : string := "port (fake)");}
    bad-default interface-default-syntax {generic (A : integer := (1 +));}
    deep-default interface-default-syntax {generic (A : integer := (((((((((((((((((1))))))))))))))))));}
    two-on-line interface-item-layout {port (A : in bit; B : out bit);}
    split-group interface-name-anchor {generic (A,
      B : natural);}
    suffix-anchor interface-line-anchor {port (
      DATA : in bit;
      A : in bit
      );}
    same-anchor interface-line-anchor {port (
      A : in bit;
      A : in bit
      );}
} {
    compare_refusal $label "entity control is\n  $body\nend entity;\n" $reason
}
set count 0
foreach type {std_logic_vector signed unsigned lane_array} {
    foreach bound {{WIDTH-1 downto 0} {0 to WIDTH - 1} {7 downto 0}} {
        foreach default {8 {2+2} {((2 + 3)*4)}} {
            foreach {before after} {{} {} {--! @brief vector input} {-- sampled}} {
                foreach inline {0 1} {
                    set code "entity combinations is\n  generic (WIDTH : positive := $default);\n"
                    if {$inline} {
                        append code "$before\n  port (A : in ${type}($bound)); $after\n"
                        set line 4
                    } else {
                        append code "  port (\n$before\n    A : in ${type}($bound) $after\n  );\n"
                        set line 5
                    }
                    append code "end entity;\n"
                    set result [exact_route combination-$count [fixture combination $code]]
                    set entity [lindex [dict get $result entities] 0]
                    set item [dict create name A mode in type "${type}($bound)" line $line]
                    if {$after ne {}} {dict set item comment sampled}
                    equal combination-$count/port [dict get $entity ports] [list $item]
                    incr count
                }
            }
        }
    }
}
equal generated-cases $count 144
puts [list COMBINATORIAL-PASS $count [info patchlevel]]
puts [list COMPATIBILITY-COMMENTS-PASS [info patchlevel]]
