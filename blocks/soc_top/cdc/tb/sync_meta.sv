// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// sync, simulation model with metastability: takes the place of
// common_cells' sync.sv in the CDC simulations (same ports).
// If the input changed within `window` before or after a clock edge, the
// first stage settles at random to the old or to the new value, as a
// flip-flop whose setup or hold time was violated does. The later stages are
// ordinary flip-flops. An ordinary RTL simulation never shows this: it
// always samples the value before the edge.
module sync #(
  parameter int unsigned STAGES     = 2,
  parameter bit          ResetValue = 1'b0
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic serial_i,
  output logic serial_o
);
  timeunit 1ns; timeprecision 1ps;

  logic [STAGES-1:0] reg_q;
  realtime window;            // half-width of the forbidden zone
  realtime t_edge, t_change;
  logic    before_edge;       // input value before its last change
  longint  n_meta;            // samples that were settled at random
  initial begin
    window = 0.5ns;
    void'($value$plusargs("meta_window=%f", window));
    t_edge = -1s; t_change = -1s; n_meta = 0; before_edge = ResetValue;
  end

  logic last_i;
  initial last_i = ResetValue;
  // input change: remember it; just after a clock edge it disturbs the
  // sample that edge took (hold violation)
  always @(serial_i) begin
    before_edge = last_i;
    last_i      = serial_i;
    t_change    = $realtime;
    if (rst_ni && ($realtime - t_edge) < window) begin
      n_meta++;
      if ($urandom_range(1)) reg_q[0] = serial_i;
    end
  end

  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      reg_q = {STAGES{ResetValue}};
    end else begin
      for (int i = STAGES - 1; i > 0; i--) reg_q[i] = reg_q[i-1];
      reg_q[0] = serial_i;
      t_edge   = $realtime;
      if (($realtime - t_change) < window) begin   // setup violation
        n_meta++;
        if ($urandom_range(1)) reg_q[0] = before_edge;
      end
    end
  end

  always @(reg_q) serial_o <= reg_q[STAGES-1];
  final if (n_meta > 0) $display("META %m %0d", n_meta);
endmodule
