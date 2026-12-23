#!/usr/bin/env bash
# =============================================================================
# run_croc_baseline.sh -- the vendored Croc platform as shipped, before any
# change of this project: build its helloworld firmware, build tb_croc_soc
# with Verilator and run it. Croc's own scripts are used unchanged.
#
# Pass: the JTAG VIP prints "Simulation finished: SUCCESS" and the UART
# prints "Hello World from Croc!".
# Log: reports/sign_off/simulation/croc_baseline.txt
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/project_config.sh"
LOG=$ROOT/reports/sign_off/simulation/croc_baseline.txt

cd "$ROOT/$CROC_DIR"
"$ROOT/scripts/eda.sh" 'make -C sw -s && cd verilator && ./run_verilator.sh --build >/dev/null && ./run_verilator.sh --run ../sw/bin/helloworld.hex' \
  | tee "$LOG.raw"

{
  echo "# Croc baseline (vendored platform, unmodified): helloworld on tb_croc_soc"
  echo "# command : scripts/run_croc_baseline.sh"
  echo "# image   : $EDA_IMAGE"
  echo
  grep -E '^\[INFO\]\[Verilator\]|Running program|^@|S i m u l a t i o n|Verilator: \$finish' "$LOG.raw" || true
} > "$LOG"
rm -f "$LOG.raw"

if grep -q 'Simulation finished: SUCCESS' "$LOG" && grep -q 'Hello World from Croc!' "$LOG"; then
  echo "PASS: croc baseline ($LOG)"
else
  echo "FAIL: croc baseline ($LOG)" >&2
  exit 1
fi
