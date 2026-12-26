// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// croc_pcie_user_domain -- Croc's user domain with the PCIe endpoint.
// It takes the place of Croc's user_domain (same OBI ports) and adds the
// PCIe link-side ports.
//
//   user_sbr (from the Croc crossbar)
//     -> obi_cut (register slice on the request; the response is not cut)
//     -> addr_decode + obi_demux (Croc's, as in user_domain.sv)
//          [UserPcieRegs] obi_to_apb4 -> APB4 on pclk (clk_i / 6)
//                         -> apb4_pclk_to_clk -> paddr[12]: PCIe or DMA registers
//          [UserPcieOb]   obi_to_axi4 -> S_AXI (outbound: CPU -> PCIe); its
//                         write channels through axi4_wr_mux
//          [UserError]    obi_err_sbr
//   PCIe M_AXI (inbound: PCIe -> SoC) -> axi4_to_obi -> obi_mux -> user_mgr (to
//   the Croc crossbar; IB_BASE points at SRAM, never back into this domain)
//   pcie_dma: reads SRAM through the same obi_mux, writes bursts to S_AXI
//   through axi4_wr_mux
//   PCIe irq -> interrupts_o[PcieIrqIdx], DMA irq -> interrupts_o[DmaIrqIdx]
//
// The PCIe TL has no PHY and no data link layer here: its TLP stream and
// flow-control ports are ports of this module (docs/architecture.md).
module croc_pcie_user_domain import croc_pkg::*; import pcie_soc_pkg::*; #(
  parameter int unsigned GpioCount        = 16,
  parameter int unsigned NumExternalIrqs  = 4,
  // PCIe endpoint (pcie_tl_axi_top) -- sized down for the ASIC flow
  parameter logic [15:0] PcieVendorId     = 16'hFEED,   // example value, not assigned by PCI-SIG
  parameter logic [15:0] PcieDeviceId     = 16'hC0C5,
  parameter int          PcieCtoTicks     = 63          // completion timeout tick (1 us), in clock cycles
) (
  input  logic      clk_i,
  input  logic      ref_clk_i,
  input  logic      rst_ni,
  input  logic      testmode_i,

  input  sbr_obi_req_t user_sbr_obi_req_i, // User Sbr (rsp_o), Croc Mgr (req_i)
  output sbr_obi_rsp_t user_sbr_obi_rsp_o,

  output mgr_obi_req_t user_mgr_obi_req_o, // User Mgr (req_o), Croc Sbr (rsp_i)
  input  mgr_obi_rsp_t user_mgr_obi_rsp_i,

  input  logic [      GpioCount-1:0] gpio_in_sync_i,
  output logic [NumExternalIrqs-1:0] interrupts_o,

  // ---- PCIe link side (TLP stream + flow control) ----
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
  // ---- PCIe status (also readable in the bridge's STATUS / INT_STATUS) ----
  output logic        pcie_cfg_mem_en_o,
  output logic        pcie_cfg_bus_master_en_o,
  output logic [4:0]  pcie_err_o             // {cpl_timeout, poisoned, unexp_cpl, ur, malformed}
);

  // ===========================================================================
  // Bridge settings (pcie_tl_axi_top parameters, docs/architecture.md)
  // ===========================================================================
  localparam int PcieSAxiIdW = 1;      // S_AXI: ID 0 CPU, ID 1 DMA
  localparam int PcieMAxiIdW = 1;
  localparam int PcieAtuNum  = 2;
  localparam int unsigned PclkDiv = 6; // APB clock = clk_i / 6

  // ===========================================================================
  // User subordinate demux (as Croc's user_domain.sv)
  // ===========================================================================
  sbr_obi_req_t [NumDemuxSbr-1:0] all_user_sbr_obi_req;
  sbr_obi_rsp_t [NumDemuxSbr-1:0] all_user_sbr_obi_rsp;

  sbr_obi_req_t user_error_obi_req, pcie_regs_obi_req, pcie_ob_obi_req;
  sbr_obi_rsp_t user_error_obi_rsp, pcie_regs_obi_rsp, pcie_ob_obi_rsp;

  assign user_error_obi_req                = all_user_sbr_obi_req[UserError];
  assign all_user_sbr_obi_rsp[UserError]   = user_error_obi_rsp;
  assign pcie_regs_obi_req                 = all_user_sbr_obi_req[UserPcieRegs];
  assign all_user_sbr_obi_rsp[UserPcieRegs] = pcie_regs_obi_rsp;
  assign pcie_ob_obi_req                   = all_user_sbr_obi_req[UserPcieOb];
  assign all_user_sbr_obi_rsp[UserPcieOb]  = pcie_ob_obi_rsp;

  // The CPU's address comes late in the cycle (register file, adder, crossbar).
  // A register slice here keeps this domain's decoder and bridges out of that
  // path, in both directions: gnt to the crossbar comes from a register too.
  // It costs one clk_i cycle per access.
  sbr_obi_req_t cut_obi_req;
  sbr_obi_rsp_t cut_obi_rsp;
  obi_cut #(
    .ObiCfg       ( SbrObiCfg        ),
    .obi_a_chan_t ( sbr_obi_a_chan_t ),
    .obi_r_chan_t ( sbr_obi_r_chan_t ),
    .obi_req_t    ( sbr_obi_req_t    ),
    .obi_rsp_t    ( sbr_obi_rsp_t    ),
    .BypassRsp    ( 1'b1             )
  ) i_user_sbr_cut (
    .clk_i,
    .rst_ni,
    .sbr_port_req_i ( user_sbr_obi_req_i ),
    .sbr_port_rsp_o ( user_sbr_obi_rsp_o ),
    .mgr_port_req_o ( cut_obi_req        ),
    .mgr_port_rsp_i ( cut_obi_rsp        )
  );

  logic [cf_math_pkg::idx_width(NumDemuxSbr)-1:0] user_idx;

  addr_decode #(
    .NoIndices ( NumDemuxSbr                    ),
    .NoRules   ( $size(UserAddrMap)             ),
    .addr_t    ( logic[SbrObiCfg.DataWidth-1:0] ),
    .rule_t    ( addr_map_rule_t                ),
    .Napot     ( 1'b0                           )
  ) i_addr_decode_user (
    .addr_i           ( cut_obi_req.a.addr        ),
    .addr_map_i       ( UserAddrMap               ),
    .idx_o            ( user_idx                  ),
    .dec_valid_o      (),
    .dec_error_o      (),
    .en_default_idx_i ( 1'b1      ),
    .default_idx_i    ( 2'(UserError) )
  );

  // Up to two transactions in flight through the demux: a register access
  // can follow an outbound PCIe access only after it answered (obi_demux
  // switches ports only when the current one has nothing outstanding).
  obi_demux #(
    .ObiCfg      ( SbrObiCfg     ),
    .obi_req_t   ( sbr_obi_req_t ),
    .obi_rsp_t   ( sbr_obi_rsp_t ),
    .NumMgrPorts ( NumDemuxSbr   ),
    .NumMaxTrans ( 2             )
  ) i_obi_demux (
    .clk_i,
    .rst_ni,
    .sbr_port_select_i ( user_idx             ),
    .sbr_port_req_i    ( cut_obi_req          ),
    .sbr_port_rsp_o    ( cut_obi_rsp          ),
    .mgr_ports_req_o   ( all_user_sbr_obi_req ),
    .mgr_ports_rsp_i   ( all_user_sbr_obi_rsp )
  );

  obi_err_sbr #(
    .ObiCfg      ( SbrObiCfg     ),
    .obi_req_t   ( sbr_obi_req_t ),
    .obi_rsp_t   ( sbr_obi_rsp_t ),
    .NumMaxTrans ( 1             ),
    .RspData     ( 32'hBADCAB1E  )
  ) i_user_err (
    .clk_i,
    .rst_ni,
    .testmode_i ( testmode_i         ),
    .obi_req_i  ( user_error_obi_req ),
    .obi_rsp_o  ( user_error_obi_rsp )
  );

  // ===========================================================================
  // Register port: OBI -> APB4 on pclk -> the PCIe registers
  // ===========================================================================
  // pclk = clk_i / 6: 10.4 MHz at a 62.5 MHz clk_i. Synchronous to
  // clk_i (constraints/croc_pcie_soc.sdc: generated clock).
  logic pclk;
  pclk_gen #(.Div(PclkDiv)) i_pclk_gen (.clk_i, .rst_ni, .pclk_o(pclk));

  // p_*: the APB bus, on pclk
  logic [12:0] p_paddr;
  logic [2:0]  p_pprot;
  logic        p_psel, p_penable, p_pwrite, p_pready, p_pslverr;
  logic [31:0] p_pwdata, p_prdata;
  logic [3:0]  p_pstrb;
  // apb_*: the same bus on clk_i. paddr[12] = 0: PCIe registers, 1: DMA registers
  logic [12:0] apb_paddr;
  logic [2:0]  apb_pprot;
  logic        apb_psel, apb_penable, apb_pwrite, apb_pready, apb_pslverr;
  logic [31:0] apb_pwdata, apb_prdata;
  logic [3:0]  apb_pstrb;

  obi_to_apb4 #(
    .ObiCfg       ( SbrObiCfg     ),
    .obi_req_t    ( sbr_obi_req_t ),
    .obi_rsp_t    ( sbr_obi_rsp_t ),
    .ApbAddrWidth ( 13            )
  ) i_obi_to_apb4 (
    .clk_i,
    .rst_ni,
    .obi_req_i ( pcie_regs_obi_req ),
    .obi_rsp_o ( pcie_regs_obi_rsp ),
    .pclk_i    ( pclk      ),
    .paddr_o   ( p_paddr   ),
    .pprot_o   ( p_pprot   ),
    .psel_o    ( p_psel    ),
    .penable_o ( p_penable ),
    .pwrite_o  ( p_pwrite  ),
    .pwdata_o  ( p_pwdata  ),
    .pstrb_o   ( p_pstrb   ),
    .pready_i  ( p_pready  ),
    .prdata_i  ( p_prdata  ),
    .pslverr_i ( p_pslverr )
  );

  apb4_pclk_to_clk #(
    .AddrWidth ( 13 ),
    .DataWidth ( 32 )
  ) i_apb4_pclk_to_clk (
    .clk_i,
    .rst_ni,
    .s_paddr_i   ( p_paddr     ),
    .s_pprot_i   ( p_pprot     ),
    .s_psel_i    ( p_psel      ),
    .s_penable_i ( p_penable   ),
    .s_pwrite_i  ( p_pwrite    ),
    .s_pwdata_i  ( p_pwdata    ),
    .s_pstrb_i   ( p_pstrb     ),
    .s_pready_o  ( p_pready    ),
    .s_prdata_o  ( p_prdata    ),
    .s_pslverr_o ( p_pslverr   ),
    .m_paddr_o   ( apb_paddr   ),
    .m_pprot_o   ( apb_pprot   ),
    .m_psel_o    ( apb_psel    ),
    .m_penable_o ( apb_penable ),
    .m_pwrite_o  ( apb_pwrite  ),
    .m_pwdata_o  ( apb_pwdata  ),
    .m_pstrb_o   ( apb_pstrb   ),
    .m_pready_i  ( apb_pready  ),
    .m_prdata_i  ( apb_prdata  ),
    .m_pslverr_i ( apb_pslverr )
  );

  logic        pcie_psel, pcie_pready, pcie_pslverr, dma_psel, dma_pready, dma_pslverr;
  logic [31:0] pcie_prdata, dma_prdata;
  assign pcie_psel   = apb_psel && !apb_paddr[12];
  assign dma_psel    = apb_psel &&  apb_paddr[12];
  assign apb_pready  = apb_paddr[12] ? dma_pready  : pcie_pready;
  assign apb_prdata  = apb_paddr[12] ? dma_prdata  : pcie_prdata;
  assign apb_pslverr = apb_paddr[12] ? dma_pslverr : pcie_pslverr;

  // ===========================================================================
  // Outbound port: OBI -> AXI4 (PCIe S_AXI)
  // ===========================================================================
  logic [PcieSAxiIdW-1:0] s_awid, s_bid, s_arid, s_rid;
  logic [31:0] s_awaddr, s_wdata, s_araddr, s_rdata;
  logic [7:0]  s_awlen, s_arlen;
  logic [2:0]  s_awsize, s_awprot, s_arsize, s_arprot;
  logic [1:0]  s_awburst, s_bresp, s_arburst, s_rresp;
  logic [3:0]  s_awcache, s_awqos, s_wstrb, s_arcache, s_arqos;
  logic        s_awlock, s_awvalid, s_awready, s_wlast, s_wvalid, s_wready, s_bvalid, s_bready;
  logic        s_arlock, s_arvalid, s_arready, s_rlast, s_rvalid, s_rready;

  // Write channels of the two managers: [0] obi_to_axi4, [1] pcie_dma
  logic [1:0][31:0] w_awaddr, w_wdata;
  logic [1:0][7:0]  w_awlen;
  logic [1:0][3:0]  w_awcache, w_wstrb;
  logic [1:0][2:0]  w_awprot;
  logic [1:0]       w_awvalid, w_awready, w_wlast, w_wvalid, w_wready, w_bvalid, w_bready;
  logic [1:0]       w_bresp;
  // constant in both managers, driven again by the mux
  logic [PcieSAxiIdW-1:0] cpu_awid, dma_awid;
  logic [2:0]             cpu_awsize;
  logic [1:0]             cpu_awburst;
  logic                   cpu_awlock;
  logic [3:0]             cpu_awqos;

  obi_to_axi4 #(
    .ObiCfg     ( SbrObiCfg     ),
    .obi_req_t  ( sbr_obi_req_t ),
    .obi_rsp_t  ( sbr_obi_rsp_t ),
    .AxiIdWidth ( PcieSAxiIdW   ),
    .MaxTrans   ( 2             )
  ) i_obi_to_axi4 (
    .clk_i,
    .rst_ni,
    .obi_req_i     ( pcie_ob_obi_req ),
    .obi_rsp_o     ( pcie_ob_obi_rsp ),
    .m_axi_awid    ( cpu_awid     ), .m_axi_awaddr  ( w_awaddr[0]  ), .m_axi_awlen  ( w_awlen[0]  ),
    .m_axi_awsize  ( cpu_awsize   ), .m_axi_awburst ( cpu_awburst  ), .m_axi_awlock ( cpu_awlock  ),
    .m_axi_awcache ( w_awcache[0] ), .m_axi_awprot  ( w_awprot[0]  ), .m_axi_awqos  ( cpu_awqos   ),
    .m_axi_awvalid ( w_awvalid[0] ), .m_axi_awready ( w_awready[0] ),
    .m_axi_wdata   ( w_wdata[0]   ), .m_axi_wstrb   ( w_wstrb[0]   ), .m_axi_wlast  ( w_wlast[0]  ),
    .m_axi_wvalid  ( w_wvalid[0]  ), .m_axi_wready  ( w_wready[0]  ),
    .m_axi_bid     ( '0           ), .m_axi_bresp   ( w_bresp      ), .m_axi_bvalid ( w_bvalid[0] ),
    .m_axi_bready  ( w_bready[0]  ),
    .m_axi_arid    ( s_arid    ), .m_axi_araddr  ( s_araddr  ), .m_axi_arlen   ( s_arlen   ),
    .m_axi_arsize  ( s_arsize  ), .m_axi_arburst ( s_arburst ), .m_axi_arlock  ( s_arlock  ),
    .m_axi_arcache ( s_arcache ), .m_axi_arprot  ( s_arprot  ), .m_axi_arqos   ( s_arqos   ),
    .m_axi_arvalid ( s_arvalid ), .m_axi_arready ( s_arready ),
    .m_axi_rid     ( s_rid     ), .m_axi_rdata   ( s_rdata   ), .m_axi_rresp   ( s_rresp   ),
    .m_axi_rlast   ( s_rlast   ), .m_axi_rvalid  ( s_rvalid  ), .m_axi_rready  ( s_rready  )
  );

  // ===========================================================================
  // DMA: SRAM -> AXI4 bursts (PCIe S_AXI), one TLP per burst
  // ===========================================================================
  // [0] inbound path, [1] DMA
  mgr_obi_req_t [1:0] mgr_mux_req;
  mgr_obi_rsp_t [1:0] mgr_mux_rsp;
  logic               dma_irq;

  assign w_awcache[1] = 4'b0000;
  assign w_awprot[1]  = 3'b010;

  pcie_dma #(
    .ObiCfg     ( MgrObiCfg     ),
    .obi_req_t  ( mgr_obi_req_t ),
    .obi_rsp_t  ( mgr_obi_rsp_t ),
    .AxiIdWidth ( PcieSAxiIdW   ),
    .AxiId      ( 1'b1          ),
    .BurstBytes ( 128           ),   // MPS_SUPPORTED of the endpoint
    .SrcBase    ( DmaSrcBase    ),
    .SrcEnd     ( DmaSrcEnd     )
  ) i_pcie_dma (
    .clk_i,
    .rst_ni,
    .paddr_i       ( apb_paddr[11:0] ),
    .psel_i        ( dma_psel       ),
    .penable_i     ( apb_penable    ),
    .pwrite_i      ( apb_pwrite     ),
    .pwdata_i      ( apb_pwdata     ),
    .pstrb_i       ( apb_pstrb      ),
    .pready_o      ( dma_pready     ),
    .prdata_o      ( dma_prdata     ),
    .pslverr_o     ( dma_pslverr    ),
    .obi_req_o     ( mgr_mux_req[1] ),
    .obi_rsp_i     ( mgr_mux_rsp[1] ),
    .m_axi_awid    ( dma_awid       ),
    .m_axi_awaddr  ( w_awaddr[1]    ),
    .m_axi_awlen   ( w_awlen[1]     ),
    .m_axi_awvalid ( w_awvalid[1]   ),
    .m_axi_awready ( w_awready[1]   ),
    .m_axi_wdata   ( w_wdata[1]     ),
    .m_axi_wstrb   ( w_wstrb[1]     ),
    .m_axi_wlast   ( w_wlast[1]     ),
    .m_axi_wvalid  ( w_wvalid[1]    ),
    .m_axi_wready  ( w_wready[1]    ),
    .m_axi_bid     ( 1'b1           ),
    .m_axi_bresp   ( w_bresp        ),
    .m_axi_bvalid  ( w_bvalid[1]    ),
    .m_axi_bready  ( w_bready[1]    ),
    .irq_o         ( dma_irq        )
  );

  axi4_wr_mux #(
    .AxiIdWidth ( PcieSAxiIdW ),
    .MaxTrans   ( 4           )
  ) i_axi4_wr_mux (
    .clk_i,
    .rst_ni,
    .s_awaddr_i    ( w_awaddr  ), .s_awlen_i     ( w_awlen   ), .s_awcache_i   ( w_awcache ),
    .s_awprot_i    ( w_awprot  ), .s_awvalid_i   ( w_awvalid ), .s_awready_o   ( w_awready ),
    .s_wdata_i     ( w_wdata   ), .s_wstrb_i     ( w_wstrb   ), .s_wlast_i     ( w_wlast   ),
    .s_wvalid_i    ( w_wvalid  ), .s_wready_o    ( w_wready  ),
    .s_bresp_o     ( w_bresp   ), .s_bvalid_o    ( w_bvalid  ), .s_bready_i    ( w_bready  ),
    .m_axi_awid    ( s_awid    ), .m_axi_awaddr  ( s_awaddr  ), .m_axi_awlen   ( s_awlen   ),
    .m_axi_awsize  ( s_awsize  ), .m_axi_awburst ( s_awburst ), .m_axi_awlock  ( s_awlock  ),
    .m_axi_awcache ( s_awcache ), .m_axi_awprot  ( s_awprot  ), .m_axi_awqos   ( s_awqos   ),
    .m_axi_awvalid ( s_awvalid ), .m_axi_awready ( s_awready ),
    .m_axi_wdata   ( s_wdata   ), .m_axi_wstrb   ( s_wstrb   ), .m_axi_wlast   ( s_wlast   ),
    .m_axi_wvalid  ( s_wvalid  ), .m_axi_wready  ( s_wready  ),
    .m_axi_bid     ( s_bid     ), .m_axi_bresp   ( s_bresp   ), .m_axi_bvalid  ( s_bvalid  ),
    .m_axi_bready  ( s_bready  )
  );

  // ===========================================================================
  // Inbound port: PCIe M_AXI -> OBI (to the Croc crossbar)
  // ===========================================================================
  logic [PcieMAxiIdW-1:0] m_awid, m_bid, m_arid, m_rid;
  logic [31:0] m_awaddr, m_wdata, m_araddr, m_rdata;
  logic [7:0]  m_awlen, m_arlen;
  logic [2:0]  m_awsize, m_awprot, m_arsize, m_arprot;
  logic [1:0]  m_awburst, m_bresp, m_arburst, m_rresp;
  logic [3:0]  m_awcache, m_awqos, m_wstrb, m_arcache, m_arqos;
  logic        m_awlock, m_awvalid, m_awready, m_wlast, m_wvalid, m_wready, m_bvalid, m_bready;
  logic        m_arlock, m_arvalid, m_arready, m_rlast, m_rvalid, m_rready;

  axi4_to_obi #(
    .ObiCfg     ( MgrObiCfg     ),
    .obi_req_t  ( mgr_obi_req_t ),
    .obi_rsp_t  ( mgr_obi_rsp_t ),
    .AxiIdWidth ( PcieMAxiIdW   ),
    .MaxTrans   ( 4             )    // one word per cycle with SRAM
  ) i_axi4_to_obi (
    .clk_i,
    .rst_ni,
    .s_axi_awid    ( m_awid    ), .s_axi_awaddr  ( m_awaddr  ), .s_axi_awlen   ( m_awlen   ),
    .s_axi_awsize  ( m_awsize  ), .s_axi_awburst ( m_awburst ), .s_axi_awlock  ( m_awlock  ),
    .s_axi_awcache ( m_awcache ), .s_axi_awprot  ( m_awprot  ), .s_axi_awqos   ( m_awqos   ),
    .s_axi_awvalid ( m_awvalid ), .s_axi_awready ( m_awready ),
    .s_axi_wdata   ( m_wdata   ), .s_axi_wstrb   ( m_wstrb   ), .s_axi_wlast   ( m_wlast   ),
    .s_axi_wvalid  ( m_wvalid  ), .s_axi_wready  ( m_wready  ),
    .s_axi_bid     ( m_bid     ), .s_axi_bresp   ( m_bresp   ), .s_axi_bvalid  ( m_bvalid  ),
    .s_axi_bready  ( m_bready  ),
    .s_axi_arid    ( m_arid    ), .s_axi_araddr  ( m_araddr  ), .s_axi_arlen   ( m_arlen   ),
    .s_axi_arsize  ( m_arsize  ), .s_axi_arburst ( m_arburst ), .s_axi_arlock  ( m_arlock  ),
    .s_axi_arcache ( m_arcache ), .s_axi_arprot  ( m_arprot  ), .s_axi_arqos   ( m_arqos   ),
    .s_axi_arvalid ( m_arvalid ), .s_axi_arready ( m_arready ),
    .s_axi_rid     ( m_rid     ), .s_axi_rdata   ( m_rdata   ), .s_axi_rresp   ( m_rresp   ),
    .s_axi_rlast   ( m_rlast   ), .s_axi_rvalid  ( m_rvalid  ), .s_axi_rready  ( m_rready  ),
    .obi_req_o     ( mgr_mux_req[0] ),
    .obi_rsp_i     ( mgr_mux_rsp[0] )
  );

  // Croc has one manager port for this domain. Round robin, word by word; the
  // words of each side stay in order.
  obi_mux #(
    .SbrPortObiCfg      ( MgrObiCfg        ),
    .MgrPortObiCfg      ( MgrObiCfg        ),
    .sbr_port_obi_req_t ( mgr_obi_req_t    ),
    .sbr_port_a_chan_t  ( mgr_obi_a_chan_t ),
    .sbr_port_obi_rsp_t ( mgr_obi_rsp_t    ),
    .sbr_port_r_chan_t  ( mgr_obi_r_chan_t ),
    .mgr_port_obi_req_t ( mgr_obi_req_t    ),
    .mgr_port_obi_rsp_t ( mgr_obi_rsp_t    ),
    .NumSbrPorts        ( 2                ),
    .NumMaxTrans        ( 4                )
  ) i_mgr_mux (
    .clk_i,
    .rst_ni,
    .testmode_i,
    .sbr_ports_req_i ( mgr_mux_req        ),
    .sbr_ports_rsp_o ( mgr_mux_rsp        ),
    .mgr_port_req_o  ( user_mgr_obi_req_o ),
    .mgr_port_rsp_i  ( user_mgr_obi_rsp_i )
  );

  // ===========================================================================
  // PCIe Transaction Layer endpoint with its AXI4 / APB4 bridge
  // ===========================================================================
  logic pcie_irq;

  pcie_tl_axi_top #(
    .VENDOR_ID       ( PcieVendorId ),
    .DEVICE_ID       ( PcieDeviceId ),
    .MPS_SUPPORTED   ( 3'd0         ),   // 128 B
    .RX_FIFO_DEPTH   ( 2048         ),   // the TL's minimum (completion budget, see docs)
    .CTO_TICK_CYCLES ( PcieCtoTicks ),
    .S_AXI_ID_W      ( PcieSAxiIdW  ),
    .M_AXI_ID_W      ( PcieMAxiIdW  ),
    .ATU_NUM         ( PcieAtuNum   ),
    .OB_WBUF_DW      ( 32           ),
    .OB_WSEG_DEPTH   ( 2            ),
    .OB_RBUF_DW      ( 256          ),
    .OB_RSEG_MAX     ( 2            ),
    .OB_AR_DEPTH     ( 2            ),
    // One word per cycle needs as many transactions in flight as the round
    // trip through axi4_to_obi has cycles (7). More than one write in flight
    // keeps the order of posted writes only if the slaves behind M_AXI keep
    // it: here all of them are behind one OBI port, axi4_to_obi writes in AW
    // order, obi_mux keeps the order of each side, and all SRAM banks answer in the next cycle (else the crossbar's
    // demux holds the beat to another subordinate back).
    .IB_RD_MAX       ( 8            ),
    .IB_WR_MAX       ( 8            )
  ) i_pcie (
    .clk           ( clk_i                  ),
    .rst_n         ( rst_ni                 ),
    .link_up       ( pcie_link_up_i         ),
    .tx_valid      ( pcie_tx_valid_o        ),
    .tx_ready      ( pcie_tx_ready_i        ),
    .tx_data       ( pcie_tx_data_o         ),
    .tx_sop        ( pcie_tx_sop_o          ),
    .tx_eop        ( pcie_tx_eop_o          ),
    .rx_valid      ( pcie_rx_valid_i        ),
    .rx_ready      ( pcie_rx_ready_o        ),
    .rx_data       ( pcie_rx_data_i         ),
    .rx_sop        ( pcie_rx_sop_i          ),
    .rx_eop        ( pcie_rx_eop_i          ),
    .fc_ph_limit   ( pcie_fc_ph_limit_i     ),
    .fc_pd_limit   ( pcie_fc_pd_limit_i     ),
    .fc_nph_limit  ( pcie_fc_nph_limit_i    ),
    .fc_npd_limit  ( pcie_fc_npd_limit_i    ),
    .fc_cplh_limit ( pcie_fc_cplh_limit_i   ),
    .fc_cpld_limit ( pcie_fc_cpld_limit_i   ),
    .fc_inf        ( pcie_fc_inf_i          ),
    .fc_ph_cons    ( pcie_fc_ph_cons_o      ),
    .fc_pd_cons    ( pcie_fc_pd_cons_o      ),
    .fc_nph_cons   ( pcie_fc_nph_cons_o     ),
    .fc_npd_cons   ( pcie_fc_npd_cons_o     ),
    .fc_cplh_cons  ( pcie_fc_cplh_cons_o    ),
    .fc_cpld_cons  ( pcie_fc_cpld_cons_o    ),
    .fc_ph_alloc   ( pcie_fc_ph_alloc_o     ),
    .fc_pd_alloc   ( pcie_fc_pd_alloc_o     ),
    .fc_nph_alloc  ( pcie_fc_nph_alloc_o    ),
    .fc_npd_alloc  ( pcie_fc_npd_alloc_o    ),
    .cfg_mem_en        ( pcie_cfg_mem_en_o        ),
    .cfg_bus_master_en ( pcie_cfg_bus_master_en_o ),
    .cfg_completer_id  (                          ),
    .cfg_mps           (                          ),
    .err_malformed     ( pcie_err_o[0]          ),
    .err_ur            ( pcie_err_o[1]          ),
    .err_unexp_cpl     ( pcie_err_o[2]          ),
    .err_poisoned      ( pcie_err_o[3]          ),
    .err_cpl_timeout   ( pcie_err_o[4]          ),
    .irq               ( pcie_irq               ),
    // S_AXI (writes from axi4_wr_mux, reads from obi_to_axi4)
    .s_axi_awid    ( s_awid    ), .s_axi_awaddr  ( s_awaddr  ), .s_axi_awlen   ( s_awlen   ),
    .s_axi_awsize  ( s_awsize  ), .s_axi_awburst ( s_awburst ), .s_axi_awlock  ( s_awlock  ),
    .s_axi_awcache ( s_awcache ), .s_axi_awprot  ( s_awprot  ), .s_axi_awqos   ( s_awqos   ),
    .s_axi_awvalid ( s_awvalid ), .s_axi_awready ( s_awready ),
    .s_axi_wdata   ( s_wdata   ), .s_axi_wstrb   ( s_wstrb   ), .s_axi_wlast   ( s_wlast   ),
    .s_axi_wvalid  ( s_wvalid  ), .s_axi_wready  ( s_wready  ),
    .s_axi_bid     ( s_bid     ), .s_axi_bresp   ( s_bresp   ), .s_axi_bvalid  ( s_bvalid  ),
    .s_axi_bready  ( s_bready  ),
    .s_axi_arid    ( s_arid    ), .s_axi_araddr  ( s_araddr  ), .s_axi_arlen   ( s_arlen   ),
    .s_axi_arsize  ( s_arsize  ), .s_axi_arburst ( s_arburst ), .s_axi_arlock  ( s_arlock  ),
    .s_axi_arcache ( s_arcache ), .s_axi_arprot  ( s_arprot  ), .s_axi_arqos   ( s_arqos   ),
    .s_axi_arvalid ( s_arvalid ), .s_axi_arready ( s_arready ),
    .s_axi_rid     ( s_rid     ), .s_axi_rdata   ( s_rdata   ), .s_axi_rresp   ( s_rresp   ),
    .s_axi_rlast   ( s_rlast   ), .s_axi_rvalid  ( s_rvalid  ), .s_axi_rready  ( s_rready  ),
    // M_AXI (to axi4_to_obi)
    .m_axi_awid    ( m_awid    ), .m_axi_awaddr  ( m_awaddr  ), .m_axi_awlen   ( m_awlen   ),
    .m_axi_awsize  ( m_awsize  ), .m_axi_awburst ( m_awburst ), .m_axi_awlock  ( m_awlock  ),
    .m_axi_awcache ( m_awcache ), .m_axi_awprot  ( m_awprot  ), .m_axi_awqos   ( m_awqos   ),
    .m_axi_awvalid ( m_awvalid ), .m_axi_awready ( m_awready ),
    .m_axi_wdata   ( m_wdata   ), .m_axi_wstrb   ( m_wstrb   ), .m_axi_wlast   ( m_wlast   ),
    .m_axi_wvalid  ( m_wvalid  ), .m_axi_wready  ( m_wready  ),
    .m_axi_bid     ( m_bid     ), .m_axi_bresp   ( m_bresp   ), .m_axi_bvalid  ( m_bvalid  ),
    .m_axi_bready  ( m_bready  ),
    .m_axi_arid    ( m_arid    ), .m_axi_araddr  ( m_araddr  ), .m_axi_arlen   ( m_arlen   ),
    .m_axi_arsize  ( m_arsize  ), .m_axi_arburst ( m_arburst ), .m_axi_arlock  ( m_arlock  ),
    .m_axi_arcache ( m_arcache ), .m_axi_arprot  ( m_arprot  ), .m_axi_arqos   ( m_arqos   ),
    .m_axi_arvalid ( m_arvalid ), .m_axi_arready ( m_arready ),
    .m_axi_rid     ( m_rid     ), .m_axi_rdata   ( m_rdata   ), .m_axi_rresp   ( m_rresp   ),
    .m_axi_rlast   ( m_rlast   ), .m_axi_rvalid  ( m_rvalid  ), .m_axi_rready  ( m_rready  ),
    // APB4 (from apb4_pclk_to_clk, on clk_i)
    .paddr   ( apb_paddr[11:0] ),
    .pprot   ( apb_pprot   ),
    .psel    ( pcie_psel   ),
    .penable ( apb_penable ),
    .pwrite  ( apb_pwrite  ),
    .pwdata  ( apb_pwdata  ),
    .pstrb   ( apb_pstrb   ),
    .prdata  ( pcie_prdata  ),
    .pready  ( pcie_pready  ),
    .pslverr ( pcie_pslverr )
  );

  always_comb begin
    interrupts_o             = '0;
    interrupts_o[PcieIrqIdx] = pcie_irq;
    interrupts_o[DmaIrqIdx]  = dma_irq;
  end

  // Not used here: the reference clock and the GPIO inputs (kept so that the
  // ports match Croc's user_domain).
  logic unused;
  assign unused = ^{ref_clk_i, gpio_in_sync_i, cpu_awid, cpu_awsize, cpu_awburst, cpu_awlock,
                    cpu_awqos, dma_awid};

endmodule
