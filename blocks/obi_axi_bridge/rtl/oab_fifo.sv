// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_fifo -- small synchronous FIFO for the OBI <-> AXI4 bridges.
//
// - DEPTH entries (any value >= 1), registers only, no fall-through:
//   data pushed in cycle n can be popped from cycle n+1.
// - push while full and pop while empty are ignored (and flagged by the
//   bridges' assertions, never done by the bridges themselves).
// - Asynchronous active-low reset, as the rest of Croc.
module oab_fifo #(
  parameter int unsigned DEPTH = 2,
  parameter type         dtype = logic
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic push_i,
  input  dtype data_i,
  input  logic pop_i,
  output dtype data_o,
  output logic full_o,
  output logic empty_o,
  output logic [$clog2(DEPTH+1)-1:0] count_o
);
  localparam int unsigned PtrW = (DEPTH > 1) ? $clog2(DEPTH) : 1;

  dtype                        mem_q [DEPTH];
  logic [PtrW-1:0]             rd_ptr_q, wr_ptr_q;
  logic [$clog2(DEPTH+1)-1:0]  cnt_q;

  logic do_push, do_pop;
  assign do_push = push_i && (cnt_q != DEPTH[$clog2(DEPTH+1)-1:0]);
  assign do_pop  = pop_i  && (cnt_q != '0);

  function automatic logic [PtrW-1:0] ptr_inc(input logic [PtrW-1:0] p);
    if (DEPTH == 1) return '0;
    return (p == PtrW'(DEPTH - 1)) ? '0 : p + 1'b1;
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_ptr_q <= '0;
      wr_ptr_q <= '0;
      cnt_q    <= '0;
    end else begin
      if (do_push) wr_ptr_q <= ptr_inc(wr_ptr_q);
      if (do_pop)  rd_ptr_q <= ptr_inc(rd_ptr_q);
      case ({do_push, do_pop})
        2'b10:   cnt_q <= cnt_q + 1'b1;
        2'b01:   cnt_q <= cnt_q - 1'b1;
        default: ;
      endcase
    end
  end

  // Storage without reset (no reset value is ever read: data_o is only used
  // while the FIFO is not empty).
  always_ff @(posedge clk_i) begin
    if (do_push) mem_q[wr_ptr_q] <= data_i;
  end

  assign data_o  = mem_q[rd_ptr_q];
  assign full_o  = (cnt_q == DEPTH[$clog2(DEPTH+1)-1:0]);
  assign empty_o = (cnt_q == '0);
  assign count_o = cnt_q;
endmodule
