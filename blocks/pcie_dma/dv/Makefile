# =============================================================================
# Block-level UVM of pcie_dma and axi4_wr_mux (Verilator + Accellera uvm-core).
# Run inside the tool image, from the repository root:
#   scripts/eda.sh 'make -C blocks/pcie_dma/dv build'
#   scripts/eda.sh 'make -C blocks/pcie_dma/dv run TEST=dma_smoke_test SEED=1'
#   scripts/eda.sh 'make -C blocks/pcie_dma/dv regress_all'
# regress_all builds and runs two variants:
#   soc  as croc_pcie_user_domain: 128-byte bursts, 4 on their way, 8 words read ahead
#   min  the corner: 16-byte bursts, 1 on its way, 1 word read ahead
# =============================================================================
ROOT      := $(abspath ../../..)
CROC      := $(ROOT)/rtl/soc_platform/croc
OAB       := $(ROOT)/blocks/obi_axi_bridge
UVM_HOME  ?= /opt/uvm-core/src
VERILATOR ?= verilator
TEST      ?= dma_smoke_test
SEED      ?= 1
SEEDS     ?= 1 2 3 4 5
GPARAMS   ?=
OBJ       ?= obj_dma_soc
LOGDIR    ?= logs/soc
RUN_TIMEOUT ?= 1800

TESTS := dma_smoke_test dma_regs_test dma_align_test dma_rand_test dma_cfg_err_test \
         dma_rd_err_test dma_wr_err_test dma_abort_test dma_perf_test \
         dma_mix_test dma_mix_heavy_test dma_rand_all_test

RTL := $(CROC)/rtl/common_cells/cf_math_pkg.sv $(CROC)/rtl/obi/obi_pkg.sv \
       $(OAB)/rtl/oab_fifo.sv \
       ../rtl/pcie_dma_pkg.sv ../rtl/pcie_dma_regs.sv ../rtl/pcie_dma.sv ../rtl/axi4_wr_mux.sv
TB  := $(OAB)/dv/if/oab_obi_if.sv $(OAB)/dv/if/oab_axi_if.sv $(OAB)/dv/if/oab_apb_if.sv \
       $(OAB)/dv/if/oab_a2o_int_if.sv $(OAB)/dv/uvm/oab_uvm_pkg.sv \
       if/dma_ctl_if.sv uvm/dma_uvm_pkg.sv tb/tb_dma.sv

FLAGS := --binary --timing -j 4 --build-jobs 4 -Wno-fatal --timescale 1ns/1ps --assert \
         -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-IGNOREDRETURN -Wno-CONSTRAINTIGN \
         -Wno-ZERODLY -Wno-TIMESCALEMOD -Wno-REALCVT -Wno-COVERIGN \
         +define+UVM_NO_DPI +define+UVM_REPORT_DISABLE_FILE_LINE \
         +incdir+$(UVM_HOME) +incdir+$(CROC)/rtl/obi/include +incdir+$(OAB)/dv/uvm +incdir+uvm

build:
	$(VERILATOR) $(FLAGS) $(UVM_HOME)/uvm_pkg.sv $(RTL) $(TB) \
	  --top-module tb_dma $(GPARAMS) -Mdir $(OBJ) -o Vtb_dma

run:
	@mkdir -p $(LOGDIR)
	./$(OBJ)/Vtb_dma +UVM_TESTNAME=$(TEST) +verilator+seed+$(SEED) 2>&1 | tee $(LOGDIR)/$(TEST)_$(SEED).log

# One line per run, JOBS runs at a time (scripts/lib/regress.sh).
regress:
	@SIM=./$(OBJ)/Vtb_dma TESTS="$(TESTS)" SEEDS="$(SEEDS)" LOGDIR=$(LOGDIR) \
	  RUN_TIMEOUT=$(RUN_TIMEOUT) ARGS= NEED="TEST PASSED" bash $(ROOT)/scripts/lib/regress.sh

# old results go first: a build that fails must not leave them behind
regress_all:
	rm -f logs/soc/regress.txt logs/min/regress.txt
	$(MAKE) build OBJ=obj_dma_soc
	$(MAKE) regress OBJ=obj_dma_soc LOGDIR=logs/soc
	$(MAKE) build OBJ=obj_dma_min GPARAMS="-GBURST_BYTES=16 -GMAX_BURSTS=1 -GFIFO_DEPTH=1"
	$(MAKE) regress OBJ=obj_dma_min LOGDIR=logs/min

clean:
	rm -rf obj_dma_soc obj_dma_min logs

.PHONY: build run regress regress_all clean
