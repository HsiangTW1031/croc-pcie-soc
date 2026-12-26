// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// axi4_wr_mux -- two AXI4 managers' write channels onto one subordinate.
//
// Both have single-word beats (awsize = 2) and INCR bursts. The ID says who a
// transaction belongs to: manager i uses ID i on every one, and B goes back by it.
//
//   AW  round robin, one register stage: a waiting manager is served after at
//       most one transaction of the other
//   W   follows the order of the AWs, burst by burst; AXI4 has no write
//       interleaving
//   B   by ID, no register
//
// MaxTrans is how many bursts may have their AW taken and their last W beat
// still to come.
module axi4_wr_mux #(
  parameter int unsigned AxiIdWidth = 1,
  parameter int unsigned MaxTrans   = 4
) (
  input  logic                       clk_i,
  input  logic                       rst_ni,

  input  logic [1:0][31:0]           s_awaddr_i,
  input  logic [1:0][7:0]            s_awlen_i,
  input  logic [1:0][3:0]            s_awcache_i,
  input  logic [1:0][2:0]            s_awprot_i,
  input  logic [1:0]                 s_awvalid_i,
  output logic [1:0]                 s_awready_o,
  input  logic [1:0][31:0]           s_wdata_i,
  input  logic [1:0][3:0]            s_wstrb_i,
  input  logic [1:0]                 s_wlast_i,
  input  logic [1:0]                 s_wvalid_i,
  output logic [1:0]                 s_wready_o,
  output logic [1:0]                 s_bresp_o,
  output logic [1:0]                 s_bvalid_o,
  input  logic [1:0]                 s_bready_i,

  output logic [AxiIdWidth-1:0]      m_axi_awid,
  output logic [31:0]                m_axi_awaddr,
  output logic [7:0]                 m_axi_awlen,
  output logic [2:0]                 m_axi_awsize,
  output logic [1:0]                 m_axi_awburst,
  output logic                       m_axi_awlock,
  output logic [3:0]                 m_axi_awcache,
  output logic [2:0]                 m_axi_awprot,
  output logic [3:0]                 m_axi_awqos,
  output logic                       m_axi_awvalid,
  input  logic                       m_axi_awready,
  output logic [31:0]                m_axi_wdata,
  output logic [3:0]                 m_axi_wstrb,
  output logic                       m_axi_wlast,
  output logic                       m_axi_wvalid,
  input  logic                       m_axi_wready,
  input  logic [AxiIdWidth-1:0]      m_axi_bid,
  input  logic [1:0]                 m_axi_bresp,
  input  logic                       m_axi_bvalid,
  output logic                       m_axi_bready
);

  // ---- AW ----
  logic last_q;                        // manager served last
  logic sel, take, of_full;

  assign sel  = (&s_awvalid_i) ? !last_q : s_awvalid_i[1];
  assign take = (|s_awvalid_i) && (!m_axi_awvalid || m_axi_awready) && !of_full;
  assign s_awready_o = {take && sel, take && !sel};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      m_axi_awvalid <= 1'b0;
      m_axi_awid    <= '0;
      m_axi_awaddr  <= '0;
      m_axi_awlen   <= '0;
      m_axi_awcache <= '0;
      m_axi_awprot  <= '0;
      last_q        <= 1'b1;
    end else begin
      if (take) begin
        m_axi_awvalid <= 1'b1;
        m_axi_awid    <= AxiIdWidth'(sel);
        m_axi_awaddr  <= s_awaddr_i[sel];
        m_axi_awlen   <= s_awlen_i[sel];
        m_axi_awcache <= s_awcache_i[sel];
        m_axi_awprot  <= s_awprot_i[sel];
        last_q        <= sel;
      end else if (m_axi_awready) begin
        m_axi_awvalid <= 1'b0;
      end
    end
  end
  assign m_axi_awsize  = 3'd2;
  assign m_axi_awburst = 2'b01;
  assign m_axi_awlock  = 1'b0;
  assign m_axi_awqos   = 4'd0;

  // ---- W ----
  logic w_sel, of_empty, w_end;
  assign w_end = m_axi_wvalid && m_axi_wready && m_axi_wlast;

  oab_fifo #(
    .DEPTH ( MaxTrans ),
    .dtype ( logic    )
  ) i_order_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( take     ),
    .data_i  ( sel      ),
    .pop_i   ( w_end    ),
    .data_o  ( w_sel    ),
    .full_o  ( of_full  ),
    .empty_o ( of_empty ),
    .count_o (          )
  );

  assign m_axi_wvalid = !of_empty && s_wvalid_i[w_sel];
  assign m_axi_wdata  = s_wdata_i[w_sel];
  assign m_axi_wstrb  = s_wstrb_i[w_sel];
  assign m_axi_wlast  = s_wlast_i[w_sel];
  assign s_wready_o   = {!of_empty && w_sel && m_axi_wready, !of_empty && !w_sel && m_axi_wready};

  // ---- B ----
  logic b_sel;
  assign b_sel        = m_axi_bid[0];
  assign s_bvalid_o   = {m_axi_bvalid && b_sel, m_axi_bvalid && !b_sel};
  assign s_bresp_o    = m_axi_bresp;
  assign m_axi_bready = s_bready_i[b_sel];

`ifndef SYNTHESIS
`ifndef OAB_NO_ASSERT
  // From the ports only. passed[i]: bursts of the other manager taken while
  // manager i was waiting; open: AW taken, last W beat to come.
  logic [1:0][1:0] passed;
  int unsigned     open_bursts;
  logic [1:0]      aw_hs;
  assign aw_hs = s_awvalid_i & s_awready_o;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      passed      <= '0;
      open_bursts <= 0;
    end else begin
      for (int unsigned i = 0; i < 2; i++) begin
        if (!s_awvalid_i[i] || aw_hs[i])            passed[i] <= '0;
        else if (aw_hs[1-i] && passed[i] != 2'd3)   passed[i] <= passed[i] + 1'b1;
      end
      open_bursts <= open_bursts + 32'(|aw_hs) - 32'(m_axi_wvalid && m_axi_wready && m_axi_wlast);
    end
  end
  a_fair : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (passed[0] <= 2'd1) && (passed[1] <= 2'd1))
    else $error("axi4_wr_mux: one manager served twice while the other waits");
  a_one_aw : assert property (@(posedge clk_i) disable iff (!rst_ni)
    !(&aw_hs))
    else $error("axi4_wr_mux: both managers served at once");
  a_order_room : assert property (@(posedge clk_i) disable iff (!rst_ni)
    open_bursts <= MaxTrans)
    else $error("axi4_wr_mux: more than MaxTrans bursts open");
`endif
`endif
endmodule
