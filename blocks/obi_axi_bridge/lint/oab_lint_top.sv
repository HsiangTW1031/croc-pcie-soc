// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// Lint wrapper: both bridges with the OBI configurations Croc uses
// (subordinate side: SbrObiCfg, 3-bit ID; manager side: MgrObiCfg, 1-bit ID).
`include "obi/typedef.svh"

module oab_lint_top #(
  parameter int unsigned SAxiIdW = 8,
  parameter int unsigned MAxiIdW = 1
) (
  input  logic clk_i,
  input  logic rst_ni,
  // obi_to_axi4 side
  input  logic        sbr_req, sbr_we,
  input  logic [31:0] sbr_addr, sbr_wdata,
  input  logic [3:0]  sbr_be,
  input  logic [2:0]  sbr_aid,
  output logic        sbr_gnt, sbr_rvalid, sbr_err,
  output logic [31:0] sbr_rdata,
  output logic [2:0]  sbr_rid,
  // axi4_to_obi side
  output logic        mgr_req, mgr_we,
  output logic [31:0] mgr_addr, mgr_wdata,
  output logic [3:0]  mgr_be,
  input  logic        mgr_gnt, mgr_rvalid, mgr_err,
  input  logic [31:0] mgr_rdata,
  // obi_to_apb4 side (shares the subordinate request of obi_to_axi4's types)
  input  logic        p_req, p_we,
  input  logic [31:0] p_addr, p_wdata,
  input  logic [3:0]  p_be,
  input  logic [2:0]  p_aid,
  output logic        p_gnt, p_rvalid, p_err,
  output logic [31:0] p_rdata,
  output logic [2:0]  p_rid,
  output logic [11:0] paddr,
  output logic [2:0]  pprot,
  output logic        psel, penable, pwrite,
  output logic [31:0] pwdata,
  output logic [3:0]  pstrb,
  input  logic        pready, pslverr,
  input  logic [31:0] prdata
);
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

  sbr_req_t sreq; sbr_rsp_t srsp;
  mgr_req_t mreq; mgr_rsp_t mrsp;

  always_comb begin
    sreq = '0;
    sreq.req = sbr_req; sreq.a.we = sbr_we; sreq.a.addr = sbr_addr;
    sreq.a.wdata = sbr_wdata; sreq.a.be = sbr_be; sreq.a.aid = sbr_aid;
    mrsp = '0;
    mrsp.gnt = mgr_gnt; mrsp.rvalid = mgr_rvalid; mrsp.r.err = mgr_err;
    mrsp.r.rdata = mgr_rdata;
  end
  assign sbr_gnt = srsp.gnt; assign sbr_rvalid = srsp.rvalid;
  assign sbr_err = srsp.r.err; assign sbr_rdata = srsp.r.rdata; assign sbr_rid = srsp.r.rid;
  assign mgr_req = mreq.req; assign mgr_we = mreq.a.we; assign mgr_addr = mreq.a.addr;
  assign mgr_wdata = mreq.a.wdata; assign mgr_be = mreq.a.be;

  // AXI4 loop: obi_to_axi4 drives axi4_to_obi directly.
  logic [SAxiIdW-1:0] awid, bid, arid, rid;
  logic [31:0] awaddr, araddr, wdata, rdata;
  logic [7:0]  awlen, arlen;
  logic [2:0]  awsize, arsize, awprot, arprot;
  logic [1:0]  awburst, arburst, bresp, rresp;
  logic [3:0]  awcache, arcache, awqos, arqos, wstrb;
  logic        awlock, arlock, awvalid, awready, wlast, wvalid, wready, bvalid, bready;
  logic        arvalid, arready, rlast, rvalid, rready;

  obi_to_axi4 #(
    .ObiCfg(SbrCfg), .obi_req_t(sbr_req_t), .obi_rsp_t(sbr_rsp_t),
    .AxiIdWidth(SAxiIdW), .MaxTrans(4)
  ) i_obi_to_axi4 (
    .clk_i, .rst_ni, .obi_req_i(sreq), .obi_rsp_o(srsp),
    .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(awsize),
    .m_axi_awburst(awburst), .m_axi_awlock(awlock), .m_axi_awcache(awcache),
    .m_axi_awprot(awprot), .m_axi_awqos(awqos), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
    .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast), .m_axi_wvalid(wvalid),
    .m_axi_wready(wready), .m_axi_bid(bid), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid),
    .m_axi_bready(bready), .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen),
    .m_axi_arsize(arsize), .m_axi_arburst(arburst), .m_axi_arlock(arlock),
    .m_axi_arcache(arcache), .m_axi_arprot(arprot), .m_axi_arqos(arqos),
    .m_axi_arvalid(arvalid), .m_axi_arready(arready), .m_axi_rid(rid), .m_axi_rdata(rdata),
    .m_axi_rresp(rresp), .m_axi_rlast(rlast), .m_axi_rvalid(rvalid), .m_axi_rready(rready)
  );

  axi4_to_obi #(
    .ObiCfg(MgrCfg), .obi_req_t(mgr_req_t), .obi_rsp_t(mgr_rsp_t),
    .AxiIdWidth(SAxiIdW), .MaxTrans(4)
  ) i_axi4_to_obi (
    .clk_i, .rst_ni,
    .s_axi_awid(awid), .s_axi_awaddr(awaddr), .s_axi_awlen(awlen), .s_axi_awsize(awsize),
    .s_axi_awburst(awburst), .s_axi_awlock(awlock), .s_axi_awcache(awcache),
    .s_axi_awprot(awprot), .s_axi_awqos(awqos), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
    .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(wlast), .s_axi_wvalid(wvalid),
    .s_axi_wready(wready), .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid),
    .s_axi_bready(bready), .s_axi_arid(arid), .s_axi_araddr(araddr), .s_axi_arlen(arlen),
    .s_axi_arsize(arsize), .s_axi_arburst(arburst), .s_axi_arlock(arlock),
    .s_axi_arcache(arcache), .s_axi_arprot(arprot), .s_axi_arqos(arqos),
    .s_axi_arvalid(arvalid), .s_axi_arready(arready), .s_axi_rid(rid), .s_axi_rdata(rdata),
    .s_axi_rresp(rresp), .s_axi_rlast(rlast), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
    .obi_req_o(mreq), .obi_rsp_i(mrsp)
  );
  sbr_req_t preq; sbr_rsp_t prsp;
  always_comb begin
    preq = '0;
    preq.req = p_req; preq.a.we = p_we; preq.a.addr = p_addr;
    preq.a.wdata = p_wdata; preq.a.be = p_be; preq.a.aid = p_aid;
  end
  assign p_gnt = prsp.gnt; assign p_rvalid = prsp.rvalid; assign p_err = prsp.r.err;
  assign p_rdata = prsp.r.rdata; assign p_rid = prsp.r.rid;

  obi_to_apb4 #(
    .ObiCfg(SbrCfg), .obi_req_t(sbr_req_t), .obi_rsp_t(sbr_rsp_t), .ApbAddrWidth(12)
  ) i_obi_to_apb4 (
    .clk_i, .rst_ni, .obi_req_i(preq), .obi_rsp_o(prsp),
    .paddr_o(paddr), .pprot_o(pprot), .psel_o(psel), .penable_o(penable), .pwrite_o(pwrite),
    .pwdata_o(pwdata), .pstrb_o(pstrb), .pready_i(pready), .prdata_i(prdata), .pslverr_i(pslverr)
  );

  wire unused = ^{MAxiIdW, mreq.a.aid, mreq.a.a_optional};
endmodule
