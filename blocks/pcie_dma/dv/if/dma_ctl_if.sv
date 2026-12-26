// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// dma_ctl_if -- the APB4 manager port of the DMA test, driven by tasks, plus the
// interrupt pin. Drives 1 ns after a rising edge, samples just before one.
interface dma_ctl_if (input logic clk, input logic rst_n);
  logic [11:0] paddr;
  logic        psel, penable, pwrite;
  logic [31:0] pwdata, prdata;
  logic [3:0]  pstrb;
  logic        pready, pslverr;
  logic        irq;
  logic        busy;                   // white box: the engine's state
  int unsigned cyc;
  logic        w_hs;                   // a W beat of the DMA is accepted
  int unsigned n_w;

  initial begin
    paddr = '0; psel = 1'b0; penable = 1'b0; pwrite = 1'b0; pwdata = '0; pstrb = '0; cyc = 0; n_w = 0;
  end
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (w_hs === 1'b1) n_w <= n_w + 1;
  end

  clocking cb @(posedge clk);
    default input #1;
    input prdata, pready, pslverr, irq, busy;
  endclocking

  task automatic xfer(input bit wr, input bit [11:0] a, input bit [31:0] d, input bit [3:0] be,
                      output bit [31:0] q, output bit err);
    @(cb);
    #1;
    paddr = a; pwrite = wr; pwdata = d; pstrb = wr ? be : 4'h0; psel = 1'b1; penable = 1'b0;
    @(cb);
    #1 penable = 1'b1;
    do @(cb); while (cb.pready !== 1'b1);
    q   = cb.prdata;
    err = cb.pslverr;
    #1 psel = 1'b0; penable = 1'b0;
  endtask
endinterface
