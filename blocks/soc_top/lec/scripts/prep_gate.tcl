# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# LEC implementation side: the synthesized netlist with functional models of
# the EZ130 standard cells (from the liberty file), SRAM macros as black
# boxes. Standard cells are flattened into the design modules; the design
# hierarchy of the netlist is kept. Output: work/gate_raw.il
# NETLIST=<file> selects another netlist (default: the sign-off netlist).

set top     croc_pcie_soc
set root    [file normalize ../../..]
set pdk     $root/rtl/soc_platform/croc/ihp13/pdk/lib
if {[info exists ::env(NETLIST)]} {
  set netlist $::env(NETLIST)
} else {
  set netlist $root/blocks/soc_top/syn/out/croc_pcie_soc_yosys.v
}
file mkdir work

yosys read_verilog $netlist
# every module read so far is a design module: keep it
yosys setattr -mod -set keep_hierarchy 1 *
yosys read_liberty -ignore_miss_func $pdk/ez130_8t_tt_1p20v_25c.lib
foreach f [glob $pdk/RM_IHPSG13_1P_*_typ_1p20V_25C.lib] { yosys read_liberty -lib $f }
# wires of the cell models (pins, internal state) are tagged, so that their
# copies made by flatten can be told from the design's own nets
yosys setattr -set lec_libcell 1 w:* A:keep_hierarchy %n %i
yosys hierarchy -top $top
yosys flatten
yosys rename -hide a:lec_libcell
yosys opt_clean
source scripts/rename_modules.tcl
lec_rename_modules work/gate_modules.txt
yosys tee -q -o work/gate_stat.txt stat
yosys write_rtlil work/gate_raw.il
