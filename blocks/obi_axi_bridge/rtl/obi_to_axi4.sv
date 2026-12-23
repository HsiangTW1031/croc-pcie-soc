// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// obi_to_axi4 -- OBI subordinate port in, AXI4 manager port out.
//
// Each OBI transaction becomes one single-beat AXI4 transaction:
//   write: AW (len 0, size DataWidth/8, INCR, word address) + one W beat
//          with wstrb = be
//   read : AR (len 0, INCR). A read whose be is one naturally aligned byte,
//          half-word (or, at 64 bit, word) is a narrow transfer of that size
//          at that address (AXI4 A3.4.1), so it touches only those bytes: a
//          byte load from a device behind the bridge does not read the other
//          bytes of the word (PCIe: First DW BE = be). Any other be reads the
//          whole bus word. Read data is on the byte lanes of its address, as
//          OBI expects.
//
// Ordering. OBI answers in request order. AXI4 orders reads among themselves
// and writes among themselves (same ID), but not a read against a write. So
// the bridge keeps up to MaxTrans transactions outstanding *of one
// direction*; a request of the other direction waits until every response
// is back. The OBI ID of each accepted request goes into an order FIFO and
// comes back on the response.
//
// Responses. OBI here has no rready (UseRReady = 0, as in Croc): the
// manager takes every response. So bready and rready are always 1 and each
// B or R beat becomes one registered OBI response, err = resp[1] (SLVERR or
// DECERR).
//
// Timing. gnt does not depend on req (no combinational loop through an
// upstream arbiter): it is high when the AXI address/data registers are
// empty, the outstanding counter is below MaxTrans and, with transactions
// outstanding, the request has their direction (a.we). A transaction
// therefore takes at least two cycles on the OBI side (accept, then
// hand-shake on AXI) -- fine for the PCIe outbound path this bridge feeds,
// which takes hundreds of cycles per read anyway.
module obi_to_axi4 #(
  parameter obi_pkg::obi_cfg_t ObiCfg     = obi_pkg::ObiDefaultConfig,
  parameter type               obi_req_t  = logic,
  parameter type               obi_rsp_t  = logic,
  parameter int unsigned       AxiIdWidth = 1,
  parameter logic [AxiIdWidth-1:0] AxiId  = '0,      // ID of every AXI transaction
  parameter logic [3:0]        AxiCache   = 4'b0000, // Device non-bufferable
  parameter logic [2:0]        AxiProt    = 3'b010,  // unprivileged, non-secure, data
  parameter int unsigned       MaxTrans   = 4        // outstanding transactions, >= 1
) (
  input  logic                         clk_i,
  input  logic                         rst_ni,

  // OBI subordinate
  input  obi_req_t                     obi_req_i,
  output obi_rsp_t                     obi_rsp_o,

  // AXI4 manager
  output logic [AxiIdWidth-1:0]        m_axi_awid,
  output logic [ObiCfg.AddrWidth-1:0]  m_axi_awaddr,
  output logic [7:0]                   m_axi_awlen,
  output logic [2:0]                   m_axi_awsize,
  output logic [1:0]                   m_axi_awburst,
  output logic                         m_axi_awlock,
  output logic [3:0]                   m_axi_awcache,
  output logic [2:0]                   m_axi_awprot,
  output logic [3:0]                   m_axi_awqos,
  output logic                         m_axi_awvalid,
  input  logic                         m_axi_awready,
  output logic [ObiCfg.DataWidth-1:0]  m_axi_wdata,
  output logic [ObiCfg.DataWidth/8-1:0] m_axi_wstrb,
  output logic                         m_axi_wlast,
  output logic                         m_axi_wvalid,
  input  logic                         m_axi_wready,
  input  logic [AxiIdWidth-1:0]        m_axi_bid,
  input  logic [1:0]                   m_axi_bresp,
  input  logic                         m_axi_bvalid,
  output logic                         m_axi_bready,
  output logic [AxiIdWidth-1:0]        m_axi_arid,
  output logic [ObiCfg.AddrWidth-1:0]  m_axi_araddr,
  output logic [7:0]                   m_axi_arlen,
  output logic [2:0]                   m_axi_arsize,
  output logic [1:0]                   m_axi_arburst,
  output logic                         m_axi_arlock,
  output logic [3:0]                   m_axi_arcache,
  output logic [2:0]                   m_axi_arprot,
  output logic [3:0]                   m_axi_arqos,
  output logic                         m_axi_arvalid,
  input  logic                         m_axi_arready,
  input  logic [AxiIdWidth-1:0]        m_axi_rid,
  input  logic [ObiCfg.DataWidth-1:0]  m_axi_rdata,
  input  logic [1:0]                   m_axi_rresp,
  input  logic                         m_axi_rlast,
  input  logic                         m_axi_rvalid,
  output logic                         m_axi_rready
);

  localparam int unsigned AW     = ObiCfg.AddrWidth;
  localparam int unsigned DW     = ObiCfg.DataWidth;
  localparam int unsigned IdW    = ObiCfg.IdWidth;
  localparam int unsigned LaneW  = $clog2(DW / 8);
  localparam int unsigned CntW   = $clog2(MaxTrans + 1);

  // ---------------------------------------------------------------------------
  // Elaboration checks
  // ---------------------------------------------------------------------------
  if (ObiCfg.UseRReady) begin : g_chk_rready
    $fatal(1, "obi_to_axi4: OBI rready is not supported (ObiCfg.UseRReady must be 0)");
  end
  if (DW != 32 && DW != 64) begin : g_chk_dw
    $fatal(1, "obi_to_axi4: DataWidth must be 32 or 64 (%0d)", DW);
  end
  if (MaxTrans < 1) begin : g_chk_maxtrans
    $fatal(1, "obi_to_axi4: MaxTrans must be >= 1 (%0d)", MaxTrans);
  end

  // ---------------------------------------------------------------------------
  // Outstanding transactions
  // ---------------------------------------------------------------------------
  logic [CntW-1:0] out_cnt_q;   // accepted, response not yet returned
  logic            out_we_q;    // direction of the outstanding transactions

  logic aw_v_q, w_v_q, ar_v_q;  // AXI channel registers hold a request
  logic slot_free;
  logic gnt;                    // OBI gnt (does not depend on req)
  logic accept;                 // OBI request granted this cycle
  logic rsp_fire;               // a B or R beat comes back this cycle

  assign slot_free = !aw_v_q && !w_v_q && !ar_v_q;
  assign gnt       = slot_free
                  && (out_cnt_q != CntW'(MaxTrans))
                  && (out_cnt_q == '0 || out_we_q == obi_req_i.a.we);
  assign accept    = obi_req_i.req && gnt;

  // B and R cannot both be valid at once on a correct subordinate (only one
  // direction is ever outstanding); an assertion below checks it.
  assign rsp_fire = (m_axi_bvalid && out_we_q) || (m_axi_rvalid && !out_we_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      out_cnt_q <= '0;
      out_we_q  <= 1'b0;
    end else begin
      case ({accept, rsp_fire})
        2'b10:   out_cnt_q <= out_cnt_q + 1'b1;
        2'b01:   out_cnt_q <= out_cnt_q - 1'b1;
        default: ;
      endcase
      if (accept) out_we_q <= obi_req_i.a.we;
    end
  end

  // ---------------------------------------------------------------------------
  // AXI address / data channel registers
  // ---------------------------------------------------------------------------
  logic [AW-1:0]   addr_q;
  logic [2:0]      arsize_q;
  logic [DW-1:0]   wdata_q;
  logic [DW/8-1:0] wstrb_q;

  // Narrow read: {size, lane offset} of a be that is one naturally aligned
  // 2**size-byte unit, else {LaneW, 0} (whole word).
  function automatic logic [2+LaneW:0] rd_footprint(input logic [DW/8-1:0] be);
    rd_footprint = {3'(LaneW), LaneW'(0)};
    for (int sz = LaneW - 1; sz >= 0; sz--) begin
      for (int off = 0; off < DW / 8; off += (1 << sz)) begin
        if (be == ((DW/8)'((1 << (1 << sz)) - 1) << off))
          rd_footprint = {3'(sz), LaneW'(off)};
      end
    end
  endfunction

  logic [2:0]       rd_size;
  logic [LaneW-1:0] rd_off;
  assign {rd_size, rd_off} = rd_footprint(obi_req_i.a.be);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      aw_v_q  <= 1'b0;
      w_v_q   <= 1'b0;
      ar_v_q  <= 1'b0;
      addr_q  <= '0;
      arsize_q <= 3'(LaneW);
      wdata_q <= '0;
      wstrb_q <= '0;
    end else begin
      if (accept) begin
        addr_q  <= {obi_req_i.a.addr[AW-1:LaneW],
                    obi_req_i.a.we ? LaneW'(0) : rd_off};
        arsize_q <= obi_req_i.a.we ? 3'(LaneW) : rd_size;
        wdata_q <= obi_req_i.a.wdata;
        wstrb_q <= obi_req_i.a.be;
        aw_v_q  <=  obi_req_i.a.we;
        w_v_q   <=  obi_req_i.a.we;
        ar_v_q  <= !obi_req_i.a.we;
      end else begin
        if (m_axi_awready) aw_v_q <= 1'b0;
        if (m_axi_wready)  w_v_q  <= 1'b0;
        if (m_axi_arready) ar_v_q <= 1'b0;
      end
    end
  end

  assign m_axi_awid    = AxiId;
  assign m_axi_awaddr  = addr_q;
  assign m_axi_awlen   = 8'd0;
  assign m_axi_awsize  = 3'(LaneW);
  assign m_axi_awburst = 2'b01;          // INCR
  assign m_axi_awlock  = 1'b0;
  assign m_axi_awcache = AxiCache;
  assign m_axi_awprot  = AxiProt;
  assign m_axi_awqos   = 4'd0;
  assign m_axi_awvalid = aw_v_q;

  assign m_axi_wdata   = wdata_q;
  assign m_axi_wstrb   = wstrb_q;
  assign m_axi_wlast   = 1'b1;
  assign m_axi_wvalid  = w_v_q;

  assign m_axi_arid    = AxiId;
  assign m_axi_araddr  = addr_q;
  assign m_axi_arlen   = 8'd0;
  assign m_axi_arsize  = arsize_q;
  assign m_axi_arburst = 2'b01;          // INCR
  assign m_axi_arlock  = 1'b0;
  assign m_axi_arcache = AxiCache;
  assign m_axi_arprot  = AxiProt;
  assign m_axi_arqos   = 4'd0;
  assign m_axi_arvalid = ar_v_q;

  assign m_axi_bready  = 1'b1;
  assign m_axi_rready  = 1'b1;

  // ---------------------------------------------------------------------------
  // Order FIFO: OBI ID of each accepted request, popped by its response
  // ---------------------------------------------------------------------------
  logic [IdW-1:0] rsp_id;
  logic           ord_empty;

  oab_fifo #(
    .DEPTH ( MaxTrans        ),
    .dtype ( logic [IdW-1:0] )
  ) i_order_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( accept            ),
    .data_i  ( obi_req_i.a.aid   ),
    .pop_i   ( rsp_fire          ),
    .data_o  ( rsp_id            ),
    .full_o  (                   ),
    .empty_o ( ord_empty         ),
    .count_o (                   )
  );

  // ---------------------------------------------------------------------------
  // OBI response register
  // ---------------------------------------------------------------------------
  logic           rvalid_q;
  logic [DW-1:0]  rdata_q;
  logic [IdW-1:0] rid_q;
  logic           err_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rvalid_q <= 1'b0;
      rdata_q  <= '0;
      rid_q    <= '0;
      err_q    <= 1'b0;
    end else begin
      rvalid_q <= rsp_fire;
      if (rsp_fire) begin
        rid_q   <= rsp_id;
        rdata_q <= out_we_q ? '0 : m_axi_rdata;
        err_q   <= out_we_q ? m_axi_bresp[1] : m_axi_rresp[1];
      end
    end
  end

  always_comb begin
    obi_rsp_o              = '0;
    obi_rsp_o.gnt          = gnt;
    obi_rsp_o.rvalid       = rvalid_q;
    obi_rsp_o.r.rdata      = rdata_q;
    obi_rsp_o.r.rid        = rid_q;
    obi_rsp_o.r.err        = err_q;
  end

  // Not used: the low bit of the AXI responses (OKAY / EXOKAY and SLVERR /
  // DECERR are not told apart) and the optional OBI request fields.
  logic unused;
  assign unused = ^{m_axi_bresp[0], m_axi_rresp[0], obi_req_i.a.a_optional};

  // ---------------------------------------------------------------------------
  // Assertions (simulation only)
  // ---------------------------------------------------------------------------
`ifndef SYNTHESIS
`ifndef OAB_NO_ASSERT
  // A response never comes without an outstanding request of its direction.
  a_b_expected : assert property (@(posedge clk_i) disable iff (!rst_ni)
    m_axi_bvalid |-> (out_cnt_q != '0 && out_we_q && !ord_empty))
    else $error("obi_to_axi4: B without an outstanding write");
  a_r_expected : assert property (@(posedge clk_i) disable iff (!rst_ni)
    m_axi_rvalid |-> (out_cnt_q != '0 && !out_we_q && !ord_empty))
    else $error("obi_to_axi4: R without an outstanding read");
  // Single-beat reads only: every R beat is the last one.
  a_rlast : assert property (@(posedge clk_i) disable iff (!rst_ni)
    m_axi_rvalid |-> m_axi_rlast)
    else $error("obi_to_axi4: R beat without rlast on a single-beat read");
  // The ID comes back unchanged.
  a_bid : assert property (@(posedge clk_i) disable iff (!rst_ni)
    m_axi_bvalid |-> (m_axi_bid == AxiId))
    else $error("obi_to_axi4: bid differs from awid");
  a_rid : assert property (@(posedge clk_i) disable iff (!rst_ni)
    m_axi_rvalid |-> (m_axi_rid == AxiId))
    else $error("obi_to_axi4: rid differs from arid");
`endif
`endif
endmodule
