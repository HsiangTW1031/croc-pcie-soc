// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// axi4_to_obi -- AXI4 subordinate port in, OBI manager port out.
//
// Each beat of an AXI burst becomes one OBI transaction on the word that holds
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
//   AW FIFO --+                                    +-- B FIFO --> B
//   AR FIFO --+--> burst --> request queue --> OBI |
//   W  FIFO ------ (one beat per cycle)      rsp --+-- R FIFO --> R
//                    \--> in-flight queue ---------^
//
// Bursts go through a pipeline: the next one is loaded in the cycle the last
// beat of the current one leaves, and it does not wait for responses. A
// stream of single-beat writes or reads therefore moves one word per cycle,
// as fast as one long burst. The PCIe endpoint's M_AXI sends such streams.
//
// Order. Writes reach OBI in AW order and reads in AR order. When both a
// write and a read wait, the direction alternates; AXI gives no order between
// the two, and a B is sent only after OBI has answered the write. Once a
// write burst is loaded, no read is started until all its beats have left; no
// other burst is started either while a loaded write waits for room in the B
// FIFO or a loaded read for room in the R FIFO. So a manager must send its W
// data, take B and take R without waiting for the other direction. The PCIe
// endpoint does (W data from the received TLP, bready = 1, R waits for no write).
//
// At most MaxTrans beats are on their way (request queue plus OBI). OBI
// responses cannot be stalled (UseRReady = 0, as in Croc), so a beat is
// issued only if its response is sure to find room: beats in flight plus
// entries of the B FIFO (writes) or of the R FIFO (reads) stay within
// MaxTrans. With a subordinate that answers in the next cycle, MaxTrans = 4
// is what one word per cycle needs.
//
// Timing. Every ready and every OBI a-channel signal comes from registers.
// OBI requests leave through a two-entry queue, and a beat is issued when the
// queue has room at the start of the cycle: gnt, which comes from the arbiter
// of a crossbar late in the cycle, only moves the queue and does not reach
// the address counter and the beat logic behind it.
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
  // AW and AR FIFOs
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [AxiIdWidth-1:0] id;
    logic [AW-1:0]         addr;
    logic [7:0]            len;
    logic [2:0]            size;
    logic [1:0]            burst;
  } burst_t;
  burst_t awf_in, awf_out, arf_in, arf_out;
  logic   awf_full, awf_empty, awf_pop, arf_full, arf_empty, arf_pop;

  assign awf_in = '{id: s_axi_awid, addr: s_axi_awaddr, len: s_axi_awlen,
                    size: s_axi_awsize, burst: s_axi_awburst};
  assign arf_in = '{id: s_axi_arid, addr: s_axi_araddr, len: s_axi_arlen,
                    size: s_axi_arsize, burst: s_axi_arburst};
  assign s_axi_awready = !awf_full;
  assign s_axi_arready = !arf_full;

  oab_fifo #(
    .DEPTH ( 2       ),
    .dtype ( burst_t )
  ) i_aw_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( s_axi_awvalid && s_axi_awready ),
    .data_i  ( awf_in    ),
    .pop_i   ( awf_pop   ),
    .data_o  ( awf_out   ),
    .full_o  ( awf_full  ),
    .empty_o ( awf_empty ),
    .count_o (           )
  );

  oab_fifo #(
    .DEPTH ( 2       ),
    .dtype ( burst_t )
  ) i_ar_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( s_axi_arvalid && s_axi_arready ),
    .data_i  ( arf_in    ),
    .pop_i   ( arf_pop   ),
    .data_o  ( arf_out   ),
    .full_o  ( arf_full  ),
    .empty_o ( arf_empty ),
    .count_o (           )
  );

  // ---------------------------------------------------------------------------
  // Write data FIFO. W beats are taken as they come, also before their AW.
  // Four entries: a beat taken together with its AW waits here for two cycles
  // (AW FIFO, burst load), and with a full flag from registers a two-entry
  // FIFO would then stall every fourth cycle.
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [DW-1:0] data;
    logic [NB-1:0] strb;
    logic          last;       // for the assertion only
  } wbeat_t;
  wbeat_t wf_in, wf_out;
  logic   wf_pop, wf_full, wf_empty;

  assign s_axi_wready = !wf_full;
  assign wf_in        = '{data: s_axi_wdata, strb: s_axi_wstrb, last: s_axi_wlast};

  oab_fifo #(
    .DEPTH ( 4       ),
    .dtype ( wbeat_t )
  ) i_wdata_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( s_axi_wvalid && s_axi_wready ),
    .data_i  ( wf_in    ),
    .pop_i   ( wf_pop   ),
    .data_o  ( wf_out   ),
    .full_o  ( wf_full  ),
    .empty_o ( wf_empty ),
    .count_o (          )
  );

  // ---------------------------------------------------------------------------
  // Current burst
  // ---------------------------------------------------------------------------
  logic                  cur_v_q;
  logic                  cur_we_q;
  logic                  cur_bad_q;      // size > bus width: SLVERR, no OBI
  logic [AxiIdWidth-1:0] cur_id_q;
  logic [AW-1:0]         cur_addr_q;     // address of the next beat
  logic [7:0]            cur_len_q;
  logic [2:0]            cur_size_q;
  logic [1:0]            cur_burst_q;
  logic [7:0]            cur_left_q;     // beats after the next one
  logic                  prio_rd_q;      // next arbitration favours reads

  logic   beat;                          // the next beat leaves this cycle
  logic   beat_last;
  logic   load;
  burst_t load_burst;

  assign beat_last = (cur_left_q == '0);
  assign load      = !cur_v_q || (beat && beat_last);

  // When both directions wait, the one that did not go last goes first.
  assign arf_pop    = load && !arf_empty && (awf_empty ||  prio_rd_q);
  assign awf_pop    = load && !awf_empty && (arf_empty || !prio_rd_q);
  assign load_burst = arf_pop ? arf_out : awf_out;

  // ---------------------------------------------------------------------------
  // Queues of the beats issued and of the responses
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [AW-1:0] addr;
    logic          we;
    logic [NB-1:0] be;
    logic [DW-1:0] wdata;
  } req_t;
  typedef struct packed {
    logic                  we;
    logic [AxiIdWidth-1:0] id;
    logic                  last;
  } meta_t;
  typedef struct packed {
    logic [AxiIdWidth-1:0] id;
    logic                  err;
  } bresp_t;
  typedef struct packed {
    logic [AxiIdWidth-1:0] id;
    logic [DW-1:0]         data;
    logic                  err;
    logic                  last;
  } rbeat_t;

  req_t            rq_in, rq_out;        // OBI requests waiting for gnt
  logic            rq_full, rq_empty;
  logic [1:0]      rq_count;
  meta_t           cur_meta, mf_out;     // beats in flight: request queue + OBI
  logic            mf_empty;
  logic [CntW-1:0] mf_count;
  bresp_t          bf_in, bf_out;
  logic            bf_push, bf_empty;
  logic [CntW-1:0] bf_count;
  rbeat_t          rf_in, rf_out;
  logic            rf_push, rf_empty;
  logic [CntW-1:0] rf_count;

  logic obi_gnt, obi_rvalid;
  assign obi_gnt    = !rq_empty && obi_rsp_i.gnt;
  assign obi_rvalid = obi_rsp_i.rvalid;

  // ---------------------------------------------------------------------------
  // Issue a beat
  // ---------------------------------------------------------------------------
  // Room for the response: see the header.
  logic wr_room, rd_room;
  assign wr_room = ((CntW+1)'(mf_count) + (CntW+1)'(bf_count)) < (CntW+1)'(MaxTrans);
  assign rd_room = ((CntW+1)'(mf_count) + (CntW+1)'(rf_count)) < (CntW+1)'(MaxTrans);

  logic beat_ok, issue, bad_done;
  assign beat_ok  = cur_v_q && (cur_we_q ? (!wf_empty && wr_room) : rd_room);
  assign issue    = beat_ok && !cur_bad_q && !rq_full;
  // A beat that is too wide never reaches OBI. It completes at once, when no
  // beat is in flight: the responses stay in order, and no OBI response can
  // come in the same cycle.
  assign bad_done = beat_ok &&  cur_bad_q && mf_empty;
  assign beat     = issue || bad_done;
  assign wf_pop   = beat && cur_we_q;

  assign cur_meta    = '{we: cur_we_q, id: cur_id_q, last: beat_last};
  assign rq_in.addr  = {cur_addr_q[AW-1:LaneW], {LaneW{1'b0}}};
  assign rq_in.we    = cur_we_q;
  assign rq_in.be    = cur_we_q ? wf_out.strb : size_lanes(cur_addr_q[LaneW-1:0], cur_size_q);
  assign rq_in.wdata = cur_we_q ? wf_out.data : '0;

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

  oab_fifo #(
    .DEPTH ( MaxTrans ),
    .dtype ( meta_t   )
  ) i_inflight_queue (
    .clk_i,
    .rst_ni,
    .push_i  ( issue      ),
    .data_i  ( cur_meta   ),
    .pop_i   ( obi_rvalid ),
    .data_o  ( mf_out     ),
    .full_o  (            ),
    .empty_o ( mf_empty   ),
    .count_o ( mf_count   )
  );

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cur_v_q     <= 1'b0;
      cur_we_q    <= 1'b0;
      cur_bad_q   <= 1'b0;
      cur_id_q    <= '0;
      cur_addr_q  <= '0;
      cur_len_q   <= '0;
      cur_size_q  <= '0;
      cur_burst_q <= '0;
      cur_left_q  <= '0;
      prio_rd_q   <= 1'b0;
    end else if (load) begin
      cur_v_q <= awf_pop || arf_pop;
      if (awf_pop || arf_pop) begin
        cur_we_q    <= awf_pop;
        cur_bad_q   <= (load_burst.size > 3'(LaneW));
        cur_id_q    <= load_burst.id;
        cur_addr_q  <= load_burst.addr;
        cur_len_q   <= load_burst.len;
        cur_size_q  <= load_burst.size;
        cur_burst_q <= load_burst.burst;
        cur_left_q  <= load_burst.len;
        prio_rd_q   <= awf_pop;
      end
    end else if (beat) begin
      cur_addr_q <= next_addr(cur_addr_q, cur_size_q, cur_len_q, cur_burst_q);
      cur_left_q <= cur_left_q - 1'b1;
    end
  end

  // ---------------------------------------------------------------------------
  // A beat completes: with its OBI response, or at once if it is too wide
  // ---------------------------------------------------------------------------
  logic  done, done_err;
  meta_t done_meta;
  logic  wr_err_q;                       // an earlier beat of this write failed

  assign done      = obi_rvalid || bad_done;
  assign done_meta = bad_done ? cur_meta : mf_out;
  assign done_err  = bad_done || obi_rsp_i.r.err;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wr_err_q <= 1'b0;
    end else if (done && done_meta.we) begin
      wr_err_q <= !done_meta.last && (wr_err_q || done_err);
    end
  end

  assign bf_push = done && done_meta.we && done_meta.last;
  assign bf_in   = '{id: done_meta.id, err: wr_err_q || done_err};
  assign rf_push = done && !done_meta.we;
  assign rf_in   = '{id: done_meta.id, data: bad_done ? '0 : obi_rsp_i.r.rdata,
                     err: done_err, last: done_meta.last};

  // ---------------------------------------------------------------------------
  // B and R channels
  // ---------------------------------------------------------------------------
  oab_fifo #(
    .DEPTH ( MaxTrans ),
    .dtype ( bresp_t  )
  ) i_bresp_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( bf_push  ),
    .data_i  ( bf_in    ),
    .pop_i   ( s_axi_bvalid && s_axi_bready ),
    .data_o  ( bf_out   ),
    .full_o  (          ),
    .empty_o ( bf_empty ),
    .count_o ( bf_count )
  );

  oab_fifo #(
    .DEPTH ( MaxTrans ),
    .dtype ( rbeat_t  )
  ) i_rdata_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( rf_push  ),
    .data_i  ( rf_in    ),
    .pop_i   ( s_axi_rvalid && s_axi_rready ),
    .data_o  ( rf_out   ),
    .full_o  (          ),
    .empty_o ( rf_empty ),
    .count_o ( rf_count )
  );

  assign s_axi_bvalid = !bf_empty;
  assign s_axi_bid    = bf_out.id;
  assign s_axi_bresp  = bf_out.err ? RespSlverr : RespOkay;

  assign s_axi_rvalid = !rf_empty;
  assign s_axi_rid    = rf_out.id;
  assign s_axi_rdata  = rf_out.data;
  assign s_axi_rresp  = rf_out.err ? RespSlverr : RespOkay;
  assign s_axi_rlast  = rf_out.last;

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
                    wf_out.last, rq_count, obi_rsp_i.r.rid};

  // ---------------------------------------------------------------------------
  // Assertions (simulation only)
  // ---------------------------------------------------------------------------
`ifndef SYNTHESIS
`ifndef OAB_NO_ASSERT
  // The manager sends exactly len + 1 W beats, wlast on the last one only.
  a_wlast : assert property (@(posedge clk_i) disable iff (!rst_ni)
    wf_pop |-> (wf_out.last == beat_last))
    else $error("axi4_to_obi: wlast does not match awlen");
  // OBI: a pending request stays stable until granted.
  a_obi_stable : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (obi_req_o.req && !obi_rsp_i.gnt) |=> (obi_req_o.req && $stable(obi_req_o.a)))
    else $error("axi4_to_obi: OBI request changed before gnt");
  // No OBI response without a granted request.
  a_obi_rsp : assert property (@(posedge clk_i) disable iff (!rst_ni)
    obi_rvalid |-> (mf_count > CntW'(rq_count)))
    else $error("axi4_to_obi: OBI rvalid without an outstanding request");
  // Responses always find room (OBI responses cannot be stalled).
  a_rf_room : assert property (@(posedge clk_i) disable iff (!rst_ni)
    rf_push |-> (rf_count < CntW'(MaxTrans)))
    else $error("axi4_to_obi: read data FIFO overflow");
  a_bf_room : assert property (@(posedge clk_i) disable iff (!rst_ni)
    bf_push |-> (bf_count < CntW'(MaxTrans)))
    else $error("axi4_to_obi: write response FIFO overflow");
  a_mf_room : assert property (@(posedge clk_i) disable iff (!rst_ni)
    issue |-> (mf_count < CntW'(MaxTrans)))
    else $error("axi4_to_obi: in-flight queue overflow");
  // When both directions wait, they alternate: none is starved.
  a_alternate : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (load && !awf_empty && !arf_empty) |-> (cur_we_q ? arf_pop : awf_pop))
    else $error("axi4_to_obi: same direction twice while the other one waits");
  // One beat completes per cycle, whatever its kind.
  a_one_done : assert property (@(posedge clk_i) disable iff (!rst_ni)
    !(bad_done && obi_rvalid))
    else $error("axi4_to_obi: OBI response while a too wide beat completes");
  // WRAP bursts must have len 1, 3, 7 or 15 and an aligned start (A3.4.1).
  a_wrap_len : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (s_axi_awvalid && s_axi_awready && s_axi_awburst == BurstWrap) |->
      (s_axi_awlen inside {8'd1, 8'd3, 8'd7, 8'd15}) &&
      ((s_axi_awaddr & ((AW'(1) << s_axi_awsize) - 1'b1)) == '0))
    else $error("axi4_to_obi: illegal WRAP write burst");
  a_wrap_len_rd : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (s_axi_arvalid && s_axi_arready && s_axi_arburst == BurstWrap) |->
      (s_axi_arlen inside {8'd1, 8'd3, 8'd7, 8'd15}) &&
      ((s_axi_araddr & ((AW'(1) << s_axi_arsize) - 1'b1)) == '0))
    else $error("axi4_to_obi: illegal WRAP read burst");
`endif
`endif
endmodule
