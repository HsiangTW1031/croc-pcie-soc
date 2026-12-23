# Third-party notices

The files written for this project are MIT licensed (`LICENSE`). The
repository also contains the third-party material below, each under its own
license. Nothing here is copied from proprietary sources.

| Material | Location | Upstream | License |
|---|---|---|---|
| Croc SoC platform (RTL, testbench, scripts, flow) | `rtl/soc_platform/croc/` | [pulp-platform/croc](https://github.com/pulp-platform/croc) @ `76a7693` | SHL-0.51 (may be treated as Apache-2.0), see `rtl/soc_platform/croc/LICENSE.md` |
| PULP IPs vendored inside Croc: common_cells, common_verification, obi, apb, riscv-dbg, idma, obi_uart, tech_cells_generic | `rtl/soc_platform/croc/rtl/*/` | [pulp-platform](https://github.com/pulp-platform) | SHL-0.51 (file headers) |
| CVE2 RISC-V core | `rtl/soc_platform/croc/rtl/cve2/` | [openhwgroup/cve2](https://github.com/openhwgroup/cve2) (from lowRISC Ibex) | Apache-2.0 (file headers) |
| EZ130 8T standard cells, IHP SG13 SRAM / IO models (Liberty, LEF, Verilog) | `rtl/soc_platform/croc/ihp13/pdk/` | ETH Zurich EZ130 8T v1.1; [IHP-GmbH/IHP-Open-PDK](https://github.com/IHP-GmbH/IHP-Open-PDK) | Apache-2.0, see `rtl/soc_platform/croc/ihp13/pdk/licenses/` and `ORIGINS.md` |
| Files derived from Croc (overrides of `croc_pkg`, `user_pkg`, `user_domain`, the SoC top and testbench pieces) | `blocks/soc_top/` | Croc, as above | SHL-0.51 for the parts taken from Croc; this project's changes MIT. Each such file says so in its header. |
| PCIe Transaction Layer endpoint | `blocks/pcie_ep/` | [HsiangTW1031/pcie-tl-uvm](https://github.com/HsiangTW1031/pcie-tl-uvm) | MIT (same author) |
| Accellera UVM library (not in the repository; fetched by the scripts) | — | [accellera-official/uvm-core](https://github.com/accellera-official/uvm-core) | Apache-2.0 |

Tools are not redistributed: they come from the IIC-OSIC-TOOLS docker image
(`TOOLCHAIN.md`), each under its own license.

If you use the EZ130 8T library, cite the reference in
`rtl/soc_platform/croc/ihp13/pdk/licenses/NOTICE.ez130_8t`.
