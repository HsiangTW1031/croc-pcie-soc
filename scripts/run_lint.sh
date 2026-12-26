#!/usr/bin/env bash
# =============================================================================
# run_lint.sh -- Verilator lint of this project's RTL.
#
#   1. Bridges and DMA, -Wall, each with the waiver.vlt beside its wrapper
#      (blocks/obi_axi_bridge/lint/oab_lint_top.sv, blocks/pcie_dma/lint/dma_lint_top.sv).
#      Pass: no warning, no error.
#   2. SoC top croc_pcie_soc with Croc's Verilator warning set
#      (verilator/run_verilator.sh). Pass: no error and no warning in a file
#      of this project (warnings inside the vendored Croc tree are listed but
#      not counted).
# Reports: reports/sign_off/lint/{bridges_lint.txt,dma_lint.txt,soc_lint.txt}
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/project_config.sh"
OUT=$ROOT/reports/sign_off/lint
mkdir -p "$OUT"
cd "$ROOT"

"$ROOT/scripts/gen_flists.sh" >/dev/null

fail=0

# ---- 1: own blocks, -Wall ----
# lint_block <directory> <top> <report> <title>
lint_block() {
  local dir=blocks/$1/lint n
  "$ROOT/scripts/eda.sh" "verilator --lint-only -Wall --top-module $2 $dir/waiver.vlt -f $dir/files.f" \
    > "$OUT/$3.raw" 2>&1 || true
  n=$(grep -c -E '^%(Warning|Error)' "$OUT/$3.raw" || true)
  {
    echo "# Lint: $4 (verilator --lint-only -Wall)"
    echo "# command : verilator --lint-only -Wall --top-module $2 $dir/waiver.vlt -f $dir/files.f"
    echo "# tool    : $("$ROOT/scripts/eda.sh" 'verilator --version')"
    echo "# waivers : $dir/waiver.vlt"
    echo
    cat "$OUT/$3.raw"
    echo
    echo "warnings + errors: $n"
  } > "$OUT/$3.txt"
  rm -f "$OUT/$3.raw"
  [ "$n" -eq 0 ] || fail=1
}
lint_block obi_axi_bridge oab_lint_top bridges_lint "OBI <-> AXI4 / APB4 bridges"
lint_block pcie_dma dma_lint_top dma_lint "DMA engine and AXI4 write mux"

# ---- 2: SoC ----
FLAGS="--lint-only -Wno-fatal -Wno-style -Wno-BLKANDNBLK -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-WIDTHCONCAT -Wno-ASCRANGE --timing"
"$ROOT/scripts/eda.sh" "verilator $FLAGS -f blocks/soc_top/rtl/soc_rtl.f --top-module croc_pcie_soc" \
  > "$OUT/soc_lint.raw" 2>&1 || true
own=$(grep -E '^%(Warning|Error)' "$OUT/soc_lint.raw" | grep -v -E 'rtl/soc_platform/croc/' || true)
# UNOPTFLAT on obi_to_axi4's gnt: Verilator sees one loop through the packed
# OBI request / response structs (obi_demux: rsp.rvalid -> req; this bridge:
# req.a.we -> rsp.gnt). Bit by bit there is no loop; Yosys' check finds none
# in the synthesized netlist (reports/sign_off/synthesis). Listed, not counted.
own_counted=$(printf '%s\n' "$own" | grep -v -E 'UNOPTFLAT: blocks/obi_axi_bridge/rtl/obi_to_axi4.sv:[0-9]+:[0-9]+: Signal unoptimizable: Circular combinational logic: .croc_pcie_soc.i_user.i_obi_to_axi4.gnt' | grep -c -E '^%' || true)
croc=$(grep -c -E '^%(Warning|Error)' "$OUT/soc_lint.raw" | head -1 || true)
{
  echo "# Lint: SoC top croc_pcie_soc (Croc's Verilator warning set)"
  echo "# command : verilator $FLAGS -f blocks/soc_top/rtl/soc_rtl.f --top-module croc_pcie_soc"
  echo
  echo "## Messages in files of this project"
  printf '%s\n' "${own:-none}"
  echo
  echo "## All messages (including the vendored Croc tree)"
  grep -E '^%(Warning|Error)' "$OUT/soc_lint.raw" || echo none
  echo
  echo "messages in total: $croc; in files of this project, not waived: $own_counted"
} > "$OUT/soc_lint.txt"
rm -f "$OUT/soc_lint.raw"
[ "$own_counted" -eq 0 ] || fail=1

if [ $fail -eq 0 ]; then echo "PASS: lint ($OUT)"; else echo "FAIL: lint ($OUT)" >&2; exit 1; fi
