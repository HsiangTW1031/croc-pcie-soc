# Static Timing Analysis (STA) Methodology and Results

`scripts/run_sta.sh` runs the timing of the synthesized netlist
(`blocks/soc_top/syn/out/croc_pcie_soc_yosys.v`) in two steps. Both use
open-source tools only. Reports are in `reports/sign_off/timing/`.

| step | tool | script | clk_sys | what it models |
|---|---|---|---|---|
| post-synthesis | OpenSTA 3.1.0 | `blocks/soc_top/sta/sta_post_syn.tcl` | 10 ns (RTL target) | cells only: ideal clocks, no wires, no buffer trees |
| placement-based (**sign-off**) | OpenROAD 26Q3 | `blocks/soc_top/sta/sta_placed.tcl` | **16 ns (62.5 MHz)** | placed cells, Steiner-tree wire RC, buffer trees, clock tree (propagated clocks), setup and hold repair |

Library corners: EZ130 8T `tt_1p20v_25c` for setup and hold, and
`ff_1p32v_m40c` for hold. The SRAM macros use their `typ_1p20V_25C` and
`fast_1p32V_m55C` models. The placement-based run uses both corners as
OpenROAD *scenes* in one run.

The project does not route (no power grid, pad ring or detailed routing),
so wires are estimates (`set_wire_rc` Metal3, `estimate_parasitics
-placement`). The flow steps and their order follow Croc's own OpenROAD
scripts (`02_placement`, `03_cts`).

## Constraints (`blocks/soc_top/constraints/croc_pcie_soc.sdc`)

The constraints are derived from Croc's SDC, with the PCIe ports added.

- **Clocks:**
  - `clk_sys` (`clk_i`): period `SYS_PERIOD_NS`, default 10;
  - `clk_jtg` (`jtag_tck_i`): 25 ns;
  - `clk_rtc` (`ref_clk_i`): 50 ns;
  - `clk_apb`: generated clock, `clk_sys` ÷ 6, at the flip-flop of
    `pclk_gen`. It is synchronous to `clk_sys`: paths between the two are
    ordinary timed paths.
  - Clock uncertainty is 0.1 ns and clock transition 0.2 ns.
- **Clock domain crossings:**
  - `clk_rtc` is in an asynchronous group of its own; it only feeds a
    synchronizer.
  - Paths between `clk_sys` and `clk_jtg` are **not cut** but have a maximum
    delay: 5 ns for the requests, acknowledges and words of the DMI CDC, one
    period of the capturing clock for everything else. Clock latency is
    ignored and hold is not checked. Croc's own constraints cut these clocks,
    and in OpenSTA that also switched off its CDC delay limit
    (`docs/verification/cdc_methodology.md`, section 4).
- **I/O:**
  - inputs are driven by `BUFX2`, outputs drive a 15 fF load;
  - JTAG, GPIO and UART I/O delays are 10 % / 30 % of their clock, `jtag_tdo_o`
    10 % / 20 %; `status_o` is 10 % of `clk_sys`;
  - the PCIe TLP link (`pcie_*_i*`, `pcie_*_o*`) is 10 % / 30 % of `clk_sys`;
  - reset, test mode and `trst` get an input delay, no hold check and a
    `set_max_delay`.
- **Design rules:** slew and capacitance limits of the library.
  `set_max_fanout` is 32 (Croc: 16). Fan-out as such is no limit of the
  library, and 16 made long chains of small buffers.

## Post-synthesis STA (clk_sys 10 ns)

| corner | setup WNS (all checks) | setup WNS, flip-flop D pins only | hold WNS |
|---|---|---|---|
| tt | −147.04 ns | **+0.46 ns** | −0.42 ns |
| ff | −94.11 ns | +3.75 ns | −0.30 ns |

- **All checks.** Before placement one net drives every reset pin directly, so
  the reset recovery checks fail by over 100 ns. Buffering builds the
  reset tree in the placement-based run; recovery then has 11.5 ns of slack.
- **D pins only.** This is the logic itself: the worst path is 9.34 ns, inside
  the CVE2 core.
- **Hold** is a matter of the clock tree and is repaired after it is built.

## Placement-based STA (sign-off, clk_sys 16 ns)

Flow:
1. **Floorplan:** 55 % utilisation, a 2.01 × 2.01 mm core. The six SRAM macros
   sit in rows from the top edge.
2. **Placement:** tie cells; the netlist's 9,904 buffers are removed;
   timing-driven global placement at density 0.65. It buffers the long and
   high-fanout nets on the way, the reset tree among them: 3,384 buffers in
   1,489 nets, then 545 in 508.
3. **`repair_design`** on the placed design: 648 more buffers in 582 nets. It
   repairs slew and capacitance to 20 % below their limits, because the
   legalization after it moves cells and makes nets longer. Without that margin
   eight SRAM pins ended up to 0.05 ns over the slew limit.
   `BUFX1` and the delay cells are excluded here: `BUFX1` has the area of
   `BUFX3` and a third of its drive. Which of the other sizes is used follows
   from the load and the slack of each net.
4. **Clock tree synthesis:** 1,348 clock buffers; `clk_sys` insertion delay
   0.93–1.62 ns. One more buffer sits at the TCK pin and drives the long wire
   to the start of its tree.
5. **Timing repair:** setup has no violation; the repair works towards 1 ns of
   slack, to leave room for routing. It resizes the cells of the worst paths and
   gets from +0.662 to +0.862 ns.
   `repair_timing -hold` (0.05 ns margin) inserted 2,336 buffers, most of them
   on the paths from `clk_sys` to `clk_apb`, whose edges come later. This is
   the price of a real divided clock.
6. **Detailed placement:** the result is legal.
7. **Hold again:** the legalization moved a few cells far enough to cost more than
   the margin: one path, from a pin of the TLP interface to a macro of the receive
   FIFO, was at −0.024 ns. So steps 5 (hold only) and 6 repeat until every path keeps
   at least half of the margin. One more pass with 5 buffers was enough.

Run time is 10 min with 4 threads; peak memory is 1.8 GB.

| check | scene | worst slack | TNS |
|---|---|---|---|
| setup, `clk_sys` | tt | **+0.862 ns** | 0 |
| setup, `clk_apb` | tt | +11.1 ns | 0 |
| setup, `clk_jtg` (`jtag_tdo_o`) | tt | +5.67 ns | 0 |
| JTAG CDC maximum delay (5 ns) | tt | +4.19 ns | 0 |
| recovery (resets) | tt | +11.5 ns | 0 |
| hold, all clocks | tt | +0.052 ns | 0 |
| hold, all clocks | ff | **+0.051 ns** | 0 |
| max slew, capacitance, fan-out | both | no violation | |

The worst path goes from the instruction register of CVE2 through the crossbar to
the debug module, all of it Croc. Design area after placement is 2.311 mm² (57 % utilisation).
Reports: `placed_summary.rpt`, `placed_setup_tt.rpt`, `placed_hold_tt.rpt`,
`placed_hold_ff.rpt`, `placed_checks.rpt`, `placed_area.rpt`.

## How the design got from 40 to 62.5 MHz

`docs/verification/timing_closure.md`: the critical path before and after, what
was changed, the other clock periods that were tried, and what the margin does
not cover.

## Reproducing

```bash
scripts/run_sta.sh post_syn
```

```bash
scripts/run_sta.sh placed
```

```bash
PLACED_PERIOD_NS=14 PLACED_FROM=cts scripts/run_sta.sh placed
```

The last command reuses the CTS checkpoint (`work/croc_pcie_soc_cts.odb`)
and only redoes timing repair and the reports.
