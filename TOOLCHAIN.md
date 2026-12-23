# Toolchain

Every flow in this repository runs on open-source tools only. They are not
installed one by one: all of them come from one docker image, so the versions
below are exactly the ones the reports in `reports/sign_off/` were made with.

## The image

| Layer | What | Pinned by |
|---|---|---|
| Base | [IIC-OSIC-TOOLS](https://github.com/iic-jku/IIC-OSIC-TOOLS) `hpretl/iic-osic-tools:2026.09` (the image Croc's own flow uses) | digest `sha256:b87b3f1a…859c` in `scripts/docker/Dockerfile` |
| Added | `z3` (Ubuntu package): the constraint solver Verilator calls for `randomize()` | Ubuntu 24.04 package |
| Added | Accellera [uvm-core](https://github.com/accellera-official/uvm-core) at `/opt/uvm-core` (`UVM_HOME=/opt/uvm-core/src`) | commit `78c0654` (2020.3.1) |

`scripts/eda.sh '<command>'` runs a command in that image, with the
repository mounted at `/work`; the first call builds the image
(`croc-pcie-soc/eda:2026.09`) from `scripts/docker/Dockerfile`. Every other
script calls `eda.sh` itself, so you never type `docker` by hand.

Already inside the image, or with all tools on `PATH`, set `EDA_NATIVE=1`.

## Versions used

| Tool | Version | Used for |
|---|---|---|
| Verilator | 5.052 (2026-09-05) | lint, RTL simulation, UVM testbenches |
| Accellera UVM | uvm-core 2020.3.1 (`78c0654`) | UVM testbenches |
| z3 | 4.8.12 | constrained random in Verilator |
| Yosys (with the built-in slang SystemVerilog frontend) | 0.69 | synthesis |
| OpenROAD | 26Q3-2443-g50432012f | floorplan, placement, CTS, routing, parasitics |
| OpenSTA | 3.1.0 (f89887b596) | static timing analysis |
| eqy / sby | v0.69 | logic equivalence checking (LEC) |
| Bender | 0.32.1 | Croc's file lists |
| RISC-V GCC (`riscv64-unknown-elf-`) | 16.1.0 | firmware (`-march=rv32i_zicsr -mabi=ilp32`) |
| KLayout | 0.30.12 | layout viewing / GDS stream-out |
| Python | 3.12.3 | report scripts |

## Host requirements

- Linux x86_64 with Docker (tested: Docker Engine 29.9, Ubuntu 24.04, 4 cores,
  15 GB RAM). On Windows use Docker Desktop with the WSL 2 backend and keep
  the repository inside the WSL file system.
- About 13 GB of disk for the image.
- The UVM builds are memory hungry: the scripts never run two of them at once.

## PDK

The IHP SG13G2 130 nm open PDK files that the flows need (EZ130 8T standard
cells, SG13 SRAM macros, IO cells: Liberty, LEF, Verilog) ship inside the
vendored Croc tree, `rtl/soc_platform/croc/ihp13/pdk/` (Apache-2.0). No
separate PDK download is needed for synthesis, STA or LEC. GDS stream-out
needs the GDS files, which Croc's `scripts/download_gds.sh` fetches.

## Check the setup

```bash
scripts/bootstrap_check.sh
```

It builds the image if needed and prints the version of every tool above.
