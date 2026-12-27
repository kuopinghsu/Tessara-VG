# Repair of a routed block that misses its timing by a little: cells with too much load and a few on the failing
# paths become stronger, and only the nets of these cells are routed again.  Everything else keeps its place and wires.
# This part finds the cells: OUT/final.odb, OUT/<block>.spef -> OUT/eco/cells.txt, one cell and its new master per line.
# eco_place.tcl puts them in, and eco.sh runs all of it.  Settings: GOAL, the slack to reach in ns.
set pdk $::env(PDK)
set out $::env(OUT)
set top $::env(TOP)
proc env {name default} { return [expr {[info exists ::env($name)] ? $::env($name) : $default}] }
set goal [env GOAL 0.02]
set_thread_count [env THREADS 4]

# ---- the block with its real wires ----------------------------------------------------------------
read_liberty $pdk/lib/NangateOpenCellLibrary_typical.lib
foreach m $::env(MACROS) { read_liberty $m.lib }
read_db $out/final.odb
source $out/groute.sdc
if {[file exists [env IO_BUDGET ""]]} { source $::env(IO_BUDGET) }
source $pdk/setRC.tcl
read_spef $out/$top.spef
set_clock_uncertainty -setup [env UNCERTAINTY 0.05] [all_clocks]
set hold [worst_slack -min]
puts "=== before: worst slack [format %.3f [worst_slack -max]], sum [format %.2f [total_negative_slack -max]], hold [format %.3f $hold]"

# ---- which cells ----------------------------------------------------------------------------------
foreach c [get_lib_cells NangateOpenCellLibrary/*] { set known([get_property $c name]) 1 }
# The next three sizes.  Clock cells and latches stay: they belong to the clock tree and to the hold times.
proc stronger {master} {
  if {![regexp {^(.*)_X([0-9]+)$} $master - base x] || [regexp {^(CLK|DLH|DLL|TLAT|FILL|TAP)} $base]} { return {} }
  set l {}
  foreach f {2 4 8} {
    set m ${base}_X[expr {$x * $f}]
    if {[info exists ::known($m)] && $m ne "OAI221_X4"} { lappend l $m }    ;# that one breaks the design rules
  }
  return $l
}
# outputs that drive more than the library allows, or whose signals change too slowly: {cell, how far beyond}
proc overloaded {} {
  with_output_to_variable text { report_check_types -max_capacitance -max_slew -violators }
  set l {}
  foreach line [split $text "\n"] {
    if {![regexp {^(\S+)/(\S+)\s+([0-9.]+)\s+([0-9.]+)\s+-[0-9.]+ \(VIOLATED\)} $line - cell pin limit value]} { continue }
    if {$limit > 0 && $pin in {Z ZN Q QN S CO}} { lappend l [list $cell [expr {$value / $limit}]] }
  }
  return $l
}
# A net that is routed again gets other detours.  In a big one with little time left that costs more than a stronger
# cell gains, so its cells stay as they are: slack of the net below 0.12 ns, more than BIG_NET pins.
proc delicate {cell} {
  foreach pin [get_pins -of_objects [get_cells $cell]] {
    set net [get_nets -of_objects $pin]
    if {![llength $net]} { continue }
    if {[llength [get_pins -of_objects $net]] <= [env BIG_NET 40]} { continue }
    if {[catch {get_property $pin slack_max} own] || ![string is double -strict $own]} { set own 99 }
    foreach driver [get_pins -of_objects $net -filter "direction==output"] {
      if {![catch {get_property $driver slack_max} v] && [string is double -strict $v]} { set own [expr {min($own, $v)}] }
    }
    if {$own < 0.12} { return 1 }
  }
  return 0
}
set changes {}
set kept 0
# A stronger cell is a bigger load itself, so there is a second round.
puts "[llength [overloaded]] outputs with too much load"
foreach round {1 2} {
  foreach o [overloaded] {
    lassign $o cell excess
    set was [get_property [get_cells $cell] ref_name]
    set m ""
    foreach m [stronger $was] {
      if {[regsub {.*_X} $m ""] >= $excess * [regsub {.*_X} $was ""]} { break }
    }
    if {$m eq "" || $excess < [env OVERLOAD 1.1]} { continue }
    if {[delicate $cell]} { incr kept; continue }
    replace_cell [get_cells $cell] NangateOpenCellLibrary/$m
    if {[worst_slack -min] < min($hold, 0)} {
      replace_cell [get_cells $cell] NangateOpenCellLibrary/$was
    } elseif {$cell ni $changes} { lappend changes $cell }
  }
}
puts "=== [llength $changes] cells got stronger because of their load, $kept stay at big nets, [llength [overloaded]] outputs with too much load are left"

# An open latch has a slack of 0, always.  So only flip-flops, clock gates and outputs count.
set ends {}
foreach pin [concat [all_registers -edge_triggered -data_pins] [get_pins -hierarchical */E] [all_outputs]] {
  if {[catch {get_property $pin slack_max} v] || ![string is double -strict $v]} { continue }
  if {$v < $goal + 0.03} { lappend ends $pin }    ;# those that a change could push below the goal, too
}
proc missing {} {
  set sum 0.0
  foreach e $::ends {
    set v [get_property $e slack_max]
    if {$v < $::goal} { set sum [expr {$sum + $::goal - $v}] }
  }
  return $sum
}
set tried {}
set now [missing]
puts "[llength $ends] ends of paths are close, [format %.3f $now] ns missing to $goal ns"
for {set n 0} {$now > 0.0005 && $n < 200} {incr n} {
  set worst $goal
  foreach e $ends {
    set v [get_property $e slack_max]
    if {$v < $worst && !([get_property $e full_name] in $tried)} { set worst $v; set end $e }
  }
  if {$worst >= $goal} { break }
  # names first: a change makes the path invalid
  set cells {}
  foreach p [get_property [lindex [find_timing_paths -path_delay max -to $end] 0] points] {
    if {[catch {get_property [get_property $p pin] full_name} name] || ![string match */* $name]} { continue }
    set cell [string range $name 0 [string last / $name]-1]
    if {$cell ni $cells} { lappend cells $cell }
  }
  set best $now
  set pick {}
  # cells at big nets only if no other one helps
  set easy {}
  set hard {}
  foreach cell $cells { if {[delicate $cell]} { lappend hard $cell } else { lappend easy $cell } }
  foreach cell [concat $easy - $hard] {
    if {$cell eq "-"} { if {$pick eq ""} { continue } else { break } }
    set was [get_property [get_cells $cell] ref_name]
    foreach m [stronger $was] {
      replace_cell [get_cells $cell] NangateOpenCellLibrary/$m
      set v [missing]
      if {$v < $best - 0.002} { set best $v; set pick [list $cell $was $m] }
      replace_cell [get_cells $cell] NangateOpenCellLibrary/$was
    }
  }
  if {$pick eq ""} {
    puts "  [get_property $end full_name] stays at [format %.3f $worst]"
    lappend tried [get_property $end full_name]
    continue
  }
  lassign $pick cell was m
  replace_cell [get_cells $cell] NangateOpenCellLibrary/$m
  set now [missing]
  if {$cell ni $changes} { lappend changes $cell }
  puts "  $cell: $was -> $m, [format %.3f $now] ns missing"
}
puts "=== with the old wires: worst slack [format %.3f [worst_slack -max]], sum [format %.2f [total_negative_slack -max]], hold [format %.3f [worst_slack -min]]"
if {![llength $changes]} { puts "=== nothing to change"; exit }
if {[worst_slack -min] < min($hold, 0)} { puts "=== hold times would suffer"; exit 1 }

file mkdir $out/eco
set f [open $out/eco/cells.txt w]
foreach cell $changes { puts $f "$cell [get_property [get_cells $cell] ref_name]" }
close $f
puts "=== [llength $changes] cells to change"
exit
