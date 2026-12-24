# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# LEC reference side: the RTL of croc_pcie_soc read and elaborated exactly as
# blocks/soc_top/syn/scripts/yosys_synth.tcl does it (same file list, slang
# options, kept hierarchy, SRAM macros as black boxes), then only the
# structural steps of that flow that change names: proc, memory_map, flatten
# of the modules that are not kept, one-bit flip-flops, splitnets. No
# optimisation: the logic is the RTL as written. Output: work/gold_raw.il
# Run from blocks/soc_top/lec:  yosys -c scripts/prep_gold.tcl

set top     croc_pcie_soc
set root    [file normalize ../../..]
set pdk     $root/rtl/soc_platform/croc/ihp13/pdk/lib
set flist   $root/blocks/soc_top/syn/soc_syn.f
set lec_dir [pwd]
file mkdir work

# standard cells instantiated in the RTL (tc_clk_*): functional models;
# SRAM macros: black boxes on both sides
yosys read_liberty -ignore_miss_func $pdk/ez130_8t_tt_1p20v_25c.lib
foreach f [glob $pdk/RM_IHPSG13_1P_*_typ_1p20V_25C.lib] { yosys read_liberty -lib $f }

yosys plugin -i slang.so
cd $root
yosys read_slang --top $top -f $flist --cmd-rename +define,+define --keep-hierarchy --allow-use-before-declare
cd $lec_dir

source $root/blocks/soc_top/syn/scripts/kept_modules.tcl
foreach m $kept_modules { yosys setattr -set keep_hierarchy 1 "t:${m}\$*" }
yosys blackbox "t:tc_sram_blackbox$*"
yosys attrmap -rename dont_touch keep
yosys attrmap -tocase keep -imap keep="true" keep=1
yosys attrmvcp -copy -attr keep
yosys hierarchy -top $top
yosys proc
yosys memory -nomap
yosys memory_map
yosys opt_clean
yosys flatten
# all names of each net before they are reduced to one (scripts/lec_names.py
# uses them to pair a register the two sides name differently)
yosys design -save lec_flat
yosys simplemap t:\$*dff* t:\$*dlatch*
yosys splitnets -format __v
yosys splitnets -ports -format __v
yosys opt_clean
yosys write_rtlil work/gold_aliases.il
# the registers synthesis merges (work/gold_opt.il, for lec_names.py only)
source $lec_dir/scripts/gold_merges.tcl
yosys design -load lec_flat
# as the synthesis flow after its flatten: one name per net, chosen by the
# same rule, one-bit flip-flops, flip-flop cells named after their register
yosys opt_clean -purge
# async-load flip-flops with a constant load value (slang's form of an
# asynchronous reset) become async-reset flip-flops, as opt_dff does in the
# synthesis flow
yosys opt_dff -nodffe -nosdff
yosys simplemap t:\$*dff* t:\$*dlatch*
yosys splitnets -format __v
yosys rename -wire -suffix _reg t:\$_*DFF*
# the two flip-flop kinds dfflibmap mapped to (DFFQ, DFFRQ): a register with
# reset value 1 becomes an inverted flip-flop, as in the netlist
# initial values do not exist in the netlist; EQY starts both sides from
# any state anyway
yosys setattr -unset init
yosys dfflegalize -cell \$_DFF_P_ x -cell \$_DFF_PN0_ x
yosys splitnets -ports -format __v
yosys opt_clean
source scripts/rename_modules.tcl
lec_rename_modules work/gold_modules.txt
yosys tee -q -o work/gold_stat.txt stat
yosys write_rtlil work/gold_raw.il
