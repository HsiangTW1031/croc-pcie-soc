# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Modules that keep their hierarchy: Croc's list, plus this project's blocks.
# Read by the synthesis flow (yosys_synth.tcl) and by the equivalence check
# (blocks/soc_top/lec/scripts/prep_gold.tcl), which must elaborate the same
# hierarchy. The FIFOs and RAMs of the PCIe endpoint are kept so that their
# read ports are module ports, i.e. cut points of the equivalence check:
# otherwise every register behind one of the flip-flop memories (up to 8,481
# flip-flops, the outbound read buffer) would carry its whole read multiplexer.
set kept_modules {
  croc_domain
  croc_pcie_user_domain
  core_wrap
  cve2_register_file_ff
  cve2_cs_registers
  dmi_jtag
  dm_top
  gpio
  clint
  bootrom
  obi_timer
  croc_idma
  obi_uart
  soc_ctrl_regs
  tc_clk*
  tc_sram_impl
  cdc_reset*
  cdc*phase_*
  cdc*_src*
  cdc*_dst*
  sync
  obi_to_axi4
  axi4_to_obi
  obi_to_apb4
  pclk_gen
  apb4_pclk_to_clk
  pcie_dma
  axi4_wr_mux
  pcie_tl_axi_top
  pcie_tl_top
  pcie_tl_rx
  pcie_tl_tx
  pcie_tl_requester
  pcie_tl_completer
  pcie_tl_cfg_space
  pcie_axi_regs
  pcie_axi_atu
  pcie_axi_ob_wr
  pcie_axi_ob_rd
  pcie_axi_ob_arb
  pcie_axi_ib
  pcie_tl_fifo
  pcie_rx_fifo_sram
  pcie_axi_ram
}
