# For the global router of the chip, read by pnr.tcl and eco_place.tcl.
# A wire next to a wide power stripe has to keep a distance of 0.9 um (metal7) or 1.5 um.  The global router does not
# know that, and it promises about 800 tracks of metal8 that don't exist, so they are closed while it runs.
# The widths are measured: with them the router counts as many free tracks as the rules leave.
proc block_beside_power {{grow {metal7 1.0 metal8 1.6 metal9 1.1}}} {
  set block [ord::get_db_block]
  set made {}
  foreach net [$block getNets] {
    if {[$net getSigType] ni {POWER GROUND}} { continue }
    foreach w [$net getSWires] {
      foreach s [$w getWires] {
        if {[$s isVia] || ![dict exists $grow [[$s getTechLayer] getName]]} { continue }
        set l [$s getTechLayer]
        set g [expr {round([dict get $grow [$l getName]] * [$block getDbUnitsPerMicron])}]
        lassign [expr {[$l getDirection] eq "HORIZONTAL" ? [list 0 $g] : [list $g 0]}] gx gy
        lappend made [odb::dbObstruction_create $block $l [expr {[$s xMin] - $gx}] [expr {[$s yMin] - $gy}] \
          [expr {[$s xMax] + $gx}] [expr {[$s yMax] + $gy}]]
      }
    }
  }
  return $made
}
# For the detailed router of the chip.  The first track beside a power stripe can be too close to it, and now and then the
# router ends with a wire there without a word.  A thin blockage on every such track keeps it free, and is far enough
# from the tracks beside it.  pnr.tcl removes the blockages behind the router.
proc close_beside_power {{layers {metal7 metal8 metal9}}} {
  set block [ord::get_db_block]
  set tech [ord::get_db_tech]
  set made 0
  foreach name $layers {
    set l [$tech findLayer $name]
    set across [expr {[$l getDirection] eq "HORIZONTAL"}]
    set grid [$block findTrackGrid $l]
    set tracks [lsort -integer [expr {$across ? [$grid getGridY] : [$grid getGridX]}]]
    set first [lindex $tracks 0]
    set step [expr {[lindex $tracks 1] - $first}]
    set half [expr {[$l getWidth] / 2}]
    set thin [expr {[$l getWidth] / 8}]
    foreach net [$block getNets] {
      if {[$net getSigType] ni {POWER GROUND}} { continue }
      foreach w [$net getSWires] {
        foreach s [$w getWires] {
          if {[$s isVia] || [[$s getTechLayer] getName] ne $name} { continue }
          lassign [expr {$across ? [list [$s yMin] [$s yMax]] : [list [$s xMin] [$s xMax]]}] low high
          set reach [expr {$half + [$l getSpacing]}]
          for {set k [expr {($low - $reach - $first) / $step}]} {$first + $k * $step < $high + $reach} {incr k} {
            set t [expr {$first + $k * $step}]
            if {$t <= $low - $reach || ($t > $low - $half && $t < $high + $half)} { continue }     ;# free, or on the stripe
            if {$across} {
              odb::dbObstruction_create $block $l [$s xMin] [expr {$t - $thin}] [$s xMax] [expr {$t + $thin}]
            } else {
              odb::dbObstruction_create $block $l [expr {$t - $thin}] [$s yMin] [expr {$t + $thin}] [$s yMax]
            }
            incr made
          }
        }
      }
    }
  }
  puts "=== $made pieces of tracks beside power stripes closed for the router"
}
