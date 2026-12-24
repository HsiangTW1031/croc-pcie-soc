#!/usr/bin/env bash
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Runs every test with every seed, JOBS at a time, and writes one line per run
# to $LOGDIR/regress.txt, always in the same order. Called by the dv Makefiles
# with SIM, TESTS, SEEDS, LOGDIR, RUN_TIMEOUT, ARGS (common plusargs) and NEED
# (a text the log must hold besides "TEST PASSED") in the environment.
# A run is a PASS only with exit status 0, those texts, no assertion message and no Verilator
# error; one that does not end within RUN_TIMEOUT seconds is a FAIL.
set -u
JOBS="${JOBS:-$(nproc)}"
export SIM LOGDIR RUN_TIMEOUT ARGS NEED
mkdir -p "$LOGDIR"
rm -f "$LOGDIR/regress.txt"      # a run that is cut off must not leave old results

run_one() {
  local t="$1" s="$2" log="$LOGDIR/$1_$2.log" r=FAIL
  # ARGS holds several words
  # shellcheck disable=SC2086
  if timeout "$RUN_TIMEOUT" "$SIM" +UVM_TESTNAME="$t" +verilator+seed+"$s" $ARGS > "$log" 2>&1 &&
     grep -q "TEST PASSED" "$log" && grep -q -E "$NEED" "$log" &&
     ! grep -q -E "\[SVA\]|%Error|Assertion failed" "$log"; then r=PASS; fi
  printf "%-28s seed=%-3s %s\n" "$t" "$s" "$r" > "$LOGDIR/$1_$2.result"
}
export -f run_one

for s in $SEEDS; do for t in $TESTS; do
  rm -f "$LOGDIR/${t}_$s.result"; echo "$t $s"
done; done | xargs -P "$JOBS" -L 1 bash -c 'run_one "$0" "$1"'

for s in $SEEDS; do for t in $TESTS; do
  cat "$LOGDIR/${t}_$s.result" 2>/dev/null || printf "%-28s seed=%-3s FAIL\n" "$t" "$s"
done; done | tee "$LOGDIR/regress.tmp"
mv "$LOGDIR/regress.tmp" "$LOGDIR/regress.txt"
