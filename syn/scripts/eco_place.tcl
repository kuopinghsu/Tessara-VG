# Second part of the repair (see eco.tcl): the changes of OUT/eco/cells.txt.
#   <cell> <master>        the cell gets this master
#   + <cell>/<pin> <master>  a buffer of this kind in front of the pin
#   ~ <net> ..             these nets are routed again
#   layers <from>-<to>     layers for the nets that are routed again, else all but metal1
#   OUT/route.odb -> OUT/eco/groute.odb: the nets of these cells have no wires, but new guides
# It has to be the database that the router wrote.  Extraction sorts the wires anew, and in final.odb the router
# takes them for something else: it stops with "non-orthogonal wire" or finds hundreds of thousands of violations.
set pdk $::env(PDK)
set out $::env(OUT)
set maxlayer [expr {[info exists ::env(MAXLAYER)] ? $::env(MAXLAYER) : "metal7"}]
set_thread_count [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 4}]
read_liberty $pdk/lib/NangateOpenCellLibrary_typical.lib
foreach m $::env(MACROS) { read_liberty $m.lib }
read_db $out/route.odb
source $out/groute.sdc
source $pdk/setRC.tcl
set block [ord::get_db_block]
set f [open $out/eco/cells.txt]
set changes [split [string trim [read $f]] "\n"]
close $f
set chip [expr {$maxlayer eq "metal10"}]
set layers metal2-$maxlayer

# ---- places ---------------------------------------------------------------------------------------
# A stronger cell is wider.  It goes to the nearest gap that is wide enough; no other cell moves.
set site [[lindex [$block getRows] 0] getSite]
set step [$site getWidth]
set height [$site getHeight]
foreach r [$block getRows] {
  set b [$r getBBox]
  lappend row([$b yMin]) [list [$b xMin] [$b xMax] [$r getOrient]]
}
foreach i [$block getInsts] {
  set b [$i getBBox]
  if {[$b yMax] - [$b yMin] == $height} { lappend used([$b yMin]) [list [$b xMin] [$b xMax] [$i getName]] }
}
# gaps of the row at y that hold a width w: {distance to (x0, y0), x, y, orientation}
proc gaps {y w x0 y0 self} {
  if {![info exists ::row($y)]} { return {} }
  set l {}
  foreach part $::row($y) {
    lassign $part low high orient
    set at $low
    set cells [expr {[info exists ::used($y)] ? [lsort -integer -index 0 $::used($y)] : {}}]
    foreach c [concat $cells [list [list $high $high {}]]] {
      lassign $c from to name
      if {$name eq $self || $to < $low || $from > $high} { continue }
      if {$from - $at >= $w} {
        set x [expr {min(max($x0, $at), $from - $w)}]
        set x [expr {$low + ($x - $low) / $::step * $::step}]
        lappend l [list [expr {abs($x - $x0) + abs($y - $y0)}] $x $y $orient]
      }
      set at [expr {max($at, $to)}]
    }
  }
  return $l
}
set nets {}
set moved 0
set made 0
foreach change $changes {
  lassign $change name master
  if {$name eq "layers"} { set layers $master; continue }
  if {$name eq "~"} {
    foreach n [lrange $change 1 end] {
      set net [$block findNet $n]
      if {$net eq "NULL"} { puts "$n: no such net"; exit 1 }
      if {$net ni $nets} { lappend nets $net }
    }
    continue
  }
  if {$name eq "+"} {
    lassign $change - pin master
    set i [$block findInst [string range $pin 0 [string last / $pin]-1]]
    if {$i eq "NULL"} { puts "$pin: not found"; exit 1 }
    set t [$i findITerm [string range $pin [string last / $pin]+1 end]]
    lassign [$i getLocation] x0 y0
    set name eco_buffer_$made
    while {[$block findInst $name] ne "NULL"} { set name eco_buffer_[incr made] }
    set i [odb::dbInst_create $block [[ord::get_db] findMaster $master] $name]
    set net [odb::dbNet_create $block ${name}_net]
    [$i findITerm A] connect [$t getNet]
    [$i findITerm Z] connect $net
    $t disconnect
    $t connect $net
    $i setSourceType TIMING
    $i setLocation $x0 $y0
    $i setPlacementStatus PLACED
    if {![info exists used($y0)]} { set used($y0) {} }
  } else {
    set i [$block findInst $name]
    if {$i eq "NULL"} { puts "$name: not found"; exit 1 }
    lassign [$i getLocation] x0 y0
    if {![$i swapMaster [[ord::get_db] findMaster $master]]} { puts "$name: can't become $master"; exit 1 }
  }
  set w [[$i getMaster] getWidth]
  set l {}
  for {set k -8} {$k <= 8} {incr k} { lappend l {*}[gaps [expr {$y0 + $k * $height}] $w $x0 $y0 [$i getName]] }
  if {![llength $l]} { puts "$name: no gap nearby"; exit 1 }
  lassign [lindex [lsort -integer -index 0 $l] 0] distance x y orient
  if {$y != $y0 || [lindex $change 0] eq "+"} { $i setOrient $orient }
  $i setLocation $x $y
  set used($y0) [lsearch -all -inline -not -exact -index 2 $used($y0) [$i getName]]
  lappend used($y) [list $x [expr {$x + $w}] [$i getName]]
  set moved [expr {max($moved, $distance)}]
  foreach t [$i getITerms] {
    set net [$t getNet]
    if {$net ne "NULL" && ![$net isSpecial] && $net ni $nets} { lappend nets $net }
  }
}
puts "the longest move: [format %.2f [expr {1.0 * $moved / [$block getDbUnitsPerMicron]}]] um"
foreach net $nets { if {[$net getWire] ne "NULL"} { odb::dbWire_destroy [$net getWire] } }
global_connect
check_placement -verbose

# ---- guides for the router, which keeps the nets that have wires ------------------------------------
set_routing_layers -signal $layers -clock [expr {$chip ? "metal7" : "metal4"}]-$maxlayer
if {$chip} { source /scripts/chip_power.tcl }
set beside [expr {$chip ? [block_beside_power] : {}}]
# As in pnr.tcl, part of the tracks is held back.  The wires that stay take whole tracks here, so in the end a spot may be
# too full by this count; whether there is room is up to the detailed router.
foreach {low high more} {0.5 0.25 {}  0.3 0.1 {}  0.1 0.05 -allow_congestion} {
  set_global_routing_layer_adjustment metal2-metal3 $low
  set_global_routing_layer_adjustment metal4-$maxlayer $high
  if {$chip} { set_global_routing_layer_adjustment metal7-metal10 0 }
  set failed [catch {global_route -congestion_iterations 15 -resistance_aware -verbose {*}$more} message]
  puts "=== global routing, $low and $high of the tracks held back: [expr {$failed ? $message : "done $more"}]"
  if {!$failed} { break }
}
if {$failed} { exit 1 }
foreach o $beside { odb::dbObstruction_destroy $o }
if {$chip} { close_beside_power }
# The database keeps the range, and the detailed router obeys it for all wires: it stops at guides of other nets outside of
# it, and finds no way around at pins that are close together.  Only the guides had to be limited.
set_routing_layers -signal metal2-$maxlayer -clock [expr {$chip ? "metal7" : "metal4"}]-$maxlayer
set f [open $out/eco/nets.txt w]          ;# for eco_keep.py
foreach net $nets { puts $f [$net getName] }
close $f
write_db $out/eco/groute.odb.part
file rename -force $out/eco/groute.odb.part $out/eco/groute.odb
puts "=== [llength $changes] changes, [llength $nets] nets to route"
exit
