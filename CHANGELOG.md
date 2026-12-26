# Changelog

## Unreleased

### DMA engine
- `pcie_dma` writes SRAM to the PCIe host in 128-byte TLPs: 222 MB/s at
  62.5 MHz, a CPU copy loop 15. Registers at 0x2000_1000, interrupt mcause 21,
  driver `fw/include/pcie_dma.h`. Specification: `blocks/pcie_dma/README.md`.
- `axi4_wr_mux` shares the endpoint's write port between the CPU and the DMA;
  an OBI mux shares the user domain's manager port between the host and the DMA.
- Verification: a UVM environment for the block, four SoC tests with their own
  firmware, fault injection. `docs/verification/dma_verification.md`.
- Signed off again at 62.5 MHz: setup +0.862 ns, hold +0.051 ns, 2.31 mm² after
  placement. Setup repair works towards 1 ns of slack, hold repair is repeated after
  legalization, and `run_sta.sh` fails on negative slack.

### Bandwidth
- Host writes into SRAM run at 222 MB/s (before: 35), host reads at 103 MB/s
  (47); payload, at 62.5 MHz. `docs/verification/bandwidth.md` has the cause, the
  changes and what limits the rest.
- `axi4_to_obi` is pipelined: it takes one word per cycle and starts a burst
  before the earlier one is answered. The endpoint may have 8 inbound writes
  outstanding (`IB_WR_MAX`, before: 1).
- New tests: short bursts for the bridge; bandwidth limits and ordering for the
  SoC. The SoC scoreboard checks every word the host writes, in order.
- The regression fails when a result is missing or the simulator does not end
  with status 0.
- Placement repairs slew and capacitance with a margin, and sign-off fails on a
  violation of either. Signed off again at 62.5 MHz: setup +1.027 ns, hold
  +0.031 ns, 2.27 mm² after placement.

### 62.5 MHz
- The SoC was signed off at 62.5 MHz (before: 40 MHz) and 2.22 mm² (5.36 mm²),
  the clock a 32-bit TL needs for PCIe Gen1 x1. `docs/verification/timing_closure.md`
  has the steps and the other variants that were tried.
- The PCIe receive FIFO is in SRAM macros (`pcie_rx_fifo_sram.sv`); the IP's
  own UVM environment passes with it.
- `axi4_to_obi` has a request queue, and a register slice (`obi_cut`) stands
  between the crossbar and the user domain.
- Synthesis has a delay target per module; placement is timing-driven and does
  not use the weakest buffers.
- `CTO_TICK_CYCLES` is 63, 1 µs at the new clock.

### APB clock and CDC check
- APB runs at 10.4 MHz: `pclk_gen` divides `clk_i` by 6, `obi_to_apb4` has its
  APB side on `pclk`, and `apb4_pclk_to_clk` hands each transfer once to the
  PCIe registers, which stay on `clk_i`. The PCIe endpoint is unchanged.
- `scripts/run_cdc.sh`: clock and reset domain crossing check of the RTL and
  the netlist, delays on the placed design, and simulation with metastable
  synchronizers. Method: `docs/verification/cdc_methodology.md`.
- Constraints: the JTAG / system paths are bounded instead of cut. Before, the
  CDC delay limit was not checked on any path between the two clocks, and the
  reported setup slack of +0.016 ns came from that limit applied to a path
  inside `clk_sys`.
- Documentation: Croc's iDMA is not built; the address map and the block
  diagram said it was.

### P5 — sign-off
- `scripts/run_synth.sh`: Yosys + slang to IHP SG13G2 cells and SRAM macros;
  PCIe FIFOs and RAMs keep their hierarchy (`kept_modules.tcl`).
- `scripts/run_sta.sh`: OpenSTA post-synthesis (tt, ff) and OpenROAD
  placement, CTS and repair with estimated parasitics. First signed off at
  40 MHz (now 62.5 MHz, above).
- `scripts/run_lec.sh`: RTL against netlist, all proved.
  - Flip-flops are paired by name (`lec_names.py`). RTL registers that
    synthesis merged are paired with the survivor (`gold_merges.tcl`).
  - EQY proves the design in partitions: SAT, then ABC PDR, then SBY.
  - ABC checks the two address translation units (`lec_cec.sh`,
    `lec_cut.py`), each with a mutant as self-check. The receive FIFO was a
    third one while it was in flip-flops; EQY proves it now.
- `scripts/run_signoff.sh`: all flows and one summary,
  `reports/sign_off/SUMMARY.txt`.
- `docs/verification/summary.md`.

### P4 — SoC-level UVM
- `blocks/soc_top/dv`: UVM testbench of `croc_pcie_soc`. Croc's `croc_vip`
  loads the firmware over JTAG; the PCIe root-complex link agent of
  pcie-tl-uvm (vendored unchanged, `dv/vip/pcie_rc`) enumerates the function,
  answers outbound reads from a host memory model and drives BAR0.
- Firmware and RC model work through a host-memory mailbox
  (`fw/include/soc_test_proto.h`); 5 tests vary the RC's behaviour.
- TLP scoreboard: outbound requests inside the ATU windows, header size,
  requester / completer IDs, MPS / MRRS, TLP coverage.
- `soc_link_driver`: factory override of the RC driver's RX stream for a
  Verilator clocking-block issue (`docs/verification/vendored_patches.md`).

### P3 — integration
- `croc_pcie_user_domain`: demux, `obi_to_apb4` (registers),
  `obi_to_axi4` (outbound), `axi4_to_obi` (inbound), `pcie_tl_axi_top`,
  irq to `interrupts_o[0]`.
- `croc_pcie_soc`: Croc's `croc_soc` with the new user domain and the PCIe
  link pins. `croc_pkg` copy with 4 SRAM banks.
- `scripts/gen_flists.sh`: simulation and synthesis file lists from Croc's
  Bender manifest with this project's files swapped in.
- `fw/`: PCIe endpoint driver and the SoC test firmware.
- The PCIe endpoint copied unchanged into `blocks/pcie_ep/rtl`.

### P2 — bridges
- `obi_to_axi4`, `axi4_to_obi`, `obi_to_apb4` (`blocks/obi_axi_bridge/`).
  `obi_to_apb4` replaces PULP's `obi_to_apb`, which never completes with a
  subordinate that holds `pready` high.
- Block UVM: 13 tests, scoreboards for each bridge, interface assertions,
  functional coverage; three MaxTrans builds (4, 2, 1).
- Adversarial review of the RTL and the testbench (14 findings, all
  confirmed, none a functional RTL bug): narrow AXI reads for byte and
  half-word loads; checks added for APB setup phases, orphan W beats, the
  OBI outstanding limit of `axi4_to_obi`, a stimulus watchdog; coverage bins
  that could not be hit replaced.
- Mutation check: 8 of 8 injected RTL faults caught by the tests.
- `scripts/run_lint.sh`: bridges lint clean with `-Wall`.

### P1 — skeleton
- Vendored Croc `76a7693` unchanged into `rtl/soc_platform/croc/`.
- Folder layout after the RISCV_APSOC project: `blocks/`, `docs/`, `fw/`,
  `scripts/`, `reports/sign_off/`.
- Tool image (`scripts/docker/Dockerfile`, `scripts/eda.sh`): IIC-OSIC-TOOLS
  2026.09 plus z3 and Accellera uvm-core.
- `scripts/run_croc_baseline.sh`: Croc's helloworld passes on Croc's own
  testbench.
