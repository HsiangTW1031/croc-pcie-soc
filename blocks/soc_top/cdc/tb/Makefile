# =============================================================================
# CDC simulation of dmi_cdc with metastability and wire skew (Verilator).
# Run inside the tool image, from the repository root:
#   scripts/eda.sh 'make -C blocks/soc_top/cdc/tb build FAULT=none'
#   scripts/eda.sh 'make -C blocks/soc_top/cdc/tb run FAULT=none SEED=1'
# FAULT: none, or a fault of scripts/make_sim_rtl.py (the test must then fail)
#
# soc_build / soc_run RATIO=...: the SoC testbench (blocks/soc_top/dv) with
# sync_meta.sv in place of sync.sv and other clock periods; the firmware is
# loaded over JTAG, then the PCIe smoke test runs.
# =============================================================================
CC    := $(abspath ../../../../rtl/soc_platform/croc/rtl/common_cells)
DBG   := $(abspath ../../../../rtl/soc_platform/croc/rtl/riscv-dbg)
W     := $(abspath ../work)
FAULT ?= none
SEED  ?= 1
ARGS  ?=
OBJ   := $(W)/obj_$(FAULT)
SIM   := $(W)/sim_$(FAULT)

build:
	python3 ../scripts/make_sim_rtl.py $(CC) $(SIM) $(FAULT)
	verilator --binary --timing -j 2 --assert -O3 --timescale 1ns/1ps -Wno-fatal -Wno-lint -Wno-style \
	  -Wno-MULTIDRIVEN -Wno-BLKANDNBLK -Wno-TIMESCALEMOD -Wno-REALCVT -Wno-ZERODLY +incdir+$(CC)/include \
	  $(DBG)/dm_pkg.sv $(CC)/cdc_reset_ctrlr_pkg.sv cdc_wire.sv sync_meta.sv $(CC)/spill_register_flushable.sv \
	  $(CC)/spill_register.sv $(SIM)/cdc_4phase.sv $(SIM)/cdc_reset_ctrlr.sv $(SIM)/cdc_2phase_clearable.sv \
	  $(DBG)/dmi_cdc.sv tb_dmi_cdc.sv --top-module tb_dmi_cdc -Mdir $(OBJ) -o sim > $(W)/build_$(FAULT).log 2>&1 \
	  || { grep -E "%Error" $(W)/build_$(FAULT).log | head; exit 1; }

run:
	$(OBJ)/sim +verilator+seed+$(SEED) $(ARGS) 2>&1 | tee $(W)/run_$(FAULT)_$(SEED).log

# ---- SoC: system / TCK period in ns
ROOT  := $(abspath ../../../..)
RATIO ?= equal
SYS_equal    := 50
TCK_equal    := 50
SYS_fast_tck := 50
TCK_fast_tck := 17
SYS_slow_tck := 25
TCK_slow_tck := 131
SDIR  := $(W)/soc_$(RATIO)
DVF   := $(ROOT)/blocks/soc_top/dv

soc_build:
	@mkdir -p $(SDIR)
	sed -e 's/ClkPeriodSys  = 50ns/ClkPeriodSys  = $(SYS_$(RATIO))ns/' -e 's/ClkPeriodJtag = 50ns/ClkPeriodJtag = $(TCK_$(RATIO))ns/' \
	  $(ROOT)/rtl/soc_platform/croc/rtl/test/tb_croc_pkg.sv > $(SDIR)/tb_croc_pkg.sv
	grep -q "ClkPeriodSys  = $(SYS_$(RATIO))ns" $(SDIR)/tb_croc_pkg.sv && grep -q "ClkPeriodJtag = $(TCK_$(RATIO))ns" $(SDIR)/tb_croc_pkg.sv
	sed -e 's#^rtl/soc_platform/croc/rtl/common_cells/sync.sv#blocks/soc_top/cdc/tb/sync_meta.sv#' $(ROOT)/blocks/soc_top/rtl/soc_rtl.f > $(SDIR)/rtl.f
	grep -q sync_meta $(SDIR)/rtl.f
	echo "system $(SYS_$(RATIO)) ns, TCK $(TCK_$(RATIO)) ns" > $(W)/soc_$(RATIO).txt
	$(MAKE) -s -C $(DVF) fw > /dev/null
	$(MAKE) -s -C $(DVF) sim OBJ=$(SDIR)/obj RTL_F=$(SDIR)/rtl.f TB_PKG=$(SDIR)/tb_croc_pkg.sv > $(SDIR)/build.log 2>&1

soc_run:
	cd $(DVF) && timeout 1800 $(SDIR)/obj/Vtb_soc +UVM_TESTNAME=soc_smoke_test +verilator+seed+$(SEED) \
	  +binary=$(ROOT)/fw/bin/pcie_soc_test.hex > $(W)/soc_$(RATIO).log 2>&1

.PHONY: build run soc_build soc_run
