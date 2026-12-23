#!/usr/bin/env bash
# Shared settings for every script in scripts/ (sourced, not run).

# Tool image (docs: TOOLCHAIN.md): built from scripts/docker/Dockerfile on top
# of the pinned IIC-OSIC-TOOLS image the first time scripts/eda.sh runs.
EDA_BASE_IMAGE=hpretl/iic-osic-tools:2026.09
EDA_IMAGE=${EDA_IMAGE:-croc-pcie-soc/eda:2026.09}

# Vendored platform
CROC_DIR=rtl/soc_platform/croc

# Chip-level top that the SoC flows (simulation, synthesis, STA, LEC) use
TOP_BLOCK=soc_top
TOP_MODULE=croc_pcie_soc
