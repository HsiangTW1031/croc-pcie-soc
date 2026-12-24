# Sign-off summary

This page says what was checked, how, and where each report and method
document is. Each section names the script that reproduces it. All tools
are open source and run in one docker image (`TOOLCHAIN.md`).

```bash
scripts/run_signoff.sh
```

That runs every flow below in order. It takes several hours and runs one
flow at a time, because the build machine has 4 cores and 15 GB.
`scripts/run_signoff.sh --collect` only summarizes the reports that are
already there, in `reports/sign_off/SUMMARY.txt`.

| Check | Tool | Result | Report |
|---|---|---|---|
| Lint | Verilator 5.052 | bridges: 0 messages with `-Wall`; SoC: 0 messages not waived in this project's files | `reports/sign_off/lint/` |
| Block simulation | Verilator + uvm-core | 195 / 195 PASS (13 tests × 5 seeds × 3 MaxTrans builds) | `reports/sign_off/simulation/oab_regression.txt` |
| Mutation | the block regression | 8 / 8 injected bridge faults caught | `reports/sign_off/simulation/oab_mutation.txt` |
| SoC simulation | Verilator + uvm-core, firmware on CVE2 | 50 / 50 PASS (5 tests × 10 seeds) | `reports/sign_off/simulation/soc_regression.txt` |
| Synthesis | Yosys 0.69 + slang | 5.02 mm² cell area, about 833 k gate equivalents (GE) without SRAM macros, `check` clean | `reports/sign_off/synthesis/` |
| Timing | OpenSTA 3.1, OpenROAD | placed, 40 MHz: setup WNS +0.016 ns, hold WNS +0.052 ns, TNS 0 | `reports/sign_off/timing/` |
| Equivalence | EQY, ABC | netlist = RTL: 17,784 / 17,784 EQY partitions and 3 ABC-checked modules proved | `reports/sign_off/lec/` |

## What "signed off" means here

The design under sign-off is the SoC core `croc_pcie_soc`: Croc with the
PCIe endpoint and the bridges in its user domain. It has no IO pads, because
the PCIe link side has more than a hundred signals and Croc's pad ring does
not fit them (`docs/phase_plan.md`). The PDK is IHP SG13G2, 130 nm, the
one Croc ships.

- **Function:** the RTL passes both UVM regressions. The tests drive the
  bridges in every mode and the endpoint through firmware running on the
  core.
- **Netlist = RTL:** the Yosys netlist is proven equivalent to the RTL, not
  sampled by simulation.
- **Timing:** after placement and clock-tree synthesis at 40 MHz, setup and
  hold close in both corners, with estimated wire parasitics. There is no
  detailed routing, so there are no extracted parasitics. That is the next
  step and not part of this sign-off.

## Lint

`scripts/run_lint.sh`.

- The bridges are clean with Verilator `-Wall`.
- The SoC top uses Croc's own warning set. Every message left is either in
  vendored Croc or a waived `UNOPTFLAT` on the combinational `gnt` path of
  `obi_to_axi4`. That path is a Verilator scheduling note, not a loop in the
  logic.

## Simulation

`scripts/run_regression.sh`.

- `docs/verification/bridge_verification.md` covers the block UVM of the
  three bridges, the adversarial review and the mutation check.
- `docs/verification/soc_verification.md` covers the SoC UVM:
  - the root-complex link agent, vendored from pcie-tl-uvm;
  - the firmware mailbox;
  - the TLP scoreboard.
- `docs/verification/vendored_patches.md` lists every vendored file that
  changed, and why.

## Synthesis

`scripts/run_synth.sh`.

- Yosys reads the SystemVerilog with slang and maps to the IHP 8-track
  standard cells and SRAM macros.
- ABC uses the `opt` script.
- PCIe FIFOs and RAMs keep their hierarchy (`kept_modules.tcl`) so that
  equivalence checking can use their ports as cut points.

Results:

- Area is 5.02 mm². Sequential cells are 43.6% of it.
- In gate equivalents (one `NAND2X1`, 5.645 µm²):

  | part | area | gate equivalents |
  |---|---|---|
  | `croc_pcie_soc` without the 4 SRAM macros (0.32 mm²) | 4.70 mm² | about 833 k |
  | of which the PCIe receive FIFO | 3.22 mm² | about 570 k |
  | everything else | 1.48 mm² | about 263 k |

  - 317,114 standard cells, of which 94,898 are flip-flops.
- The PCIe receive FIFO is 3.22 mm² (64 % of the total). It is 34 bits ×
  2048 entries in flip-flops, sized for the largest posted TLP.
- `docs/verification/sta_methodology.md` explains what a macro would save.

## Timing

`scripts/run_sta.sh`; method and analysis in
`docs/verification/sta_methodology.md`.

Two runs:

- **Post-synthesis**, ideal clocks at 100 MHz. This is a logic-depth check:
  the worst D-pin path at the tt corner is −0.81 ns.
- **Placed**, the sign-off run:
  - OpenROAD placement and clock-tree synthesis;
  - `repair_design` and `repair_timing`;
  - estimated parasitics;
  - two corners: tt for setup and hold, ff for hold.

The sign-off clock is 40 MHz (25 ns). The same flow at 100 MHz and 50 MHz
did not close: −15.3 ns and −2.05 ns after repair. The worst paths are:

- the 34 × 2048 receive FIFO's read multiplexer;
- the address path of `axi4_to_obi`.

Both are explained in the STA document, with what would fix each. Clock
fan-out and the JTAG clock's capacitance are waived with reasons.

## Equivalence

`scripts/run_lec.sh`; method in `docs/verification/lec_methodology.md`.

- **Gold:** the RTL elaborated by the same Yosys, before any optimization,
  with the same hierarchy as the netlist.
- **Gate:** the netlist, with the IHP cells replaced by their logic
  functions.
- **Flip-flop pairing:** flip-flops are paired by name, which gives both
  sides the same state.
- **Most of the design:** EQY splits it into small partitions at
  flip-flops and submodule pins, and proves each one with SAT or SBY.
- **Three modules with ABC:** the receive FIFO, which is too large for EQY,
  and the two address translation units, whose 52-bit adders are too hard
  for EQY's SAT. Their flip-flops are cut into ports, and ABC proves the
  combinational miter (`lec_cec.sh`).
- **Self-check:** a mutant of each ABC-checked netlist must fail the same
  check.

Results (`reports/sign_off/lec/lec_summary.txt`):

| check | result |
|---|---|
| receive FIFO, ABC (69,656 flip-flops cut) | PASS: UNSAT in 420 s; self-check SAT |
| address translation units, ABC | PASS: UNSAT in 0.3 s each; self-check SAT |
| `pcie_tl_rx`, EQY | PASS: 1,005 / 1,005 partitions |
| rest of the SoC, EQY | PASS: 16,779 / 16,779 partitions (16,764 by SAT, 15 by ABC PDR) |

- **Flip-flop pairing:** 94,890 netlist flip-flops are paired with RTL
  registers. Another 42 RTL registers are twins that synthesis merged into
  another register; they are paired with the survivor.
- **Not proved by LEC:** the SRAM macro contents (black boxes) and timing.
  STA covers timing. Simulation covers whether the RTL itself is correct.
