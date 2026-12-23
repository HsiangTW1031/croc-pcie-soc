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

  initial begin
    fw_running = 1'b0;
    eoc        = 1'b0;
    exit_code  = '0;
  end
endinterface
