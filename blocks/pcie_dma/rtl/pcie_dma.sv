// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_dma -- one-channel DMA engine: reads the SoC's memory over OBI, writes
// it as AXI4 bursts to the PCIe endpoint, which makes one TLP of each burst.
//
//   APB4 --> registers --> start, addresses, length
//
//   read side   address counter -> request queue -> OBI -> data FIFO
//   write side  burst planner -> AW register -> AXI AW
//                     \-> burst queue -> W register  -> AXI W
//                                     \-> B queue  <-- AXI B
//
// Bursts. A burst never crosses a BurstBytes boundary of the destination. With
// BurstBytes = 128, the endpoint's max payload size, each burst is one TLP and
// none crosses 4 KB. Only the first and the last burst can be shorter.
//
// Order. All writes have one ID and leave in address order. DONE is set after
// the B of the last burst. The endpoint answers in AW order, when it has
// handed the burst to the Transaction Layer, and posted TLPs stay in order. So a
// flag that the CPU writes to the host after DONE arrives after the data.
// This holds while the link stays up. A link that goes down takes the TLPs with it
// that wait in the endpoint for credits, up to 4 (2 full ones), although their B was
// OKAY. To be sure, software reads a word from the host after DONE (a read does not
// pass them), then looks at INT_STATUS.LINK_DOWN; if set, BYTES_DONE does not count.
//
// Errors. The first one ends the transfer; the code stays in STATUS.
//   ErrCfg    SRC, DST or LEN not a multiple of 4, LEN 0, or the source not
//             inside [SrcBase, SrcEnd). Nothing is moved.
//   ErrRead   OBI error. The word and all that follow are not written.
//   ErrWrite  B with SLVERR or DECERR (OB_EN 0, no ATU window, link down, no BME).
//   ErrAbort  CTRL.ABORT came before the last word had left.
// After an error no new burst is started. AXI wants every beat of a burst that
// has been started, so the rest of it is sent with wstrb = 0: the endpoint
// sends no such word to the host.
//
// The source window is checked here and not left to software for a reason: a
// read from the PCIe outbound window waits for a completion, and that may be
// stuck behind a posted write of the host that waits for the same OBI port.
//
// Timing. Every OBI and AXI output comes from registers or from a small FIFO;
// gnt moves only the request queue.
module pcie_dma
  import pcie_dma_pkg::*;
#(
  parameter obi_pkg::obi_cfg_t     ObiCfg     = obi_pkg::ObiDefaultConfig,
  parameter type                   obi_req_t  = logic,
  parameter type                   obi_rsp_t  = logic,
  parameter int unsigned           AxiIdWidth = 1,
  parameter logic [AxiIdWidth-1:0] AxiId      = '0,
  parameter int unsigned           BurstBytes = 128,           // power of two, 8 .. 1024
  parameter int unsigned           MaxBursts  = 4,             // bursts without a B
  parameter int unsigned           FifoDepth  = 8,             // words read ahead
  parameter logic [31:0]           SrcBase    = 32'h1000_0000, // memory the DMA may read
  parameter logic [31:0]           SrcEnd     = 32'h1000_2000  // first address after it
) (
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // APB4 subordinate (registers)
  input  logic [11:0]           paddr_i,
  input  logic                  psel_i,
  input  logic                  penable_i,
  input  logic                  pwrite_i,
  input  logic [31:0]           pwdata_i,
  input  logic [3:0]            pstrb_i,
  output logic                  pready_o,
  output logic [31:0]           prdata_o,
  output logic                  pslverr_o,

  // OBI manager (reads only)
  output obi_req_t              obi_req_o,
  input  obi_rsp_t              obi_rsp_i,

  // AXI4 manager, write channels only
  output logic [AxiIdWidth-1:0] m_axi_awid,
  output logic [31:0]           m_axi_awaddr,
  output logic [7:0]            m_axi_awlen,
  output logic                  m_axi_awvalid,
  input  logic                  m_axi_awready,
  output logic [31:0]           m_axi_wdata,
  output logic [3:0]            m_axi_wstrb,
  output logic                  m_axi_wlast,
  output logic                  m_axi_wvalid,
  input  logic                  m_axi_wready,
  input  logic [AxiIdWidth-1:0] m_axi_bid,
  input  logic [1:0]            m_axi_bresp,
  input  logic                  m_axi_bvalid,
  output logic                  m_axi_bready,

  output logic                  irq_o
);

  localparam int unsigned BurstW = $clog2(BurstBytes / 4);        // word index in a burst
  localparam int unsigned WordW  = $clog2((SrcEnd - SrcBase) / 4 + 1);
  localparam int unsigned OutW   = $clog2(MaxBursts + 1);
  localparam int unsigned FfW    = $clog2(FifoDepth + 1);

  if (ObiCfg.UseRReady || ObiCfg.AddrWidth != 32 || ObiCfg.DataWidth != 32) begin : g_chk_obi
    $fatal(1, "pcie_dma: OBI must have 32-bit address and data and no rready");
  end
  if (BurstBytes != (32'd1 << $clog2(BurstBytes)) || BurstBytes < 8 || BurstBytes > 1024) begin : g_chk_burst
    $fatal(1, "pcie_dma: BurstBytes must be a power of two from 8 to 1024 (%0d)", BurstBytes);
  end
  if (SrcEnd <= SrcBase || SrcEnd - SrcBase < BurstBytes) begin : g_chk_src
    $fatal(1, "pcie_dma: the source window must hold at least one burst");
  end
  if (MaxBursts < 1 || FifoDepth < 1) begin : g_chk_depth
    $fatal(1, "pcie_dma: MaxBursts and FifoDepth must be >= 1");
  end

  // ---------------------------------------------------------------------------
  // Registers and control
  // ---------------------------------------------------------------------------
  typedef enum logic [1:0] { StIdle, StCheck, StRun } state_e;
  state_e      state_q;
  logic        start, abort, busy, xfer_end;
  logic [31:0] src, dst, len;
  err_code_e   err_q;
  logic [WordW-1:0] done_words_q;      // words of the bursts confirmed so far

  assign busy = (state_q != StIdle);

  pcie_dma_regs i_regs (
    .clk_i,
    .rst_ni,
    .paddr_i,
    .psel_i,
    .penable_i,
    .pwrite_i,
    .pwdata_i,
    .pstrb_i,
    .pready_o,
    .prdata_o,
    .pslverr_o,
    .start_o      ( start    ),
    .abort_o      ( abort    ),
    .src_o        ( src      ),
    .dst_o        ( dst      ),
    .len_o        ( len      ),
    .busy_i       ( busy     ),
    .end_i        ( xfer_end ),
    .err_code_i   ( err_q    ),
    .bytes_done_i ( 32'({done_words_q, 2'b00}) ),
    .irq_o
  );

  // StCheck: the registers are stable while busy
  logic [32:0] src_end;
  logic        cfg_ok;
  assign src_end = {1'b0, src} + {1'b0, len};
  assign cfg_ok  = (src[1:0] == 2'b00) && (dst[1:0] == 2'b00) && (len[1:0] == 2'b00) &&
                   (len != '0) && (src >= SrcBase) && (src_end <= {1'b0, SrcEnd});

  logic stop;                          // an error was seen: finish what was started
  assign stop = (err_q != ErrNone);

  // ---------------------------------------------------------------------------
  // Read side
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [31:0] data;
    logic        err;
  } word_t;

  logic [31:2]      rd_addr_q;         // next word to read
  logic [WordW-1:0] rd_left_q;         // words still to request
  logic             rq_push, rq_full, rq_empty, obi_gnt;
  logic [31:2]      rq_addr;
  logic [FfW-1:0]   rd_out_q;          // requested, not answered: queue + OBI
  word_t            df_in, df_out;
  logic             df_pop, df_empty;
  logic [FfW-1:0]   df_count;

  // Responses cannot be stalled: a word is requested only if its place in the
  // data FIFO is free.
  assign rq_push = (state_q == StRun) && !stop && (rd_left_q != '0) && !rq_full &&
                   (((FfW+1)'(rd_out_q) + (FfW+1)'(df_count)) < (FfW+1)'(FifoDepth));
  assign obi_gnt = !rq_empty && obi_rsp_i.gnt;

  oab_fifo #(
    .DEPTH ( 2              ),
    .dtype ( logic [31:2]   )
  ) i_req_queue (
    .clk_i,
    .rst_ni,
    .push_i  ( rq_push   ),
    .data_i  ( rd_addr_q ),
    .pop_i   ( obi_gnt   ),
    .data_o  ( rq_addr   ),
    .full_o  ( rq_full   ),
    .empty_o ( rq_empty  ),
    .count_o (           )
  );

  always_comb begin
    obi_req_o         = '0;
    obi_req_o.req     = !rq_empty;
    obi_req_o.a.addr  = {rq_addr, 2'b00};
    obi_req_o.a.we    = 1'b0;
    obi_req_o.a.be    = '1;
  end

  assign df_in = '{data: obi_rsp_i.r.rdata, err: obi_rsp_i.r.err};

  oab_fifo #(
    .DEPTH ( FifoDepth ),
    .dtype ( word_t    )
  ) i_data_fifo (
    .clk_i,
    .rst_ni,
    .push_i  ( obi_rsp_i.rvalid ),
    .data_i  ( df_in    ),
    .pop_i   ( df_pop   ),
    .data_o  ( df_out   ),
    .full_o  (          ),
    .empty_o ( df_empty ),
    .count_o ( df_count )
  );

  // ---------------------------------------------------------------------------
  // Burst planner and AW
  // ---------------------------------------------------------------------------
  logic [31:2]      wr_addr_q;         // start of the next burst
  logic [WordW-1:0] wr_left_q;         // words not yet in a burst
  logic [BurstW:0]  to_bound, plan_n;  // words: to the boundary, of the next burst
  logic             plan;
  logic [OutW-1:0]  out_q;             // bursts planned, B not yet here
  logic             b_fire;

  assign to_bound = (BurstW+1)'(BurstBytes / 4) - {1'b0, wr_addr_q[2 +: BurstW]};
  assign plan_n   = (wr_left_q < WordW'(to_bound)) ? (BurstW+1)'(wr_left_q) : to_bound;
  assign plan     = (state_q == StRun) && !stop && (wr_left_q != '0) &&
                    (!m_axi_awvalid || m_axi_awready) && (out_q != OutW'(MaxBursts));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      m_axi_awvalid <= 1'b0;
      m_axi_awaddr  <= '0;
      m_axi_awlen   <= '0;
    end else if (plan) begin
      m_axi_awvalid <= 1'b1;
      m_axi_awaddr  <= {wr_addr_q, 2'b00};
      m_axi_awlen   <= 8'(plan_n - 1'b1);
    end else if (m_axi_awready) begin
      m_axi_awvalid <= 1'b0;
    end
  end
  assign m_axi_awid = AxiId;

  // ---------------------------------------------------------------------------
  // W
  // ---------------------------------------------------------------------------
  logic [BurstW:0] wq_n;               // words of the burst being sent
  logic            wq_empty, wq_pop;
  logic [OutW-1:0] wq_count;
  logic [BurstW:0] beat_q;             // beats of it that left the data FIFO
  logic            w_load, w_last, w_kill;

  oab_fifo #(
    .DEPTH ( MaxBursts        ),
    .dtype ( logic [BurstW:0] )
  ) i_burst_queue (
    .clk_i,
    .rst_ni,
    .push_i  ( plan     ),
    .data_i  ( plan_n   ),
    .pop_i   ( wq_pop   ),
    .data_o  ( wq_n     ),
    .full_o  (          ),
    .empty_o ( wq_empty ),
    .count_o ( wq_count )
  );

  // w_kill: this beat and all after it carry no data. After a stop the beats
  // no longer wait for the data FIFO, which is emptied on its own.
  assign w_kill = stop || df_out.err;
  assign w_last = (beat_q == wq_n - 1'b1);
  assign w_load = (!m_axi_wvalid || m_axi_wready) && !wq_empty && (stop || !df_empty);
  assign wq_pop = w_load && w_last;
  assign df_pop = !df_empty && (stop || w_load);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      m_axi_wvalid <= 1'b0;
      m_axi_wdata  <= '0;
      m_axi_wstrb  <= '0;
      m_axi_wlast  <= 1'b0;
      beat_q       <= '0;
    end else begin
      if (w_load) begin
        m_axi_wvalid <= 1'b1;
        m_axi_wdata  <= w_kill ? '0 : df_out.data;
        m_axi_wstrb  <= w_kill ? 4'h0 : 4'hF;
        m_axi_wlast  <= w_last;
        beat_q       <= w_last ? '0 : beat_q + 1'b1;
      end else if (m_axi_wready) begin
        m_axi_wvalid <= 1'b0;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // B: bursts in order, each with its length and whether it was sent whole
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [BurstW:0] n;
    logic            whole;
  } sent_t;
  sent_t bq_in, bq_out;
  logic  bq_empty;

  assign bq_in  = '{n: wq_n, whole: !w_kill};
  assign b_fire = m_axi_bvalid && m_axi_bready;
  assign m_axi_bready = 1'b1;

  oab_fifo #(
    .DEPTH ( MaxBursts ),
    .dtype ( sent_t    )
  ) i_b_queue (
    .clk_i,
    .rst_ni,
    .push_i  ( wq_pop   ),
    .data_i  ( bq_in    ),
    .pop_i   ( b_fire   ),
    .data_o  ( bq_out   ),
    .full_o  (          ),
    .empty_o ( bq_empty ),
    .count_o (          )
  );

  // ---------------------------------------------------------------------------
  // Sequencing, errors, progress
  // ---------------------------------------------------------------------------
  logic rd_err, wr_err, abort_ok, drained;
  logic hole_q;                        // a burst failed or was cut: stop counting

  assign rd_err   = w_load && !stop && df_out.err;
  assign wr_err   = b_fire && m_axi_bresp[1];
  // Too late when the last beat goes into the W register in this cycle or is there
  // already: the transfer then ends as if ABORT had not been written.
  assign abort_ok = abort && ((state_q == StCheck) || (wr_left_q != '0) ||
                              (wq_count > OutW'(wq_pop)));
  assign drained  = (stop || wr_left_q == '0) && (out_q == '0) && (rd_out_q == '0) && df_empty;
  assign xfer_end = (state_q == StRun) && drained;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= StIdle;
      err_q        <= ErrNone;
      rd_addr_q    <= '0;
      rd_left_q    <= '0;
      rd_out_q     <= '0;
      wr_addr_q    <= '0;
      wr_left_q    <= '0;
      out_q        <= '0;
      done_words_q <= '0;
      hole_q       <= 1'b0;
    end else begin
      case (state_q)
        StIdle: if (start) begin
          state_q      <= StCheck;
          err_q        <= ErrNone;
          done_words_q <= '0;
          hole_q       <= 1'b0;
        end
        StCheck: begin
          // nothing is left to do after a refusal: StRun ends at once
          state_q   <= StRun;
          rd_addr_q <= src[31:2];
          wr_addr_q <= dst[31:2];
          rd_left_q <= cfg_ok ? len[2 +: WordW] : '0;
          wr_left_q <= cfg_ok ? len[2 +: WordW] : '0;
          if (!cfg_ok)       err_q <= ErrCfg;
          else if (abort_ok) err_q <= ErrAbort;
        end
        StRun: begin
          if (xfer_end) state_q <= StIdle;
          if (!stop) begin
            if (rd_err)        err_q <= ErrRead;
            else if (wr_err)   err_q <= ErrWrite;
            else if (abort_ok) err_q <= ErrAbort;
          end
          if (rq_push) begin
            rd_addr_q <= rd_addr_q + 1'b1;
            rd_left_q <= rd_left_q - 1'b1;
          end
          if (plan) begin
            wr_addr_q <= wr_addr_q + 30'(plan_n);
            wr_left_q <= wr_left_q - WordW'(plan_n);
          end
          if (b_fire) begin
            if (m_axi_bresp[1] || !bq_out.whole) hole_q <= 1'b1;
            else if (!hole_q) done_words_q <= done_words_q + WordW'(bq_out.n);
          end
        end
        default: state_q <= StIdle;
      endcase
      case ({plan, b_fire})
        2'b10:   out_q <= out_q + 1'b1;
        2'b01:   out_q <= out_q - 1'b1;
        default: ;
      endcase
      case ({rq_push, obi_rsp_i.rvalid})
        2'b10:   rd_out_q <= rd_out_q + 1'b1;
        2'b01:   rd_out_q <= rd_out_q - 1'b1;
        default: ;
      endcase
    end
  end

  logic unused;
  assign unused = ^{m_axi_bid, m_axi_bresp[0], obi_rsp_i.r.rid, bq_empty};

  // ---------------------------------------------------------------------------
  // Assertions (simulation only)
  // ---------------------------------------------------------------------------
`ifndef SYNTHESIS
`ifndef OAB_NO_ASSERT
  a_df_room : assert property (@(posedge clk_i) disable iff (!rst_ni)
    obi_rsp_i.rvalid |-> (df_count < FfW'(FifoDepth)) && (rd_out_q != '0))
    else $error("pcie_dma: read data without a request or without room");
  a_b_expected : assert property (@(posedge clk_i) disable iff (!rst_ni)
    m_axi_bvalid |-> !bq_empty)
    else $error("pcie_dma: B before the last W beat of its burst");
  a_bid : assert property (@(posedge clk_i) disable iff (!rst_ni)
    m_axi_bvalid |-> (m_axi_bid == AxiId))
    else $error("pcie_dma: bid differs from awid");
  a_src : assert property (@(posedge clk_i) disable iff (!rst_ni)
    obi_req_o.req |-> (obi_req_o.a.addr >= SrcBase && obi_req_o.a.addr < SrcEnd))
    else $error("pcie_dma: read outside the source window");
  // Idle means idle: nothing left anywhere for the next transfer.
  a_idle : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (state_q == StIdle) |-> (rq_empty && df_empty && wq_empty && bq_empty && out_q == '0 &&
                             rd_out_q == '0 && beat_q == '0 && !m_axi_awvalid && !m_axi_wvalid))
    else $error("pcie_dma: something left over after the end of a transfer");
  a_all_done : assert property (@(posedge clk_i) disable iff (!rst_ni)
    (xfer_end && !stop) |-> (32'({done_words_q, 2'b00}) == len && !hole_q))
    else $error("pcie_dma: DONE without every byte confirmed");
`endif
`endif
endmodule
