// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_ctl_if -- testbench control and status between the TB top (firmware
// load over JTAG, end-of-code detection) and the UVM test.
interface soc_ctl_if (input logic clk);
  logic        fw_running;   // firmware loaded and the core resumed
  logic        eoc;          // main() returned: CORESTATUS bit 0
  logic [30:0] exit_code;    // CORESTATUS[31:1] = main() return value
  logic        irq;          // interrupts_o[0] of the user domain (PCIe irq)
  logic        ib_beat;      // a word of the PCIe host is granted at the crossbar (white box)
  logic        ib_we;        // ... its request
  logic [31:0] ib_addr, ib_wdata;
  logic [3:0]  ib_be;
  int unsigned cycle;        // clock cycles since time 0
  int unsigned n_ib_beat;    // granted words
  int unsigned last_ib_beat; // cycle of the last one
  // white box, what soc_order_test must have reached
  int unsigned max_ib_wr;    // most inbound writes on M_AXI without a B
  int unsigned n_bank_sw;    // SRAM bank changes right behind a beat to the other bank
  // for information
  int unsigned max_wr_ahead; // most writes a read had to wait for in the endpoint

  // inbound writes in the order of their grants, for the scoreboard
  typedef struct { logic [31:0] addr, data; logic [3:0] be; } ib_wr_t;
  ib_wr_t ib_wr_q[$];

  always @(posedge clk) begin
    cycle <= cycle + 1;
    if (ib_beat === 1'b1) begin
      n_ib_beat    <= n_ib_beat + 1;
      last_ib_beat <= cycle;
      if (ib_we === 1'b1) begin
        ib_wr_t w;
        w.addr = ib_addr; w.data = ib_wdata; w.be = ib_be;
        ib_wr_q.push_back(w);
      end
    end
  end

  initial begin
    fw_running = 1'b0;
    eoc        = 1'b0;
    exit_code  = '0;
    cycle        = 0;
    n_ib_beat    = 0;
    last_ib_beat = 0;
    max_ib_wr    = 0;
    max_wr_ahead = 0;
    n_bank_sw    = 0;
  end
endinterface
