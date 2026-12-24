#!/usr/bin/env bash
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Combinational equivalence of one module, cut at its flip-flops: RTL (gold)
# against the netlist (gate), with Yosys and ABC.
#
# For modules EQY's SAT strategies handle badly:
# - the PCIe receive FIFO (2048 x 34 flip-flops, a 2048-to-1 read
#   multiplexer): the netlist's 34 read-data bits share one decoder of the
#   read pointer, which has no names to match, so every read-data partition
#   holds the whole 34-bit multiplexer, and the SAT problem ran out of
#   memory;
# - the two address translation units (64-bit adders, no flip-flops): SAT
#   took more than 15 minutes per sum bit.
# ABC's SAT sweeping (iprove) handles both.
#
#   1. scripts/lec_cut.py   both sides without flip-flops: Q an input, D, C,
#                           R and the reset value outputs, named after the
#                           register (the same pairing as EQY's)
#   2. yosys                miter of the two (ports paired by name), to AIG
#   3. ABC iprove           UNSATISFIABLE = no input makes them differ
#   4. self-check           the same with one D input of the netlist side
#                           (a module without flip-flops: one output) tied
#                           to 0 must be SATISFIABLE (the check sees a
#                           difference)
# Run inside the EDA image, from blocks/soc_top/lec:
#   scripts/lec_cec.sh <module> <report>
# Inputs: work/gold.il, work/gate.il.
set -euo pipefail
mod=$1
rep=$2
w=work/cec_$mod
mkdir -p "$w"

python3 scripts/lec_cut.py "$mod" work/gold.il work/gate.il "$w/gold.il" "$w/gate.il" > "$w/cut.txt"
# self-check mutant: first flip-flop D input of the netlist side tied to 0;
# without flip-flops, the first output port (lec_names.py drives each through
# a buffer) tied to 0
python3 - "$w/gate.il" "$w/gate_mut.il" <<'EOF'
import re, sys
s = open(sys.argv[1]).read()
m = re.search(r'^  connect (\\cutd\.\S+) \S+$', s, re.M)
if m:
    new, what = f"  connect {m.group(1)} 1'0", m.group(1)
else:
    m = re.search(r'^(  cell \$_BUF_ \$lec\$outbuf\$\d+\n    connect \\A )\S+(\n    connect \\Y (\S+)\n)', s, re.M)
    new, what = m.group(1) + "1'0" + m.group(2), 'output ' + m.group(3)
open(sys.argv[2], 'w').write(s[:m.start()] + new + s[m.end():])
open(sys.argv[2] + '.txt', 'w').write(what + '\n')
EOF

for v in "" _mut; do
  cat > "$w/miter$v.ys" <<EOF
read_rtlil $w/gold.il
rename $mod gold
# RTL don't-care values (x) as 0: a refinement of the RTL, so a proof
# still shows that the netlist implements the RTL
setundef -zero gold
read_rtlil $w/gate$v.il
rename $mod gate
miter -equiv -flatten gold gate miter
hierarchy -top miter
delete t:\$scopeinfo
flatten
techmap
opt -fast
aigmap
opt_clean
write_aiger -zinit $w/miter$v.aig
EOF
  yosys -q -l "$w/miter$v.log" "$w/miter$v.ys" > /dev/null 2>&1
  yosys-abc -c "read_aiger $w/miter$v.aig; print_stats; strash; iprove" > "$w/abc$v.log" 2>&1
done

res=$(grep -oE "UNSATISFIABLE|SATISFIABLE" "$w/abc.log" | tail -1)
chk=$(grep -oE "UNSATISFIABLE|SATISFIABLE" "$w/abc_mut.log" | tail -1)
{
  echo "# Combinational equivalence of $mod, cut at its flip-flops"
  echo "# (scripts/lec_cec.sh: lec_cut.py, yosys miter, ABC iprove)"
  echo
  cat "$w/cut.txt"
  echo "miter: $(grep -m1 'i/o' "$w/abc.log" | sed 's/\x1b\[[0-9;]*m//g; s/^[^:]*: *//')"
  echo "ABC iprove: $res  ($(grep -oE 'Time = +[0-9.]+ sec' "$w/abc.log" | tail -1))"
  echo "self-check, netlist $(cat "$w/gate_mut.il.txt") tied to 0: $chk (expected SATISFIABLE)"
  if [ "$res" = UNSATISFIABLE ] && [ "$chk" = SATISFIABLE ]; then echo "result: PASS"; else echo "result: FAIL"; fi
} > "$rep"
cat "$rep"
grep -q "result: PASS" "$rep"
