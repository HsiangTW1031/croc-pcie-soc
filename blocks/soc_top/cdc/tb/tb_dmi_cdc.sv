// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// Random test of dmi_cdc, the one multi-bit clock domain crossing of the SoC
// (JTAG TCK <-> system clock). Synchronizers settle at random when their
// setup or hold time is violated (sync_meta.sv), the wires between the
// domains have random skew (cdc_wire.sv). A run is a series of rounds; each
// round has its own two clock periods (ratios from 1:16 to 16:1, equal and
// almost equal periods included) and jitter.
//
//   traffic   requests JTAG -> core, a response for each core -> JTAG, random
//             gaps and back-pressure. Checked: every item arrives once, in
//             order, unchanged.
//   events    between bursts: JTAG clear, TRST, system reset, at a random
//             moment while items are in flight. Items may be lost then, but
//             nothing corrupted or older than the event may arrive after it,
//             and the channel must work again.
module tb_dmi_cdc;
  timeunit 1ns; timeprecision 1ps;

  int rounds = 60, items = 40, seed_dummy;
  bit events = 1;
  int errors = 0, n_req = 0, n_rsp = 0, n_event[4], n_lost = 0;

  logic tck = 0, clk = 0, trst_n = 0, rst_n = 0;
  realtime p_tck = 50ns, p_clk = 25ns;
  int jit = 0;     // peak jitter in ps
  always #(p_tck / 2 + $urandom_range(jit) * 1ps) tck = ~tck;
  always #(p_clk / 2 + $urandom_range(jit) * 1ps) clk = ~clk;

  dm::dmi_req_t  j_req, c_req;
  dm::dmi_resp_t j_rsp, c_rsp;
  logic j_req_v = 0, j_req_r, j_clear = 0, j_rsp_v, j_rsp_r = 0;
  logic c_req_v, c_req_r = 0, c_rsp_v = 0, c_rsp_r, c_rst_n;

  dmi_cdc dut (
    .tck_i(tck), .trst_ni(trst_n),
    .jtag_dmi_req_i(j_req), .jtag_dmi_ready_o(j_req_r), .jtag_dmi_valid_i(j_req_v),
    .jtag_dmi_cdc_clear_i(j_clear),
    .jtag_dmi_resp_o(j_rsp), .jtag_dmi_valid_o(j_rsp_v), .jtag_dmi_ready_i(j_rsp_r),
    .clk_i(clk), .rst_ni(rst_n),
    .core_dmi_rst_no(c_rst_n),
    .core_dmi_req_o(c_req), .core_dmi_valid_o(c_req_v), .core_dmi_ready_i(c_req_r),
    .core_dmi_resp_i(c_rsp), .core_dmi_ready_o(c_rsp_r), .core_dmi_valid_i(c_rsp_v));

  // response to a request: every response bit depends on the request, so a
  // mix of two items is not a legal item
  function automatic dm::dmi_resp_t answer(dm::dmi_req_t r);
    answer.data = r.data ^ {r.addr, 18'h2A5A5, r.addr};
    answer.resp = r.data[1:0];
  endfunction

  dm::dmi_req_t  q_req[$];    // sent, not yet seen by the core
  dm::dmi_resp_t q_rsp[$];    // answered, not yet seen by JTAG
  dm::dmi_req_t  q_core[$];   // accepted by the core, to be answered
  bit run = 0;                // traffic allowed
  bit lossy = 0;              // an event is in progress: items may be lost
  int to_send = 0, gap = 2, bp = 2;

  function automatic void fail(string s);
    if (errors < 20) $display("ERROR @%0t %s (tck %.3f ns, clk %.3f ns)", $realtime, s, p_tck, p_clk);
    errors++;
  endfunction

  // --- JTAG side
  always @(posedge tck) if (trst_n) begin
    if (j_req_v && j_req_r) begin
      q_req.push_back(j_req);
      n_req++; to_send--;
      j_req_v <= 0;
    end
    if (run && !j_clear && (!j_req_v || j_req_r) && to_send > (j_req_v && j_req_r ? 0 : 0) && $urandom_range(gap) == 0) begin
      j_req_v <= 1;
      j_req   <= '{addr: 7'($urandom), op: dm::dtm_op_e'(1 + $urandom_range(1)), data: $urandom};
    end
    if (!run || j_clear) j_req_v <= 0;
    j_rsp_r <= $urandom_range(bp) == 0;
    if (j_rsp_v && j_rsp_r) begin
      automatic int i = 0;
      while (lossy && i < q_rsp.size() && q_rsp[i] !== j_rsp) i++;
      if (i >= q_rsp.size())      fail($sformatf("response %h not expected", j_rsp));
      else if (q_rsp[i] !== j_rsp) fail($sformatf("response %h, expected %h", j_rsp, q_rsp[i]));
      repeat (i + 1) if (q_rsp.size() > 0) void'(q_rsp.pop_front());
      n_rsp++;
    end
  end

  // --- core side
  always @(posedge clk) if (rst_n) begin
    c_req_r <= $urandom_range(bp) == 0;
    if (c_req_v && c_req_r) begin
      automatic int i = 0;
      while (lossy && i < q_req.size() && q_req[i] !== c_req) i++;
      if (i >= q_req.size())      fail($sformatf("request %h not expected", c_req));
      else if (q_req[i] !== c_req) fail($sformatf("request %h, expected %h", c_req, q_req[i]));
      repeat (i + 1) if (q_req.size() > 0) void'(q_req.pop_front());
      q_core.push_back(c_req);
    end
    if (c_rsp_v && c_rsp_r) begin
      q_rsp.push_back(c_rsp);
      c_rsp_v <= 0;
      void'(q_core.pop_front());
    end else if (!c_rsp_v && q_core.size() > 0 && $urandom_range(gap) == 0) begin
      c_rsp_v <= 1;
      c_rsp   <= answer(q_core[0]);
    end
    // what dm_top does with this signal: flush its response FIFO
    if (!c_rst_n) begin
      c_rsp_v <= 0;
      q_core.delete();
    end
  end

  task automatic settle(int n);
    fork
      repeat (n) @(posedge tck);
      repeat (n) @(posedge clk);
    join
  endtask

  task automatic traffic(int n);
    to_send = n; gap = $urandom_range(6); bp = $urandom_range(4); run = 1;
    fork : wait_done
      begin
        wait (to_send == 0);
        wait (q_req.size() == 0 && q_core.size() == 0 && q_rsp.size() == 0);
        disable wait_done;
      end
      begin
        repeat (n) settle(400);
        fail($sformatf("traffic hangs: %0d to send, %0d / %0d / %0d in flight",
                       to_send, q_req.size(), q_core.size(), q_rsp.size()));
        disable wait_done;
      end
    join
    run = 0;
  endtask

  // one disturbance while items are in flight
  task automatic event_now();
    automatic int kind = $urandom_range(3);
    automatic realtime d;
    to_send = 1000; gap = $urandom_range(3); bp = $urandom_range(4); run = 1;
    settle($urandom_range(30, 3));
    d = $urandom_range(int'(p_tck * 1000.0)) * 1ps;
    #d;
    lossy = 1;
    n_event[kind]++;
    if (kind == 0 || kind == 3) begin          // clear, as dmi_jtag does in Test-Logic-Reset
      @(posedge tck); run = 0; j_req_v <= 0;
      j_clear <= 1;
      repeat ($urandom_range(5, 1)) @(posedge tck);
      j_clear <= 0;
    end
    if (kind == 1) begin                       // TRST, asynchronous both ways
      trst_n = 0; run = 0; j_req_v = 0; j_rsp_r = 0;
      #($urandom_range(300000, 20000) * 1ps);
      trst_n = 1;
    end
    if (kind == 2 || kind == 3) begin          // system reset, released by rstgen
      run = 0;
      rst_n = 0; c_req_r = 0; c_rsp_v = 0; q_core.delete();
      #($urandom_range(300000, 20000) * 1ps);
      @(posedge clk); #100ps rst_n = 1;
    end
    // the probe waits before it goes on; nothing old may be left after that
    j_req_v = 0;
    fork
      repeat (120) @(posedge tck);
      repeat (120) @(posedge clk);
    join
    n_lost += q_req.size() + q_rsp.size();
    q_req.delete(); q_rsp.delete();
    if (q_core.size() > 0 || c_rsp_v) begin    // answers to pre-event requests: flushed by reset or by core_dmi_rst_no
      fail("the core side was not flushed");
      q_core.delete();
    end
    lossy = 0;
    j_req_v = 0;
  endtask

  initial begin
    void'($value$plusargs("rounds=%d", rounds));
    void'($value$plusargs("items=%d", items));
    void'($value$plusargs("events=%d", events));
    #200ns; trst_n = 1; #33ns; @(posedge clk); #100ps rst_n = 1;
    for (int r = 0; r < rounds; r++) begin
      automatic realtime a = $urandom_range(40000, 10000) * 1ps;
      automatic realtime b;
      case ($urandom_range(5))
        0:       b = a;
        1:       b = a + $urandom_range(50) * 1ps;
        2, 3:    b = a * ($urandom_range(16000, 1000) / 1000.0);
        default: b = a * ($urandom_range(3000, 1000) / 1000.0);
      endcase
      if ($urandom_range(1)) begin p_tck = a; p_clk = b; end
      else                   begin p_tck = b; p_clk = a; end
      jit = $urandom_range(1) ? $urandom_range(400) : 0;
      settle(20);
      traffic($urandom_range(items, 1));
      if (events) event_now();
      traffic($urandom_range(items, 1));
    end
    $display("rounds %0d, requests %0d, responses %0d, events: clear %0d, TRST %0d, system reset %0d, clear + reset %0d, items lost in events %0d",
             rounds, n_req, n_rsp, n_event[0], n_event[1], n_event[2], n_event[3], n_lost);
    $display("RESULT %s, %0d errors", errors == 0 ? "PASS" : "FAIL", errors);
    $finish;
  end
endmodule
