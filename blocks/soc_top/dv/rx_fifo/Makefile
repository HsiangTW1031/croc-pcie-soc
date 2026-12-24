# =============================================================================
# Random test of the SRAM receive FIFO (Verilator, no UVM). From the root:
#   scripts/eda.sh 'make -s -C blocks/soc_top/dv/rx_fifo regress'
# =============================================================================
TC    := ../../../../rtl/soc_platform/croc/rtl/tech_cells_generic
RTL   ?= ../../rtl/pcie_rx_fifo_sram.sv
SEEDS ?= 1 2 3 4 5 6 7 8 9 10
OBJ   ?= obj_dir
LOG   ?= logs

build:
	@mkdir -p $(LOG)
	verilator --binary --timing -j 4 --assert --timescale 1ns/1ps -Wno-fatal -Wno-lint -Wno-style \
	  $(TC)/tc_sram.sv $(TC)/tc_sram_impl.sv $(RTL) tb_rx_fifo.sv \
	  --top-module tb_rx_fifo -Mdir $(OBJ) -o sim > $(LOG)/build.log 2>&1

regress: build
	@: > $(LOG)/regress.txt
	@for s in $(SEEDS); do \
	  ./$(OBJ)/sim +verilator+seed+$$s > $(LOG)/$$s.log 2>&1; \
	  if grep -q "^RESULT PASS" $(LOG)/$$s.log && ! grep -q "%Error" $(LOG)/$$s.log; then r=PASS; else r=FAIL; fi; \
	  printf "%-26s seed=%-3s %s\n" tb_rx_fifo $$s $$r | tee -a $(LOG)/regress.txt; done

.PHONY: build regress
