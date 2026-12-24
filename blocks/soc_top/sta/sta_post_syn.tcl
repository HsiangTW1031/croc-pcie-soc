# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Post-synthesis static timing analysis of croc_pcie_soc with OpenSTA, one
# corner per run (CORNER=tt|ff):
#   tt: EZ130 8T tt 1.20 V 25 C,  IHP SRAM typ  1.20 V 25 C
#   ff: EZ130 8T ff 1.32 V -40 C, IHP SRAM fast 1.32 V -55 C
# Setup and hold are both reported for each corner; setup sign-off is tt
# (the only slow-side library of the PDK is tt), hold sign-off is ff.
# Ideal clocks and no wire parasitics (no place and route in this flow).
# Run from blocks/soc_top/sta:  CORNER=tt sta -no_splash -exit sta_post_syn.tcl
# Reports go to ./reports/sta_<corner>_*.rpt

set corner  [expr {[info exists ::env(CORNER)] ? $::env(CORNER) : "tt"}]
set root    [file normalize ../../..]
set pdk     $root/rtl/soc_platform/croc/ihp13/pdk/lib
if {[info exists ::env(NETLIST)]} {
  set netlist $::env(NETLIST)
} else {
  set netlist $root/blocks/soc_top/syn/out/croc_pcie_soc_yosys.v
}
set rep     reports
file mkdir $rep

switch $corner {
  tt { set cell_lib ez130_8t_tt_1p20v_25c.lib;  set sram_glob *_typ_1p20V_25C.lib }
  ff { set cell_lib ez130_8t_ff_1p32v_m40c.lib; set sram_glob *_fast_1p32V_m55C.lib }
  default { puts "unknown CORNER $corner"; exit 1 }
}
read_liberty $pdk/$cell_lib
foreach f [lsort [glob $pdk/RM_IHPSG13_1P_$sram_glob]] { read_liberty $f }

read_verilog $netlist
link_design croc_pcie_soc
read_sdc $root/blocks/soc_top/constraints/croc_pcie_soc.sdc

proc note {file msg} {
  set f [open $file a]; puts $f $msg; close $f
  puts $msg
}

set pre $rep/sta_${corner}
set sum ${pre}_summary.rpt
foreach f [list $sum ${pre}_setup_data.rpt ${pre}_setup.rpt ${pre}_hold.rpt ${pre}_checks.rpt] { file delete -force $f }

note $sum "croc_pcie_soc post-synthesis STA, corner $corner ($cell_lib)"
note $sum "tool: OpenSTA [sta::version]"
note $sum "netlist: [file tail $netlist]"
note $sum "clocks: [join [lmap c [all_clocks] {format "%s %.3f ns" [get_name $c] [get_property $c period]}] {, }]"
note $sum "ideal clocks, no wire parasitics"
note $sum "\n== setup =="
report_worst_slack -max -digits 3 >> $sum
report_tns -max -digits 3 >> $sum
note $sum "\n== hold =="
report_worst_slack -min -digits 3 >> $sum
report_tns -min -digits 3 >> $sum
note $sum "\n== setup to flip-flop D pins only (no reset recovery checks) =="
set dpins [get_pins -of_objects [all_registers -edge_triggered] -filter "name == D"]
report_checks -path_delay max -to $dpins -group_path_count 1 -format end >> $sum
note $sum "\n== worst setup endpoint per path group =="
report_checks -path_delay max -group_path_count 1 -format end >> $sum
note $sum "\n== worst hold endpoint per path group =="
report_checks -path_delay min -group_path_count 1 -format end >> $sum
note $sum "\n== design rule violations (slew, capacitance, fanout) =="
report_check_types -max_slew -max_capacitance -max_fanout -violators >> $sum

report_checks -path_delay max -group_path_count 10 -fields {slew cap fanout} -digits 3 > ${pre}_setup.rpt
report_checks -path_delay max -to $dpins -group_path_count 5 -fields {slew cap fanout} -digits 3 > ${pre}_setup_data.rpt
report_checks -path_delay min -group_path_count 10 -digits 3 > ${pre}_hold.rpt
check_setup -verbose > ${pre}_checks.rpt
report_check_types -max_slew -max_capacitance -max_fanout -violators -verbose >> ${pre}_checks.rpt
