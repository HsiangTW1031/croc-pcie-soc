# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# CDC check, netlist side: the synthesized netlist, hierarchy flattened,
# standard cells kept as instances (work/netlist.json), and the function of
# every standard cell as gates (work/cells.json).
# Run from blocks/soc_top/cdc:  yosys -c scripts/prep_netlist.tcl
set root [file normalize ../../..]
set pdk  $root/rtl/soc_platform/croc/ihp13/pdk/lib
yosys read_liberty -ignore_miss_func $pdk/ez130_8t_tt_1p20v_25c.lib
yosys attrmap -remove src
yosys write_json work/cells.json
yosys design -reset
yosys read_liberty -lib $pdk/ez130_8t_tt_1p20v_25c.lib
foreach f [glob $pdk/RM_IHPSG13_1P_*_typ_1p20V_25C.lib] { yosys read_liberty -lib $f }
yosys read_verilog $root/blocks/soc_top/syn/out/croc_pcie_soc_yosys.v
yosys attrmap -remove src
yosys hierarchy -top croc_pcie_soc
yosys setattr -unset keep_hierarchy *
yosys setattr -mod -unset keep_hierarchy *
yosys flatten
yosys delete t:\$scopeinfo
yosys opt_clean -purge
yosys write_json work/netlist.json
