# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Post-synthesis static timing analysis of croc_pcie_soc with OpenSTA.
#   corner tt: EZ130 8T tt 1.20 V 25 C, IHP SRAM typ 1.20 V 25 C  (setup + hold)
#   corner ff: EZ130 8T ff 1.32 V -40 C, IHP SRAM fast 1.32 V -55 C (hold)
# Ideal clocks and no wire parasitics: the place-and-route estimate is
# sta_placed.tcl. Run from blocks/soc_top/sta:  sta -exit sta_post_syn.tcl
# Reports go to ./reports.

set root    [file normalize ../../..]
set pdk     $root/rtl/soc_platform/croc/ihp13/pdk/lib
set netlist $root/blocks/soc_top/syn/out/croc_pcie_soc_yosys.v
set rep     reports
file mkdir $rep

define_corners tt ff
read_liberty -corner tt $pdk/ez130_8t_tt_1p20v_25c.lib
read_liberty -corner ff $pdk/ez130_8t_ff_1p32v_m40c.lib
foreach f [glob $pdk/RM_IHPSG13_1P_*_typ_1p20V_25C.lib]   { read_liberty -corner tt $f }
foreach f [glob $pdk/RM_IHPSG13_1P_*_fast_1p32V_m55C.lib] { read_liberty -corner ff $f }

read_verilog $netlist
link_design croc_pcie_soc
read_sdc $root/blocks/soc_top/constraints/croc_pcie_soc.sdc

proc note {file msg} {
  set f [open $file a]; puts $f $msg; close $f
  puts $msg
}

set sum $rep/sta_post_syn_summary.rpt
foreach f [list $sum $rep/sta_post_syn_setup.rpt $rep/sta_post_syn_hold.rpt $rep/sta_post_syn_checks.rpt] {
  file delete -force $f
}

note $sum "croc_pcie_soc post-synthesis STA (OpenSTA [sta::version]), clk_sys period [get_property [get_clocks clk_sys] period] ns"
note $sum "Ideal clocks, no wire parasitics."
note $sum "\n== setup, corner tt (EZ130 tt 1.20 V 25 C) =="
report_wns -max -corner tt >> $sum
report_tns -max -corner tt >> $sum
note $sum "\n== hold, corner tt =="
report_wns -min -corner tt >> $sum
report_tns -min -corner tt >> $sum
note $sum "\n== setup, corner ff (EZ130 ff 1.32 V -40 C) =="
report_wns -max -corner ff >> $sum
note $sum "\n== hold, corner ff =="
report_wns -min -corner ff >> $sum
report_tns -min -corner ff >> $sum
note $sum "\n== worst path per clock, setup tt =="
report_checks -path_delay max -corner tt -group_path_count 1 -format end >> $sum
note $sum "\n== worst path per clock, hold ff =="
report_checks -path_delay min -corner ff -group_path_count 1 -format end >> $sum

report_checks -path_delay max -corner tt -group_path_count 10 -fields {slew cap fanout} -digits 3 > $rep/sta_post_syn_setup.rpt
report_checks -path_delay min -corner ff -group_path_count 10 -digits 3 > $rep/sta_post_syn_hold.rpt
check_setup -verbose > $rep/sta_post_syn_checks.rpt
report_check_types -max_slew -max_capacitance -max_fanout -violators -corner tt >> $rep/sta_post_syn_checks.rpt
