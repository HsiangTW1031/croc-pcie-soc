#!/usr/bin/env bash
# Print the version of every tool of TOOLCHAIN.md; exit 1 if one is missing.
# Runs inside the tool image (scripts/bootstrap_check.sh calls it via eda.sh).
fail=0
chk() {
  local name=$1; shift
  local out
  out=$("$@" 2>&1 | head -1)
  if [ -n "$out" ]; then printf '%-10s %s\n' "$name" "$out"; else printf '%-10s MISSING\n' "$name"; fail=1; fi
}
chk verilator verilator --version
chk yosys     yosys -V
chk slang     sh -c 'yosys -p "help read_slang" 2>/dev/null | grep -m1 -o "read_slang \[options\]"'
chk openroad  openroad -version
chk opensta   sta -version
chk eqy       eqy --version
chk bender    bender --version
chk gcc       riscv64-unknown-elf-gcc --version
chk z3        z3 --version
chk uvm       sh -c 'test -f "$UVM_HOME/uvm_pkg.sv" && echo "$UVM_HOME"'
chk python3   python3 --version
exit $fail
