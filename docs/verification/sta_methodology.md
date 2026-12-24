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
| tt | −136.43 ns | **+0.45 ns** | −0.42 ns |
| ff | −87.13 ns | +3.73 ns | −0.30 ns |

- **All checks.** Before placement one net drives every reset pin directly, so
  the reset recovery checks fail by over 100 ns. Buffering builds the
  reset tree in the placement-based run; recovery then has 11.2 ns of slack.
- **D pins only.** This is the logic itself: the worst path is 9.35 ns, inside
  the CVE2 core.
- **Hold** is a matter of the clock tree and is repaired after it is built.

## Placement-based STA (sign-off, clk_sys 16 ns)

Flow:
1. **Floorplan:** 55 % utilisation, a 1.98 × 1.98 mm core. The six SRAM macros
   sit in rows from the top edge.
2. **Placement:** tie cells; the netlist's 9,586 buffers are removed;
   timing-driven global placement at density 0.65. It buffers the long and
   high-fanout nets on the way, the reset tree among them: 3,280 buffers in
   1,458 nets, then 374 in 364.
3. **`repair_design`** on the placed design: 261 more buffers in 259 nets.
   `BUFX1` and the delay cells are excluded here: `BUFX1` has the area of
   `BUFX3` and a third of its drive. Which of the other sizes is used follows
   from the load and the slack of each net.
4. **Clock tree synthesis:** 1,277 clock buffers; `clk_sys` insertion delay
   0.92–1.58 ns, skew 0.66 ns.
5. **Timing repair:** no setup violation was left to repair.
   `repair_timing -hold` (0.05 ns margin) inserted 2,261 buffers, most of them
   on the paths from `clk_sys` to `clk_apb`, whose edges come later. This is
   the price of a real divided clock.
6. **Detailed placement:** the result is legal.

Run time is 10 min with 4 threads; peak memory is 1.7 GB.

| check | scene | worst slack | TNS |
|---|---|---|---|
| setup, `clk_sys` | tt | **+0.615 ns** | 0 |
| setup, `clk_apb` | tt | +11.5 ns | 0 |
| setup, `clk_jtg` (`jtag_tdo_o`) | tt | +5.33 ns | 0 |
| JTAG CDC maximum delay (5 ns) | tt | +4.27 ns | 0 |
| recovery (resets) | tt | +11.2 ns | 0 |
| hold, all clocks | ff | **+0.051 ns** | 0 |
| max slew, capacitance, fan-out | both | no violation | |

The worst path is inside CVE2: from the instruction register to
`crash_dump_o`. Design area after placement is 2.225 mm² (57 % utilisation).
Reports: `placed_summary.rpt`, `placed_setup_tt.rpt`, `placed_hold_tt.rpt`,
`placed_hold_ff.rpt`, `placed_checks.rpt`, `placed_area.rpt`.

## How the design got from 40 to 62.5 MHz

62.5 MHz is what a 32-bit Transaction Layer needs for PCIe Gen1 x1: 250 MB/s
divided by 4 bytes. The first version closed at 40 MHz with 0.07 ns to spare.

| version | clk_sys | setup WNS before repair | final setup WNS | hold WNS | area |
|---|---|---|---|---|---|
| first RTL | 25 ns | −2.38 ns | +0.073 ns | +0.052 ns | 5.36 mm² |
| first RTL, only the constraint changed | 16 ns | −11.38 ns (5,979 endpoints) | stopped | | |
| **final RTL (sign-off)** | **16 ns** | **+0.615 ns** | **+0.615 ns** | **+0.051 ns** | **2.22 mm²** |
| final RTL, CPU / crossbar / bridges flattened | 16 ns | +1.875 ns | +1.875 ns | +0.053 ns | 2.22 mm² |
| final RTL | 14 ns (71 MHz) | −1.39 ns | +0.026 ns | +0.044 ns | 2.23 mm² |
| final RTL | 12.5 ns (80 MHz) | −2.89 ns | +0.004 ns | +0.017 ns | 2.23 mm² |

(The rows at 16 ns and below: `placed_summary.rpt`, `sweep_*.rpt`. The first
row, the endpoint count and the areas of the variants come from run logs that
are not kept. The 14 and 12.5 ns runs start from the clock tree of the 16 ns
run.)

What changed:

1. **The receive FIFO is in SRAM** (`blocks/soc_top/rtl/pcie_rx_fifo_sram.sv`).
   In flip-flops it was 3.22 mm², 64 % of the design, and it pushed the CPU,
   the crossbar and the bridges far apart. In two SRAM macros it is 0.31 mm².
2. **The longest path is cut in two places.** It went from the CPU's register
   file through the crossbar to the user domain, back through the crossbar's
   arbiter, and into the address counter of `axi4_to_obi`. A register slice
   (Croc's `obi_cut`) now stands at the entrance of the user domain, at the
   cost of one cycle per CPU access to PCIe. `axi4_to_obi` sends its requests
   through a two-entry queue, at no cost.
3. **Synthesis asks for more.** ABC maps one kept module at a time. A path
   through six modules stays far below a 10 ns target in each of them, so
   nothing was optimised for speed. The target per module is now 2.5 ns.
4. **Buffers.** On the old critical path 16 inserted buffers took 7.6 of
   24.7 ns, and 15 of them were `BUFX1`.

**Why not the flattened netlist, with 1.3 ns more slack?** It is not needed at
62.5 MHz, it had four design-rule violations left, and flattening changes the
instance names that the constraints, the equivalence check and the CDC check
rely on.

**Why not 80 MHz?** It closes with 4 ps of setup and 17 ps of hold slack, on
estimated wires. That is no margin.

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
