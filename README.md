# croc-pcie-soc

A small RISC-V SoC with a PCIe endpoint, built and signed off with
open-source tools only.

- **Platform:** [Croc](https://github.com/pulp-platform/croc) from the PULP
  Platform: a CVE2 (RV32) core on an OBI crossbar, IHP 130 nm open PDK.
- **PCIe:** the Transaction Layer endpoint of
  [pcie-tl-uvm](https://github.com/HsiangTW1031/pcie-tl-uvm), with its AXI4 /
  APB bridge, in Croc's user domain.
- **Bridges:** OBI → AXI4, AXI4 → OBI and OBI → APB4 with a divided APB clock,
  written for this project.
- **Verification:** block-level UVM for the bridges, SoC-level UVM with a PCIe
  root-complex agent and firmware running on the core (Verilator).
- **Sign-off:** Yosys synthesis, OpenROAD / OpenSTA timing, eqy equivalence,
  clock domain crossing check.

## Architecture

[![croc_pcie_soc block diagram](docs/images/architecture.svg)](docs/architecture.md)

Blocks, data paths and parameters: [`docs/architecture.md`](docs/architecture.md).
Addresses: [`docs/memory_map.md`](docs/memory_map.md).
How the clock got from 40 to 62.5 MHz: [`docs/verification/timing_closure.md`](docs/verification/timing_closure.md).
What the PCIe host can move per second, and why: [`docs/verification/bandwidth.md`](docs/verification/bandwidth.md).

## Status

Signed off, see [`docs/verification/summary.md`](docs/verification/summary.md).

| Check | Result |
|---|---|
| Block UVM (bridges) | 240 / 240 PASS |
| SoC UVM (firmware + PCIe RC agent) | 70 / 70 PASS |
| Fault injection | 24 / 24 injected faults caught |
| Synthesis (Yosys, IHP SG13G2) | 2.18 mm² cell area with 6 SRAM macros, about 275 k GE without them |
| Timing (OpenROAD placed, OpenSTA) | **62.5 MHz**: setup +1.027 ns, hold +0.031 ns |
| Bandwidth, PCIe host ↔ SRAM | write 222 MB/s, read 103 MB/s (a Gen1 x1 link carries at most 216 MB/s of payload) |
| Clock domain crossings | 30 synchronizers, 6 buses, 0 violations |
| Equivalence (EQY + ABC) | netlist = RTL, 18,393 / 18,393 partitions proved |

## Quick start

Needs Docker (`TOOLCHAIN.md`).

```bash
scripts/bootstrap_check.sh
```

```bash
scripts/run_croc_baseline.sh
```

```bash
scripts/run_regression.sh
```

Every sign-off flow, one after another (several hours):

```bash
scripts/run_signoff.sh
```

## Layout

| Path | Content |
|---|---|
| `rtl/soc_platform/croc/` | vendored Croc, unchanged (`rtl/soc_platform/VENDORED_SOURCE.md`) |
| `blocks/obi_axi_bridge/` | OBI ↔ AXI4 and OBI → APB4 bridges: RTL, UVM, lint |
| `blocks/pcie_ep/` | PCIe TL endpoint (copy of pcie-tl-uvm) |
| `blocks/soc_top/` | SoC top, user domain, constraints, synthesis, STA, LEC, CDC, SoC-level UVM |
| `fw/` | bare-metal firmware and PCIe driver |
| `scripts/` | flows: regression, lint, synthesis, STA, LEC, CDC, report collection |
| `reports/sign_off/` | committed reports of each flow |
| `docs/` | architecture, memory map, verification notes |

## License

MIT for the files of this project (`LICENSE`). Third-party material keeps its
own license: `THIRD_PARTY_NOTICES.md`.
