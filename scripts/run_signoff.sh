#!/usr/bin/env bash
# =============================================================================
# run_signoff.sh -- every sign-off flow in order, then one summary of all.
#
#   lint        scripts/run_lint.sh
#   simulation  scripts/run_regression.sh   (receive FIFO, bridge, DMA and SoC UVM regressions)
#   synthesis   scripts/run_synth.sh        (Yosys)
#   timing      scripts/run_sta.sh          (OpenSTA post-synthesis, OpenROAD placed)
#   lec         scripts/run_lec.sh          (EQY + ABC)
#   cdc         scripts/run_cdc.sh          (structure, delay, simulation)
#
#   scripts/run_signoff.sh            run all of it (several hours, one flow at
#                                     a time: the machine has 4 cores, 15 GB)
#   scripts/run_signoff.sh --collect  only summarize the reports already there
# Summary: reports/sign_off/SUMMARY.txt
# =============================================================================
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT=$ROOT/reports/sign_off
cd "$ROOT"

flows="lint regression synth sta lec cdc"
declare -A rc
for f in $flows; do
  if [ "${1:-}" = "--collect" ]; then
    "$ROOT/scripts/run_$f.sh" --collect > /dev/null 2>&1; rc[$f]=$?
  else
    echo "== $f"
    "$ROOT/scripts/run_$f.sh"; rc[$f]=$?
  fi
done

line() { printf '%-11s %-5s %s\n' "$1" "$2" "$3"; }
# timing passes when the placed run's worst setup and hold slack are >= 0 and
# no slew or capacitance limit is broken
if awk '/^worst slack (max|min)/ && $4 < 0 {bad=1} END {exit bad}' "$OUT"/timing/placed_summary.rpt 2>/dev/null \
   && [ -f "$OUT"/timing/placed_summary.rpt ] \
   && [ -f "$OUT"/timing/placed_checks.rpt ] && ! grep -q VIOLATED "$OUT"/timing/placed_checks.rpt; then rc[sta]=${rc[sta]}; else rc[sta]=1; fi
{
  echo "# croc_pcie_soc sign-off summary (scripts/run_signoff.sh)"
  echo
  line lint "$([ "${rc[lint]}" = 0 ] && echo PASS || echo FAIL)" \
    "$(grep -h 'not waived\|warnings + errors' "$OUT"/lint/*.txt | tr '\n' ' ')"
  line simulation "$([ "${rc[regression]}" = 0 ] && echo PASS || echo FAIL)" \
    "$(grep -hc ' PASS$' "$OUT"/simulation/rx_fifo.txt "$OUT"/simulation/oab_regression.txt "$OUT"/simulation/dma_regression.txt "$OUT"/simulation/soc_regression.txt | awk '{s+=$1} END {print s}') runs PASS; mutation $(grep -h '^mutants' "$OUT"/simulation/*_mutation.txt | tr '\n' ' ')"
  line synthesis "$([ "${rc[synth]}" = 0 ] && echo PASS || echo FAIL)" \
    "$(grep -h 'Chip area' "$OUT"/synthesis/synthesis_summary.txt | sed 's/.*: //' | awk '{printf "area %.2f mm^2", $1/1e6}'); $(tail -1 "$OUT"/synthesis/synthesis_summary.txt)"
  line timing "$([ "${rc[sta]}" = 0 ] && echo PASS || echo FAIL)" \
    "placed, clk_sys 16 ns: $(sed -n 's/^worst slack max/setup WNS/p; s/^worst slack min/hold WNS/p' "$OUT"/timing/placed_summary.rpt | tr '\n' ' ')"
  line lec "$([ "${rc[lec]}" = 0 ] && echo PASS || echo FAIL)" \
    "$(awk '/^PASS /{p=$2} /^partitions:/{n=$2} END {print p " / " n}' "$OUT"/lec/lec_counts.txt) EQY partitions proved; ABC modules: $(grep -l '^result: PASS' "$OUT"/lec/lec_cec_*.txt | wc -l) / $(ls "$OUT"/lec/lec_cec_*.txt | wc -l) PASS"
  line cdc "$([ "${rc[cdc]}" = 0 ] && echo PASS || echo FAIL)" \
    "$(grep -h '^synchronizers:' "$OUT"/cdc/cdc_netlist.txt | tr -d ':'), $(grep -c 'source bits' "$OUT"/cdc/cdc_netlist.txt) buses; $(grep -h '^== violations' "$OUT"/cdc/cdc_rtl.txt "$OUT"/cdc/cdc_netlist.txt | awk '{s += $NF} END {print s + 0}') violations; self-test $(grep -c '^  caught' "$OUT"/cdc/cdc_rtl.txt) / $(grep -cE '^  (caught|MISSED)' "$OUT"/cdc/cdc_rtl.txt); $(grep -c 'RESULT PASS' "$OUT"/cdc/cdc_simulation.txt) simulations PASS"
} > "$OUT/SUMMARY.txt"
cat "$OUT/SUMMARY.txt"
for f in $flows; do [ "${rc[$f]}" = 0 ] || exit 1; done
