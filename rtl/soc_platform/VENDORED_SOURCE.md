# Vendored source: Croc (complete SoC platform)

- Upstream: https://github.com/pulp-platform/croc
- Vendored commit: `76a7693c3e3abbc258d88d06946af5549c982a4a`
- Upstream commit date: 2026-12-17
- Location here: `rtl/soc_platform/croc/`
- License: **Solderpad Hardware License v0.51** (`croc/LICENSE.md`). SHL-0.51
  lets the licensee treat the work as Apache-2.0. Individual files keep their
  own SPDX headers: SHL-0.51 (PULP IPs: common_cells, obi, apb, riscv-dbg,
  idma, obi_uart, peripherals, Croc's own RTL), Apache-2.0 (the CVE2 core,
  the IHP / EZ130 PDK files under `ihp13/pdk/`) and MIT (one formatting
  script). See `THIRD_PARTY_NOTICES.md` at the repository root.

## What was copied

Every file that upstream tracks at that commit, **except**:

| Not copied | Why |
|---|---|
| `.github/` | upstream CI, irrelevant here |
| `artistic/` | logo and layout artwork (3 files and a git submodule), not needed for any flow; the ArtistIC links in Croc's README therefore only work upstream |
| `ihp13/sg13g2/`, `ihp13/sg13cmos5l/` | git submodules holding the full IHP PDKs; the flows only use the trimmed mirror in `ihp13/pdk/`, which *is* copied |

That is 424 of upstream's 426 tracked files (outside the excluded
directories); the two missing entries are the two PDK submodules.

## Modifications

**None inside `rtl/soc_platform/croc/`.** The tree is byte-identical to
upstream, so it can be diffed against, or replaced by, a newer Croc.

Where this project needs a different version of a Croc file, it keeps its own
copy outside this directory and swaps it into the file list at build time
(`blocks/soc_top/rtl/`); `docs/verification/vendored_patches.md` lists every
such override with the reason and the diff.

## Why Croc

Croc is an educational SoC from the PULP Platform (ETH Zurich and University
of Bologna): a CVE2 RV32 core on an OBI crossbar, with a user domain meant for
adding designs, and a complete open-source flow (Verilator, Yosys, OpenROAD,
KLayout) on the open IHP 130 nm PDK. It fits a project that has only
open-source tools.

## Baseline check

`scripts/run_croc_baseline.sh` builds and runs Croc's own helloworld test on
Croc's own testbench with Croc's own scripts, before anything of this project
is involved. Its log is `reports/sign_off/simulation/croc_baseline.txt`.
