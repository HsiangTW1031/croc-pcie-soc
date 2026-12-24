#!/usr/bin/env bash
# =============================================================================
# run_regression.sh -- every simulation regression, with one summary each.
#
#   rx_fifo  blocks/soc_top/dv/rx_fifo: random test x 10 seeds of the SRAM
#            receive FIFO                          -> rx_fifo.txt
#   bridges  blocks/obi_axi_bridge/dv: 13 tests x 5 seeds on three builds
#            (MaxTrans 4, 2, 1; APB clock)         -> oab_regression.txt
#   soc      blocks/soc_top/dv: firmware on CVE2 + PCIe root-complex model,
#            5 tests x SOC_SEEDS seeds              -> soc_regression.txt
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
SOC=$ROOT/blocks/soc_top/dv
SOC_SEEDS=${SOC_SEEDS:-"1 2 3 4 5 6 7 8 9 10"}
mkdir -p "$OUT"
cd "$ROOT"

if [ "${1:-}" != "--collect" ]; then
  "$ROOT/scripts/gen_flists.sh" >/dev/null
  "$ROOT/scripts/eda.sh" 'make -s -C blocks/soc_top/dv/rx_fifo regress'
  "$ROOT/scripts/eda.sh" 'make -s -C blocks/obi_axi_bridge/dv regress_all'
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
    case $v in m4) d="MaxTrans 4 (default)";; m2) d="MaxTrans 2 (SoC value)";; m1) d="MaxTrans 1";; esac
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
  grep -A6 "functional coverage" "$OAB/logs/m4/oab_rand_all_test_1.log" | sed 's/^UVM_INFO @ [0-9]*: //' || echo "no log"
  echo
  echo "## scoreboards, oab_rand_all_test seed 1, build m4"
  grep -h -E "^UVM_INFO.*\[(O2A_SB|A2O_SB|O2P_SB)\]" "$OAB/logs/m4/oab_rand_all_test_1.log" | sed 's/^UVM_INFO @ [0-9]*: //' || true
} > "$OUT/oab_regression.txt"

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
  echo "# SoC regression: croc_pcie_soc, firmware fw/tests/pcie_soc_test.c on CVE2 + PCIe RC model (UVM, $ver)"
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
  echo "## one run in detail: soc_smoke_test seed 1"
  grep -h -E "\[TEST\]|\[RC_FW\]|\[SOC_SB\]|\[LINK_MON\] TLPs|\[UART\] [a-z]|end of code|walltime" \
    "$SOC/logs/soc_smoke_test_1.log" | grep -v "raw:" | sed 's/^UVM_INFO @ [0-9]*: //' || echo "no log"
} > "$OUT/soc_regression.txt"

fails=$(cat "$RXF/logs/regress.txt" "$OAB"/logs/m*/regress.txt "$SOC/logs/regress.txt" 2>/dev/null | grep -c ' FAIL$' || true)
total=$(cat "$RXF/logs/regress.txt" "$OAB"/logs/m*/regress.txt "$SOC/logs/regress.txt" 2>/dev/null | grep -c -E ' (PASS|FAIL)$' || true)
echo "regression: $((total - fails))/$total PASS ($OUT)"
[ "$fails" -eq 0 ]
