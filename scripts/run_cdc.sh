#!/usr/bin/env bash
# =============================================================================
# run_cdc.sh -- clock and reset domain crossing check of croc_pcie_soc
# (blocks/soc_top/cdc, method: docs/verification/cdc_methodology.md).
#
#   structure   cdc_check.py on the RTL (with its self-test) and on the
#               synthesized netlist: every crossing, its synchronizer or
#               handshake, resets, ports
#   delay       sta_cdc.tcl: delay of every crossing on the placed design
#               (needs scripts/run_sta.sh placed)
#   sim         dmi_cdc with random clock ratios, metastability and wire skew;
#               then with four faults, which the test must find
#   soc         the SoC with metastable synchronizers and three TCK / system
#               clock ratios: firmware over JTAG, then the PCIe smoke test
#
#   scripts/run_cdc.sh               all of it
#   scripts/run_cdc.sh <part>...     only these parts, then the summary
#   scripts/run_cdc.sh --collect     only the summary of the last runs
# Reports: reports/sign_off/cdc/
# =============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CDC=$ROOT/blocks/soc_top/cdc
W=$CDC/work
OUT=$ROOT/reports/sign_off/cdc
SEEDS=${CDC_SEEDS:-"1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20"}
FAULTS="raw_request no_ack no_isolate no_clear"
RATIOS="equal fast_tck slow_tck"
mkdir -p "$OUT" "$W"
cd "$ROOT"
eda() { "$ROOT/scripts/eda.sh" "cd blocks/soc_top/cdc && $1"; }

parts=${*:-structure delay sim soc}
[ "$parts" = "--collect" ] && parts=""
for part in $parts; do
  case $part in
    structure)
      "$ROOT/scripts/gen_flists.sh" > /dev/null
      # RTL and netlist side by side: one core and at most 5 GB each
      eda "yosys -q -l work/prep_rtl.log -c scripts/prep_rtl.tcl > /dev/null && \
           python3 scripts/cdc_check.py work/rtl.json work/cdc_rtl.txt --label RTL --self-test > work/check_rtl.log" &
      eda "yosys -q -l work/prep_netlist.log -c scripts/prep_netlist.tcl > /dev/null && \
           python3 scripts/cdc_check.py work/netlist.json work/cdc_netlist.txt --label 'synthesized netlist' \
             --cells work/cells.json --pairs work/pairs_netlist.txt > work/check_netlist.log" &
      wait ;;
    delay)
      eda "openroad -exit scripts/sta_cdc.tcl > work/sta_cdc.log 2>&1" || true ;;
    sim)
      eda "for f in none $FAULTS; do make -s -C tb build FAULT=\$f; done"
      eda "rm -f work/run_*.log; for s in $SEEDS; do echo none \$s; done > work/runs.txt; \
           for f in $FAULTS; do for s in 1 2 3; do echo \$f \$s; done; done >> work/runs.txt; \
           xargs -P 4 -L 1 sh -c 'timeout 300 make -s -C tb run FAULT=\$0 SEED=\$1 > /dev/null 2>&1' < work/runs.txt" || true ;;
    soc)
      for r in $RATIOS; do eda "make -s -C tb soc_build RATIO=$r"; done
      eda "echo $RATIOS | xargs -n 1 -P 3 sh -c 'make -s -C tb soc_run RATIO=\$0 > /dev/null 2>&1'" || true ;;
    *) echo "unknown part $part" >&2; exit 2 ;;
  esac
done

# ---- summary
ok=1
verdict() { if [ "$1" = 1 ]; then echo PASS; else echo FAIL; fi; }
for s in rtl netlist; do
  [ -f "$W/cdc_$s.txt" ] && cp "$W/cdc_$s.txt" "$OUT/cdc_$s.txt"
done
[ -f "$W/cdc_delay.txt" ] && cp "$W/cdc_delay.txt" "$OUT/cdc_delay.txt"
{
  echo "# Simulation of the clock domain crossings (scripts/run_cdc.sh sim soc)"
  echo "# $("$ROOT/scripts/eda.sh" 'verilator --version')"
  echo
  echo "## dmi_cdc: random clock ratios, metastability in every synchronizer, up to 5 ns of wire skew"
  for s in $SEEDS; do
    l=$W/run_none_$s.log
    printf 'seed %-3s %s\n' "$s" "$(grep -h '^RESULT' "$l" 2>/dev/null || echo 'RESULT FAIL, no result')"
  done
  echo
  cat $(for s in $SEEDS; do echo "$W/run_none_$s.log"; done) 2>/dev/null | awk '
    /^rounds/ {for (i = 1; i < NF; i++) {if ($i == "rounds") r += $(i+1); if ($i == "requests") q += $(i+1);
               if ($i == "responses") p += $(i+1); if ($i == "clear") c += $(i+1); if ($i == "TRST") t += $(i+1);
               if ($i == "reset") s += $(i+1)}}
    /^META/   {n[$2] += $3}
    END {printf "total: %d rounds (clock pairs), %d requests, %d responses; events: %d TAP clears, %d TRST, %d system resets, some with a clear\n", r, q, p, c, t, s
         m = 0; for (k in n) {m++; x += n[k]; if (min == "" || n[k] < min) min = n[k]}
         printf "samples settled at random: %d, in %d synchronizers, at least %d in each\n", x, m, min}'
  echo
  echo "## the same test on broken copies: it must fail"
  for f in $FAULTS; do
    n=0; for s in 1 2 3; do grep -q '^RESULT PASS' "$W/run_${f}_$s.log" 2>/dev/null && n=$((n + 1)); done
    printf '%-12s %s  %s\n' "$f" "$([ $n = 0 ] && [ -f "$W/run_${f}_1.log" ] && echo caught || echo MISSED)" \
      "$(grep -h -m1 '^ERROR' "$W/run_${f}_1.log" 2>/dev/null | cut -c1-110)"
  done
  echo
  echo "## SoC: firmware loaded over JTAG, PCIe smoke test, metastability in every synchronizer"
  for r in $RATIOS; do
    l=$W/soc_$r.log
    if grep -q "TEST PASSED" "$l" 2>/dev/null && grep -q "end of code, return value 0x0$" "$l" && ! grep -qE "\[SVA\]|%Error|Assertion failed" "$l"; then v=PASS; else v=FAIL; fi
    printf '%-10s %-34s %s  samples settled at random: %s\n' "$r" "$(cat "$W/soc_$r.txt" 2>/dev/null)" "$v" \
      "$(awk '/^META/ {n += $3} END {print n + 0}' "$l" 2>/dev/null)"
  done
} > "$OUT/cdc_simulation.txt"

v_rtl=0;  grep -q '^result: PASS' "$OUT/cdc_rtl.txt"     2>/dev/null && v_rtl=1
v_net=0;  grep -q '^result: PASS' "$OUT/cdc_netlist.txt" 2>/dev/null && v_net=1
v_dly=0;  grep -q '^result: PASS' "$OUT/cdc_delay.txt"   2>/dev/null && v_dly=1
v_sim=1;  grep -qE 'RESULT FAIL|MISSED| FAIL ' "$OUT/cdc_simulation.txt" && v_sim=0
for v in $v_rtl $v_net $v_dly $v_sim; do [ "$v" = 1 ] || ok=0; done
{
  echo "# CDC / RDC check of croc_pcie_soc (scripts/run_cdc.sh)"
  echo "# method: docs/verification/cdc_methodology.md"
  echo
  printf '%-30s %s\n' "structure, RTL" "$(verdict $v_rtl)" "structure, netlist" "$(verdict $v_net)" \
    "delay of the crossings" "$(verdict $v_dly)" "simulation" "$(verdict $v_sim)"
  echo "CDC result: $(verdict $ok)"
  echo
  for s in rtl netlist; do
    echo "## $s"
    grep -hE '^== (crossings|violations)|^synchronizers:|flip-flops.*SRAM| of these |^  (caught|MISSED)' "$OUT/cdc_$s.txt" 2>/dev/null || echo "no result"
    echo
  done
  echo "## delay"
  cat "$OUT/cdc_delay.txt" 2>/dev/null || echo "no result"
  echo
  tail -n +3 "$OUT/cdc_simulation.txt"
} > "$OUT/cdc_summary.txt"

if [ $ok = 1 ]; then echo "PASS: CDC ($OUT)"; else echo "FAIL: CDC ($OUT)" >&2; exit 1; fi
