#!/usr/bin/env bash
# =============================================================================
# run_sta.sh -- static timing analysis of the synthesized croc_pcie_soc.
#
#   post-synthesis  OpenSTA, corners tt and ff, ideal clocks, no wires,
#                   clk_sys at the RTL design target, 10 ns (100 MHz)
#                   (blocks/soc_top/sta/sta_post_syn.tcl)
#   placed          OpenROAD: floorplan, placement, buffering, clock tree,
#                   setup / hold repair, Steiner wire estimate; STA at tt
#                   and ff, clk_sys at the sign-off period, 16 ns (62.5 MHz)
#                   (blocks/soc_top/sta/sta_placed.tcl)
#
#   scripts/run_sta.sh                  both
#   scripts/run_sta.sh post_syn|placed  one of them
#   scripts/run_sta.sh --collect        only copy the reports
#   POST_SYN_PERIOD_NS / PLACED_PERIOD_NS   clk_sys period of each (10 / 16)
#   PLACED_FROM=cts                     placed: resume after CTS (same netlist)
# Constraints: blocks/soc_top/constraints/croc_pcie_soc.sdc
# Reports: reports/sign_off/timing/
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/project_config.sh"
STA=$ROOT/blocks/soc_top/sta
OUT=$ROOT/reports/sign_off/timing
what=${1:-all}
mkdir -p "$OUT" "$STA/reports" "$STA/work"
cd "$ROOT"

if [ "$what" = all ] || [ "$what" = post_syn ]; then
  for c in tt ff; do
    "$ROOT/scripts/eda.sh" "cd blocks/soc_top/sta && SYS_PERIOD_NS=${POST_SYN_PERIOD_NS:-10} CORNER=$c sta -no_splash -exit sta_post_syn.tcl > work/post_syn_$c.log 2>&1"
  done
fi
if [ "$what" = all ] || [ "$what" = placed ]; then
  "$ROOT/scripts/eda.sh" "cd blocks/soc_top/sta && SYS_PERIOD_NS=${PLACED_PERIOD_NS:-16} PNR_THREADS=${PNR_THREADS:-4} SETUP_PASSES=${SETUP_PASSES:-300} REPAIR_TNS=${REPAIR_TNS:-0} PLACED_FROM=${PLACED_FROM:-} /usr/bin/time -v openroad -no_splash -exit sta_placed.tcl > work/placed.log 2>&1"
fi

# OpenROAD prints the area to the log only
[ -f "$STA/work/placed.log" ] && grep -h "^Design area" "$STA/work/placed.log" | tail -1 > "$STA/reports/placed_area.rpt" || true
cp "$STA"/reports/*.rpt "$OUT/" 2>/dev/null || true
cp "$ROOT/blocks/soc_top/constraints/croc_pcie_soc.sdc" "$OUT/"
echo "STA reports: $OUT"
if [ "$what" != post_syn ]; then
  [ -f "$STA/reports/placed_checks.rpt" ] || { echo "no placed_checks.rpt" >&2; exit 1; }
  drv=$(grep -c VIOLATED "$STA/reports/placed_checks.rpt" || true)
  echo "slew / capacitance violations, placed: $drv"
  neg=$(grep -E '^worst slack (max|min) -' "$STA/reports/placed_summary.rpt" || true)
  grep -E '^worst slack' "$STA/reports/placed_summary.rpt"
  [ -z "$neg" ] || { echo "placed: negative slack" >&2; exit 1; }
  [ "$drv" -eq 0 ]
fi
ls "$OUT"
