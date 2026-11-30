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
puts [list COMPATIBILITY-COMMENTS-PASS [info patchlevel]]
