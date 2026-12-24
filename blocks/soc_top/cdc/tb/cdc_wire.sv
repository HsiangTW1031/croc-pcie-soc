// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// The wires between two clock domains, for the CDC simulation: every bit is
// late by its own random delay, up to the limit the constraints give the DMI
// CDC paths (set_max_delay 5 ns, constraints/croc_pcie_soc.sdc). So a bus
// arrives with skew, and the request can overtake its data.
module cdc_wire #(
  parameter int unsigned Width = 1
) (
  input  logic [Width-1:0] a_i,
  output logic [Width-1:0] y_o
);
  timeunit 1ns; timeprecision 1ps;
  int max_ps = 5000;
  initial void'($value$plusargs("wire_ps=%d", max_ps));
  for (genvar i = 0; i < Width; i++) begin : gen_bit
    initial y_o[i] = 1'b0;
    always @(a_i[i]) y_o[i] <= #($urandom_range(max_ps) * 1ps) a_i[i];
  end
endmodule
