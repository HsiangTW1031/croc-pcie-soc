// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_a2o_int_if -- states of the pipeline inside axi4_to_obi (white box), for
// functional coverage only. Driven by tb_oab.
interface oab_a2o_int_if (input logic clk, input logic rst_n);
  logic load;          // a burst is loaded
  logic load_we;       // ... it is a write
  logic both;          // ... and the other direction waits too
  logic b2b;           // ... in the cycle the last beat of the previous one leaves
  logic prev_we;       // direction of the previous burst
  logic wr_blocked;    // a write beat waits only for room in the B FIFO
  logic rd_blocked;    // a read beat waits only for room in the R FIFO
  logic wide_waits;    // a too wide beat waits for the beats in flight
  logic rq_full;       // OBI request queue
  logic wf_full;       // W FIFO
  logic aw_full, ar_full;

  clocking mon_cb @(posedge clk);
    default input #1;
    input load, load_we, both, b2b, prev_we, wr_blocked, rd_blocked, wide_waits,
          rq_full, wf_full, aw_full, ar_full;
  endclocking
endinterface
