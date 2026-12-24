# Phase plan

| Phase | Content | Exit criterion | Status |
|---|---|---|---|
| P0 | Toolchain: one docker image with every tool (`TOOLCHAIN.md`) | `scripts/bootstrap_check.sh` prints every version | done |
| P1 | Skeleton: vendor Croc unchanged, APSOC-style folder layout, baseline run | Croc's own helloworld passes on Croc's own testbench (`reports/sign_off/simulation/croc_baseline.txt`) | done |
| P2 | OBI ↔ AXI4 / APB4 bridges (`blocks/obi_axi_bridge/`), own design, with block-level UVM | lint clean; block UVM regression passes | done |
| P3 | Integration: PCIe TL endpoint in Croc's user domain, SoC top, bare-metal driver | firmware smoke test on the SoC passes | done |
| P4 | SoC-level UVM: PCIe root-complex link agent + firmware on CVE2 | SoC regression passes (`reports/sign_off/simulation/`) | done |
| P5 | Sign-off with open-source tools: Yosys synthesis, OpenROAD / OpenSTA STA, eqy LEC | reports in `reports/sign_off/{synthesis,timing,lec}` | done (`docs/verification/summary.md`) |

## Decisions

- **Vendored Croc stays byte-identical** (`rtl/soc_platform/VENDORED_SOURCE.md`).
  Where a Croc file must change, this project keeps a copy under
  `blocks/soc_top/rtl/` and swaps it into the file list;
  `docs/verification/vendored_patches.md` lists each one.
- **The PCIe endpoint is a copy** of `pcie_tl_axi_top` from
  [pcie-tl-uvm](https://github.com/HsiangTW1031/pcie-tl-uvm), with smaller
  buffer parameters for the ASIC flow. The source repository is not changed.
- **No clock of its own for PCIe.** The PCIe TL runs on Croc's system clock;
  only the APB bus has a slower one, divided from it (`docs/architecture.md`). There is no PHY
  and no data link layer: the TL's TLP stream and flow-control credit ports
  are pins of the SoC top. Verification drives them with a TLP-level
  root-complex agent, as in pcie-tl-uvm.
- **Bridges are written for this project**; neither pulp-platform/obi nor
  pulp-platform/axi has an OBI ↔ AXI4 bridge. The register port was planned
  on PULP's `obi_to_apb`, which Croc vendors; it never completes with a
  subordinate that ties `pready` high (the PCIe register block does), so the
  project has its own `obi_to_apb4` (`docs/verification/vendored_patches.md`).
- **Sign-off is block level on the SoC core** (`croc_pcie_soc`, no IO pads):
  the PCIe link side has more than a hundred signals, which do not fit Croc's
  pad ring. The PDK is the IHP 130 nm open PDK that Croc ships.
