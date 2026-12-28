# Clock tree of the chip, read by pnr.tcl.  The tree builder of OpenROAD stops to divide at 15 sinks, and the chip has 27, its
# blocks: that gave two buffers with wires of some mm to all of them, and 0.65 ns between the first block and the last.
# Here the blocks are divided in halves until one is left.  Every group has a buffer in its middle, and in front of every
# block there are as many more as it takes to let the clock arrive at the flip-flops of all blocks at the same time.  The
# models of the blocks say how long it takes from their pin to the flip-flops (model_latency in pnr.tcl).
# The wires are on metal7 to metal10, where 1 mm costs next to nothing.

# the free place for a cell that is closest to x, y: the blocks leave rows only between them
proc clock_spot {x y} {
  global clock_rows
  set u [[ord::get_db_block] getDbUnitsPerMicron]
  if {![info exists clock_rows]} {
    set clock_rows {}
    foreach r [[ord::get_db_block] getRows] {
      set b [$r getBBox]
      if {[$b xMax] - [$b xMin] > 12 * $u} { lappend clock_rows [list [$b xMin] [$b yMin] [$b xMax]] }
    }
  }
  set best {1e18 0 0}
  foreach r $clock_rows {
    lassign $r x0 y0 x1
    set xx [expr {max($x0 + $u, min($x, $x1 - 8 * $u))}]
    set d [expr {abs($xx - $x) + abs($y0 - $y)}]
    if {$d < [lindex $best 0]} { set best [list $d $xx $y0] }
  }
  return [lrange $best 1 2]
}
# a buffer at x, y behind net; returns the net behind it
proc clock_buffer {master net x y} {
  global clock_n
  set b [ord::get_db_block]
  incr clock_n
  set c [odb::dbInst_create $b [[ord::get_db] findMaster $master] chipclk_$clock_n]
  set q [odb::dbNet_create $b chipclk_net_$clock_n]
  $q setSigType CLOCK
  $c setSourceType TIMING
  [$c findITerm A] connect $net
  [$c findITerm Z] connect $q
  $c setLocation {*}[clock_spot $x $y]
  $c setPlacementStatus PLACED
  return $q
}
# net starts at fx, fy; sinks: {block x y} ..
proc clock_branch {net fx fy sinks} {
  global clock_leaf
  set u [[ord::get_db_block] getDbUnitsPerMicron]
  set xs [lsort -integer [lmap s $sinks {lindex $s 1}]]
  set ys [lsort -integer [lmap s $sinks {lindex $s 2}]]
  set x [expr {([lindex $xs 0] + [lindex $xs end]) / 2}]
  set y [expr {([lindex $ys 0] + [lindex $ys end]) / 2}]
  set far [expr {int((abs($x - $fx) + abs($y - $fy)) / (1200.0 * $u))}]
  for {set i 1} {$i <= $far} {incr i} {
    set f [expr {double($i) / ($far + 1)}]
    set net [clock_buffer BUF_X16 $net [expr {int($fx + $f * ($x - $fx))}] [expr {int($fy + $f * ($y - $fy))}]]
  }
  if {[llength $sinks] == 1} {
    set b [lindex $sinks 0 0]
    set clock_leaf($b) [list $net $x $y]            ;# more buffers go in here
    set q [clock_buffer BUF_X16 $net $x $y]
    [[[ord::get_db_block] findInst $b] findITerm clk] connect $q
    return
  }
  set net [clock_buffer BUF_X16 $net $x $y]
  set k [expr {[lindex $xs end] - [lindex $xs 0] > [lindex $ys end] - [lindex $ys 0] ? 1 : 2}]
  set l [lsort -integer -index $k $sinks]
  set half [expr {[llength $l] / 2}]
  clock_branch $net $x $y [lrange $l 0 [expr {$half - 1}]]
  clock_branch $net $x $y [lrange $l $half end]
}
# block -> ns from its pin to its flip-flops
proc clock_inside {} {
  foreach m $::env(MACROS) {
    set f [open $m.lib]
    if {![regexp {timing_type : max_clock_tree_path;.*?values\("([0-9.]+)"\)} [read $f] - ns]} { puts "$m: no clock delay"; exit 1 }
    close $f
    set r(vg_top_[file tail $m]) $ns
  }
  return [array get r]
}
proc chip_clock {move} {
  global clock_leaf clock_n
  set block [ord::get_db_block]
  set net [$block findNet clk]
  set clock_n 0
  set sinks {}
  foreach t [$net getITerms] {
    set b [$t getBBox]
    lappend sinks [list [[$t getInst] getName] [expr {([$b xMin] + [$b xMax]) / 2}] [expr {([$b yMin] + [$b yMax]) / 2}]]
    $t disconnect
  }
  set p [[lindex [$net getBTerms] 0] getBBox]
  $net setSigType CLOCK
  clock_branch $net [$p xMin] [$p yMin] $sinks
  puts "clock tree of the chip: $clock_n buffers for [llength $sinks] blocks"
  set_propagated_clock [all_clocks]
  array set inside [clock_inside]
  # clock.txt: some blocks have too little time on one side and plenty on the other, so their clock comes later
  foreach s $sinks {
    set b [lindex $s 0]
    set inside($b) [expr {$inside($b) - [block_option later 0 [string range $b 7 end]]}]
  }
  for {set i 1} {$i <= 8} {incr i} {
    global_connect
    detailed_placement {*}$move
    estimate_parasitics -placement
    foreach s $sinks {
      set b [lindex $s 0]
      set at($b) [expr {[get_property [get_pins $b/clk] arrival_max_rise] + $inside($b)}]
    }
    set l [lsort -real [lmap {b v} [array get at] {set v}]]
    set last [lindex $l end]
    puts "clock of the blocks, round $i: flip-flops, without what is later on purpose, at [format {%.3f to %.3f} [lindex $l 0] $last] ns"
    set more 0
    foreach s $sinks {
      set b [lindex $s 0]
      lassign $clock_leaf($b) net x y
      # a BUF_X4 in such a chain takes 0.023 ns; at first some less than needed, as the last ones count exactly
      set n [expr {int(($last - $at($b)) / ($i < 3 ? 0.027 : 0.023))}]
      if {!$n} { continue }
      # the net can feed another branch as well: only the way to this block gets longer
      set mine [clock_way $block $b $net]
      set q $net
      for {set j 0} {$j < $n} {incr j} { set q [clock_buffer BUF_X4 $q $x $y] }
      $mine disconnect
      $mine connect $q
      set clock_leaf($b) [list $q $x $y]
      incr more $n
    }
    puts "    $more buffers more"
    if {!$more} { break }
  }
  ports_clock
}
# input of the last buffer in front of a block
proc clock_way {block b net} {
  set out [[$block findInst $b] findITerm clk]
  set d [[$out getNet] getFirstOutput]
  set a [[$d getInst] findITerm A]
  if {[[$a getNet] getName] ne [$net getName]} { puts "$b: clock tree is not what it should be"; exit 1 }
  return $a
}
# The ports belong to clock io: whatever sits around the chip has its flip-flops behind such a tree as well.  Its delay is
# the mean of all blocks.  Behind the router this comes again with the real wires: the estimate was 0.05 ns too long, for all
# blocks alike, and at the ports these 0.05 ns would be missing or be too many.
proc ports_clock {} {
  array set inside [clock_inside]
  set sum 0.0
  foreach b [array names inside] { set sum [expr {$sum + [get_property [get_pins $b/clk] arrival_max_rise] + $inside($b)}] }
  set ns [format %.4f [expr {$sum / [array size inside]}]]
  set_clock_latency $ns [get_clocks io]
  puts "clock of the ports: $ns ns"
}
