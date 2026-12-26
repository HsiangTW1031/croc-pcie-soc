// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// tb_dma -- UVM testbench top of pcie_dma and axi4_wr_mux.
`include "obi/typedef.svh"
`timescale 1ns/1ps

module tb_dma #(
  parameter int unsigned BURST_BYTES = 128,
  parameter int unsigned MAX_BURSTS  = 4,
  parameter int unsigned FIFO_DEPTH  = 8
);
  import uvm_pkg::*;
  import dma_uvm_pkg::*;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  initial begin
    repeat (10) @(posedge clk);
    rst_n <= 1'b1;
  end

  dma_ctl_if ctl (.clk, .rst_n);
  oab_obi_if obi (.clk, .rst_n);
  oab_axi_if cpu (.clk, .rst_n);
  oab_axi_if dma (.clk, .rst_n);       // the DMA's own port, for its assertions
  oab_axi_if sub (.clk, .rst_n);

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
  assign obi.req   = oreq.req;
  assign obi.addr  = oreq.a.addr;
  assign obi.we    = oreq.a.we;
  assign obi.be    = oreq.a.be;
  assign obi.wdata = oreq.a.wdata;
  assign obi.aid   = 8'(oreq.a.aid);
  assign obi.gnt   = obi.req && obi.gnt_en;
  always_comb begin
    orsp         = '0;
    orsp.gnt     = obi.gnt;
    orsp.rvalid  = obi.rvalid;
    orsp.r.rdata = obi.rdata;
    orsp.r.rid   = obi.rid[0];
    orsp.r.err   = obi.err;
  end

  logic dma_awid;
  pcie_dma #(
    .ObiCfg     ( MgrCfg      ),
    .obi_req_t  ( mgr_req_t   ),
    .obi_rsp_t  ( mgr_rsp_t   ),
    .AxiIdWidth ( 1           ),
    .AxiId      ( 1'b1        ),
    .BurstBytes ( BURST_BYTES ),
    .MaxBursts  ( MAX_BURSTS  ),
    .FifoDepth  ( FIFO_DEPTH  )
  ) i_dma (
    .clk_i         ( clk         ),
    .rst_ni        ( rst_n       ),
    .paddr_i       ( ctl.paddr   ),
    .psel_i        ( ctl.psel    ),
    .penable_i     ( ctl.penable ),
    .pwrite_i      ( ctl.pwrite  ),
    .pwdata_i      ( ctl.pwdata  ),
    .pstrb_i       ( ctl.pstrb   ),
    .pready_o      ( ctl.pready  ),
    .prdata_o      ( ctl.prdata  ),
    .pslverr_o     ( ctl.pslverr ),
    .obi_req_o     ( oreq        ),
    .obi_rsp_i     ( orsp        ),
    .m_axi_awid    ( dma_awid    ),
    .m_axi_awaddr  ( dma.awaddr  ),
    .m_axi_awlen   ( dma.awlen   ),
    .m_axi_awvalid ( dma.awvalid ),
    .m_axi_awready ( dma.awready ),
    .m_axi_wdata   ( dma.wdata   ),
    .m_axi_wstrb   ( dma.wstrb   ),
    .m_axi_wlast   ( dma.wlast   ),
    .m_axi_wvalid  ( dma.wvalid  ),
    .m_axi_wready  ( dma.wready  ),
    .m_axi_bid     ( 1'b1        ),
    .m_axi_bresp   ( dma.bresp   ),
    .m_axi_bvalid  ( dma.bvalid  ),
    .m_axi_bready  ( dma.bready  ),
    .irq_o         ( ctl.irq     )
  );
  assign dma.awid    = 8'(dma_awid);
  assign dma.awsize  = 3'd2;
  assign dma.awburst = 2'b01;
  assign {dma.awlock, dma.awcache, dma.awprot, dma.awqos} = '0;
  assign dma.bid     = 8'd1;
  assign {dma.arvalid, dma.arready, dma.rvalid, dma.rready} = '0;
  assign ctl.busy    = i_dma.busy;
  assign ctl.w_hs    = dma.wvalid && dma.wready;

  logic sub_awid;
  axi4_wr_mux #(.AxiIdWidth(1), .MaxTrans(MAX_BURSTS)) i_mux (
    .clk_i         ( clk   ),
    .rst_ni        ( rst_n ),
    .s_awaddr_i    ( {dma.awaddr,  cpu.awaddr}  ),
    .s_awlen_i     ( {dma.awlen,   cpu.awlen}   ),
    .s_awcache_i   ( {dma.awcache, cpu.awcache} ),
    .s_awprot_i    ( {dma.awprot,  cpu.awprot}  ),
    .s_awvalid_i   ( {dma.awvalid, cpu.awvalid} ),
    .s_awready_o   ( {dma.awready, cpu.awready} ),
    .s_wdata_i     ( {dma.wdata,   cpu.wdata}   ),
    .s_wstrb_i     ( {dma.wstrb,   cpu.wstrb}   ),
    .s_wlast_i     ( {dma.wlast,   cpu.wlast}   ),
    .s_wvalid_i    ( {dma.wvalid,  cpu.wvalid}  ),
    .s_wready_o    ( {dma.wready,  cpu.wready}  ),
    .s_bresp_o     ( dma.bresp                  ),
    .s_bvalid_o    ( {dma.bvalid,  cpu.bvalid}  ),
    .s_bready_i    ( {dma.bready,  cpu.bready}  ),
    .m_axi_awid    ( sub_awid    ),
    .m_axi_awaddr  ( sub.awaddr  ),
    .m_axi_awlen   ( sub.awlen   ),
    .m_axi_awsize  ( sub.awsize  ),
    .m_axi_awburst ( sub.awburst ),
    .m_axi_awlock  ( sub.awlock  ),
    .m_axi_awcache ( sub.awcache ),
    .m_axi_awprot  ( sub.awprot  ),
    .m_axi_awqos   ( sub.awqos   ),
    .m_axi_awvalid ( sub.awvalid ),
    .m_axi_awready ( sub.awready ),
    .m_axi_wdata   ( sub.wdata   ),
    .m_axi_wstrb   ( sub.wstrb   ),
    .m_axi_wlast   ( sub.wlast   ),
    .m_axi_wvalid  ( sub.wvalid  ),
    .m_axi_wready  ( sub.wready  ),
    .m_axi_bid     ( sub.bid[0]  ),
    .m_axi_bresp   ( sub.bresp   ),
    .m_axi_bvalid  ( sub.bvalid  ),
    .m_axi_bready  ( sub.bready  )
  );
  assign sub.awid  = 8'(sub_awid);
  assign cpu.bid   = 8'd0;
  assign cpu.bresp = dma.bresp;
  assign {cpu.arready, cpu.rvalid, cpu.rlast} = '0;
  assign {sub.arvalid, sub.rready, sub.arid, sub.araddr, sub.arlen, sub.arsize, sub.arburst} = '0;

  initial begin
    uvm_config_db #(virtual dma_ctl_if)::set(null, "uvm_test_top", "ctl_vif", ctl);
    uvm_config_db #(virtual oab_obi_if)::set(null, "uvm_test_top", "obi_vif", obi);
    uvm_config_db #(virtual oab_axi_if)::set(null, "uvm_test_top", "sub_vif", sub);
    uvm_config_db #(virtual oab_axi_if)::set(null, "uvm_test_top", "cpu_vif", cpu);
    uvm_config_db #(int unsigned)::set(null, "uvm_test_top", "burst_bytes", BURST_BYTES);
    uvm_config_db #(int unsigned)::set(null, "uvm_test_top", "max_bursts", MAX_BURSTS);
    run_test("dma_smoke_test");
  end
endmodule
