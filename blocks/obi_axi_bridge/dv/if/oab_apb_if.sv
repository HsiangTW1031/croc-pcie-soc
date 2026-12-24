// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_apb_if -- one APB4 port (32-bit data, paddr up to 32 bits; the
// testbench connects the low bits).
//   sub_cb : APB subordinate agent      mon_cb : monitor
// Protocol assertions (APB4 2.1 / 3.1), sampled at the falling edge (see
// oab_obi_if), or at the rising edge with sva_pos = 1, which the port on pclk
// needs: its pready comes from the faster clk and settles only in the second
// half of the pclk cycle. Setup is followed by access with the same transfer; the
// transfer stays unchanged while pready is low; pstrb is 0 on reads.
interface oab_apb_if (input logic clk, input logic rst_n, input logic sva_pos);
  logic [31:0] paddr;
  logic [2:0]  pprot;
  logic        psel;
  logic        penable;
  logic        pwrite;
  logic [31:0] pwdata;
  logic [3:0]  pstrb;
  logic        pready;
  logic [31:0] prdata;
  logic        pslverr;

  clocking sub_cb @(posedge clk);
    default input #1 output #1;
    input  paddr, pprot, psel, penable, pwrite, pwdata, pstrb;
    output pready, prdata, pslverr;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1;
    input paddr, pprot, psel, penable, pwrite, pwdata, pstrb, pready, prdata, pslverr;
  endclocking

`ifndef OAB_NO_SVA
  logic sva_clk;
  assign sva_clk = sva_pos ? clk : !clk;
  a_setup_access : assert property (@(posedge sva_clk) disable iff (!rst_n)
    (psel && !penable) |=> (psel && penable && $stable({paddr, pprot, pwrite, pwdata, pstrb})))
    else $error("[SVA] APB setup phase not followed by its access phase");
  a_wait_hold : assert property (@(posedge sva_clk) disable iff (!rst_n)
    (psel && penable && !pready) |=> (psel && penable && $stable({paddr, pprot, pwrite, pwdata, pstrb})))
    else $error("[SVA] APB transfer changed during wait states");
  // every transfer starts with a SETUP cycle (psel, !penable) ...
  a_setup_first : assert property (@(posedge sva_clk) disable iff (!rst_n)
    $rose(penable) |-> $past(psel && !penable))
    else $error("[SVA] APB access phase without a setup phase");
  a_psel_rise : assert property (@(posedge sva_clk) disable iff (!rst_n)
    $rose(psel) |-> !penable)
    else $error("[SVA] APB psel rose together with penable");
  // ... and penable drops after the access phase that completed
  a_access_end : assert property (@(posedge sva_clk) disable iff (!rst_n)
    (psel && penable && pready) |=> !penable)
    else $error("[SVA] APB penable held after a completed transfer");
  a_no_penable_alone : assert property (@(posedge sva_clk) disable iff (!rst_n)
    penable |-> psel)
    else $error("[SVA] APB penable without psel");
  a_rd_strb : assert property (@(posedge sva_clk) disable iff (!rst_n)
    (psel && !pwrite) |-> (pstrb == 4'h0))
    else $error("[SVA] APB pstrb not 0 on a read");
  a_no_x : assert property (@(posedge sva_clk) disable iff (!rst_n)
    !$isunknown({psel, penable}) && (psel -> !$isunknown({paddr, pwrite, pstrb})))
    else $error("[SVA] APB control is X");
`endif
endinterface
