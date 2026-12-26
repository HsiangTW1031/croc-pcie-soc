# Timing Closure Log: 40 MHz to 62.5 MHz

How the SoC got from 40 to 62.5 MHz: what limited it, how that was found, what
was changed, and why it stops there. The method of the timing runs is in
`docs/verification/sta_methodology.md`.

Target: 62.5 MHz (16 ns). A 32-bit Transaction Layer moves 4 bytes per cycle,
and PCIe Gen1 x1 carries 250 MB/s after 8b/10b coding: 250 / 4 = 62.5 MHz.

## Result

All rows are after placement, clock tree and timing repair, except where noted.

| version | clk_sys | setup WNS before repair | final setup WNS | final hold WNS | area |
|---|---|---|---|---|---|
| first RTL | 25 ns (40 MHz) | −2.38 ns | +0.073 ns | +0.052 ns | 5.36 mm² |
| first RTL, only the constraint changed | 16 ns | −11.38 ns (5,979 endpoints) | stopped | | |
| **new RTL (chosen)** | **16 ns (62.5 MHz)** | **+0.615 ns** | **+0.615 ns** | **+0.051 ns** | **2.22 mm²** |
| new RTL, CPU / crossbar / bridges flattened | 16 ns | +1.875 ns | +1.875 ns | +0.053 ns | 2.22 mm² |
| new RTL | 14 ns (71 MHz) | −1.39 ns | +0.026 ns | +0.044 ns | 2.23 mm² |
| new RTL | 12.5 ns (80 MHz) | −2.89 ns | +0.004 ns | +0.017 ns | 2.23 mm² |

"New RTL" is commit `a2bacd0`. Where the numbers come from:

- 16 ns and below: `reports/sign_off/timing/` of `a2bacd0`
  (`placed_summary.rpt`, `sweep_*.rpt`,
  `sweep_old_rtl_16ns_before_repair.rpt`).
- First row: a run of the first RTL with the APB clock divider and the
  corrected JTAG constraints. Its report is not kept. The last committed
  report at 40 MHz is the one of `309e529`: +0.016 ns overall, limited by a
  JTAG crossing, and +0.341 ns for `clk_sys`.
- Setup before repair, the endpoint count and the areas of the variants: run
  logs, not kept.
- The 14 and 12.5 ns runs start from the clock tree of the 16 ns run.

The version signed off now is newer: `axi4_to_obi` was rewritten for bandwidth
(`docs/verification/bandwidth.md`). At 16 ns it closes with +1.027 ns setup,
+0.031 ns hold and 2.27 mm². The gain does not come from the bridge: the same
netlist had +0.548 ns until slew and capacitance were repaired with a margin of
20 %, which puts stronger cells on the long nets. The variants in the table were
not repeated with it.

With the DMA engine (`blocks/pcie_dma/`) it closes with **+0.862 ns** setup, **+0.051 ns**
hold and 2.31 mm². The DMA is on no critical path: the worst one goes from CVE2
through the crossbar to the debug module. The first run had a hold violation
of 0.024 ns, made by the legalization after the hold repair; the flow now repeats the
repair until none is left (`docs/verification/sta_methodology.md`).

## Step 1: is it the constraint, or the design?

The first run changed only the clock period, 25 to 16 ns. The worst slack went
to −11.38 ns, with 5,979 failing endpoints. Timing repair can recover one or
two nanoseconds with larger cells and buffers. It cannot recover eleven, so
the run was stopped and the critical path was read instead.

## Step 2: read the critical path

The worst register-to-register path of the first RTL
(`git show 309e529:reports/sign_off/timing/placed_setup_tt.rpt`, group
`clk_sys`) starts in the CPU's instruction register and ends in the address
counter of `axi4_to_obi`. It takes 24.4 ns:

| part of the path | delay |
|---|---|
| CPU: register file, forwarding, address adder | 10.1 ns |
| crossbar: address decoding, request to the user domain | 4.9 ns |
| user domain: demultiplexer, `obi_to_axi4`, grant back | 4.5 ns |
| crossbar again: arbiter, grant to the other manager | 0.9 ns |
| `axi4_to_obi`: grant into the address counter | 4.1 ns |

The same path by kind of cell:

| | cells | delay | share |
|---|---|---|---|
| logic | 60 | 17.1 ns | 70 % |
| `BUFX1`, the weakest buffer | 14 | 6.5 ns | 27 % |
| larger buffers | 3 | 0.8 ns | 3 % |

This shows two separate problems:

- **Architecture.** One path crosses the chip twice. It leaves the CPU, passes
  a bridge that has nothing to do with the access, comes back through the
  arbiter, and ends in a second bridge. No cell sizing removes that.
- **Implementation.** More than a quarter of the time is spent in the weakest
  buffer of the library.

The area report showed a third one: the receive FIFO of the PCIe endpoint, 2048
× 34 bits in flip-flops, took 3.22 of 5.36 mm². It pushed everything else
apart, which made the wires long and the buffers necessary.

## Step 3: what was changed

| # | change | where | effect | cost |
|---|---|---|---|---|
| 1 | receive FIFO in SRAM macros instead of flip-flops | `blocks/soc_top/rtl/pcie_rx_fifo_sram.sv` | 3.22 → 0.31 mm²; the core shrinks from 3.02 × 3.02 to 1.98 × 1.98 mm, so wires are shorter everywhere | a few cycles of latency when the FIFO was empty |
| 2 | register slice (`obi_cut`) at the entrance of the user domain | `croc_pcie_user_domain.sv` | cuts the path after the crossbar, in both directions | one cycle per CPU access to PCIe |
| 3 | two-entry request queue in `axi4_to_obi` | `axi4_to_obi.sv` | the crossbar's grant no longer reaches the address counter | none |
| 4 | delay target per module 10 → 2.5 ns | `blocks/soc_top/syn` | ABC maps one kept module at a time. A path through six modules stays below 10 ns in each of them, so nothing was optimised for speed | none visible in the area |
| 5 | timing-driven placement; `BUFX1` and delay cells not used by `repair_design`; `set_max_fanout` 16 → 32 | `sta_placed.tcl`, SDC | no `BUFX1` left on the critical path. `BUFX1` has the area of `BUFX3` and a third of its drive | none |

Changes 1 to 3 are RTL, 4 and 5 are tool settings. The PCIe endpoint's own
files are unchanged: the build script swaps in the SRAM version of one module.

`set_max_fanout` looks like a relaxation, but the limit of 16 was a rule of
thumb and not a limit of the library. It made long chains of small buffers.
The real electrical limits, slew and capacitance, still apply and are clean.

## Step 4: the critical path afterwards

`reports/sign_off/timing/placed_setup_tt.rpt` of `a2bacd0`:

| | before | after |
|---|---|---|
| from | CPU instruction register | CPU instruction register |
| to | address counter of `axi4_to_obi` | `crash_dump_o`, inside the CPU |
| delay | 24.4 ns | 15.2 ns |
| cells | 77 | 56 |
| in buffers | 7.3 ns (17 cells) | 1.6 ns (6 cells) |

The longest path is now inside the CVE2 core. The bridges and the PCIe
endpoint no longer limit the clock. To go faster, the CPU itself would have
to change (more pipeline stages, or the flattened netlist), and Croc's files
are kept unchanged here.

## Step 5: why 62.5 MHz and not 71 or 80

Both close, but only just. The repair step works until the slack is positive
and stops there:

| | 62.5 MHz | 71 MHz | 80 MHz |
|---|---|---|---|
| setup slack before repair | +0.615 ns | −1.39 ns | −2.89 ns |
| setup slack after repair | +0.615 ns | +0.026 ns | +0.004 ns |
| share of the period | 3.8 % | 0.2 % | 0.03 % |

What comes after this point only takes slack away: real routing instead of
estimated wires, crosstalk, on-chip variation, and the power grid's voltage
drop. At 71 and 80 MHz nothing is left for them. At 62.5 MHz the repair step
had no setup path to fix, so the tool still has all its means in reserve.

Limits of the 62.5 MHz result:

- **No slow corner.** The cell library that Croc brings has models for tt
  (1.20 V, 25 °C) and ff (1.32 V, −40 °C) only. A tape-out checks setup at the
  slow corner (low voltage, high temperature), where every cell is slower.
  Setup at tt says nothing about that corner, and 0.6 ns would not cover it.
- **No routing.** Wire delays are Steiner-tree estimates.

## Why not the flattened netlist

Flattening the CPU, the crossbar and the bridges gives 1.26 ns more slack,
because ABC then sees whole paths. It was not taken:

- 62.5 MHz does not need it;
- four slew violations were left;
- it changes the instance names that the constraints, the equivalence check
  and the CDC check rely on.

It is the first thing to try if a later step needs more slack.
