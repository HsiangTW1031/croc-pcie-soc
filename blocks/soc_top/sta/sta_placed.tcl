# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Placement-based timing of croc_pcie_soc with OpenROAD: the step between the
# post-synthesis STA (sta_post_syn.tcl, ideal clocks, no wires, no buffer
# trees) and a full place and route, which this project does not do.
#
#   floorplan (55 % utilisation, SRAM macros in rows from the top edge, pins placed)
#   -> buffer the high-fanout nets (reset tree) -> global placement
#   -> wire parasitics from placement -> repair slew / cap / fanout
#   -> clock tree synthesis, propagated clocks -> setup and hold repair
#   -> detailed placement (legal) -> STA at tt (setup, hold) and ff (hold)
#
# Wires: Steiner-tree estimate on Metal3 RC (no routing). The steps and
# their order follow Croc's openroad/scripts (02_placement, 03_cts), with the
# pad ring, power grid and routing left out.
# Run from blocks/soc_top/sta:  openroad -no_splash -exit sta_placed.tcl
# Reports: ./reports/cts_*.rpt (after CTS, before timing repair) and
#          ./reports/placed_*.rpt (final)
# Env: SYS_PERIOD_NS (clk_sys period, read by the SDC; run_sta.sh sets the
#      sign-off period, 16 ns), PNR_THREADS (4), SETUP_PASSES (300),
#      REPAIR_TNS (0 = worst path of each endpoint group only),
#      PLACED_FROM=cts (resume from the CTS checkpoint)

set root    [file normalize ../../..]
set pdk     $root/rtl/soc_platform/croc/ihp13/pdk
set netlist [expr {[info exists ::env(NETLIST)] ? $::env(NETLIST) : "$root/blocks/soc_top/syn/out/croc_pcie_soc_yosys.v"}]
set rep     reports
file mkdir $rep
set threads [expr {[info exists ::env(PNR_THREADS)] ? $::env(PNR_THREADS) : 4}]
set_thread_count $threads
# timing repair effort (OpenROAD repair_timing -max_passes, -repair_tns)
set setup_passes [expr {[info exists ::env(SETUP_PASSES)] ? $::env(SETUP_PASSES) : 300}]
# timing-driven placement (TIMING_DRIVEN=0: wire length only)
set timing_driven [expr {[info exists ::env(TIMING_DRIVEN)] ? $::env(TIMING_DRIVEN) : 1}]
set repair_tns   [expr {[info exists ::env(REPAIR_TNS)] ? $::env(REPAIR_TNS) : 0}]

# ---- technology (as Croc's init_tech.tcl) ----
set libs_tt [concat $pdk/lib/ez130_8t_tt_1p20v_25c.lib [lsort [glob $pdk/lib/RM_IHPSG13_1P_*_typ_1p20V_25C.lib]]]
set libs_ff [concat $pdk/lib/ez130_8t_ff_1p32v_m40c.lib [lsort [glob $pdk/lib/RM_IHPSG13_1P_*_fast_1p32V_m55C.lib]]]
foreach f [concat $libs_tt $libs_ff] { read_liberty $f }

proc stage {msg} { utl::report "==== $msg ([clock format [clock seconds] -format %T])" }
file mkdir work
# Slack that repair aims for: setup leaves room for routing, hold for the
# legalization of the cells after the repair (ns)
set setup_margin 1.0
set hold_margin  0.05
# Slew and capacitance are repaired to this much below their limits (percent),
# because the legalization that follows moves cells and makes nets longer.
set drv_margin 20
# PLACED_FROM=cts: resume from the checkpoint written after clock tree
# synthesis (work/croc_pcie_soc_cts.odb), to try timing repair settings
set from_cts [expr {[info exists ::env(PLACED_FROM)] && $::env(PLACED_FROM) eq "cts"}]
if {$from_cts} {
  read_db work/croc_pcie_soc_cts.odb
} else {
  read_lef $pdk/lef/ez130_cmos5l_tech.lef
  read_lef $pdk/lef/ez130_8t.lef
  foreach f [lsort [glob $pdk/lef/RM_IHPSG13_1P_*.lef]] { read_lef $f }
  read_verilog $netlist
  link_design croc_pcie_soc
}
read_sdc $root/blocks/soc_top/constraints/croc_pcie_soc.sdc
# two scenes: tt (setup and hold), ff (hold)
define_scene tt -liberty $libs_tt
define_scene ff -liberty $libs_ff
set_wire_rc -clock  -layer Metal3
set_wire_rc -signal -layer Metal3

# ---- reports ----
proc note {file msg} {
  set f [open $file a]; puts $f $msg; close $f
  puts $msg
}
# write_reports <tag>: <tag>_summary, _setup_tt, _hold_tt, _hold_ff, _checks
proc write_reports {tag what} {
  global rep netlist core_txt
  set sum $rep/${tag}_summary.rpt
  foreach f [list $sum $rep/${tag}_setup_tt.rpt $rep/${tag}_hold_tt.rpt $rep/${tag}_hold_ff.rpt $rep/${tag}_checks.rpt] { file delete -force $f }
  note $sum "croc_pcie_soc placement-based STA (OpenROAD [ord::openroad_version]): $what"
  note $sum "netlist: [file tail $netlist], propagated clocks after CTS, Steiner wire estimate (Metal3 RC)"
  note $sum $core_txt
  note $sum "\n== design area / utilisation =="
  report_design_area >> $sum
  note $sum "\n== worst slack and TNS, all scenes =="
  report_worst_slack -max -digits 3 >> $sum
  report_worst_slack -min -digits 3 >> $sum
  report_tns -max -digits 3 >> $sum
  report_tns -min -digits 3 >> $sum
  note $sum "\n== clock skew =="
  report_clock_skew -setup >> $sum
  report_clock_skew -hold >> $sum
  note $sum "\n== clock latency (min / max insertion delay) =="
  report_clock_latency >> $sum
  foreach sc {tt ff} {
    note $sum "\n== worst setup endpoint per path group, scene $sc =="
    report_checks -path_delay max -scenes $sc -group_path_count 1 -format end >> $sum
    note $sum "\n== worst hold endpoint per path group, scene $sc =="
    report_checks -path_delay min -scenes $sc -group_path_count 1 -format end >> $sum
  }
  note $sum "\n== design rule violations =="
  report_check_types -max_slew -max_capacitance -max_fanout -violators >> $sum
  report_checks -path_delay max -scenes tt -group_path_count 10 -fields {slew cap fanout} -digits 3 > $rep/${tag}_setup_tt.rpt
  report_checks -path_delay min -scenes tt -group_path_count 10 -digits 3 > $rep/${tag}_hold_tt.rpt
  report_checks -path_delay min -scenes ff -group_path_count 10 -digits 3 > $rep/${tag}_hold_ff.rpt
  check_setup -verbose > $rep/${tag}_checks.rpt
  report_check_types -max_slew -max_capacitance -max_fanout -violators -verbose >> $rep/${tag}_checks.rpt
}

if {!$from_cts} {
# ---- floorplan ----
stage "floorplan"
initialize_floorplan -utilization 55 -aspect_ratio 1 -core_space 20 -site CoreSite
make_tracks
set core [ord::get_core_area]
set cx0 [lindex $core 0]; set cy0 [lindex $core 1]
set cx1 [lindex $core 2]; set cy1 [lindex $core 3]
utl::report "core area: [format %.1f [expr $cx1-$cx0]] x [format %.1f [expr $cy1-$cy0]] um"

# SRAM macros in rows from the top edge of the core, tallest first
set macros {}
foreach inst [[ord::get_db_block] getInsts] {
  set m [$inst getMaster]
  if {[string match "RM_IHPSG13_*" [$m getName]]} {
    lappend macros [list [$inst getName] [ord::dbu_to_microns [$m getWidth]] [ord::dbu_to_microns [$m getHeight]]]
  }
}
set macros [lsort -index 0 $macros]
set macros [lsort -real -decreasing -index 2 $macros]
puts "macros: [llength $macros]"
set x [expr $cx0 + 40]; set y [expr $cy1 - 20]; set row_h 0
foreach m $macros {
  lassign $m name w h
  if {$x + $w > $cx1 - 40} { set x [expr $cx0 + 40]; set y [expr $y - $row_h - 60]; set row_h 0 }
  place_macro -macro_name $name -location [list $x [expr $y - $h]] -orientation R0
  set x [expr $x + $w + 60]
  if {$h > $row_h} { set row_h $h }
}
cut_rows -halo_width_x 10 -halo_width_y 10
tapcell -distance 40 -tapcell_master WELLTAP -endcap_master WELLTAP -halo_width_x 1 -halo_width_y 1
place_pins -hor_layers Metal3 -ver_layers Metal2

# ---- placement ----
stage "repair tie fanout, buffers"
# Cells that fan-out repair must not pick: BUFX1 has the area of BUFX3 and a
# third of its drive, DLY cells are slow on purpose. Which of the others is
# used follows from the load and the slack of each net.
set weak_cells {BUFX1 DLY*}
foreach c $weak_cells { set_dont_use $c }
repair_tie_fanout TIEHI/Y
repair_tie_fanout TIELO/Y
remove_buffers
stage "global placement"
if {$timing_driven} { global_placement -timing_driven -density 0.65 } else { global_placement -density 0.65 }
estimate_parasitics -placement
stage "repair design"
repair_design -slew_margin $drv_margin -cap_margin $drv_margin
detailed_placement

# ---- clock tree ----
stage "clock tree synthesis"
clock_tree_synthesis -buf_list {BUFX24 BUFX16 BUFX12 BUFX8} -root_buf BUFX24 -sink_clustering_enable -repair_clock_nets
set_propagated_clock [all_clocks]
# The tree starts in the middle of its registers, more than 1 mm from the TCK
# pin: a buffer at the pin drives that wire, not the pin.
set pin [[[ord::get_db_block] findBTerm jtag_tck_i] getBBox]
insert_buffer -buffer_cell BUFX8 -net jtag_tck_i -buffer_name tck_pin_buf \
  -location [list [ord::dbu_to_microns [$pin xMin]] [ord::dbu_to_microns [$pin yMin]]]
detailed_placement
estimate_parasitics -placement
write_db work/croc_pcie_soc_cts.odb
}
set core [ord::get_core_area]
set core_txt "core: [format %.1f [expr [lindex $core 2]-[lindex $core 0]]] x [format %.1f [expr [lindex $core 3]-[lindex $core 1]]] um"
set_propagated_clock [all_clocks]
estimate_parasitics -placement
stage "reports after CTS, before timing repair"
write_reports cts "after CTS, before timing repair"

# ---- timing repair ----
stage "repair timing"
if {$from_cts} { foreach c {BUFX1 DLY*} { set_dont_use $c } ; set weak_cells {BUFX1 DLY*} }
repair_design -slew_margin $drv_margin -cap_margin $drv_margin
repair_timing -setup -setup_margin $setup_margin -max_passes $setup_passes -repair_tns $repair_tns
foreach c $weak_cells { unset_dont_use $c }      ;# delay is what a hold fix needs
repair_timing -hold -hold_margin $hold_margin
detailed_placement
estimate_parasitics -placement
# Legalization moves cells and can cost a path more than the margin. Repair the
# few that lost it again, in the legal placement, until all keep half of it.
for {set eco 1} {$eco <= 5 && [sta::worst_slack_cmd "min"] < 0.5e-9 * $hold_margin} {incr eco} {
  stage "hold repair after legalization, pass $eco"
  repair_timing -hold -hold_margin $hold_margin
  detailed_placement
  estimate_parasitics -placement
}
check_placement -verbose

stage "reports"
write_reports placed "after timing repair (final)"
write_def work/croc_pcie_soc_placed.def
