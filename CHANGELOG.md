# Changelog

## Unreleased

### P5 — sign-off
- `scripts/run_synth.sh`: Yosys + slang to IHP SG13G2 cells and SRAM macros;
  PCIe FIFOs and RAMs keep their hierarchy (`kept_modules.tcl`).
- `scripts/run_sta.sh`: OpenSTA post-synthesis (tt, ff) and OpenROAD
  placement, CTS and repair with estimated parasitics. Signed off at 40 MHz;
  100 MHz and 50 MHz runs and the critical paths in
  `docs/verification/sta_methodology.md`.
- `scripts/run_lec.sh`: RTL against netlist, all proved.
  - Flip-flops are paired by name (`lec_names.py`). RTL registers that
    synthesis merged are paired with the survivor (`gold_merges.tcl`).
  - EQY proves the design in partitions: SAT, then ABC PDR, then SBY.
  - ABC checks three modules with their flip-flops cut into ports
    (`lec_cec.sh`, `lec_cut.py`): the PCIe receive FIFO and the two address
    translation units. Each check has a mutant as self-check.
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
