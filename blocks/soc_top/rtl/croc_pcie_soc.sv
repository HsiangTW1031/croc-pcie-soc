// Copyright 2024 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors (croc_soc.sv, which this file is based on):
// - Philippe Sauter <phsauter@iis.ee.ethz.ch>
//
// croc_pcie_soc -- SoC top of this project, derived from Croc's croc_soc.sv
// (Croc 76a7693). The changes are MIT licensed (Copyright (c) 2026
// HsiangTW1031): the user domain is croc_pcie_user_domain instead of
// user_domain, and its PCIe link-side and status ports are ports of this top.
// Croc's croc_domain is used unchanged. docs/verification/vendored_patches.md
// lists every difference to Croc.
module croc_pcie_soc import croc_pkg::*; #(
  parameter int unsigned GpioCount    = 16,
  parameter int          PcieCtoTicks = 63    // 1 us at 62.5 MHz
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic ref_clk_i,
  input  logic testmode_i,
  output logic status_o,

  input  logic jtag_tck_i,
  input  logic jtag_tdi_i,
  output logic jtag_tdo_o,
  input  logic jtag_tms_i,
  input  logic jtag_trst_ni,

  input  logic uart_rx_i,
  output logic uart_tx_o,

  input  logic [GpioCount-1:0] gpio_i,       // Input from GPIO pins
  output logic [GpioCount-1:0] gpio_o,       // Output to GPIO pins
  output logic [GpioCount-1:0] gpio_out_en_o, // Output enable signal; 0 -> input, 1 -> output

  // ---- PCIe link side (TLP stream + flow control, no PHY / DLL) ----
  input  logic        pcie_link_up_i,
  output logic        pcie_tx_valid_o,
  input  logic        pcie_tx_ready_i,
  output logic [31:0] pcie_tx_data_o,
  output logic        pcie_tx_sop_o,
  output logic        pcie_tx_eop_o,
  input  logic        pcie_rx_valid_i,
  output logic        pcie_rx_ready_o,
  input  logic [31:0] pcie_rx_data_i,
  input  logic        pcie_rx_sop_i,
  input  logic        pcie_rx_eop_i,
  input  logic [7:0]  pcie_fc_ph_limit_i,
  input  logic [11:0] pcie_fc_pd_limit_i,
  input  logic [7:0]  pcie_fc_nph_limit_i,
  input  logic [11:0] pcie_fc_npd_limit_i,
  input  logic [7:0]  pcie_fc_cplh_limit_i,
  input  logic [11:0] pcie_fc_cpld_limit_i,
  input  logic [5:0]  pcie_fc_inf_i,
  output logic [7:0]  pcie_fc_ph_cons_o,
  output logic [11:0] pcie_fc_pd_cons_o,
  output logic [7:0]  pcie_fc_nph_cons_o,
  output logic [11:0] pcie_fc_npd_cons_o,
  output logic [7:0]  pcie_fc_cplh_cons_o,
  output logic [11:0] pcie_fc_cpld_cons_o,
  output logic [7:0]  pcie_fc_ph_alloc_o,
  output logic [11:0] pcie_fc_pd_alloc_o,
  output logic [7:0]  pcie_fc_nph_alloc_o,
  output logic [11:0] pcie_fc_npd_alloc_o,
  output logic        pcie_cfg_mem_en_o,
  output logic        pcie_cfg_bus_master_en_o,
  output logic [4:0]  pcie_err_o
);

  logic synced_rst_n;

  rstgen i_rstgen (
    .clk_i,
    .rst_ni,
    .test_mode_i ( testmode_i ),
    .rst_no      ( synced_rst_n ),
    .init_no     ()
  );

// Connection between Croc_domain and User_domain: User Sbr, Croc Mgr
sbr_obi_req_t user_sbr_obi_req;
sbr_obi_rsp_t user_sbr_obi_rsp;

// Connection between Croc_domain and User_domain: Croc Sbr, User Mgr
mgr_obi_req_t user_mgr_obi_req;
mgr_obi_rsp_t user_mgr_obi_rsp;

localparam int unsigned NumExternalIrqs = 4;
logic [NumExternalIrqs-1:0] interrupts;
logic [      GpioCount-1:0] gpio_in_sync;

croc_domain #(
  .GpioCount       ( GpioCount       ),
  .NumExternalIrqs ( NumExternalIrqs )
) i_croc (
  .clk_i,
  .rst_ni ( synced_rst_n ),
  .ref_clk_i,
  .testmode_i,

  .jtag_tck_i,
  .jtag_tdi_i,
  .jtag_tdo_o,
  .jtag_tms_i,
  .jtag_trst_ni,

  .uart_rx_i,
  .uart_tx_o,

  .gpio_i,
  .gpio_o,
  .gpio_out_en_o,

  .gpio_in_sync_o ( gpio_in_sync ),

  .user_sbr_obi_req_o  ( user_sbr_obi_req ),
  .user_sbr_obi_rsp_i  ( user_sbr_obi_rsp ),

  .user_mgr_obi_req_i  ( user_mgr_obi_req ),
  .user_mgr_obi_rsp_o  ( user_mgr_obi_rsp ),

  .interrupts_i ( interrupts ),
  .core_busy_o  ( status_o   )
);

croc_pcie_user_domain #(
  .GpioCount       ( GpioCount       ),
  .NumExternalIrqs ( NumExternalIrqs ),
  .PcieCtoTicks    ( PcieCtoTicks    )
) i_user (
  .clk_i,
  .rst_ni ( synced_rst_n ),
  .ref_clk_i,
  .testmode_i,

  .user_sbr_obi_req_i ( user_sbr_obi_req ),
  .user_sbr_obi_rsp_o ( user_sbr_obi_rsp ),

  .user_mgr_obi_req_o ( user_mgr_obi_req ),
  .user_mgr_obi_rsp_i ( user_mgr_obi_rsp ),

  .gpio_in_sync_i ( gpio_in_sync ),
  .interrupts_o   ( interrupts   ),

  .pcie_link_up_i,
  .pcie_tx_valid_o,
  .pcie_tx_ready_i,
  .pcie_tx_data_o,
  .pcie_tx_sop_o,
  .pcie_tx_eop_o,
  .pcie_rx_valid_i,
  .pcie_rx_ready_o,
  .pcie_rx_data_i,
  .pcie_rx_sop_i,
  .pcie_rx_eop_i,
  .pcie_fc_ph_limit_i,
  .pcie_fc_pd_limit_i,
  .pcie_fc_nph_limit_i,
  .pcie_fc_npd_limit_i,
  .pcie_fc_cplh_limit_i,
  .pcie_fc_cpld_limit_i,
  .pcie_fc_inf_i,
  .pcie_fc_ph_cons_o,
  .pcie_fc_pd_cons_o,
  .pcie_fc_nph_cons_o,
  .pcie_fc_npd_cons_o,
  .pcie_fc_cplh_cons_o,
  .pcie_fc_cpld_cons_o,
  .pcie_fc_ph_alloc_o,
  .pcie_fc_pd_alloc_o,
  .pcie_fc_nph_alloc_o,
  .pcie_fc_npd_alloc_o,
  .pcie_cfg_mem_en_o,
  .pcie_cfg_bus_master_en_o,
  .pcie_err_o
);

endmodule
