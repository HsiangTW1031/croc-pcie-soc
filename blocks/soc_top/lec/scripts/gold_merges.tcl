# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Which RTL registers does synthesis merge? Sourced by prep_gold.tcl, with
# the flattened, multi-bit RTL saved as `lec_flat`: the optimisation passes
# of blocks/soc_top/syn/scripts/yosys_synth.tcl, in the same order and on
# multi-bit registers as there, then the same bit split as gold_aliases.il.
# Two registers whose nets are connected afterwards were merged (same next
# state, same reset value). scripts/lec_names.py reads work/gold_opt.il for
# that only; the reference side that EQY proves against stays the
# unoptimised RTL (work/gold.il).

yosys design -load lec_flat
yosys opt_expr
yosys opt -noff
yosys wreduce
yosys peepopt
yosys opt_clean
yosys opt -full
yosys share
yosys opt
yosys opt -fast
yosys opt_dff -sat -nodffe -nosdff
yosys share
yosys opt -full
yosys simplemap t:\$*dff* t:\$*dlatch*
yosys splitnets -format __v
yosys splitnets -ports -format __v
yosys opt_clean
yosys write_rtlil work/gold_opt.il
