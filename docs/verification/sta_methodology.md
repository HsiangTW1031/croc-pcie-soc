# Static Timing Analysis (STA) Methodology and Results

`scripts/run_sta.sh` runs the timing of the synthesized netlist
(`blocks/soc_top/syn/out/croc_pcie_soc_yosys.v`) in two steps. Both use
open-source tools only. Reports are in `reports/sign_off/timing/`.

| step | tool | script | clk_sys | what it models |
|---|---|---|---|---|
| post-synthesis | OpenSTA 3.1.0 | `blocks/soc_top/sta/sta_post_syn.tcl` | 10 ns (RTL target) | cells only: ideal clocks, no wires, no buffer trees |
| placement-based (**sign-off**) | OpenROAD 26Q3 | `blocks/soc_top/sta/sta_placed.tcl` | **25 ns (40 MHz)** | placed cells, Steiner-tree wire RC, buffer trees, clock tree (propagated clocks), setup and hold repair |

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
  - `clk_rtc` (`ref_clk_i`): 50 ns.
  - The three clocks are asynchronous groups. Clock uncertainty is 0.1 ns
    and clock transition 0.2 ns.
- **JTAG CDC:** the `cdc_2phase` paths of the debug module get
  `set_max_delay 3.0`.
- **I/O:**
  - inputs are driven by `BUFX2`, outputs drive a 15 fF load;
  - JTAG, GPIO and UART I/O delays are 10 % / 30 % of their clock;
  - the PCIe TLP link (`pcie_*_i*`, `pcie_*_o*`) is 10 % / 30 % of `clk_sys`;
  - reset, test mode and `trst` get an input delay, no hold check and a
    `set_max_delay`.
- **Design rules:** `set_max_fanout 16`.

## Post-synthesis STA (clk_sys 10 ns)

| corner | setup WNS (all checks) | setup WNS, flip-flop D pins only | hold WNS |
|---|---|---|---|
| tt | −132.95 ns | **−0.81 ns** | −0.12 ns |
| ff | −84.85 ns  | +2.90 ns | −0.14 ns |

- **All checks.** Before placement, the reset net from `i_rstgen` drives
  7,874 flip-flop reset pins directly, with a 112 ns slew. Synthesis does
  not build buffer trees, so the reset *recovery* checks fail by over
  100 ns. This is not a design problem: `repair_design` builds the reset
  tree in the placement-based run, and the recovery checks then pass with
  19.85 ns of slack.
- **D pins only.** This is the logic itself, without the reset net. The
  worst path is about 10.7 ns at tt (≈ 92 MHz):
  - start: the CVE2 instruction register (`id_stage_i.controller_i.instr_i`);
  - the register-file read port;
  - the load/store address;
  - the main OBI crossbar;
  - the user-domain demux;
  - `obi_to_axi4`'s request path;
  - the crossbar arbiter, where the CPU and `axi4_to_obi` share a target;
  - end: `axi4_to_obi`'s `addr_q` (its request register issues when
    `!req_q || gnt`).

  `reports/sign_off/timing/sta_tt_setup_data.rpt` has the full path.
- **Hold.** The −0.12 ns is at an SRAM `A_DIN` pin, with ideal clocks.
  After CTS and hold repair, all hold checks pass.

## Placement-based STA (sign-off, clk_sys 25 ns)

Flow:
1. **Floorplan:** 55 % utilisation, which gives a 3.02 × 3.02 mm core.
   The four SRAM macros sit along the top edge, with tap cells and I/O
   pins.
2. **Placement:** tie cells; the netlist buffers are removed (31,399);
   global placement at density 0.65.
3. **`repair_design`:** 27,412 buffers in 4,263 nets, including the reset
   tree.
4. **Clock tree synthesis:**
   - 6,779 clock buffers (BUFX8–24), `clk_sys` sinks clustered;
   - `clk_sys` insertion delay 1.18–1.99 ns, skew 0.81 ns.
5. **Timing repair:** `repair_timing -setup` resized 9 cells and
   `repair_timing -hold` (0.05 ns margin) inserted 38 hold buffers.
6. **Detailed placement:** the result is legal.

Run time is 12–16 min with 4 threads; peak memory is 4.1 GB.

| check | scene | worst slack | TNS |
|---|---|---|---|
| setup, clk_sys | tt | +0.34 ns | 0 |
| setup, clk_jtg (`jtag_tdo_o`) | tt | +4.55 ns | 0 |
| setup, JTAG CDC max-delay (3 ns) | tt | **+0.016 ns** | 0 |
| recovery (resets) | tt | +19.85 ns | 0 |
| hold, all clocks | tt | +0.10 ns | 0 |
| hold, all clocks | ff | **+0.052 ns** | 0 |
| max slew | both | no violation | |

Design area after placement and repair is 5.352 mm² (59 % utilisation). Reports:
`placed_summary.rpt`, `placed_setup_tt.rpt`, `placed_hold_tt.rpt`,
`placed_hold_ff.rpt`, `placed_checks.rpt`.

### Why 40 MHz and not 100 MHz

The placed and clock-tree-synthesized design was timed at three `clk_sys`
periods, each from the checkpoint after CTS. The 10 ns and 20 ns runs used
the first netlist, which had the PCIe FIFOs flattened. Its logic is the same
as the final netlist's, and at 25 ns it gave +0.12 ns. The final netlist
keeps the FIFOs as modules for the LEC (`docs/verification/lec_methodology.md`).

| clk_sys | netlist | setup WNS before repair | after `repair_timing` | reports |
|---|---|---|---|---|
| 10 ns | first | −17.0 ns (82,365 failing endpoints) | stopped after 10 passes at −15.3 ns (> 20 min, no end) | `cts_*_10ns.rpt` |
| 20 ns | first | −7.0 ns (542) | −2.05 ns (100) | `cts_*_20ns.rpt`, `placed_*_20ns.rpt` |
| 25 ns | first | −2.0 ns (115) | +0.12 ns (0) | (not kept) |
| **25 ns** | **final** | −1.41 ns (94) | **+0.016 ns (0)** | `cts_*.rpt`, `placed_*.rpt` |

Two things cost the 2.5× between the post-synthesis estimate (≈ 92 MHz)
and the placed result:

1. **Die size.** The PCIe receive FIFO (`pcie_tl_rx.u_rx_fifo`) is 2048 ×
   34 bits of flip-flops. That is 3.41 mm², 68 % of the cell area. It
   spreads the design over a 3 mm square: the CPU, the crossbar, the user
   domain and the bridges end up far apart. The critical path above
   crosses that distance several times. At 10 ns the FIFO's own write
   paths also fail: its write data fans out to 2048 words across the die.
2. **The path itself.** The path from the CPU to `axi4_to_obi` is
   combinational through the crossbar twice: request, then grant through
   the arbiter. It has about 75 cell stages.

Ways to reach a higher frequency, which are not done here because they
change verified RTL:

- Put the RX FIFO in a `RM_IHPSG13_1P_2048x64` SRAM macro, with a small
  prefetch stage for the TL's first-word-fall-through read. The estimate:
  about 1.6 mm² of cells plus a 0.49 mm² macro, at 55 % utilisation, so
  the die would shrink from 3.0 mm to about 2 mm on a side.
- In `axi4_to_obi`, issue a request only when the request register is
  empty (`!req_q`), not also on the cycle it is granted. This cuts the
  grant path from the crossbar, at the cost of one idle cycle between
  beats.

### Waived design-rule items (placement-based run)

| item | count | reason |
|---|---|---|
| max fanout > 16 at clock-tree leaf buffers (`clkbuf_*`) | 725 (fanout 17–22) | The SDC's `set_max_fanout 16` is meant for signal nets. CTS sizes the leaf clusters by slew and capacitance, and no clock net breaks either. No signal net breaks the fanout limit. |
| max capacitance at input port `jtag_tck_i` | 1 (0.23 pF vs 0.19 pF) | The port is modelled as driven by a `BUFX2`. In silicon an I/O pad drives it, and the pad ring is not part of this flow. |

## Reproducing

```bash
scripts/run_sta.sh post_syn
```

```bash
scripts/run_sta.sh placed
```

```bash
PLACED_PERIOD_NS=20 PLACED_FROM=cts scripts/run_sta.sh placed
```

The last command reuses the CTS checkpoint (`work/croc_pcie_soc_cts.odb`)
and only redoes timing repair and the reports.
