// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_test.sv -- tests. Each test sets the responder behaviour and runs one
// or both bridges' sequences; the base test waits until every transaction
// is answered and prints TEST PASSED / TEST FAILED.

class oab_base_test extends uvm_test;
  `uvm_component_utils(oab_base_test)
  oab_env     env;
  oab_env_cfg cfg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    cfg = oab_env_cfg::type_id::create("cfg");
    if (!uvm_config_db #(virtual oab_obi_if)::get(this, "", "o2a_obi_vif", cfg.o2a_obi.vif) ||
        !uvm_config_db #(virtual oab_axi_if)::get(this, "", "o2a_axi_vif", cfg.o2a_axi.vif) ||
        !uvm_config_db #(virtual oab_axi_if)::get(this, "", "a2o_axi_vif", cfg.a2o_axi.vif) ||
        !uvm_config_db #(virtual oab_obi_if)::get(this, "", "a2o_obi_vif", cfg.a2o_obi.vif) ||
        !uvm_config_db #(virtual oab_obi_if)::get(this, "", "o2p_obi_vif", cfg.o2p_obi.vif) ||
        !uvm_config_db #(virtual oab_apb_if)::get(this, "", "o2p_apb_vif", cfg.o2p_apb.vif))
      `uvm_fatal("CFG", "virtual interfaces not set by the testbench top")
    void'(uvm_config_db #(int unsigned)::get(this, "", "o2a_max_trans", cfg.o2a_max_trans));
    void'(uvm_config_db #(int unsigned)::get(this, "", "a2o_max_trans", cfg.a2o_max_trans));
    cfg.a2o_axi.max_out = 2 * cfg.a2o_max_trans;
    configure();
    uvm_config_db #(oab_env_cfg)::set(this, "env", "cfg", cfg);
    env = oab_env::type_id::create("env", this);
  endfunction

  // test-specific responder settings
  virtual function void configure();
  endfunction

  // test-specific stimulus
  virtual task stimulus();
  endtask

  task run_phase(uvm_phase phase);
    int unsigned guard;
    phase.raise_objection(this);
    repeat (5) @(posedge cfg.o2a_obi.vif.clk);
    wait (cfg.o2a_obi.vif.rst_n === 1'b1);
    repeat (2) @(posedge cfg.o2a_obi.vif.clk);
    // a bridge that stops answering must fail the test, not hang it
    fork : watchdog
      stimulus();
      begin
        repeat (cfg.stim_timeout_cycles) @(posedge cfg.o2a_obi.vif.clk);
        `uvm_fatal("TEST", $sformatf("stimulus not finished after %0d cycles (DUT hung?)",
                                     cfg.stim_timeout_cycles))
      end
    join_any
    disable watchdog;
    // drain: every request answered on both sides
    guard = 0;
    while (!env.idle() && guard < 200000) begin
      @(posedge cfg.o2a_obi.vif.clk);
      guard++;
    end
    if (!env.idle()) `uvm_error("TEST", "transactions still outstanding at the end of the test")
    repeat (20) @(posedge cfg.o2a_obi.vif.clk);
    phase.drop_objection(this);
  endtask

  // helpers
  protected task run_o2a(oab_obi_seq s);
    s.start(env.o2a_obi.sqr);
  endtask
  protected task run_a2o(oab_axi_seq s);
    s.start(env.a2o_axi.sqr);
  endtask
  protected task run_o2p(oab_obi_seq s);
    s.start(env.o2p_obi.sqr);
  endtask
  protected function oab_obi_seq apb_seq(int unsigned n);
    oab_obi_seq s = oab_obi_seq::type_id::create("p");
    s.n = n; s.base = 32'h2000_0000; s.span = 32'h1000;
    return s;
  endfunction

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int n_err = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    $display("\n==================================================================");
    $display("  %s : %s  (UVM_ERROR+UVM_FATAL = %0d)", get_type_name(),
             (n_err == 0) ? "TEST PASSED" : "TEST FAILED", n_err);
    $display("==================================================================\n");
  endfunction
endclass

// -----------------------------------------------------------------------------
// Smoke: a few transactions through both bridges.
class oab_smoke_test extends oab_base_test;
  `uvm_component_utils(oab_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task stimulus();
    oab_obi_seq o = oab_obi_seq::type_id::create("o");
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    o.n = 40;
    a.n = 30; a.len_max = 7; a.bursts = '{3'd1};
    fork run_o2a(o); run_a2o(a); run_o2p(apb_seq(30)); join
  endtask
endclass

// -----------------------------------------------------------------------------
// obi_to_axi4
// -----------------------------------------------------------------------------
// Random traffic, random AXI ready and latency.
class oab_o2a_rand_test extends oab_base_test;
  `uvm_component_utils(oab_o2a_rand_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.o2a_axi.awready_pct = 60; cfg.o2a_axi.wready_pct = 60; cfg.o2a_axi.arready_pct = 60;
    cfg.o2a_axi.b_lat_max = 8; cfg.o2a_axi.r_lat_max = 8;
  endfunction
  task stimulus();
    oab_obi_seq o = oab_obi_seq::type_id::create("o");
    o.n = 2000;
    run_o2a(o);
  endtask
endclass

// Back-to-back requests against a slow subordinate: the outstanding limit
// and the direction switch are hit often.
class oab_o2a_outstanding_test extends oab_base_test;
  `uvm_component_utils(oab_o2a_outstanding_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.o2a_axi.b_lat_min = 6; cfg.o2a_axi.b_lat_max = 20;
    cfg.o2a_axi.r_lat_min = 6; cfg.o2a_axi.r_lat_max = 20;
  endfunction
  task stimulus();
    oab_obi_seq o = oab_obi_seq::type_id::create("o");
    o.n = 1500; o.b2b = 1; o.run_len = 6;
    run_o2a(o);
  endtask
endclass

// Error responses: SLVERR and DECERR ranges plus random errors.
class oab_o2a_err_test extends oab_base_test;
  `uvm_component_utils(oab_o2a_err_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    oab_err_range r1 = oab_err_range::type_id::create("r1");
    oab_err_range r2 = oab_err_range::type_id::create("r2");
    r1.lo = 32'h4000_0100; r1.hi = 32'h4000_013F; r1.resp = 2'b10;   // SLVERR
    r2.lo = 32'h4000_0200; r2.hi = 32'h4000_023F; r2.resp = 2'b11;   // DECERR
    cfg.o2a_axi.err_ranges.push_back(r1);
    cfg.o2a_axi.err_ranges.push_back(r2);
    cfg.o2a_axi.err_pct = 10; cfg.o2a_axi.err_resp = 2'b11;
    cfg.o2a_axi.b_lat_max = 4; cfg.o2a_axi.r_lat_max = 4;
  endfunction
  task stimulus();
    oab_obi_seq o = oab_obi_seq::type_id::create("o");
    o.n = 1500;
    run_o2a(o);
  endtask
endclass

// -----------------------------------------------------------------------------
// axi4_to_obi
// -----------------------------------------------------------------------------
class oab_a2o_incr_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_incr_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task stimulus();
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 300; a.bursts = '{3'd1}; a.size_min = 2;
    run_a2o(a);
  endtask
endclass

class oab_a2o_fixed_wrap_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_fixed_wrap_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task stimulus();
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 400; a.bursts = '{3'd0, 3'd2}; a.len_max = 15;
    run_a2o(a);
  endtask
endclass

// 1- and 2-byte beats, unaligned starts.
class oab_a2o_narrow_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_narrow_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task stimulus();
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 400; a.size_max = 1; a.len_max = 31;
    run_a2o(a);
  endtask
endclass

// Sizes wider than the bus: SLVERR, nothing on OBI; mixed with legal bursts.
class oab_a2o_bad_size_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_bad_size_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task stimulus();
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 300; a.bursts = '{3'd0, 3'd1}; a.len_max = 15; a.wide_pct = 40;
    run_a2o(a);
  endtask
endclass

// OBI error responses.
class oab_a2o_err_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_err_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    oab_err_range r = oab_err_range::type_id::create("r");
    r.lo = 32'h1000_0400; r.hi = 32'h1000_04FF;
    cfg.a2o_obi.err_ranges.push_back(r);
    cfg.a2o_obi.err_pct = 5;
    cfg.a2o_obi.lat_max = 4;
  endfunction
  task stimulus();
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 300; a.len_max = 31; a.span = 32'h800;
    run_a2o(a);
  endtask
endclass

// Back-pressure everywhere: slow gnt, long OBI latency, B / R not ready.
class oab_a2o_backpressure_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_backpressure_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.a2o_obi.gnt_pct = 40; cfg.a2o_obi.lat_min = 1; cfg.a2o_obi.lat_max = 10;
    cfg.a2o_axi.bready_pct = 30; cfg.a2o_axi.rready_pct = 30;
  endfunction
  task stimulus();
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 250; a.len_max = 63;
    run_a2o(a);
  endtask
endclass

// Single beats without a gap, the traffic of the PCIe endpoint, against slow
// B / R channels, a slow OBI and errors: responses pile up behind short bursts.
class oab_a2o_short_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_short_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.a2o_obi.gnt_pct = 60; cfg.a2o_obi.lat_min = 1; cfg.a2o_obi.lat_max = 5;
    cfg.a2o_obi.err_pct = 5;
    cfg.a2o_axi.bready_pct = 15; cfg.a2o_axi.rready_pct = 15;
    cfg.a2o_axi.max_out = 32;
  endfunction
  protected task singles(int unsigned wr_pct, int unsigned wide_pct);
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 250; a.wr_pct = wr_pct; a.wide_pct = wide_pct; a.single = 1; a.zero_dly = 1;
    a.bursts = '{3'd1};
    run_a2o(a);
    while (!env.idle()) @(cfg.a2o_obi.vif.mon_cb);
  endtask
  task stimulus();
    for (int unsigned pair = 0; pair < 2; pair++) begin
      cfg.a2o_axi.aw_w_pair = (pair == 1);
      singles(100, 0);
      singles(0, 0);
      singles(50, 0);
      singles(50, 20);
    end
    if (env.a2o_axi.drv.n_pairs < 300) `uvm_error("TEST", "AW and W were not driven together")
  endtask
endclass

// Long bursts (up to 256 beats) back to back, no delays.
class oab_a2o_long_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_long_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.a2o_obi.lat_min = 1; cfg.a2o_obi.lat_max = 3;
  endfunction
  task stimulus();
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    a.n = 80; a.bursts = '{3'd1}; a.size_min = 2; a.zero_dly = 1;
    a.base = 32'h1000_0000; a.span = 32'h1000;
    run_a2o(a);
  endtask
endclass

// Throughput: streams without delays against an OBI subordinate that always
// grants and answers in the next cycle. A beat holds one of the MaxTrans
// places for four cycles (request queue, OBI, response FIFO), so the bridge
// must move min(1, MaxTrans / 4) words per cycle, single beats as fast as
// bursts.
class oab_a2o_stream_test extends oab_base_test;
  `uvm_component_utils(oab_a2o_stream_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.a2o_axi.max_out = 32;
  endfunction

  protected task stream(string what, int unsigned wr_pct, int unsigned len, int unsigned n);
    oab_axi_seq      a = oab_axi_seq::type_id::create("a");
    longint unsigned cyc = 0, first = 0, last = 0;
    int unsigned     beats = 0, total = n * (len + 1), limit;
    a.n = n; a.wr_pct = wr_pct; a.zero_dly = 1; a.size_min = 2; a.bursts = '{3'd1};
    a.len_max = len; a.single = (len == 0); a.fixed_len = 1;
    fork
      run_a2o(a);
      while (beats < total) begin
        @(cfg.a2o_obi.vif.mon_cb);
        cyc++;
        if (cfg.a2o_obi.vif.mon_cb.req === 1'b1 && cfg.a2o_obi.vif.mon_cb.gnt === 1'b1) begin
          if (beats == 0) first = cyc;
          last = cyc;
          beats++;
        end
      end
    join
    while (!env.idle()) @(cfg.a2o_obi.vif.mon_cb);
    limit = (cfg.a2o_max_trans >= 4) ? total : (total * 4 + cfg.a2o_max_trans - 1) / cfg.a2o_max_trans;
    limit += limit / 50 + 8;
    `uvm_info("STREAM", $sformatf("%-22s %0d words in %0d cycles (limit %0d)", what, total, last - first + 1, limit), UVM_LOW)
    if (last - first + 1 > limit)
      `uvm_error("STREAM", $sformatf("%s: %0d words took %0d cycles, limit %0d", what, total, last - first + 1, limit))
  endtask

  task stimulus();
    stream("single-beat writes", 100, 0, 512);
    stream("single-beat reads",    0, 0, 512);
    stream("single beats, mixed", 50, 0, 512);
    stream("16-beat writes",     100, 15, 32);
    stream("16-beat reads",        0, 15, 32);
  endtask
endclass

// The same with AW and W raised together, as pcie_axi_ib does: a stall of one
// channel then stops the other too.
class oab_a2o_stream_pair_test extends oab_a2o_stream_test;
  `uvm_component_utils(oab_a2o_stream_pair_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    super.configure();
    cfg.a2o_axi.aw_w_pair = 1;
  endfunction
  task stimulus();
    stream("AW + W together",       100, 0, 512);
    stream("AW + W together, mixed", 50, 0, 512);
    if (env.a2o_axi.drv.n_pairs < 600) `uvm_error("TEST", "AW and W were not driven together")
  endtask
endclass

// -----------------------------------------------------------------------------
// obi_to_apb4: wait states, pslverr, pready high outside the access phase.
class oab_o2p_rand_test extends oab_base_test;
  `uvm_component_utils(oab_o2p_rand_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.o2p_apb.wait_max = 6; cfg.o2p_apb.err_pct = 15;
  endfunction
  task stimulus();
    oab_obi_seq p = apb_seq(1500);
    run_o2p(p);
  endtask
endclass

// -----------------------------------------------------------------------------
// All three bridges, everything random at once.
class oab_rand_all_test extends oab_base_test;
  `uvm_component_utils(oab_rand_all_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    oab_err_range r = oab_err_range::type_id::create("r");
    r.lo = 32'h4000_0300; r.hi = 32'h4000_033F; r.resp = 2'b10;
    cfg.o2a_axi.err_ranges.push_back(r);
    cfg.o2a_axi.awready_pct = 70; cfg.o2a_axi.wready_pct = 70; cfg.o2a_axi.arready_pct = 70;
    cfg.o2a_axi.b_lat_max = 12; cfg.o2a_axi.r_lat_max = 12;
    cfg.a2o_obi.gnt_pct = 70; cfg.a2o_obi.lat_max = 6; cfg.a2o_obi.err_pct = 3;
    cfg.a2o_axi.bready_pct = 70; cfg.a2o_axi.rready_pct = 70;
    cfg.o2p_apb.wait_max = 4; cfg.o2p_apb.err_pct = 5;
  endfunction
  task stimulus();
    oab_obi_seq o = oab_obi_seq::type_id::create("o");
    oab_axi_seq a = oab_axi_seq::type_id::create("a");
    oab_axi_seq w = oab_axi_seq::type_id::create("w");
    o.n = 3000;
    a.n = 400; a.len_max = 255;
    w.n = 100; w.wide_pct = 30; w.len_max = 15; w.bursts = '{3'd0, 3'd1};
    fork
      run_o2a(o);
      begin run_a2o(a); run_a2o(w); end
      run_o2p(apb_seq(1000));
    join
  endtask
endclass
