# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# CDC check, RTL side: croc_pcie_soc elaborated as the synthesis flow does it
# (same file list and slang options), flattened to one-bit gates and
# flip-flops, no optimisation across registers. Output: work/rtl.json
# Run from blocks/soc_top/cdc:  yosys -c scripts/prep_rtl.tcl
set top  croc_pcie_soc
set root [file normalize ../../..]
set pdk  $root/rtl/soc_platform/croc/ihp13/pdk/lib
set here [pwd]
yosys read_liberty -ignore_miss_func $pdk/ez130_8t_tt_1p20v_25c.lib
foreach f [glob $pdk/RM_IHPSG13_1P_*_typ_1p20V_25C.lib] { yosys read_liberty -lib $f }
yosys plugin -i slang.so
cd $root
yosys read_slang --top $top -f blocks/soc_top/syn/soc_syn.f --cmd-rename +define,+define --keep-hierarchy --allow-use-before-declare
cd $here
yosys hierarchy -top $top
yosys proc
yosys memory -nomap
yosys memory_map
yosys setattr -unset keep_hierarchy *
yosys setattr -mod -unset keep_hierarchy *
yosys attrmap -remove src
yosys flatten
yosys delete t:\$scopeinfo
yosys opt_clean
# slang writes an asynchronous reset as an async load of a constant
yosys opt_dff -nodffe -nosdff
# RTL don't-care values as 0: which value they get is up to synthesis, and
# the netlist run checks the one it chose
yosys setundef -zero
yosys techmap
yosys opt_clean
yosys splitnets -format __v
yosys rename -wire -suffix _reg t:\$_*DFF*
yosys write_json work/rtl.json
