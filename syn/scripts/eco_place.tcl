# Second part of the repair (see eco.tcl): the cells of OUT/eco/cells.txt get their new masters.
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
foreach change $changes {
  lassign $change name master
  set i [$block findInst $name]
  if {$i eq "NULL"} { puts "$name: not found"; exit 1 }
  lassign [$i getLocation] x0 y0
  if {![$i swapMaster [[ord::get_db] findMaster $master]]} { puts "$name: can't become $master"; exit 1 }
  set w [[$i getMaster] getWidth]
  set l {}
  for {set k -8} {$k <= 8} {incr k} { lappend l {*}[gaps [expr {$y0 + $k * $height}] $w $x0 $y0 [$i getName]] }
  if {![llength $l]} { puts "$name: no gap nearby"; exit 1 }
  lassign [lindex [lsort -integer -index 0 $l] 0] distance x y orient
  if {$y != $y0} { $i setOrient $orient }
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
set_routing_layers -signal metal2-$maxlayer -clock metal4-$maxlayer
# As in pnr.tcl, part of the tracks is held back.  The wires that stay take whole tracks here, so in the end a spot may be
# too full by this count; whether there is room is up to the detailed router.
foreach {low high more} {0.5 0.25 {}  0.3 0.1 {}  0.1 0.05 -allow_congestion} {
  set_global_routing_layer_adjustment metal2-metal3 $low
  set_global_routing_layer_adjustment metal4-$maxlayer $high
  set failed [catch {global_route -congestion_iterations 15 -resistance_aware -verbose {*}$more} message]
  puts "=== global routing, $low and $high of the tracks held back: [expr {$failed ? $message : "done $more"}]"
  if {!$failed} { break }
}
if {$failed} { exit 1 }
write_db $out/eco/groute.odb.part
file rename -force $out/eco/groute.odb.part $out/eco/groute.odb
puts "=== [llength $changes] cells changed, [llength $nets] nets to route"
exit
