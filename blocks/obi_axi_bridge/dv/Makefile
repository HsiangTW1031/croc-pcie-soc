# =============================================================================
# Block-level UVM of the OBI <-> AXI4 / APB4 bridges (Verilator + Accellera
# uvm-core). Run inside the tool image, e.g. from the repository root:
#   scripts/eda.sh 'make -C blocks/obi_axi_bridge/dv build'
#   scripts/eda.sh 'make -C blocks/obi_axi_bridge/dv run TEST=oab_smoke_test SEED=1'
#   scripts/eda.sh 'make -C blocks/obi_axi_bridge/dv regress'
#   scripts/eda.sh 'make -C blocks/obi_axi_bridge/dv regress_all'
# regress_all builds and runs three variants (MaxTrans of both AXI bridges;
# the APB clock and what is behind obi_to_apb4):
#   m4  MaxTrans 4 (default, coverage is judged on this build); pclk = clk / 4,
#       edges late as in an RTL simulation; APB agent on pclk
#   m2  as croc_pcie_user_domain: MaxTrans 2; pclk = clk / 6, edges as in
#       hardware; apb4_pclk_to_clk, APB agent on clk
#   m1  the corners: MaxTrans 1; pclk = clk / 2, edges early;
#       apb4_pclk_to_clk, APB agent on clk
# =============================================================================
ROOT      := $(abspath ../../..)
CROC      := $(ROOT)/rtl/soc_platform/croc
UVM_HOME  ?= /opt/uvm-core/src
VERILATOR ?= verilator
TEST      ?= oab_smoke_test
SEED      ?= 1
SEEDS     ?= 1 2 3 4 5
GPARAMS   ?=
OBJ       ?= obj_oab
LOGDIR    ?= logs
RUN_TIMEOUT ?= 1800

TESTS := oab_smoke_test \
         oab_o2a_rand_test oab_o2a_outstanding_test oab_o2a_err_test \
         oab_a2o_incr_test oab_a2o_fixed_wrap_test oab_a2o_narrow_test oab_a2o_bad_size_test \
         oab_a2o_err_test oab_a2o_backpressure_test oab_a2o_long_test \
         oab_o2p_rand_test oab_rand_all_test

RTL := $(CROC)/rtl/common_cells/cf_math_pkg.sv $(CROC)/rtl/obi/obi_pkg.sv \
       ../rtl/oab_fifo.sv ../rtl/obi_to_axi4.sv ../rtl/axi4_to_obi.sv ../rtl/obi_to_apb4.sv \
       ../rtl/pclk_gen.sv ../rtl/apb4_pclk_to_clk.sv
TB  := if/oab_obi_if.sv if/oab_axi_if.sv if/oab_apb_if.sv uvm/oab_uvm_pkg.sv tb/tb_oab.sv

FLAGS := --binary --timing -j 4 --build-jobs 4 -Wno-fatal --timescale 1ns/1ps --assert \
         -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-IGNOREDRETURN -Wno-CONSTRAINTIGN \
         -Wno-ZERODLY -Wno-TIMESCALEMOD -Wno-REALCVT -Wno-COVERIGN \
         +define+UVM_NO_DPI +define+UVM_REPORT_DISABLE_FILE_LINE \
         +incdir+$(UVM_HOME) +incdir+$(CROC)/rtl/obi/include +incdir+uvm

build:
	$(VERILATOR) $(FLAGS) $(UVM_HOME)/uvm_pkg.sv $(RTL) $(TB) \
	  --top-module tb_oab $(GPARAMS) -Mdir $(OBJ) -o Vtb_oab

run:
	@mkdir -p $(LOGDIR)
	./$(OBJ)/Vtb_oab +UVM_TESTNAME=$(TEST) +verilator+seed+$(SEED) 2>&1 | tee $(LOGDIR)/$(TEST)_$(SEED).log

# One line per run: PASS only with "TEST PASSED" and no assertion / Verilator
# error. A run that does not end within RUN_TIMEOUT seconds is a FAIL.
regress:
	@mkdir -p $(LOGDIR)
	@: > $(LOGDIR)/regress.txt
	@for s in $(SEEDS); do for t in $(TESTS); do \
	  timeout $(RUN_TIMEOUT) ./$(OBJ)/Vtb_oab +UVM_TESTNAME=$$t +verilator+seed+$$s > $(LOGDIR)/$${t}_$$s.log 2>&1; \
	  if grep -q "TEST PASSED" $(LOGDIR)/$${t}_$$s.log && \
	     ! grep -q -E "\[SVA\]|%Error|Assertion failed" $(LOGDIR)/$${t}_$$s.log; then r=PASS; else r=FAIL; fi; \
	  printf "%-28s seed=%-3s %s\n" $$t $$s $$r | tee -a $(LOGDIR)/regress.txt; \
	done; done

regress_all:
	$(MAKE) build OBJ=obj_oab_m4
	$(MAKE) regress OBJ=obj_oab_m4 LOGDIR=logs/m4
	$(MAKE) build OBJ=obj_oab_m2 GPARAMS="-GO2A_MAX=2 -GA2O_MAX=2 -GAPB_SYNC=1 -GPCLK_DIV=6 -GPCLK_EDGE=0"
	$(MAKE) regress OBJ=obj_oab_m2 LOGDIR=logs/m2
	$(MAKE) build OBJ=obj_oab_m1 GPARAMS="-GO2A_MAX=1 -GA2O_MAX=1 -GAPB_SYNC=1 -GPCLK_DIV=2 -GPCLK_EDGE=2"
	$(MAKE) regress OBJ=obj_oab_m1 LOGDIR=logs/m1

clean:
	rm -rf obj_oab obj_oab_m4 obj_oab_m2 obj_oab_m1 obj_dbg logs

.PHONY: build run regress regress_all clean
