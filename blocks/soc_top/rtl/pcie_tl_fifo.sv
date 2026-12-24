// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_tl_fifo -- takes the place of blocks/pcie_ep/rtl/pcie_tl_fifo.sv in the
// SoC (same module name, parameters and ports). The one FIFO that is large,
// the 2048 x 34 receive buffer of pcie_tl_rx, is built from SRAM macros
// (pcie_rx_fifo_sram); every other one is the original, in flip-flops.
// With the SRAM, data written can take a few cycles until `empty` falls. The
// receive parser waits for !empty before each word, so it only gets later.
module pcie_tl_fifo #(
  parameter int WIDTH = 32,
  parameter int DEPTH = 16
) (
  input  logic             clk,
  input  logic             rst_n,
  input  logic             clr,      // synchronous flush

  input  logic             wr_en,
  input  logic [WIDTH-1:0] din,
  output logic             full,

  input  logic             rd_en,
  output logic [WIDTH-1:0] dout,
  output logic             empty,

  output logic [$clog2(DEPTH):0] count
);
  if (WIDTH == 34 && DEPTH == 2048) begin : gen_sram
    pcie_rx_fifo_sram i_fifo (
      .clk, .rst_n, .clr, .wr_en, .din, .full, .rd_en, .dout, .empty, .count
    );
  end else begin : gen_ff
    localparam int AW = $clog2(DEPTH);

    logic [WIDTH-1:0] mem [DEPTH];
    logic [AW:0]      wptr, rptr;

    assign count = wptr - rptr;
    assign full  = (count == (AW+1)'(DEPTH));
    assign empty = (count == '0);
    assign dout  = mem[rptr[AW-1:0]];

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        wptr <= '0;
        rptr <= '0;
      end else if (clr) begin
        wptr <= '0;
        rptr <= '0;
      end else begin
        if (wr_en && !full)  wptr <= wptr + 1'b1;
        if (rd_en && !empty) rptr <= rptr + 1'b1;
      end
    end

    always_ff @(posedge clk) begin
      if (wr_en && !full) mem[wptr[AW-1:0]] <= din;
    end
  end

endmodule : pcie_tl_fifo
