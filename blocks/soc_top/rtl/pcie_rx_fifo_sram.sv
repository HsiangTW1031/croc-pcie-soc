// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_rx_fifo_sram -- synchronous FIFO, 2048 entries of 34 bits (32 data,
// 2 flags), in single-port SRAM macros, one write and one read per cycle.
//
// Two entries make one SRAM word, so writing and reading each need the port
// only every second cycle:
//   data   1024 x 64   {data of entry 2n+1, data of entry 2n}
//   flags    64 x 64   16 groups of {flags 2n+1, flags 2n}, written with the
//                      bit mask
//
//   din -> half (one entry) --pair complete--> SRAM --> queue (8) -> dout
//              \----------- SRAM empty -------------------/
//
// A write has priority on the port. A read is started when the queue has room
// for a pair. An entry that waits for its partner goes to the queue directly
// when nothing older is left in the SRAM, so a single entry is never stuck.
//
// first-word-fall-through: dout is valid whenever !empty. Unlike in a FIFO of
// flip-flops, empty can be 1 while entries are on their way to the queue:
// it falls two cycles after a write into the empty FIFO. A long run of reads
// has no gaps: the queue holds enough for the cycles in which a write takes
// the port. count and full are exact.
module pcie_rx_fifo_sram (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        clr,       // synchronous flush

  input  logic        wr_en,     // ignored while full
  input  logic [33:0] din,
  output logic        full,

  input  logic        rd_en,     // ignored while empty
  output logic [33:0] dout,
  output logic        empty,

  output logic [11:0] count      // entries stored, wherever they are
);

  typedef logic [33:0] entry_t;

  // ---- entries stored
  logic [11:0] cnt_q;
  logic        do_wr, do_rd;
  assign full  = cnt_q[11];
  assign count = cnt_q;
  assign do_wr = wr_en && !full;
  assign do_rd = rd_en && !empty;

  // ---- half: an entry that waits for its partner
  logic   half_v_q;
  entry_t half_q;

  // ---- SRAM pointers, in pairs, with a wrap bit
  logic [10:0] wp_q, rp_q;
  logic        ram_empty;
  logic        ram_we, ram_re;
  logic        rd_v_q;           // SRAM data are valid in this cycle
  logic [3:0]  rd_grp_q;         // their flag group
  assign ram_empty = (wp_q == rp_q);

  // ---- output queue
  entry_t     oq_q [8];
  logic [2:0] oq_wp_q, oq_rp_q;
  logic [3:0] oq_cnt_q;
  assign empty = (oq_cnt_q == 4'd0);
  assign dout  = oq_q[oq_rp_q];

  logic half_to_oq;
  assign half_to_oq = half_v_q && ram_empty && !rd_v_q && !oq_cnt_q[3];
  assign ram_we     = do_wr && half_v_q && !half_to_oq;
  assign ram_re     = !ram_we && !ram_empty && (oq_cnt_q <= (rd_v_q ? 4'd4 : 4'd6));

  // ---- SRAM
  logic [9:0]  ram_addr;
  logic [63:0] ram_rdata, flg_rdata;
  logic [15:0] flg_be;
  assign ram_addr = ram_we ? wp_q[9:0] : rp_q[9:0];
  assign flg_be   = 16'd1 << wp_q[3:0];

  tc_sram_impl #(
    .NumWords ( 1024 ), .DataWidth ( 64 ), .ByteWidth ( 8 ), .NumPorts ( 1 ), .Latency ( 1 )
  ) i_ram_data (
    .clk_i   ( clk              ),
    .rst_ni  ( rst_n            ),
    .impl_i  ( 1'b0             ),
    .impl_o  (                  ),
    .req_i   ( ram_we || ram_re ),
    .we_i    ( ram_we           ),
    .addr_i  ( ram_addr         ),
    .wdata_i ( {din[31:0], half_q[31:0]} ),
    .be_i    ( '1               ),
    .rdata_o ( ram_rdata        )
  );

  tc_sram_impl #(
    .NumWords ( 64 ), .DataWidth ( 64 ), .ByteWidth ( 4 ), .NumPorts ( 1 ), .Latency ( 1 )
  ) i_ram_flags (
    .clk_i   ( clk              ),
    .rst_ni  ( rst_n            ),
    .impl_i  ( 1'b0             ),
    .impl_o  (                  ),
    .req_i   ( ram_we || ram_re ),
    .we_i    ( ram_we           ),
    .addr_i  ( ram_addr[9:4]    ),
    .wdata_i ( {16{din[33:32], half_q[33:32]}} ),
    .be_i    ( flg_be           ),
    .rdata_o ( flg_rdata        )
  );

  logic [3:0] rd_flags;
  entry_t     rd_first, rd_second;
  assign rd_flags  = flg_rdata[{rd_grp_q, 2'b00} +: 4];
  assign rd_first  = {rd_flags[1:0], ram_rdata[31:0]};
  assign rd_second = {rd_flags[3:2], ram_rdata[63:32]};

  // ---- control
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt_q    <= '0;
      half_v_q <= 1'b0;
      wp_q     <= '0;
      rp_q     <= '0;
      rd_v_q   <= 1'b0;
      oq_wp_q  <= '0;
      oq_rp_q  <= '0;
      oq_cnt_q <= '0;
    end else if (clr) begin
      cnt_q    <= '0;
      half_v_q <= 1'b0;
      wp_q     <= '0;
      rp_q     <= '0;
      rd_v_q   <= 1'b0;
      oq_wp_q  <= '0;
      oq_rp_q  <= '0;
      oq_cnt_q <= '0;
    end else begin
      cnt_q <= cnt_q + 12'(do_wr) - 12'(do_rd);
      if (do_wr)                     half_v_q <= !half_v_q || half_to_oq;
      else if (half_to_oq)           half_v_q <= 1'b0;
      if (ram_we) wp_q <= wp_q + 11'd1;
      if (ram_re) rp_q <= rp_q + 11'd1;
      rd_v_q   <= ram_re;
      oq_wp_q  <= oq_wp_q + (rd_v_q ? 3'd2 : 3'(half_to_oq));
      oq_rp_q  <= oq_rp_q + 3'(do_rd);
      oq_cnt_q <= oq_cnt_q + (rd_v_q ? 4'd2 : 4'(half_to_oq)) - 4'(do_rd);
    end
  end

  // ---- data: no reset, read only where valid
  always_ff @(posedge clk) begin
    if (do_wr)  half_q   <= din;
    if (ram_re) rd_grp_q <= rp_q[3:0];
    if (rd_v_q) begin
      oq_q[oq_wp_q]        <= rd_first;
      oq_q[oq_wp_q + 3'd1] <= rd_second;
    end else if (half_to_oq) begin
      oq_q[oq_wp_q]        <= half_q;
    end
  end

`ifndef SYNTHESIS
  a_ram_room : assert property (@(posedge clk) disable iff (!rst_n)
    ram_we |-> ((wp_q - rp_q) < 11'd1024)) else $error("pcie_rx_fifo_sram: SRAM overflow");
  a_oq_room : assert property (@(posedge clk) disable iff (!rst_n)
    rd_v_q |-> (oq_cnt_q <= 4'd6)) else $error("pcie_rx_fifo_sram: queue overflow");
`endif
endmodule
