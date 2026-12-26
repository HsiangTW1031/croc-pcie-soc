# =============================================================================
# SoC-level UVM of croc_pcie_soc (Verilator + Accellera uvm-core).
# The firmware on CVE2 and the Root Complex model of the test work through
# one hand-shake (fw/tests/pcie_soc_test.c, pcie_dma_test.c). Run inside the tool image, from
# the repository root:
#   scripts/eda.sh 'make -C blocks/soc_top/dv build'      firmware + simulator
#   scripts/eda.sh 'make -C blocks/soc_top/dv run TEST=soc_smoke_test SEED=1'
#   scripts/eda.sh 'make -C blocks/soc_top/dv regress'
# The RTL file list is blocks/soc_top/rtl/soc_rtl.f (scripts/gen_flists.sh).
# =============================================================================
ROOT      := $(abspath ../../..)
CROC      := $(ROOT)/rtl/soc_platform/croc
UVM_HOME  ?= /opt/uvm-core/src
VERILATOR ?= verilator
TEST      ?= soc_smoke_test
SEED      ?= 1
SEEDS     ?= 1 2 3
OBJ       ?= $(abspath obj_soc)
LOGDIR    ?= logs
# firmware of each test: tb_croc_pcie_soc.sv; +binary=<hex> in PLUSARGS overrides it
FW_DIR    ?= $(ROOT)/fw/bin
RUN_TIMEOUT ?= 3600
PLUSARGS  ?=

TESTS := soc_smoke_test soc_backpressure_test soc_fast_link_test soc_ib_single_dw_test soc_perf_test soc_order_test \
         soc_rand_test soc_dma_test soc_dma_backpressure_test soc_dma_rand_test soc_dma_perf_test

DV := $(abspath .)
# replaced by the CDC simulation (blocks/soc_top/cdc/tb)
TB_PKG ?= $(CROC)/rtl/test/tb_croc_pkg.sv
RTL_F  ?= blocks/soc_top/rtl/soc_rtl.f
TB := $(TB_PKG) $(CROC)/rtl/test/croc_vip.sv \
      $(DV)/vip/pcie_rc/if/pcie_link_if.sv $(DV)/vip/pcie_rc/if/pcie_req_if.sv \
      $(DV)/vip/pcie_rc/if/pcie_tgt_if.sv $(DV)/if/soc_ctl_if.sv \
      $(DV)/vip/pcie_rc/pcie_rc_vip_pkg.sv $(DV)/uvm/soc_uvm_pkg.sv \
      $(DV)/tb/tb_croc_pcie_soc.sv

# Croc's own Verilator options (verilator/run_verilator.sh) plus those uvm-core needs
FLAGS := --binary --timing -j 4 --build-jobs 4 --timescale 1ns/1ps --assert -O3 \
         -Wno-fatal -Wno-lint -Wno-style -Wno-BLKANDNBLK -Wno-ASCRANGE \
         -Wno-SYMRSVDWORD -Wno-IGNOREDRETURN -Wno-CONSTRAINTIGN -Wno-ZERODLY \
         -Wno-TIMESCALEMOD -Wno-REALCVT -Wno-COVERIGN -Wno-MULTIDRIVEN \
         --x-assign fast --x-initial fast \
         +define+UVM_NO_DPI +define+UVM_REPORT_DISABLE_FILE_LINE \
         +incdir+$(UVM_HOME) +incdir+$(DV)/vip/pcie_rc +incdir+$(DV)/uvm

build: fw sim

fw:
	$(MAKE) -C $(ROOT)/fw

sim:
	cd $(ROOT) && $(VERILATOR) $(FLAGS) $(UVM_HOME)/uvm_pkg.sv -f $(RTL_F) $(TB) \
	  --top-module tb_croc_pcie_soc -Mdir $(OBJ) -o Vtb_soc

run:
	@mkdir -p $(LOGDIR)
	./obj_soc/Vtb_soc +UVM_TESTNAME=$(TEST) +verilator+seed+$(SEED) +fw_dir=$(FW_DIR) $(PLUSARGS) 2>&1 | \
	  tee $(LOGDIR)/$(TEST)_$(SEED).log

# One line per run, JOBS runs at a time (scripts/lib/regress.sh). The firmware
# must also have returned 0.
regress:
	@SIM=./obj_soc/Vtb_soc TESTS="$(TESTS)" SEEDS="$(SEEDS)" LOGDIR=$(LOGDIR) \
	  RUN_TIMEOUT=$(RUN_TIMEOUT) ARGS="+fw_dir=$(FW_DIR) $(PLUSARGS)" \
	  NEED="end of code, return value 0x0$$" bash $(ROOT)/scripts/lib/regress.sh

clean:
	rm -rf obj_soc logs

.PHONY: build fw sim run regress clean
