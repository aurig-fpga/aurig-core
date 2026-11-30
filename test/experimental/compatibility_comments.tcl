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
puts [list COMPATIBILITY-COMMENTS-PASS [info patchlevel]]
