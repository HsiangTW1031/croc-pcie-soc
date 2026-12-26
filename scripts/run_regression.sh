#!/usr/bin/env bash
# =============================================================================
# run_regression.sh -- every simulation regression, with one summary each.
#
#   rx_fifo  blocks/soc_top/dv/rx_fifo: random test x 10 seeds of the SRAM
#            receive FIFO                          -> rx_fifo.txt
#   bridges  blocks/obi_axi_bridge/dv: 16 tests x 5 seeds on three builds
#            (MaxTrans, APB clock)                -> oab_regression.txt
#   dma      blocks/pcie_dma/dv: 12 tests x 5 seeds on two builds (as in the
#            SoC, smallest)                       -> dma_regression.txt
#   soc      blocks/soc_top/dv: firmware on CVE2 + PCIe root-complex model,
#            11 tests x SOC_SEEDS seeds             -> soc_regression.txt
#
#   scripts/run_regression.sh            build and run all
#   scripts/run_regression.sh --collect  only summarize the existing logs
#   SOC_SEEDS="1 2 3" scripts/run_regression.sh
# Reports: reports/sign_off/simulation/
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/project_config.sh"
OUT=$ROOT/reports/sign_off/simulation
OAB=$ROOT/blocks/obi_axi_bridge/dv
DMA=$ROOT/blocks/pcie_dma/dv
SOC=$ROOT/blocks/soc_top/dv
SOC_SEEDS=${SOC_SEEDS:-"1 2 3 4 5 6 7 8 9 10"}
mkdir -p "$OUT"
cd "$ROOT"

RESULTS="$ROOT/blocks/soc_top/dv/rx_fifo/logs/regress.txt $OAB/logs/m4/regress.txt
         $OAB/logs/m2/regress.txt $OAB/logs/m1/regress.txt $DMA/logs/soc/regress.txt $DMA/logs/min/regress.txt $SOC/logs/regress.txt"

if [ "${1:-}" != "--collect" ]; then
  # shellcheck disable=SC2086
  rm -f $RESULTS                    # nothing of an earlier run may be counted
  "$ROOT/scripts/gen_flists.sh" >/dev/null
  "$ROOT/scripts/eda.sh" 'make -s -C blocks/soc_top/dv/rx_fifo regress'
  "$ROOT/scripts/eda.sh" 'make -s -C blocks/obi_axi_bridge/dv regress_all'
  "$ROOT/scripts/eda.sh" 'make -s -C blocks/pcie_dma/dv regress_all'
  "$ROOT/scripts/eda.sh" "make -s -C blocks/soc_top/dv build && make -s -C blocks/soc_top/dv regress SEEDS=\"$SOC_SEEDS\""
fi

ver=$("$ROOT/scripts/eda.sh" 'verilator --version')

# ---- bridges ----
{
  echo "# Block regression: OBI <-> AXI4 / APB4 bridges (UVM, $ver)"
  echo "# command: scripts/run_regression.sh (make -C blocks/obi_axi_bridge/dv regress_all)"
  echo "# PASS = \"TEST PASSED\" and no assertion / Verilator error in the log"
  for v in m4 m2 m1; do
    f=$OAB/logs/$v/regress.txt
    case $v in m4) d="MaxTrans 4 (obi_to_axi4), 2 (axi4_to_obi)";;
      m2) d="MaxTrans 2 (obi_to_axi4), 4 (axi4_to_obi), as in the SoC";;
      m1) d="MaxTrans 1, 1";; esac
    echo
    echo "## build $v: $d"
    if [ -f "$f" ]; then
      cat "$f"
      echo "-> $(grep -c ' PASS$' "$f") PASS, $(grep -c ' FAIL$' "$f") FAIL"
    else
      echo "no results"
    fi
  done
  echo
  echo "## functional coverage, oab_rand_all_test seed 1, build m4"
  grep -A7 "functional coverage" "$OAB/logs/m4/oab_rand_all_test_1.log" | sed 's/^UVM_INFO @ [0-9]*: //' || echo "no log"
  echo
  echo "## scoreboards, oab_rand_all_test seed 1, build m4"
  grep -h -E "^UVM_INFO.*\[(O2A_SB|A2O_SB|O2P_SB)\]" "$OAB/logs/m4/oab_rand_all_test_1.log" | sed 's/^UVM_INFO @ [0-9]*: //' || true
} > "$OUT/oab_regression.txt"

# ---- DMA ----
{
  echo "# Block regression: DMA engine and AXI4 write mux (UVM, $ver)"
  echo "# command: scripts/run_regression.sh (make -C blocks/pcie_dma/dv regress_all)"
  echo "# PASS = \"TEST PASSED\" and no assertion / Verilator error in the log"
  for v in soc min; do
    f=$DMA/logs/$v/regress.txt
    case $v in soc) d="128-byte bursts, 4 on their way, 8 words read ahead, as in the SoC";;
      min) d="16-byte bursts, 1 on its way, 1 word read ahead";; esac
    echo
    echo "## build $v: $d"
    if [ -f "$f" ]; then
      cat "$f"
      echo "-> $(grep -c ' PASS$' "$f") PASS, $(grep -c ' FAIL$' "$f") FAIL"
    else
      echo "no results"
    fi
  done
  echo
  echo "## seed 1, build soc: scoreboard, coverage, rate"
  for t in $(sed -n 's/ *seed=1 .*//p' "$DMA/logs/soc/regress.txt" 2>/dev/null); do
    grep -h -E "^UVM_INFO.*\[(DMA_SB|DMA_COV|PERF|DMA)\]" "$DMA/logs/soc/${t}_1.log" | sed "s/^UVM_INFO @ [0-9]*: uvm_test_top[a-z.]*/$t/" || true
  done
} > "$OUT/dma_regression.txt"

# ---- receive FIFO ----
RXF=$ROOT/blocks/soc_top/dv/rx_fifo
{
  echo "# Random test of pcie_rx_fifo_sram, the SRAM receive FIFO ($ver)"
  echo "# command: scripts/run_regression.sh (make -C blocks/soc_top/dv/rx_fifo regress)"
  echo
  cat "$RXF/logs/regress.txt" 2>/dev/null || echo "no results"
  echo
  grep -h "^writes" "$RXF"/logs/[0-9]*.log 2>/dev/null || true
} > "$OUT/rx_fifo.txt"

# ---- SoC ----
{
  echo "# SoC regression: croc_pcie_soc, firmware fw/tests/pcie_{soc,dma}_test.c on CVE2 + PCIe RC model (UVM, $ver)"
  echo "# command: scripts/run_regression.sh (make -C blocks/soc_top/dv regress SEEDS=\"$SOC_SEEDS\")"
  echo "# PASS = \"TEST PASSED\", firmware return value 0 (CORESTATUS), no assertion / Verilator error"
  echo
  if [ -f "$SOC/logs/regress.txt" ]; then
    cat "$SOC/logs/regress.txt"
    echo "-> $(grep -c ' PASS$' "$SOC/logs/regress.txt") PASS, $(grep -c ' FAIL$' "$SOC/logs/regress.txt") FAIL"
  else
    echo "no results"
  fi
  echo
  echo "## bandwidth: lowest and highest of all seeds, MB/s at 62.5 MHz"
  for t in soc_perf_test soc_dma_perf_test; do
    for s in $(sed -n "s/^$t .*seed=\([0-9]*\).*/\1/p" "$SOC/logs/regress.txt" 2>/dev/null); do
      cat "$SOC/logs/${t}_$s.log" 2>/dev/null || true
    done
  done |
    sed -n -E 's/.*\[PERF\] (.*[^ ]) +[0-9]+ bytes in [0-9]+ cycles: ([0-9]+) MB.*/\1|\2/p' |
    awk -F'|' '{ if (!($1 in n)) { o[++k] = $1; lo[$1] = $2; hi[$1] = $2 } n[$1]++
                 if ($2 < lo[$1]) lo[$1] = $2; if ($2 > hi[$1]) hi[$1] = $2 }
               END { for (i = 1; i <= k; i++) printf "%-32s %4d .. %d  (%d seeds)\n", o[i], lo[o[i]], hi[o[i]], n[o[i]] }'
  echo
  echo "## DMA jobs, soc_dma_test, soc_dma_backpressure_test and soc_dma_rand_test, every seed"
  for t in soc_dma_test soc_dma_backpressure_test soc_dma_rand_test; do
    for s in $(sed -n "s/^$t .*seed=\([0-9]*\).*/\1/p" "$SOC/logs/regress.txt" 2>/dev/null); do
      grep -h -E "\[DMA\] ([0-9]+ jobs|link down)" "$SOC/logs/${t}_$s.log" 2>/dev/null |
        sed "s/^UVM_INFO @ [0-9]*: .*\[DMA\] /$t seed $s: /" || true
    done
  done
  echo
  echo "## one run in detail: soc_smoke_test seed 1"
  grep -h -E "\[TEST\]|\[RC_FW\]|\[SOC_SB\]|\[LINK_MON\] TLPs|\[UART\] [a-z]|end of code|walltime" \
    "$SOC/logs/soc_smoke_test_1.log" | grep -v "raw:" | sed 's/^UVM_INFO @ [0-9]*: //' || echo "no log"
} > "$OUT/soc_regression.txt"

missing=0
for f in $RESULTS; do [ -s "$f" ] || { echo "no results: $f"; missing=1; }; done
# shellcheck disable=SC2086
fails=$(cat $RESULTS 2>/dev/null | grep -c ' FAIL$' || true)
# shellcheck disable=SC2086
total=$(cat $RESULTS 2>/dev/null | grep -c -E ' (PASS|FAIL)$' || true)
echo "regression: $((total - fails))/$total PASS ($OUT)"
[ "$fails" -eq 0 ] && [ "$missing" -eq 0 ]
