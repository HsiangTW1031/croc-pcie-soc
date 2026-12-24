// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// axi4_to_obi -- AXI4 subordinate port in, OBI manager port out.
//
// One AXI burst at a time, write or read; when both an AW and an AR wait,
// the direction alternates. Restriction that follows: once an AW is taken,
// no AR is taken until all its W beats have arrived, so a manager must be
// able to send the W data of an accepted AW without waiting for read data
// (the PCIe endpoint's M_AXI takes its write data from the received TLP).
// Each beat of the burst becomes one OBI transaction on the word that holds
// it:
//   burst   FIXED, INCR and WRAP (len 1, 3, 7, 15) are supported
//   size    1, 2 or 4 bytes (up to the bus width); a larger size is
//           answered with SLVERR without touching OBI
//   write   OBI be = wstrb (the AXI manager puts the strobes on the right
//           lanes); one B after the OBI response of the last beat, SLVERR
//           if any beat had OBI err
//   read    OBI be = the lanes of the beat's size container; rresp per beat,
//           SLVERR if that beat had OBI err
//   lock    exclusive accesses are not supported: they are done as normal
//           ones and answered OKAY (AXI4: OKAY to an exclusive = failed)
//
// OBI requests are pipelined, one beat per cycle, up to MaxTrans outstanding.
// They leave through a two-entry queue, and a beat is issued when the queue
// has room at the start of the cycle. gnt therefore only moves the queue: it
// comes from the arbiter of a crossbar, late in the cycle, and must not reach
// the address counter and the beat logic behind it. The OBI port has no
// rready (UseRReady = 0, as in Croc), so a read beat is issued only if the
// read data FIFO has room for its response -- the R channel can then stall
// without loss.
//
// Timing. wready comes from registers (a two-beat W FIFO); awready / arready
// are the arbitration of awvalid / arvalid in the idle state. The OBI
// a-channel comes from registers (stable until gnt, as OBI requires).
module axi4_to_obi #(
  parameter obi_pkg::obi_cfg_t ObiCfg     = obi_pkg::ObiDefaultConfig,
  parameter type               obi_req_t  = logic,
  parameter type               obi_rsp_t  = logic,
  parameter int unsigned       AxiIdWidth = 1,
  parameter int unsigned       MaxTrans   = 4   // outstanding OBI transactions, >= 1
) (
  input  logic                          clk_i,
  input  logic                          rst_ni,

  // AXI4 subordinate
  input  logic [AxiIdWidth-1:0]         s_axi_awid,
  input  logic [ObiCfg.AddrWidth-1:0]   s_axi_awaddr,
  input  logic [7:0]                    s_axi_awlen,
  input  logic [2:0]                    s_axi_awsize,
  input  logic [1:0]                    s_axi_awburst,
  input  logic                          s_axi_awlock,
  input  logic [3:0]                    s_axi_awcache,
  input  logic [2:0]                    s_axi_awprot,
  input  logic [3:0]                    s_axi_awqos,
  input  logic                          s_axi_awvalid,
  output logic                          s_axi_awready,
  input  logic [ObiCfg.DataWidth-1:0]   s_axi_wdata,
  input  logic [ObiCfg.DataWidth/8-1:0] s_axi_wstrb,
  input  logic                          s_axi_wlast,
  input  logic                          s_axi_wvalid,
  output logic                          s_axi_wready,
  output logic [AxiIdWidth-1:0]         s_axi_bid,
  output logic [1:0]                    s_axi_bresp,
  output logic                          s_axi_bvalid,
  input  logic                          s_axi_bready,
  input  logic [AxiIdWidth-1:0]         s_axi_arid,
  input  logic [ObiCfg.AddrWidth-1:0]   s_axi_araddr,
  input  logic [7:0]                    s_axi_arlen,
  input  logic [2:0]                    s_axi_arsize,
  input  logic [1:0]                    s_axi_arburst,
  input  logic                          s_axi_arlock,
  input  logic [3:0]                    s_axi_arcache,
  input  logic [2:0]                    s_axi_arprot,
  input  logic [3:0]                    s_axi_arqos,
  input  logic                          s_axi_arvalid,
  output logic                          s_axi_arready,
  output logic [AxiIdWidth-1:0]         s_axi_rid,
  output logic [ObiCfg.DataWidth-1:0]   s_axi_rdata,
  output logic [1:0]                    s_axi_rresp,
  output logic                          s_axi_rlast,
  output logic                          s_axi_rvalid,
  input  logic                          s_axi_rready,

  // OBI manager
  output obi_req_t                      obi_req_o,
  input  obi_rsp_t                      obi_rsp_i
);

  localparam int unsigned AW    = ObiCfg.AddrWidth;
  localparam int unsigned DW    = ObiCfg.DataWidth;
  localparam int unsigned NB    = DW / 8;
  localparam int unsigned LaneW = $clog2(NB);
  localparam int unsigned CntW  = $clog2(MaxTrans + 1);

  localparam logic [1:0] BurstFixed = 2'b00;
  localparam logic [1:0] BurstIncr  = 2'b01;
  localparam logic [1:0] BurstWrap  = 2'b10;
  localparam logic [1:0] RespOkay   = 2'b00;
  localparam logic [1:0] RespSlverr = 2'b10;

  // ---------------------------------------------------------------------------
  // Elaboration checks
  // ---------------------------------------------------------------------------
  if (ObiCfg.UseRReady) begin : g_chk_rready
    $fatal(1, "axi4_to_obi: OBI rready is not supported (ObiCfg.UseRReady must be 0)");
  end
  if (DW != 32 && DW != 64) begin : g_chk_dw
    $fatal(1, "axi4_to_obi: DataWidth must be 32 or 64 (%0d)", DW);
  end
  if (MaxTrans < 1) begin : g_chk_maxtrans
    $fatal(1, "axi4_to_obi: MaxTrans must be >= 1 (%0d)", MaxTrans);
  end

  // ---------------------------------------------------------------------------
  // Burst address helper (AXI4 A3.4.1)
  // ---------------------------------------------------------------------------
  function automatic logic [AW-1:0] next_addr(input logic [AW-1:0] addr,
                                               input logic [2:0]    size,
                                               input logic [7:0]    len,
                                               input logic [1:0]    burst);
    logic [AW-1:0] bytes, aligned, wrap_size, wrap_mask, incr;
    bytes   = AW'(1) << size;
    aligned = addr & ~(bytes - 1'b1);          // later beats are size-aligned
    incr    = aligned + bytes;
    case (burst)
      BurstFixed: return addr;
      BurstWrap: begin
        wrap_size = bytes * (AW'(len) + 1'b1);  // len + 1 is 2, 4, 8 or 16
        wrap_mask = wrap_size - 1'b1;
        return (addr & ~wrap_mask) | (incr & wrap_mask);
      end
      BurstIncr:  return incr;
      default:    return incr;                  // reserved 2'b11: as INCR
    endcase
  endfunction

  // Lanes of a beat's size container at addr (read byte enables).
  function automatic logic [NB-1:0] size_lanes(input logic [LaneW-1:0] lane,
                                               input logic [2:0]       size);
    logic [NB-1:0]    m;
    logic [LaneW-1:0] base;
    m    = NB'((1 << (1 << size)) - 1);
    base = lane & ~LaneW'((1 << size) - 1);
    return m << base;
  endfunction

  // ---------------------------------------------------------------------------
  // Burst state
  // ---------------------------------------------------------------------------
  typedef enum logic [1:0] { Idle, Write, Read, WrResp } state_e;
  state_e state_q;

  logic [AxiIdWidth-1:0] id_q;
  logic [AW-1:0]         addr_q;         // address of the next beat to issue
  logic [7:0]            len_q;
  logic [2:0]            size_q;
  logic [1:0]            burst_q;
  logic                  bad_q;          // size > bus width: SLVERR, no OBI
  logic [8:0]            issue_left_q;   // beats still to issue
  logic [8:0]            rsp_left_q;     // beats whose response is still due
  logic [8:0]            w_left_q;       // W beats still to accept
  logic                  wr_err_q;       // some write beat had OBI err
  logic                  prio_rd_q;      // next arbitration favours reads

  // AW / AR are accepted only in Idle. When both wait, the direction that
  // did not go last goes first. (ready depends on valid here, which AXI4
  // allows; valid never depends on ready.)
  logic aw_take, ar_take;
  always_comb begin
    aw_take = 1'b0;
    ar_take = 1'b0;
    if (state_q == Idle) begin
      if (s_axi_awvalid && s_axi_arvalid) begin
        ar_take =  prio_rd_q;
        aw_take = !prio_rd_q;
      end else begin
        aw_take = s_axi_awvalid;
        ar_take = s_axi_arvalid;
      end
    end
  end
  assign s_axi_awready = aw_take;
  assign s_axi_arready = ar_take;

  logic bad_size_aw, bad_size_ar;
  assign bad_size_aw = (s_axi_awsize > 3'(LaneW));
  assign bad_size_ar = (s_axi_arsize > 3'(LaneW));

  // ---------------------------------------------------------------------------
  // Write data FIFO (two beats: wready comes from a register and W can
  // stream one beat per cycle)
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [DW-1:0] data;
    logic [NB-1:0] strb;
  } wbeat_t;
  wbeat_t wf_in, wf_out;
  logic   wf_push, wf_pop, wf_full, wf_empty;

  assign s_axi_wready = (state_q == Write) && !wf_full && (w_left_q != '0);
  assign wf_push      = s_axi_wvalid && s_axi_wready;
  assign wf_in.data   = s_axi_wdata;
  assign wf_in.strb   = s_axi_wstrb;

  oab_fifo #(
    .DEPTH ( 2       ),
    .dtype ( wbeat_t )
  ) i_wdata_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( wf_push  ),
    .data_i  ( wf_in    ),
    .pop_i   ( wf_pop   ),
    .data_o  ( wf_out   ),
    .full_o  ( wf_full  ),
    .empty_o ( wf_empty ),
    .count_o (          )
  );

  // ---------------------------------------------------------------------------
  // Read data FIFO (R channel)
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [AxiIdWidth-1:0] id;
    logic [DW-1:0]         data;
    logic [1:0]            resp;
    logic                  last;
  } rbeat_t;
  rbeat_t rf_in, rf_out;
  logic   rf_push, rf_pop, rf_empty;
  logic [$clog2(MaxTrans+1)-1:0] rf_count;

  // ---------------------------------------------------------------------------
  // OBI request queue
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [AW-1:0] addr;
    logic          we;
    logic [NB-1:0] be;
    logic [DW-1:0] wdata;
  } req_t;
  req_t            rq_in, rq_out;
  logic            rq_full, rq_empty;
  logic [1:0]      rq_count;
  logic [CntW-1:0] obi_out_q;        // OBI requests granted, response not back

  logic obi_gnt, obi_rvalid;
  assign obi_gnt    = !rq_empty && obi_rsp_i.gnt;
  assign obi_rvalid = obi_rsp_i.rvalid;

  // In flight = in the request queue (granted this cycle or not) plus
  // granted and not yet answered. For reads also count the beats waiting in
  // the read data FIFO: OBI responses cannot be stalled, so a read is issued
  // only when its response is sure to find room.
  logic [CntW+1:0] wr_inflight, rd_reserved;
  assign wr_inflight = (CntW+2)'(obi_out_q) + (CntW+2)'(rq_count);
  assign rd_reserved = wr_inflight + (CntW+2)'(rf_count);

  logic issue_wr, issue_rd, issue;
  assign issue_wr = (state_q == Write) && !bad_q && !wf_empty && (issue_left_q != '0)
                 && !rq_full && (wr_inflight < (CntW+2)'(MaxTrans));
  assign issue_rd = (state_q == Read)  && !bad_q && (issue_left_q != '0)
                 && !rq_full && (rd_reserved < (CntW+2)'(MaxTrans));
  assign issue    = issue_wr || issue_rd;

  assign rq_in.addr  = {addr_q[AW-1:LaneW], {LaneW{1'b0}}};
  assign rq_in.we    = issue_wr;
  assign rq_in.be    = issue_wr ? wf_out.strb : size_lanes(addr_q[LaneW-1:0], size_q);
  assign rq_in.wdata = issue_wr ? wf_out.data : '0;

  oab_fifo #(
    .DEPTH ( 2     ),
    .dtype ( req_t )
  ) i_req_queue (
    .clk_i,
    .rst_ni,
    .push_i  ( issue    ),
    .data_i  ( rq_in    ),
    .pop_i   ( obi_gnt  ),
    .data_o  ( rq_out   ),
    .full_o  ( rq_full  ),
    .empty_o ( rq_empty ),
    .count_o ( rq_count )
  );

  // Bad-size bursts never reach OBI: write beats are dropped as they come,
  // read beats are pushed as SLVERR while the FIFO has room.
  logic bad_wr_drop, bad_rd_push;
  assign bad_wr_drop = (state_q == Write) && bad_q && !wf_empty;
  assign bad_rd_push = (state_q == Read)  && bad_q && (issue_left_q != '0)
                    && (rf_count < ($clog2(MaxTrans+1))'(MaxTrans));

  assign wf_pop = issue_wr || bad_wr_drop;

  // ---------------------------------------------------------------------------
  // Sequential logic
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= Idle;
      id_q         <= '0;
      addr_q       <= '0;
      len_q        <= '0;
      size_q       <= '0;
      burst_q      <= '0;
      bad_q        <= 1'b0;
      issue_left_q <= '0;
      rsp_left_q   <= '0;
      w_left_q     <= '0;
      wr_err_q     <= 1'b0;
      prio_rd_q    <= 1'b0;
      obi_out_q    <= '0;
    end else begin
      // ---- accept a burst ---------------------------------------------------
      if (aw_take) begin
        id_q         <= s_axi_awid;
        addr_q       <= s_axi_awaddr;
        len_q        <= s_axi_awlen;
        size_q       <= s_axi_awsize;
        burst_q      <= s_axi_awburst;
        bad_q        <= bad_size_aw;
        issue_left_q <= 9'(s_axi_awlen) + 9'd1;
        rsp_left_q   <= 9'(s_axi_awlen) + 9'd1;
        w_left_q     <= 9'(s_axi_awlen) + 9'd1;
        wr_err_q     <= 1'b0;
        prio_rd_q    <= 1'b1;
        state_q      <= Write;
      end
      if (ar_take) begin
        id_q         <= s_axi_arid;
        addr_q       <= s_axi_araddr;
        len_q        <= s_axi_arlen;
        size_q       <= s_axi_arsize;
        burst_q      <= s_axi_arburst;
        bad_q        <= bad_size_ar;
        issue_left_q <= 9'(s_axi_arlen) + 9'd1;
        rsp_left_q   <= 9'(s_axi_arlen) + 9'd1;
        prio_rd_q    <= 1'b0;
        state_q      <= Read;
      end

      if (wf_push) w_left_q <= w_left_q - 1'b1;

      // ---- beat put into the request queue --------------------------------
      if (issue) begin
        addr_q       <= next_addr(addr_q, size_q, len_q, burst_q);
        issue_left_q <= issue_left_q - 1'b1;
      end

      case ({obi_gnt, obi_rvalid})
        2'b10:   obi_out_q <= obi_out_q + 1'b1;
        2'b01:   obi_out_q <= obi_out_q - 1'b1;
        default: ;
      endcase

      // ---- beats completed --------------------------------------------------
      // A beat completes with its OBI response, or, in a bad-size burst, when
      // it is dropped (write) or pushed as SLVERR (read).
      if (bad_wr_drop || bad_rd_push) begin
        issue_left_q <= issue_left_q - 1'b1;
      end
      if ((obi_rvalid && !bad_q) || bad_wr_drop || bad_rd_push) begin
        rsp_left_q <= rsp_left_q - 1'b1;
        if (state_q == Write && (bad_wr_drop || obi_rsp_i.r.err)) wr_err_q <= 1'b1;
        if (rsp_left_q == 9'd1) state_q <= (state_q == Write) ? WrResp : Idle;
      end

      // ---- write response ---------------------------------------------------
      if (state_q == WrResp && s_axi_bready) begin
        state_q <= Idle;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // R channel
  // ---------------------------------------------------------------------------
  // Beats of a finished read burst may still drain while the next burst
  // runs, so the ID travels with each beat.
  assign rf_push    = (state_q == Read) && ((obi_rvalid && !bad_q) || bad_rd_push);
  assign rf_in.id   = id_q;
  assign rf_in.data = bad_q ? '0 : obi_rsp_i.r.rdata;
  assign rf_in.resp = (bad_q || obi_rsp_i.r.err) ? RespSlverr : RespOkay;
  assign rf_in.last = (rsp_left_q == 9'd1);
  assign rf_pop     = s_axi_rvalid && s_axi_rready;

  oab_fifo #(
    .DEPTH ( MaxTrans ),
    .dtype ( rbeat_t  )
  ) i_rdata_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( rf_push  ),
    .data_i  ( rf_in    ),
    .pop_i   ( rf_pop   ),
    .data_o  ( rf_out   ),
    .full_o  (          ),
    .empty_o ( rf_empty ),
    .count_o ( rf_count )
  );

  assign s_axi_rvalid = !rf_empty;
  assign s_axi_rid    = rf_out.id;
  assign s_axi_rdata  = rf_out.data;
  assign s_axi_rresp  = rf_out.resp;
  assign s_axi_rlast  = rf_out.last;

  // ---------------------------------------------------------------------------
  // B channel
  // ---------------------------------------------------------------------------
  assign s_axi_bvalid = (state_q == WrResp);
  assign s_axi_bid    = id_q;
  assign s_axi_bresp  = wr_err_q ? RespSlverr : RespOkay;

  // ---------------------------------------------------------------------------
  // OBI request
  // ---------------------------------------------------------------------------
  always_comb begin
    obi_req_o         = '0;
    obi_req_o.req     = !rq_empty;
    obi_req_o.a.addr  = rq_out.addr;
    obi_req_o.a.we    = rq_out.we;
    obi_req_o.a.be    = rq_out.be;
    obi_req_o.a.wdata = rq_out.wdata;
    obi_req_o.a.aid   = '0;
  end

  // Not used: exclusive access, cache, protection and QoS attributes.
  logic unused;
  assign unused = ^{s_axi_awlock, s_axi_awcache, s_axi_awprot, s_axi_awqos,
                    s_axi_arlock, s_axi_arcache, s_axi_arprot, s_axi_arqos,
                    s_axi_wlast, obi_rsp_i.r.rid};

  // ---------------------------------------------------------------------------
  // Assertions (simulation only)
  // ---------------------------------------------------------------------------
`ifndef SYNTHESIS
`ifndef OAB_NO_ASSERT
  // The manager sends exactly len + 1 W beats, wlast on the last one only.
  a_wlast : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (s_axi_wvalid && s_axi_wready) |-> (s_axi_wlast == (w_left_q == 9'd1)))
    else $error("axi4_to_obi: wlast does not match awlen");
  // OBI: a pending request stays stable until granted.
  a_obi_stable : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (obi_req_o.req && !obi_rsp_i.gnt) |=> (obi_req_o.req && $stable(obi_req_o.a)))
    else $error("axi4_to_obi: OBI request changed before gnt");
  // No OBI response without an outstanding request.
  a_obi_rsp : assert property (@(posedge clk_i) disable iff (!rst_ni)
    obi_rvalid |-> (obi_out_q != '0))
    else $error("axi4_to_obi: OBI rvalid without an outstanding request");
  // The read data FIFO never overflows (OBI responses cannot be stalled).
  a_rf_room : assert property (@(posedge clk_i) disable iff (!rst_ni)
    rf_push |-> (rf_count < ($clog2(MaxTrans+1))'(MaxTrans)))
    else $error("axi4_to_obi: read data FIFO overflow");
  // A write burst never completes before all its W beats were taken.
  a_w_done : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (state_q == WrResp) |-> (w_left_q == '0 && wf_empty))
    else $error("axi4_to_obi: write response before every W beat");
  // WRAP bursts must have len 1, 3, 7 or 15 and an aligned start (A3.4.1).
  a_wrap_len : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (aw_take && s_axi_awburst == BurstWrap) |->
      (s_axi_awlen inside {8'd1, 8'd3, 8'd7, 8'd15}) &&
      ((s_axi_awaddr & ((AW'(1) << s_axi_awsize) - 1'b1)) == '0))
    else $error("axi4_to_obi: illegal WRAP write burst");
  a_wrap_len_rd : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (ar_take && s_axi_arburst == BurstWrap) |->
      (s_axi_arlen inside {8'd1, 8'd3, 8'd7, 8'd15}) &&
      ((s_axi_araddr & ((AW'(1) << s_axi_arsize) - 1'b1)) == '0))
    else $error("axi4_to_obi: illegal WRAP read burst");
`endif
`endif
endmodule
