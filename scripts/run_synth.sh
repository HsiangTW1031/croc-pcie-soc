#!/usr/bin/env bash
# =============================================================================
# run_synth.sh -- synthesis of croc_pcie_soc with Yosys (+ slang, ABC) on the
# IHP SG13G2 / EZ130 8-track library, Croc's flow
# (blocks/soc_top/syn/scripts/yosys_synth.tcl).
#
#   SYN_ABC=opt   (default) Croc's full ABC script, the sign-off netlist
#   SYN_ABC=fast  a short ABC script for quick turn-around
#   SYN_PERIOD_PS delay target of ABC per kept module (default 2500)
#   --collect     only collect the reports of the last run
#
# Netlist: blocks/soc_top/syn/out/croc_pcie_soc_yosys.v (not in git)
# Reports: reports/sign_off/synthesis/
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/project_config.sh"
SYN=$ROOT/blocks/soc_top/syn
OUT=$ROOT/reports/sign_off/synthesis
ABC=${SYN_ABC:-opt}
mkdir -p "$OUT" "$SYN/tmp"
cd "$ROOT"

if [ "${1:-}" != "--collect" ]; then
  "$ROOT/scripts/gen_flists.sh" >/dev/null
  "$ROOT/scripts/eda.sh" "cd blocks/soc_top/syn && SYN_ABC=$ABC /usr/bin/time -v yosys -c scripts/yosys_synth.tcl > tmp/run_$ABC.log 2>&1"
fi

P=croc_pcie_soc
for r in area area_logic check instances memories; do
  cp "$SYN/reports/${P}_$r.rpt" "$OUT/"
done
{
  echo "# Synthesis of croc_pcie_soc"
  echo "# command : scripts/run_synth.sh (SYN_ABC=$ABC)"
  echo "# tool    : $("$ROOT/scripts/eda.sh" 'yosys -V')"
  echo "# library : EZ130 8T tt 1.20 V 25 C, IHP SRAM macros typ"
  echo
  grep -E "Elapsed \(wall clock\)|Maximum resident" "$SYN/tmp/run_$ABC.log" | sed 's/^\s*//'
  echo
  echo "## area, from ${P}_area.rpt"
  grep -A1 "Chip area for top module" "$SYN/reports/${P}_area.rpt" | head -2 | sed 's/^\s*//'
  echo
  echo "## area of each kept module, its own cells only (um^2), largest first"
  grep "Chip area for module" "$SYN/reports/${P}_area.rpt" \
    | sed -E "s/.*module '\\\\?([^']*)': ([0-9.]+)/\2 \1/" | sort -rn \
    | awk '{printf "%14.1f  %s\n", $1, $2}' 
  echo
  echo "## check"
  if grep -q -i "warning" "$SYN/reports/${P}_check.rpt"; then
    grep -i "warning" "$SYN/reports/${P}_check.rpt"
  else
    echo "no warnings (${P}_check.rpt)"
  fi
} > "$OUT/synthesis_summary.txt"
if grep -q -i "warning" "$SYN/reports/${P}_check.rpt"; then
  echo "FAIL: synthesis check has warnings ($OUT)" >&2; exit 1
fi
echo "PASS: synthesis ($OUT)"
