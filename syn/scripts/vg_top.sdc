# Constraints of vg_top.  Used by OpenSTA after synthesis and by OpenROAD.
set period [expr {[info exists ::env(PERIOD)] ? $::env(PERIOD) : 2.0}]
create_clock -name clk -period $period [get_ports clk]
create_clock -name io -period $period   ;# of the ports: it gets the delay of the clock tree (chip_clock.tcl), as in block.sdc
set_clock_uncertainty [expr {[info exists ::env(UNCERTAINTY)] ? $::env(UNCERTAINTY) : 0.05}] [get_clocks {clk io}]
set_clock_transition 0.05 [get_clocks clk]

# AXI ports: a quarter of the clock on each side is outside
set ins [list]
foreach p [all_inputs -no_clocks] { if {[get_property $p full_name] ne "rst_n"} { lappend ins $p } }
set_input_delay [expr {0.25 * $period}] -clock io $ins
set_output_delay [expr {0.25 * $period}] -clock io [all_outputs]
set_driving_cell -lib_cell BUF_X4 $ins
set_load 10 [all_outputs]

# asynchronous reset, synchronised by vg_rst_sync
set_false_path -from [get_ports rst_n]

# Configuration: the registers change at least four clocks before they are copied (GO_LAT in vg_regs),
# the copies four clocks before a unit uses them (LAT in vg_ctl).  synth.py lists the flip-flops.
if {[info exists ::env(STATIC_CELLS)] && [file exists $::env(STATIC_CELLS)]} {
  set f [open $::env(STATIC_CELLS)]
  set st [list]
  foreach n [split [string trim [read $f]] "\n"] {
    set c [get_cells -quiet $n]
    if {[llength $c]} { lappend st [lindex $c 0] }
  }
  close $f
  puts "static flip-flops: [llength $st]"
  if {[llength $st]} {
    set_multicycle_path 4 -setup -from $st
    set_multicycle_path 3 -hold -from $st
  }
}

# The same where the blocks are only timing models, without such flip-flops: blocks/<b>/quiet.txt has the inputs of
# a block that depend on nothing else.  The exception hangs on the output that drives them, because buffers may come between.
if {[info exists ::env(QUIET_DIR)]} {
  set st [list]
  foreach q [lsort [glob $::env(QUIET_DIR)/*/quiet.txt]] {
    set f [open $q]
    set b vg_top_[file tail [file dirname $q]]
    foreach n [split [string trim [read $f]] "\n"] {
      set p [get_pins -quiet $b/$n]
      if {![llength $p]} { continue }
      foreach d [get_pins -quiet -of_objects [get_nets -of_objects $p]] {
        if {[get_property $d direction] ne "output"} { continue }
        set k [get_property $d full_name]
        if {![info exists quiet($k)]} { set quiet($k) 1; lappend st $d }
      }
    }
    close $f
  }
  puts "static wires between the blocks: [llength $st]"
  if {[llength $st]} {
    set_multicycle_path 4 -setup -through $st
    set_multicycle_path 3 -hold -through $st
  }
}
