#!/usr/bin/env bash
# =============================================================================
# run_lec.sh -- logic equivalence check, RTL against the synthesized netlist,
# with Yosys EQY (blocks/soc_top/lec).
#
#   1. scripts/prep_gold.tcl  RTL elaborated as the synthesis flow reads it
#      (with scripts/gold_merges.tcl: the synthesis optimisations on a copy
#      of the RTL side, to see which registers synthesis merged)
#   2. scripts/prep_gate.tcl  netlist + functional models of the cells
#   3. scripts/lec_names.py   same names for the flip-flops on both sides,
#                             every other internal name made private; an RTL
#                             register merged by synthesis paired with the
#                             survivor
#   4. scripts/lec_cec.sh     modules cut at their flip-flops and proved with
#                             ABC (iprove): the two address translation units
#   5. eqy, hierarchical, two runs one after the other:
#        croc_pcie_soc_rx.eqy  pcie_tl_rx with its receive FIFO
#        croc_pcie_soc.eqy     the rest of the SoC; pcie_tl_rx and the
#                              address translation units black boxes
#      partition at flip-flops and ports, prove each partition (SAT
#      induction; ABC PDR and SBY k-induction as fall-backs). After each run the bulky partition
#      database is deleted; the per-partition results are kept.
#
#   scripts/run_lec.sh            all of it (two to four hours)
#   scripts/run_lec.sh --collect  only summarize the last EQY runs
#   LEC_JOBS=n                    parallel EQY jobs (default 4)
# Reports: reports/sign_off/lec/
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/project_config.sh"
LEC=$ROOT/blocks/soc_top/lec
OUT=$ROOT/reports/sign_off/lec
JOBS=${LEC_JOBS:-4}
RUNS="rx soc"                       # results in work/eqy_<run>
# modules proved with ABC: instance and module
CECS="u_atu_rd:pcie_axi_atu__i_user_i_pcie_u_atu_rd
u_atu_wr:pcie_axi_atu__i_user_i_pcie_u_atu_wr"
cfg_of() { if [ "$1" = rx ]; then echo croc_pcie_soc_rx.eqy; else echo croc_pcie_soc.eqy; fi; }
mkdir -p "$OUT" "$LEC/work"
cd "$ROOT"

if [ "${1:-}" != "--collect" ]; then
  "$ROOT/scripts/gen_flists.sh" >/dev/null
  "$ROOT/scripts/eda.sh" "cd blocks/soc_top/lec && \
    yosys -q -l work/prep_gold.log -c scripts/prep_gold.tcl >/dev/null && \
    yosys -q -l work/prep_gate.log -c scripts/prep_gate.tcl >/dev/null && \
    python3 scripts/lec_names.py work/gold_aliases.il work/gold_raw.il work/gate_raw.il \
      work/gold.il work/gate.il work/lec_names.txt work/gold_opt.il"
  for c in $CECS; do
    "$ROOT/scripts/eda.sh" "cd blocks/soc_top/lec && scripts/lec_cec.sh ${c#*:} work/lec_cec_${c%%:*}.txt" || true
  done
  # no result of an earlier run may stand in for one that did not start
  for r in $RUNS; do
    for f in PASS FAIL ERROR UNKNOWN; do rm -f "$LEC/work/eqy_$r/$f"; done
    rm -f "$LEC/work/eqy_$r.out" "$LEC/work/eqy_${r}_c.out"
  done
  for r in $RUNS; do
    "$ROOT/scripts/eda.sh" "cd blocks/soc_top/lec && \
      /usr/bin/time -f 'eqy wall %e s, peak %M KB' /foss/tools/yosys/bin/eqy -f -k -j $JOBS -d work/eqy_$r $(cfg_of $r) > work/eqy_$r.out 2>&1" || true
    python3 "$LEC/scripts/lec_prune.py" "$LEC/work/eqy_$r"
  done
fi

python3 "$LEC/scripts/lec_report.py" "$LEC/work" "$OUT" $RUNS

overall=PASS
{
  echo "# Logic equivalence check: croc_pcie_soc RTL (gold) vs synthesized netlist (gate)"
  echo "# command : scripts/run_lec.sh"
  echo "# tool    : $("$ROOT/scripts/eda.sh" 'yosys -V'), EQY (Yosys EQY), solvers: yosys sat, ABC pdr (sby), yices (sby), ABC iprove"
  echo "# netlist : blocks/soc_top/syn/out/croc_pcie_soc_yosys.v"
  echo "# method  : hierarchical: two modules with ABC, then two EQY runs;"
  echo "#           see docs/verification/lec_methodology.md"
  echo
  for c in $CECS; do
    f=$LEC/work/lec_cec_${c%%:*}.txt
    st=$(grep -h "^result:" "$f" 2>/dev/null | awk '{print $2}')
    [ "$st" = "PASS" ] || overall=FAIL
    echo "${c%%:*} ${c#*:} (scripts/lec_cec.sh, ABC iprove): ${st:-none}"
    grep -h "^lec_cut\|^ABC\|^self-check" "$f" 2>/dev/null | sed 's/^/  /' || true
  done
  for r in $RUNS; do
    # EQY marks its verdict with a file of that name in the workdir
    st=$(cd "$LEC/work/eqy_$r" 2>/dev/null && ls PASS FAIL ERROR UNKNOWN 2>/dev/null | head -1 || true)
    st=${st:-none}
    [ "$st" = "PASS" ] || overall=FAIL
    echo "EQY run $r ($(cfg_of $r)): $st"
    grep -h "eqy wall\|eqy -c wall" "$LEC/work/eqy_$r.out" "$LEC/work/eqy_${r}_c.out" 2>/dev/null | sed 's/^/  /' || true
  done
  echo "LEC result: $overall"
  echo
  cat "$OUT/lec_counts.txt"
  echo
  echo "## flip-flop pairing (scripts/lec_names.py)"
  tail -1 "$LEC/work/lec_names.txt"
  echo
  echo "## partitions not proved"
  grep -v -E "^(PASS|#)" "$OUT/lec_partitions.txt" || echo "none"
} > "$OUT/lec_summary.txt"
cp "$LEC/work/lec_names.txt" "$OUT/lec_ff_pairing.txt"
for c in $CECS; do cp "$LEC/work/lec_cec_${c%%:*}.txt" "$OUT/" 2>/dev/null || true; done

if [ "$overall" = "PASS" ]; then echo "PASS: LEC ($OUT)"; else echo "FAIL: LEC ($OUT)" >&2; exit 1; fi
