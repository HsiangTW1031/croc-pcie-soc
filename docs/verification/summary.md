# Sign-off summary

This page says what was checked, how, and where each report and method
document is. Each section names its script. All tools
are open source and run in one docker image (`TOOLCHAIN.md`).

```bash
scripts/run_signoff.sh
```

That runs every flow below in order, except two that were run separately: the
mutation check, and the PCIe IP's own UVM environment, which belongs to
pcie-tl-uvm. It takes several hours and runs one
flow at a time, because the build machine has 4 cores and 15 GB.
`scripts/run_signoff.sh --collect` only summarizes the reports that are
already there, in `reports/sign_off/SUMMARY.txt`.

| Check | Tool | Result | Report |
|---|---|---|---|
| Lint | Verilator 5.052 | bridges and DMA: 0 messages with `-Wall`; SoC: 0 messages not waived in this project's files | `reports/sign_off/lint/` |
| Block simulation, bridges | Verilator + uvm-core | 240 / 240 PASS (16 tests × 5 seeds × 3 builds: MaxTrans and APB clock) | `reports/sign_off/simulation/oab_regression.txt` |
| Block simulation, DMA | Verilator + uvm-core | 120 / 120 PASS (12 tests × 5 seeds × 2 builds) | `reports/sign_off/simulation/dma_regression.txt` |
| Receive FIFO | Verilator, random test against a model | 10 / 10 PASS | `reports/sign_off/simulation/rx_fifo.txt` |
| PCIe IP with that FIFO | the UVM environments of pcie-tl-uvm | 23 / 23 PASS; AXI bridge with the SoC's inbound settings (`IB_WR_MAX` = `IB_RD_MAX` = 8) 49 / 49 PASS | `reports/sign_off/simulation/pcie_ip_uvm.txt` |
| Mutation | the block tests and the SoC tests | 40 / 40 injected faults caught | `reports/sign_off/simulation/oab_mutation.txt`, `dma_mutation.txt` |
| SoC simulation | Verilator + uvm-core, firmware on CVE2 | 110 / 110 PASS (11 tests × 10 seeds, two firmwares) | `reports/sign_off/simulation/soc_regression.txt` |
| Synthesis | Yosys 0.69 + slang | 2.23 mm² cell area with 6 SRAM macros, about 282 k gate equivalents (GE) without them, `check` clean | `reports/sign_off/synthesis/` |
| Timing | OpenSTA 3.1, OpenROAD | placed, **62.5 MHz**: setup WNS +0.862 ns, hold WNS +0.051 ns, TNS 0 | `reports/sign_off/timing/` |
| Clock domain crossings | `cdc_check.py` (Yosys, z3), OpenROAD, Verilator | RTL and netlist: 30 synchronizers, 6 buses, 0 violations; self-test 16 / 16; 0 errors in simulation with metastability | `reports/sign_off/cdc/` |
| Equivalence | EQY, ABC | netlist = RTL: 19,155 / 19,155 EQY partitions and 2 ABC-checked modules proved | `reports/sign_off/lec/` |

## What "signed off" means here

The design under sign-off is the SoC core `croc_pcie_soc`: Croc with the
PCIe endpoint, the bridges and the DMA engine in its user domain. It has no IO pads, because
the PCIe link side has more than a hundred signals and Croc's pad ring does
not fit them (`docs/phase_plan.md`). The PDK is IHP SG13G2, 130 nm, the
one Croc ships.

- **Function:** the RTL passes all UVM regressions. The tests drive the
  bridges and the DMA in every mode and the endpoint through firmware running on the
  core.
- **Netlist = RTL:** the Yosys netlist is proven equivalent to the RTL, not
  sampled by simulation.
- **Clock domain crossings:** every path between the asynchronous clocks was
  found by tracing and goes through a synchronizer or a proven handshake
  (`docs/verification/cdc_methodology.md`, with the known residual risk).
- **Timing:** after placement and clock-tree synthesis at 62.5 MHz, setup and
  hold close in both corners, with estimated wire parasitics. There is no
  detailed routing, so there are no extracted parasitics. That is the next
  step and not part of this sign-off.

## Lint

`scripts/run_lint.sh`.

- The bridges and the DMA are clean with Verilator `-Wall`.
- The SoC top uses Croc's own warning set. Every message left is either in
  vendored Croc or a waived `UNOPTFLAT` on the combinational `gnt` path of
  `obi_to_axi4`. That path is a Verilator scheduling note, not a loop in the
  logic.

## Simulation

`scripts/run_regression.sh`.

- `docs/verification/bridge_verification.md` covers the block UVM of the
  bridges and the APB clock, the adversarial review and the mutation check.
- `docs/verification/dma_verification.md` covers the DMA engine, from the block
  to the SoC.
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

- Area is 2.23 mm². Sequential cells are 30.0 % of it.
- In gate equivalents (one `NAND2X1`, 5.645 µm²):

  | part | area | gate equivalents |
  |---|---|---|
  | standard cells | 1.59 mm² | about 282 k |
  | 4 SRAM macros of the SoC, 8 KB | 0.32 mm² | |
  | 2 SRAM macros of the PCIe receive FIFO | 0.31 mm² | |

  - 114,722 cells, of which 27,420 are flip-flops.
- The DMA engine with its mux and connections takes 0.043 mm², about 7.6 k GE.
- The PCIe receive FIFO (34 bits × 2048) was in flip-flops at first: 3.22 mm²,
  about 570 k GE. It is in SRAM now (`docs/verification/timing_closure.md`).

## Timing

`scripts/run_sta.sh`; method and analysis in
`docs/verification/sta_methodology.md`.

Two runs:

- **Post-synthesis**, ideal clocks at 100 MHz. This is a logic-depth check:
  the worst D-pin path at the tt corner has +0.46 ns.
- **Placed**, the sign-off run:
  - OpenROAD placement and clock-tree synthesis;
  - `repair_design` and `repair_timing`;
  - estimated parasitics;
  - two corners: tt for setup and hold, ff for hold.

The sign-off clock is 62.5 MHz (16 ns), the rate at which the 32-bit
Transaction Layer carries PCIe Gen1 x1 (250 MB/s). It closes with +0.862 ns
and without any design-rule violation; the APB bus runs at a sixth of it.
An earlier version was also closed at 71 and 80 MHz, but without margin for
routing.
How it got here from 40 MHz: `docs/verification/timing_closure.md`.
What the host can move per second at this clock: `docs/verification/bandwidth.md`.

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
- **Two modules with ABC:** the address translation units, whose 52-bit adders
  are too hard for EQY's SAT (`lec_cec.sh`).
- **Self-check:** a mutant of each ABC-checked netlist must fail the same
  check.

Results (`reports/sign_off/lec/lec_summary.txt`):

| check | result |
|---|---|
| address translation units, ABC | PASS: UNSAT in 0.3 s each; self-check SAT |
| `pcie_tl_rx` with its receive FIFO, EQY | PASS: 1,484 / 1,484 partitions |
| rest of the SoC, EQY | PASS: 17,671 / 17,671 partitions |

- **Flip-flop pairing:** 27,411 netlist flip-flops are paired with RTL
  registers. Another 47 RTL registers are twins that synthesis merged into
  another register; they are paired with the survivor.
- **Not proved by LEC:** the SRAM macro contents (black boxes) and timing.
  STA covers timing. Simulation covers whether the RTL itself is correct.
