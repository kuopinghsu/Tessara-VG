# Timing of the finished chip, runs in OpenSTA.
#   MODE flat     the blocks in FLAT (default: all) with every gate and their extracted wires, the others as models
#   MODE model    the chip with the timing models of the blocks
# Environment: BLOCKS (names), PERIOD.  Output: worst slacks, slowest paths, paths between blocks.
set all /build/blocks       ;# vg_top.sdc has variables of its own, b is one
set mode [expr {[info exists ::env(MODE)] ? $::env(MODE) : "flat"}]
set flat [expr {$mode ne "flat" ? {} : [info exists ::env(FLAT)] ? $::env(FLAT) : $::env(BLOCKS)}]
read_liberty $::env(PDK)/lib/NangateOpenCellLibrary_typical.lib
foreach l [glob /sram/*.lib] { read_liberty $l }
foreach n $::env(BLOCKS) {
  if {$n ni $flat} { read_liberty $all/$n/out/$n.lib; continue }
  exec grep -v "^ FILLCELL" $all/$n/out/$n.v > /tmp/$n.[pid].v      ;# half of the cells, without function
  read_verilog /tmp/$n.[pid].v
  file delete /tmp/$n.[pid].v
}
read_verilog $all/top/out/vg_top.v
link_design vg_top
if {[llength $flat]} {
  # configuration flip-flops: blocks/<b>/static.txt has the names inside the block
  set ::env(STATIC_CELLS) /tmp/static_[pid].txt
  set f [open $::env(STATIC_CELLS) w]
  foreach n $flat {
    set g [open $all/$n/static.txt]
    foreach c [split [string trim [read $g]] "\n"] { if {$c ne ""} { puts $f "vg_top_$n/$c" } }
    close $g
  }
  close $f
}
if {[llength $flat] < [llength $::env(BLOCKS)]} { set ::env(QUIET_DIR) $all }
source /scripts/vg_top.sdc
set_propagated_clock [get_clocks clk]
# the ports: the outside is behind a clock tree as long as this one
set f [open $all/top/out/final.sdc]
if {![regexp {set_clock_latency ([0-9.]+) \[get_clocks \{io\}\]} [read $f] - ns]} { puts "Error: no clock delay of the ports"; exit 1 }
close $f
set_clock_latency $ns [get_clocks io]
# -reduce: a third less memory, and the same times to the last digit
foreach n $flat { read_spef -reduce -path vg_top_$n $all/$n/out/$n.spef }
# A wire that goes into such a block has a piece in each file, and the tool would count none of them.
set wires $all/top/out/vg_top.spef
if {[llength $flat]} {
  set wires /tmp/joined_[pid].spef
  puts [exec python3 /scripts/join_spef.py $all $wires {*}$flat]
}
read_spef -reduce $wires
if {[llength $flat]} { file delete $wires $::env(STATIC_CELLS) }
puts "=== $mode"
report_worst_slack -max -digits 3
report_worst_slack -min -digits 3
report_tns -digits 3
report_clock_skew
# A latch that is open when the data arrive has a slack of 0, always.  What is left at all other ends of paths:
set least 99
foreach p [concat [all_registers -edge_triggered -data_pins] [get_pins -hierarchical */E] [all_outputs]] {
  if {![catch {get_property $p slack_max} v] && [string is double -strict $v] && $v < $least} { set least $v; set end $p }
}
puts "=== flip-flops, gates of clocks and ports: [format %.3f $least] at [get_property $end full_name]"
puts "=== slowest paths"
report_checks -path_delay max -group_path_count 20 -unique -fields {slew cap fanout} -digits 3
puts "=== shortest paths"
report_checks -path_delay min -group_path_count 5 -unique -digits 3
report_check_types -max_slew -max_cap -violators
puts "=== done"
exit
