// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// tb_oab -- UVM testbench top of the OBI <-> AXI4 bridges.
//   i_o2a : obi_to_axi4 with Croc's subordinate OBI configuration (3-bit ID)
//   i_a2o : axi4_to_obi with Croc's manager OBI configuration (1-bit ID)
//   i_o2p : obi_to_apb4 with the subordinate configuration, 12-bit APB address
// O2A_MAX / A2O_MAX set MaxTrans of each DUT (-G on the Verilator line).
`include "obi/typedef.svh"
`timescale 1ns/1ps

module tb_oab #(
  parameter int unsigned O2A_MAX = 4,
  parameter int unsigned A2O_MAX = 4
);
  import uvm_pkg::*;
  import oab_uvm_pkg::*;

  localparam int unsigned AxiIdW = 4;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;
  initial begin
    repeat (10) @(posedge clk);
    rst_n <= 1'b1;
  end

  oab_obi_if o2a_obi (.clk, .rst_n);
  oab_axi_if o2a_axi (.clk, .rst_n);
  oab_axi_if a2o_axi (.clk, .rst_n);
  oab_obi_if a2o_obi (.clk, .rst_n);
  oab_obi_if o2p_obi (.clk, .rst_n);
  oab_apb_if o2p_apb (.clk, .rst_n);

  // ---------------------------------------------------------------------------
  // OBI types (as croc_pkg: SbrObiCfg with a 3-bit ID, MgrObiCfg with 1 bit)
  // ---------------------------------------------------------------------------
  localparam obi_pkg::obi_cfg_t SbrCfg = '{
    UseRReady: 1'b0, CombGnt: 1'b0, AddrWidth: 32, DataWidth: 32, IdWidth: 3,
    Integrity: 1'b0, BeFull: 1'b1, OptionalCfg: '0 };
  localparam obi_pkg::obi_cfg_t MgrCfg = '{
    UseRReady: 1'b0, CombGnt: 1'b0, AddrWidth: 32, DataWidth: 32, IdWidth: 1,
    Integrity: 1'b0, BeFull: 1'b1, OptionalCfg: '0 };
  `OBI_TYPEDEF_MINIMAL_A_OPTIONAL(a_opt_t)
  `OBI_TYPEDEF_MINIMAL_R_OPTIONAL(r_opt_t)
  `OBI_TYPEDEF_A_CHAN_T(sbr_a_t, 32, 32, 3, a_opt_t)
  `OBI_TYPEDEF_R_CHAN_T(sbr_r_t, 32, 3, r_opt_t)
  `OBI_TYPEDEF_REQ_T(sbr_req_t, sbr_a_t)
  `OBI_TYPEDEF_RSP_T(sbr_rsp_t, sbr_r_t)
  `OBI_TYPEDEF_A_CHAN_T(mgr_a_t, 32, 32, 1, a_opt_t)
  `OBI_TYPEDEF_R_CHAN_T(mgr_r_t, 32, 1, r_opt_t)
  `OBI_TYPEDEF_REQ_T(mgr_req_t, mgr_a_t)
  `OBI_TYPEDEF_RSP_T(mgr_rsp_t, mgr_r_t)

  // ---------------------------------------------------------------------------
  // DUT 1: obi_to_axi4
  // ---------------------------------------------------------------------------
  sbr_req_t o2a_req;
  sbr_rsp_t o2a_rsp;
  always_comb begin
    o2a_req         = '0;
    o2a_req.req     = o2a_obi.req;
    o2a_req.a.addr  = o2a_obi.addr;
    o2a_req.a.we    = o2a_obi.we;
    o2a_req.a.be    = o2a_obi.be;
    o2a_req.a.wdata = o2a_obi.wdata;
    o2a_req.a.aid   = o2a_obi.aid[2:0];
  end
  assign o2a_obi.gnt    = o2a_rsp.gnt;
  assign o2a_obi.rvalid = o2a_rsp.rvalid;
  assign o2a_obi.rdata  = o2a_rsp.r.rdata;
  assign o2a_obi.rid    = {5'b0, o2a_rsp.r.rid};
  assign o2a_obi.err    = o2a_rsp.r.err;

  logic [AxiIdW-1:0] o2a_awid, o2a_arid;
  assign o2a_axi.awid = {{(8-AxiIdW){1'b0}}, o2a_awid};
  assign o2a_axi.arid = {{(8-AxiIdW){1'b0}}, o2a_arid};

  obi_to_axi4 #(
    .ObiCfg     ( SbrCfg    ),
    .obi_req_t  ( sbr_req_t ),
    .obi_rsp_t  ( sbr_rsp_t ),
    .AxiIdWidth ( AxiIdW    ),
    .MaxTrans   ( O2A_MAX   )
  ) i_o2a (
    .clk_i         ( clk               ),
    .rst_ni        ( rst_n             ),
    .obi_req_i     ( o2a_req           ),
    .obi_rsp_o     ( o2a_rsp           ),
    .m_axi_awid    ( o2a_awid          ),
    .m_axi_awaddr  ( o2a_axi.awaddr    ),
    .m_axi_awlen   ( o2a_axi.awlen     ),
    .m_axi_awsize  ( o2a_axi.awsize    ),
    .m_axi_awburst ( o2a_axi.awburst   ),
    .m_axi_awlock  ( o2a_axi.awlock    ),
    .m_axi_awcache ( o2a_axi.awcache   ),
    .m_axi_awprot  ( o2a_axi.awprot    ),
    .m_axi_awqos   ( o2a_axi.awqos     ),
    .m_axi_awvalid ( o2a_axi.awvalid   ),
    .m_axi_awready ( o2a_axi.awready   ),
    .m_axi_wdata   ( o2a_axi.wdata     ),
    .m_axi_wstrb   ( o2a_axi.wstrb     ),
    .m_axi_wlast   ( o2a_axi.wlast     ),
    .m_axi_wvalid  ( o2a_axi.wvalid    ),
    .m_axi_wready  ( o2a_axi.wready    ),
    .m_axi_bid     ( o2a_axi.bid[AxiIdW-1:0] ),
    .m_axi_bresp   ( o2a_axi.bresp     ),
    .m_axi_bvalid  ( o2a_axi.bvalid    ),
    .m_axi_bready  ( o2a_axi.bready    ),
    .m_axi_arid    ( o2a_arid          ),
    .m_axi_araddr  ( o2a_axi.araddr    ),
    .m_axi_arlen   ( o2a_axi.arlen     ),
    .m_axi_arsize  ( o2a_axi.arsize    ),
    .m_axi_arburst ( o2a_axi.arburst   ),
    .m_axi_arlock  ( o2a_axi.arlock    ),
    .m_axi_arcache ( o2a_axi.arcache   ),
    .m_axi_arprot  ( o2a_axi.arprot    ),
    .m_axi_arqos   ( o2a_axi.arqos     ),
    .m_axi_arvalid ( o2a_axi.arvalid   ),
    .m_axi_arready ( o2a_axi.arready   ),
    .m_axi_rid     ( o2a_axi.rid[AxiIdW-1:0] ),
    .m_axi_rdata   ( o2a_axi.rdata     ),
    .m_axi_rresp   ( o2a_axi.rresp     ),
    .m_axi_rlast   ( o2a_axi.rlast     ),
    .m_axi_rvalid  ( o2a_axi.rvalid    ),
    .m_axi_rready  ( o2a_axi.rready    )
  );

  // ---------------------------------------------------------------------------
  // DUT 2: axi4_to_obi
  // ---------------------------------------------------------------------------
  mgr_req_t a2o_req;
  mgr_rsp_t a2o_rsp;
  assign a2o_obi.req   = a2o_req.req;
  assign a2o_obi.addr  = a2o_req.a.addr;
  assign a2o_obi.we    = a2o_req.a.we;
  assign a2o_obi.be    = a2o_req.a.be;
  assign a2o_obi.wdata = a2o_req.a.wdata;
  assign a2o_obi.aid   = {7'b0, a2o_req.a.aid};
  assign a2o_obi.gnt   = a2o_obi.req & a2o_obi.gnt_en;
  always_comb begin
    a2o_rsp         = '0;
    a2o_rsp.gnt     = a2o_obi.gnt;
    a2o_rsp.rvalid  = a2o_obi.rvalid;
    a2o_rsp.r.rdata = a2o_obi.rdata;
    a2o_rsp.r.rid   = a2o_obi.rid[0];
    a2o_rsp.r.err   = a2o_obi.err;
  end

  logic [AxiIdW-1:0] a2o_bid, a2o_rid;
  assign a2o_axi.bid = {{(8-AxiIdW){1'b0}}, a2o_bid};
  assign a2o_axi.rid = {{(8-AxiIdW){1'b0}}, a2o_rid};

  axi4_to_obi #(
    .ObiCfg     ( MgrCfg    ),
    .obi_req_t  ( mgr_req_t ),
    .obi_rsp_t  ( mgr_rsp_t ),
    .AxiIdWidth ( AxiIdW    ),
    .MaxTrans   ( A2O_MAX   )
  ) i_a2o (
    .clk_i         ( clk               ),
    .rst_ni        ( rst_n             ),
    .s_axi_awid    ( a2o_axi.awid[AxiIdW-1:0] ),
    .s_axi_awaddr  ( a2o_axi.awaddr    ),
    .s_axi_awlen   ( a2o_axi.awlen     ),
    .s_axi_awsize  ( a2o_axi.awsize    ),
    .s_axi_awburst ( a2o_axi.awburst   ),
    .s_axi_awlock  ( a2o_axi.awlock    ),
    .s_axi_awcache ( a2o_axi.awcache   ),
    .s_axi_awprot  ( a2o_axi.awprot    ),
    .s_axi_awqos   ( a2o_axi.awqos     ),
    .s_axi_awvalid ( a2o_axi.awvalid   ),
    .s_axi_awready ( a2o_axi.awready   ),
    .s_axi_wdata   ( a2o_axi.wdata     ),
    .s_axi_wstrb   ( a2o_axi.wstrb     ),
    .s_axi_wlast   ( a2o_axi.wlast     ),
    .s_axi_wvalid  ( a2o_axi.wvalid    ),
    .s_axi_wready  ( a2o_axi.wready    ),
    .s_axi_bid     ( a2o_bid           ),
    .s_axi_bresp   ( a2o_axi.bresp     ),
    .s_axi_bvalid  ( a2o_axi.bvalid    ),
    .s_axi_bready  ( a2o_axi.bready    ),
    .s_axi_arid    ( a2o_axi.arid[AxiIdW-1:0] ),
    .s_axi_araddr  ( a2o_axi.araddr    ),
    .s_axi_arlen   ( a2o_axi.arlen     ),
    .s_axi_arsize  ( a2o_axi.arsize    ),
    .s_axi_arburst ( a2o_axi.arburst   ),
    .s_axi_arlock  ( a2o_axi.arlock    ),
    .s_axi_arcache ( a2o_axi.arcache   ),
    .s_axi_arprot  ( a2o_axi.arprot    ),
    .s_axi_arqos   ( a2o_axi.arqos     ),
    .s_axi_arvalid ( a2o_axi.arvalid   ),
    .s_axi_arready ( a2o_axi.arready   ),
    .s_axi_rid     ( a2o_rid           ),
    .s_axi_rdata   ( a2o_axi.rdata     ),
    .s_axi_rresp   ( a2o_axi.rresp     ),
    .s_axi_rlast   ( a2o_axi.rlast     ),
    .s_axi_rvalid  ( a2o_axi.rvalid    ),
    .s_axi_rready  ( a2o_axi.rready    ),
    .obi_req_o     ( a2o_req           ),
    .obi_rsp_i     ( a2o_rsp           )
  );

  // ---------------------------------------------------------------------------
  // DUT 3: obi_to_apb4
  // ---------------------------------------------------------------------------
  sbr_req_t o2p_req;
  sbr_rsp_t o2p_rsp;
  always_comb begin
    o2p_req         = '0;
    o2p_req.req     = o2p_obi.req;
    o2p_req.a.addr  = o2p_obi.addr;
    o2p_req.a.we    = o2p_obi.we;
    o2p_req.a.be    = o2p_obi.be;
    o2p_req.a.wdata = o2p_obi.wdata;
    o2p_req.a.aid   = o2p_obi.aid[2:0];
  end
  assign o2p_obi.gnt    = o2p_rsp.gnt;
  assign o2p_obi.rvalid = o2p_rsp.rvalid;
  assign o2p_obi.rdata  = o2p_rsp.r.rdata;
  assign o2p_obi.rid    = {5'b0, o2p_rsp.r.rid};
  assign o2p_obi.err    = o2p_rsp.r.err;

  logic [11:0] o2p_paddr;
  assign o2p_apb.paddr = {20'h0, o2p_paddr};

  obi_to_apb4 #(
    .ObiCfg       ( SbrCfg    ),
    .obi_req_t    ( sbr_req_t ),
    .obi_rsp_t    ( sbr_rsp_t ),
    .ApbAddrWidth ( 12        )
  ) i_o2p (
    .clk_i     ( clk             ),
    .rst_ni    ( rst_n           ),
    .obi_req_i ( o2p_req         ),
    .obi_rsp_o ( o2p_rsp         ),
    .paddr_o   ( o2p_paddr       ),
    .pprot_o   ( o2p_apb.pprot   ),
    .psel_o    ( o2p_apb.psel    ),
    .penable_o ( o2p_apb.penable ),
    .pwrite_o  ( o2p_apb.pwrite  ),
    .pwdata_o  ( o2p_apb.pwdata  ),
    .pstrb_o   ( o2p_apb.pstrb   ),
    .pready_i  ( o2p_apb.pready  ),
    .prdata_i  ( o2p_apb.prdata  ),
    .pslverr_i ( o2p_apb.pslverr )
  );

  initial begin
    uvm_config_db #(virtual oab_obi_if)::set(null, "uvm_test_top", "o2p_obi_vif", o2p_obi);
    uvm_config_db #(virtual oab_apb_if)::set(null, "uvm_test_top", "o2p_apb_vif", o2p_apb);
    uvm_config_db #(virtual oab_obi_if)::set(null, "uvm_test_top", "o2a_obi_vif", o2a_obi);
    uvm_config_db #(virtual oab_axi_if)::set(null, "uvm_test_top", "o2a_axi_vif", o2a_axi);
    uvm_config_db #(virtual oab_axi_if)::set(null, "uvm_test_top", "a2o_axi_vif", a2o_axi);
    uvm_config_db #(virtual oab_obi_if)::set(null, "uvm_test_top", "a2o_obi_vif", a2o_obi);
    uvm_config_db #(int unsigned)::set(null, "uvm_test_top", "o2a_max_trans", O2A_MAX);
    uvm_config_db #(int unsigned)::set(null, "uvm_test_top", "a2o_max_trans", A2O_MAX);
    run_test();
  end
endmodule
