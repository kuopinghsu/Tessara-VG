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
