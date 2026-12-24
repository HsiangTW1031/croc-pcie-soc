// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pclk_gen -- APB clock: clk_i divided by an even number, 50 % duty cycle.
//
// pclk_o comes straight from a flip-flop, so it has no glitches. Every edge
// of it follows an edge of clk_i: the two clocks are synchronous, paths
// between them are timed (create_generated_clock in the constraints) and
// need no synchronizer.
// It is decoded from a counter and not from its own old value: the clock net
// then feeds clock pins only, and no data path (whose hold time could not be
// repaired) starts on it.
// pclk_o is 0 in reset; its first rising edge comes Div/2 cycles of clk_i
// after the release, so a reset released on clk_i is also safe for the
// flip-flops on pclk_o.
module pclk_gen #(
  parameter int unsigned Div = 4      // even, >= 2
) (
  input  logic clk_i,
  input  logic rst_ni,
  output logic pclk_o
);

  if (Div < 2 || Div % 2 != 0) begin : g_chk_div
    $fatal(1, "pclk_gen: Div must be even and at least 2 (%0d)", Div);
  end

  localparam int unsigned Half = Div / 2;
  localparam int unsigned CntW = $clog2(Div);

  logic [CntW-1:0] cnt_q;             // 0 .. Div-1
  logic            pclk_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cnt_q  <= '0;
      pclk_q <= 1'b0;
    end else begin
      cnt_q  <= (cnt_q == CntW'(Div - 1)) ? '0 : cnt_q + CntW'(1);
      pclk_q <= (cnt_q >= CntW'(Half - 1)) && (cnt_q != CntW'(Div - 1));
    end
  end

  assign pclk_o = pclk_q;
endmodule
