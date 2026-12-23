# Copyright (c) 2022 ETH Zurich and University of Bologna.
# Copyright (c) 2026 HsiangTW1031
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Synthesis of croc_pcie_soc with Yosys + yosys-slang + ABC on the IHP 130 nm
# open PDK (EZ130 8T standard cells, IHP SRAM macros).
#
# Based on Croc's yosys/scripts/yosys_synthesis.tcl and init_tech.tcl
# (Authors: Philippe Sauter <phsauter@iis.ee.ethz.ch>), Croc 76a7693.
# Changes: the top is croc_pcie_soc and the file list blocks/soc_top/syn/soc_syn.f;
# more modules keep their hierarchy (the PCIe endpoint, the bridges, the user
# domain) for the reports and the equivalence check; no IO cells; an optional
# shorter ABC script (SYN_ABC=fast); outputs in blocks/soc_top/syn/{out,reports,tmp}.
#
# Run from blocks/soc_top/syn:  yosys -c scripts/yosys_synth.tcl

set top_design  croc_pcie_soc
set proj_name   croc_pcie_soc
set root        [file normalize ../../..]
set croc_dir    $root/rtl/soc_platform/croc
set pdk_dir     $croc_dir/ihp13/pdk
set sv_flist    $root/blocks/soc_top/syn/soc_syn.f
set out_dir     out
set tmp_dir     tmp
set rep_dir     reports
set period_ps   [expr {[info exists ::env(SYN_PERIOD_PS)] ? $::env(SYN_PERIOD_PS) : 10000}]
set abc_kind    [expr {[info exists ::env(SYN_ABC)] ? $::env(SYN_ABC) : "opt"}]
file mkdir $out_dir $tmp_dir $rep_dir

# -----------------------------------------------------------------------------
# Technology (as Croc's init_tech.tcl, without IO cells)
set tech_cells  [list "$pdk_dir/lib/ez130_8t_tt_1p20v_25c.lib"]
set tech_macros [glob -directory $pdk_dir/lib RM_IHPSG13*_typ_1p20V_25C.lib]
set tech_cell_tiehi {TIEHI Y}
set tech_cell_tielo {TIELO Y}
set lib_list [concat $tech_cells $tech_macros]
set liberty_args [concat {*}[lmap lib $lib_list {concat "-liberty" $lib}]]
set tech_cells_args [concat {*}[lmap lib $tech_cells {concat "-liberty" $lib}]]
foreach file $lib_list {
  yosys read_liberty -lib "$file"
}

# ABC script: substitute the path of the LMS record library
proc processAbcScript {abc_script} {
  global tmp_dir croc_dir
  set abc_out_path $tmp_dir/[file tail $abc_script]
  set raw [read -nonewline [open $abc_script r]]
  set txt [string map -nocase [list "src/lazy_man_synth_library.aig" "$croc_dir/yosys/src/lazy_man_synth_library.aig"] $raw]
  set f [open $abc_out_path w]
  puts -nonewline $f $txt
  close $f
  return $abc_out_path
}

# -----------------------------------------------------------------------------
# Read the design
yosys plugin -i slang.so
# the file list is relative to the repository root
set syn_dir [pwd]
cd $root
yosys read_slang --top $top_design -f $sv_flist \
        --cmd-rename +define,+define \
        --keep-hierarchy \
        --allow-use-before-declare
cd $syn_dir

# hierarchy kept (Croc's list, plus this project's blocks)
foreach m {
  croc_domain croc_pcie_user_domain core_wrap cve2_register_file_ff cve2_cs_registers
  dmi_jtag dm_top gpio clint bootrom obi_timer croc_idma obi_uart soc_ctrl_regs
  tc_clk* tc_sram_impl cdc_reset* cdc*phase_* cdc*_src* cdc*_dst* sync
  obi_to_axi4 axi4_to_obi obi_to_apb4
  pcie_tl_axi_top pcie_tl_top pcie_tl_rx pcie_tl_tx pcie_tl_requester pcie_tl_completer
  pcie_tl_cfg_space pcie_axi_regs pcie_axi_atu pcie_axi_ob_wr pcie_axi_ob_rd pcie_axi_ob_arb
  pcie_axi_ib
} {
  yosys setattr -set keep_hierarchy 1 "t:${m}\$*"
}

yosys blackbox "t:tc_sram_blackbox$*"
yosys attrmap -rename dont_touch keep
yosys attrmap -tocase keep -imap keep="true" keep=1
yosys attrmvcp -copy -attr keep

# -----------------------------------------------------------------------------
# Generic synthesis (Croc's sequence)
yosys hierarchy -top $top_design
yosys check
yosys proc
yosys tee -q -o "${rep_dir}/${proj_name}_elaborated.rpt" stat
yosys write_verilog -norename -noexpr -attr2comment ${tmp_dir}/${proj_name}_yosys_elaborated.v

yosys opt_expr
yosys opt -noff
yosys fsm
yosys wreduce
yosys peepopt
yosys opt_clean
yosys opt -full
yosys booth
yosys share
yosys opt
yosys memory -nomap
yosys tee -q -o "${rep_dir}/${proj_name}_memories.rpt" select -list t:\$mem_v2
yosys memory_map
yosys opt -fast

yosys opt_dff -sat -nodffe -nosdff
yosys share
yosys opt -full
yosys clean -purge
yosys tee -q -o "${rep_dir}/${proj_name}_abstract.rpt" stat -width -tech cmos

yosys techmap
yosys opt -fast
yosys clean -purge
yosys tee -q -o "${rep_dir}/${proj_name}_generic.rpt" stat -tech cmos

yosys flatten
yosys clean -purge

# Keep flip-flop names
yosys splitnets -format __v
yosys rename -wire -suffix _reg t:*DFF*
yosys autoname t:*DFF* %n
yosys clean -purge
yosys tee -q -o ${rep_dir}/${proj_name}_instances.rpt select -list "t:RM_IHPSG13_*"

# -----------------------------------------------------------------------------
# Technology mapping
yosys dfflibmap {*}$tech_cells_args
if {$abc_kind eq "fast"} {
  set abc_script [processAbcScript scripts/abc-fast.script]
} else {
  set abc_script [processAbcScript scripts/abc-opt.script]
}
yosys abc {*}$tech_cells_args -D $period_ps -script $abc_script -constr scripts/abc.constr -showtmp
yosys clean -purge

# -----------------------------------------------------------------------------
# Netlist for STA / LEC
yosys write_verilog -norename -noexpr -attr2comment ${out_dir}/${proj_name}_netlist_debug.v
yosys splitnets -ports -format __v
yosys setundef -zero
yosys clean -purge
yosys hilomap -singleton -hicell {*}$tech_cell_tiehi -locell {*}$tech_cell_tielo

yosys tee -q -o "${rep_dir}/${proj_name}_check.rpt" check
yosys tee -q -o "${rep_dir}/${proj_name}_area.rpt" stat -top $top_design {*}$liberty_args
yosys tee -q -o "${rep_dir}/${proj_name}_area_logic.rpt" stat -top $top_design {*}$tech_cells_args
yosys write_verilog -noattr -noexpr -nohex -nodec ${out_dir}/${proj_name}_yosys.v
