// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// Lint wrapper: pcie_dma and axi4_wr_mux connected as in croc_pcie_user_domain, with
// Croc's manager OBI configuration.
`include "obi/typedef.svh"

module dma_lint_top (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [11:0] paddr,
  input  logic        psel, penable, pwrite,
  input  logic [31:0] pwdata,
  input  logic [3:0]  pstrb,
  output logic        pready, pslverr,
  output logic [31:0] prdata,
  output logic        req, we,
  output logic [31:0] addr, wdata,
  output logic [3:0]  be,
  output logic        aid,
  input  logic        gnt, rvalid, err, rid,
  input  logic [31:0] rdata,
  // the other manager
  input  logic [31:0] c_awaddr, c_wdata,
  input  logic [7:0]  c_awlen,
  input  logic [3:0]  c_awcache, c_wstrb,
  input  logic [2:0]  c_awprot,
  input  logic        c_awvalid, c_wlast, c_wvalid, c_bready,
  output logic        c_awready, c_wready, c_bvalid,
  output logic [1:0]  c_bresp,
  output logic        awid, awlock, awvalid, wlast, wvalid, bready, irq, dma_awid,
  output logic [31:0] awaddr, wdata_o,
  output logic [7:0]  awlen,
  output logic [2:0]  awsize, awprot,
  output logic [1:0]  awburst,
  output logic [3:0]  awcache, awqos, wstrb,
  input  logic        awready, wready, bid, bvalid,
  input  logic [1:0]  bresp
);
  localparam obi_pkg::obi_cfg_t MgrCfg = '{
    UseRReady: 1'b0, CombGnt: 1'b0, AddrWidth: 32, DataWidth: 32, IdWidth: 1,
    Integrity: 1'b0, BeFull: 1'b1, OptionalCfg: '0 };
  `OBI_TYPEDEF_MINIMAL_A_OPTIONAL(a_opt_t)
  `OBI_TYPEDEF_MINIMAL_R_OPTIONAL(r_opt_t)
  `OBI_TYPEDEF_A_CHAN_T(mgr_a_t, 32, 32, 1, a_opt_t)
  `OBI_TYPEDEF_R_CHAN_T(mgr_r_t, 32, 1, r_opt_t)
  `OBI_TYPEDEF_REQ_T(mgr_req_t, mgr_a_t)
  `OBI_TYPEDEF_RSP_T(mgr_rsp_t, mgr_r_t)

  mgr_req_t oreq;
  mgr_rsp_t orsp;
  assign {req, we, addr, wdata, be, aid} = {oreq.req, oreq.a.we, oreq.a.addr, oreq.a.wdata, oreq.a.be, oreq.a.aid};
  always_comb begin
    orsp         = '0;
    orsp.gnt     = gnt;
    orsp.rvalid  = rvalid;
    orsp.r.rdata = rdata;
    orsp.r.rid   = rid;
    orsp.r.err   = err;
  end

  logic [31:0] d_awaddr, d_wdata;
  logic [7:0]  d_awlen;
  logic [3:0]  d_wstrb;
  logic        d_awvalid, d_awready, d_wlast, d_wvalid, d_wready, d_bvalid, d_bready;

  pcie_dma #(
    .ObiCfg    ( MgrCfg    ),
    .obi_req_t ( mgr_req_t ),
    .obi_rsp_t ( mgr_rsp_t ),
    .AxiId     ( 1'b1      )
  ) i_dma (
    .clk_i, .rst_ni,
    .paddr_i ( paddr ), .psel_i ( psel ), .penable_i ( penable ), .pwrite_i ( pwrite ),
    .pwdata_i ( pwdata ), .pstrb_i ( pstrb ), .pready_o ( pready ), .prdata_o ( prdata ),
    .pslverr_o ( pslverr ),
    .obi_req_o ( oreq ), .obi_rsp_i ( orsp ),
    .m_axi_awid ( dma_awid ), .m_axi_awaddr ( d_awaddr ), .m_axi_awlen ( d_awlen ),
    .m_axi_awvalid ( d_awvalid ), .m_axi_awready ( d_awready ),
    .m_axi_wdata ( d_wdata ), .m_axi_wstrb ( d_wstrb ), .m_axi_wlast ( d_wlast ),
    .m_axi_wvalid ( d_wvalid ), .m_axi_wready ( d_wready ),
    .m_axi_bid ( 1'b1 ), .m_axi_bresp ( c_bresp ), .m_axi_bvalid ( d_bvalid ),
    .m_axi_bready ( d_bready ), .irq_o ( irq )
  );

  axi4_wr_mux i_mux (
    .clk_i, .rst_ni,
    .s_awaddr_i ( {d_awaddr, c_awaddr} ), .s_awlen_i ( {d_awlen, c_awlen} ),
    .s_awcache_i ( {4'd0, c_awcache} ), .s_awprot_i ( {3'd2, c_awprot} ),
    .s_awvalid_i ( {d_awvalid, c_awvalid} ), .s_awready_o ( {d_awready, c_awready} ),
    .s_wdata_i ( {d_wdata, c_wdata} ), .s_wstrb_i ( {d_wstrb, c_wstrb} ),
    .s_wlast_i ( {d_wlast, c_wlast} ), .s_wvalid_i ( {d_wvalid, c_wvalid} ),
    .s_wready_o ( {d_wready, c_wready} ),
    .s_bresp_o ( c_bresp ), .s_bvalid_o ( {d_bvalid, c_bvalid} ), .s_bready_i ( {d_bready, c_bready} ),
    .m_axi_awid ( awid ), .m_axi_awaddr ( awaddr ), .m_axi_awlen ( awlen ), .m_axi_awsize ( awsize ),
    .m_axi_awburst ( awburst ), .m_axi_awlock ( awlock ), .m_axi_awcache ( awcache ),
    .m_axi_awprot ( awprot ), .m_axi_awqos ( awqos ), .m_axi_awvalid ( awvalid ),
    .m_axi_awready ( awready ), .m_axi_wdata ( wdata_o ), .m_axi_wstrb ( wstrb ),
    .m_axi_wlast ( wlast ), .m_axi_wvalid ( wvalid ), .m_axi_wready ( wready ),
    .m_axi_bid ( bid ), .m_axi_bresp ( bresp ), .m_axi_bvalid ( bvalid ), .m_axi_bready ( bready )
  );
endmodule
