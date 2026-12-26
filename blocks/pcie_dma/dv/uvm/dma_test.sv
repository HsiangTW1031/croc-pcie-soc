// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// dma_test.sv -- tests of pcie_dma and axi4_wr_mux.

// Writes of the CPU side: one to four words, some strobes, never the DMA's area
class dma_cpu_seq extends uvm_sequence #(oab_axi_item);
  `uvm_object_utils(dma_cpu_seq)
  bit          stop;
  int unsigned max_gap = 20;
  int unsigned n_max   = 1_000_000;
  function new(string name = "dma_cpu_seq"); super.new(name); endfunction
  task body();
    for (int unsigned i = 0; i < n_max && !stop; i++) begin
      req = oab_axi_item::type_id::create("cpu");
      start_item(req);
      // own timing: the item's distributions do not go with a small max_gap
      req.c_dly.constraint_mode(0);
      if (!req.randomize() with { dir == OAB_WRITE; id == 0; size == 2; burst == 2'b01; len <= 3;
                                  addr[1:0] == 0; addr[31:12] == 20'h47FF_F; a_dly <= local::max_gap; foreach (w_dly[i]) w_dly[i] <= 2; })
        `uvm_fatal("SEQ", "randomize failed")
      req.cache = 4'($urandom()); req.prot = 3'($urandom());
      finish_item(req);
    end
  endtask
endclass

class dma_base_test extends uvm_test;
  `uvm_component_utils(dma_base_test)
  dma_env     env;
  dma_env_cfg cfg;
  bit         with_cpu;
  int unsigned cpu_gap = 20;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    cfg = dma_env_cfg::type_id::create("cfg");
    if (!uvm_config_db #(virtual dma_ctl_if)::get(this, "", "ctl_vif", cfg.ctl) ||
        !uvm_config_db #(virtual oab_obi_if)::get(this, "", "obi_vif", cfg.obi.vif) ||
        !uvm_config_db #(virtual oab_axi_if)::get(this, "", "sub_vif", cfg.sub.vif) ||
        !uvm_config_db #(virtual oab_axi_if)::get(this, "", "cpu_vif", cfg.cpu.vif))
      `uvm_fatal("CFG", "virtual interfaces not set by the testbench top")
    void'(uvm_config_db #(int unsigned)::get(this, "", "burst_bytes", cfg.burst_bytes));
    void'(uvm_config_db #(int unsigned)::get(this, "", "max_bursts", cfg.max_bursts));
    configure();
    uvm_config_db #(dma_env_cfg)::set(this, "env", "cfg", cfg);
    env = dma_env::type_id::create("env", this);
  endfunction

  virtual function void configure(); endfunction
  virtual task stimulus(); endtask

  protected function void random_bus();
    cfg.obi.gnt_pct     = $urandom_range(20, 100);
    cfg.obi.lat_min     = 1;
    cfg.obi.lat_max     = $urandom_range(1, 6);
    cfg.sub.awready_pct = $urandom_range(20, 100);
    cfg.sub.wready_pct  = $urandom_range(20, 100);
    cfg.sub.b_lat_min   = $urandom_range(0, 5);
    cfg.sub.b_lat_max   = cfg.sub.b_lat_min + $urandom_range(0, 60);
  endfunction

  // ---- registers ----
  protected task wr(bit [11:0] a, bit [31:0] d, bit exp_err = 0, bit [3:0] be = 4'hF);
    bit [31:0] q; bit e;
    cfg.ctl.xfer(1, a, d, be, q, e);
    if (e != exp_err) `uvm_error("REG", $sformatf("write %03h <- %08h: pslverr %0b", a, d, e))
  endtask
  protected task rd(bit [11:0] a, output bit [31:0] q);
    bit e;
    cfg.ctl.xfer(0, a, 0, 0, q, e);
    if (e) `uvm_error("REG", $sformatf("read %03h: pslverr", a))
  endtask
  protected task expect_reg(bit [11:0] a, bit [31:0] exp);
    bit [31:0] q;
    rd(a, q);
    if (q != exp) `uvm_error("REG", $sformatf("read %03h: %08h, expected %08h", a, q, exp))
  endtask

  // ---- one transfer ----
  protected task go(bit [31:0] s, bit [31:0] d, bit [31:0] l);
    wr(RegSrc, s); wr(RegDst, d); wr(RegLen, l);
    env.sb.begin_xfer(s, d, l);
    wr(RegCtrl, 32'h1);
  endtask

  protected task do_abort();
    env.sb.abort_written();
    wr(RegCtrl, 2);
    env.sb.abort_done();
  endtask

  // by interrupt or by polling, then compare and clear
  protected task finish(bit use_irq, output err_code_e code);
    bit [31:0] st, is_, bd, q;
    int unsigned n = 0;
    if (use_irq) begin
      while (cfg.ctl.cb.irq !== 1'b1 && n < 500_000) begin @(cfg.ctl.cb); n++; end
    end else begin
      do begin rd(RegStatus, st); n++; end while (st[0] && n < 100_000);
    end
    rd(RegStatus, st); rd(RegIntStatus, is_); rd(RegBytesDone, bd);
    if (st[0] || (is_[1:0] == 0)) `uvm_fatal("DMA", $sformatf("no end of transfer: STATUS %08h INT_STATUS %08h", st, is_))
    code = err_code_e'(st[6:4]);
    env.sb.end_xfer(is_[0], is_[1], code, bd);
    wr(RegIntStatus, is_);
    expect_reg(RegIntStatus, 0);
    if (cfg.ctl.cb.irq !== 1'b0) `uvm_error("DMA", "irq still high after the clear")
  endtask

  protected task one(bit [31:0] s, bit [31:0] d, bit [31:0] l, output err_code_e code);
    bit use_irq = $urandom_range(0, 1);
    wr(RegIntEnable, use_irq ? 3 : 0);
    go(s, d, l);
    finish(use_irq, code);
  endtask

  protected task good(bit [31:0] s, bit [31:0] d, bit [31:0] l);
    err_code_e c;
    one(s, d, l, c);
    if (c != ErrNone) `uvm_error("DMA", $sformatf("%08h -> %08h, %0d bytes: code %0d", s, d, l, c))
    else for (int unsigned i = 0; i < l; i += 4)      // end to end, memory against memory
      if (cfg.sub.mem.read(d + i) != cfg.obi.mem.read(s + i))
        `uvm_error("DMA", $sformatf("host %08h is %08h, source %08h", d + i, cfg.sub.mem.read(d + i), cfg.obi.mem.read(s + i)))
  endtask

  protected task pick(output bit [31:0] s, d, l, input int unsigned max_w = 300);
    int unsigned w;
    case ($urandom_range(0, 5))
      0:       w = $urandom_range(1, 7);
      1:       w = 32 * $urandom_range(1, 4);
      2:       w = $urandom_range(1, 64);
      default: w = $urandom_range(1, max_w);
    endcase
    l = 4 * w;
    s = cfg.src_base + 4 * $urandom_range(0, (cfg.src_end - cfg.src_base) / 4 - w);
    if ($urandom_range(0, 9) == 0) s = cfg.src_end - l;             // up to the last word
    d = 32'h4000_0000 + 4 * $urandom_range(0, 'h3FFF);
    if ($urandom_range(0, 2) == 0) d[6:0] = 0;
  endtask

  protected task fill();
    for (bit [31:0] a = cfg.src_base; a < cfg.src_end; a += 4) cfg.obi.mem.write(a, $urandom(), 4'hF);
  endtask

  task run_phase(uvm_phase phase);
    dma_cpu_seq cs = dma_cpu_seq::type_id::create("cs");
    phase.raise_objection(this);
    wait (cfg.ctl.rst_n === 1'b1);
    repeat (5) @(cfg.ctl.cb);
    fill();
    fork : watchdog
      begin
        if (with_cpu) begin
          cs.max_gap = cpu_gap;
          fork cs.start(env.cpu.sqr); join_none
        end
        stimulus();
        cs.stop = 1;
        while (!env.cpu.drv.idle()) @(cfg.ctl.cb);
        repeat (100) @(cfg.ctl.cb);
        while (!env.cpu.drv.idle()) @(cfg.ctl.cb);
        // nothing may move when no transfer runs
        repeat (200) @(cfg.ctl.cb);
      end
      begin
        repeat (3_000_000) @(cfg.ctl.cb);
        `uvm_fatal("TEST", "stimulus not finished (DUT hung?)")
      end
    join_any
    disable watchdog;
    phase.drop_objection(this);
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int n = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    $display("  %s : %s  (UVM_ERROR+UVM_FATAL = %0d)", get_type_name(), n == 0 ? "TEST PASSED" : "TEST FAILED", n);
  endfunction
endclass

`define DMA_TEST_NEW(T) `uvm_component_utils(T) \
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

class dma_smoke_test extends dma_base_test;
  `DMA_TEST_NEW(dma_smoke_test)
  task stimulus();
    good(32'h1000_0000, 32'h4000_0000, 256);
    good(32'h1000_0104, 32'h4000_0F84, 4);
    good(32'h1000_0000, 32'h4000_2000, 8192);       // the whole window
  endtask
endclass

// Reset values, strobes, read-only registers, what is refused while busy
class dma_regs_test extends dma_base_test;
  `DMA_TEST_NEW(dma_regs_test)

  // INT_STATUS cleared around the end of a transfer: a clear that completes before or
  // at the end must not take the result away
  task clear_at_end();
    int unsigned n_same = 0;
    bit [31:0]   q;
    cfg.sub.wready_pct = 100;                  // the same length every time
    repeat (2) @(cfg.ctl.cb);
    for (int unsigned d = 0; d < 60; d++) begin
      bit was_busy;
      go(32'h1000_0040, 32'h4000_0000, 16);
      repeat (d) @(cfg.ctl.cb);
      wr(RegIntStatus, 3);
      was_busy = cfg.ctl.cb.busy;            // before the edge of the clear
      if (was_busy && !cfg.ctl.busy) n_same++;
      do rd(RegStatus, q); while (q[0]);
      expect_reg(RegIntStatus, was_busy ? 1 : 0);
      env.sb.end_xfer(1, 0, ErrNone, 16);
      wr(RegIntStatus, 3);
    end
    if (n_same == 0) `uvm_error("REG", "no clear in the cycle of the end")
    configure();
  endtask
  function void configure(); cfg.sub.wready_pct = 10; endfunction
  task stimulus();
    bit [31:0] q, m[4]; bit e; err_code_e c;
    bit [11:0] rw[4] = '{RegSrc, RegDst, RegLen, RegIntEnable};
    expect_reg(RegId, DmaIdValue); expect_reg(RegVersion, DmaVersionValue);
    expect_reg(RegCtrl, 0); expect_reg(RegStatus, 0); expect_reg(RegIntStatus, 0);
    expect_reg(RegBytesDone, 0);
    foreach (rw[i]) begin expect_reg(rw[i], 0); m[i] = 0; end
    repeat (100) begin
      int i = $urandom_range(0, 3);
      bit [3:0] be = 4'($urandom()); bit [31:0] d = $urandom();
      wr(rw[i], d, 0, be);
      for (int b = 0; b < 4; b++) if (be[b]) m[i][8*b +: 8] = d[8*b +: 8];
      if (rw[i] == RegIntEnable) m[i] &= 3;
      foreach (rw[j]) expect_reg(rw[j], m[j]);
    end
    // read-only and missing registers
    wr(RegId, 0, 1); wr(RegVersion, 0, 1); wr(RegStatus, 0, 1); wr(RegBytesDone, 0, 1);
    for (int a = 'h28; a < 'h1000; a = (a << 1) + 4) begin
      wr(12'(a), 1, 1);
      cfg.ctl.xfer(0, 12'(a), 0, 0, q, e);
      if (!e || q != 0) `uvm_error("REG", $sformatf("read of missing %03h: %08h, pslverr %0b", a, q, e))
    end
    // narrow accesses as the debug module makes them
    wr(RegSrc, 32'h1234_5678); wr(RegSrc + 1, 32'hAAAA_AAAA, 0, 4'b0010); wr(RegSrc + 2, 32'h5555_5555, 0, 4'b1100);
    expect_reg(RegSrc, 32'h5555_AA78); expect_reg(RegId + 2, DmaIdValue);
    // no START without its strobe, no ABORT while idle
    wr(RegIntEnable, 3);
    wr(RegCtrl, 1, 0, 4'hE); wr(RegCtrl, 2);
    repeat (20) @(cfg.ctl.cb);
    expect_reg(RegStatus, 0); expect_reg(RegIntStatus, 0);
    // while busy
    go(32'h1000_0000, 32'h4000_0000, 1024);
    rd(RegStatus, q); if (!q[0]) `uvm_error("REG", "not busy after START")
    wr(RegSrc, 1, 1); wr(RegDst, 1, 1); wr(RegLen, 1, 1); wr(RegCtrl, 1, 1);
    wr(RegCtrl, 3, 1);                       // refused as a whole: no ABORT either
    expect_reg(RegSrc, 32'h1000_0000); expect_reg(RegDst, 32'h4000_0000); expect_reg(RegLen, 1024);
    finish(1, c);
    if (c != ErrNone) `uvm_error("REG", "refused writes disturbed the transfer")
    // START and ABORT together while idle: it starts
    wr(RegSrc, 32'h1000_0000); wr(RegDst, 32'h4000_0000); wr(RegLen, 256);
    env.sb.begin_xfer(32'h1000_0000, 32'h4000_0000, 256);
    wr(RegCtrl, 3);
    finish(1, c);
    if (c != ErrNone) `uvm_error("REG", $sformatf("START with ABORT while idle: code %0d", c))
    clear_at_end();
    // each bit clears alone and is masked alone; START clears the old result
    wr(RegIntEnable, 2);
    go(32'h1000_0000, 32'h4000_0000, 4);
    do rd(RegStatus, q); while (q[0]);
    expect_reg(RegIntStatus, 1);
    if (cfg.ctl.cb.irq !== 0) `uvm_error("REG", "irq for a bit that is not enabled")
    wr(RegIntStatus, 2); expect_reg(RegIntStatus, 1);
    wr(RegIntStatus, 1, 0, 4'hE); expect_reg(RegIntStatus, 1);
    env.sb.end_xfer(1, 0, ErrNone, 4);
    go(32'h1000_0002, 32'h4000_0000, 4);
    finish(1, c);
    if (c != ErrCfg) `uvm_error("REG", "misaligned source accepted")
  endtask
endclass

// Every start in a burst with every short length
class dma_align_test extends dma_base_test;
  `DMA_TEST_NEW(dma_align_test)
  function void configure(); cfg.sub.b_lat_max = 10; endfunction
  task stimulus();
    for (int unsigned o = 0; o < 32; o++)
      for (int unsigned w = 1; w <= 70; w += $urandom_range(1, 5))
        good(cfg.src_base + 4 * $urandom_range(0, 1900), 32'h4000_1000 + 4 * o, 4 * w);
  endtask
endclass

class dma_rand_test extends dma_base_test;
  `DMA_TEST_NEW(dma_rand_test)
  task stimulus();
    repeat (15) begin
      random_bus();
      repeat (10) begin
        bit [31:0] s, d, l;
        pick(s, d, l);
        good(s, d, l);
      end
    end
  endtask
endclass

// Not allowed: each rule alone, at its limit, and just inside it
class dma_cfg_err_test extends dma_base_test;
  `DMA_TEST_NEW(dma_cfg_err_test)
  task refuse(bit [31:0] s, d, l);
    err_code_e c;
    one(s, d, l, c);
    if (c != ErrCfg) `uvm_error("DMA", $sformatf("%08h -> %08h, %0d bytes not refused (code %0d)", s, d, l, c))
  endtask
  task stimulus();
    bit [31:0] b = cfg.src_base, e = cfg.src_end, h = 32'h4000_0000;
    for (int i = 1; i < 4; i++) begin
      refuse(b + i, h, 64); refuse(b, h + i, 64); refuse(b, h, 64 + i); refuse(b, h, i);
    end
    refuse(b, h, 0);
    refuse(b - 4, h, 64); refuse(b - 4, h, 4); refuse(e, h, 4); refuse(e - 4, h, 8);
    refuse(b, h, e - b + 4); refuse(32'h4000_0000, h, 64); refuse(32'h2000_0000, h, 4); refuse(0, h, 4);
    refuse(b, h, 32'hFFFF_FFFC); refuse(b + 4, h, 32'hFFFF_FFFC); refuse(e - 4, h, 32'hF000_0004);
    good(e - 4, h, 4); good(b, h, e - b); good(b, h, 4);
    repeat (100) begin
      bit [31:0] s, d, l; err_code_e c;
      pick(s, d, l, 40);
      if ($urandom_range(0, 1)) s ^= 1 << $urandom_range(0, 31);
      if ($urandom_range(0, 1)) l ^= 1 << $urandom_range(0, 31);
      one(s, d, l, c);                 // the scoreboard knows what is legal
    end
  endtask
endclass

class dma_rd_err_test extends dma_base_test;
  `DMA_TEST_NEW(dma_rd_err_test)
  task stimulus();
    repeat (120) begin
      bit [31:0] s, d, l; err_code_e c; bit [31:0] at;
      oab_err_range r = oab_err_range::type_id::create("r");
      random_bus();
      pick(s, d, l, 150);
      at = s + 4 * $urandom_range(0, l / 4 - 1);
      r.lo = at; r.hi = at + 3;
      cfg.obi.err_ranges.delete();
      cfg.obi.err_ranges.push_back(r);
      one(s, d, l, c);
      if (c != ErrRead) `uvm_error("DMA", $sformatf("failed read at %08h: code %0d", at, c))
      cfg.obi.err_ranges.delete();
      if ($urandom_range(0, 1)) begin pick(s, d, l, 40); good(s, d, l); end   // works again
    end
  endtask
endclass

class dma_wr_err_test extends dma_base_test;
  `DMA_TEST_NEW(dma_wr_err_test)
  task stimulus();
    repeat (120) begin
      bit [31:0] s, d, l; err_code_e c; bit [31:0] at;
      oab_err_range r = oab_err_range::type_id::create("r");
      random_bus();
      pick(s, d, l, 200);
      at = (d + 4 * $urandom_range(0, l / 4 - 1)) & ~(cfg.burst_bytes - 1);
      if (at < d) at = d;                       // the start of one of its bursts
      r.lo = at; r.hi = at; r.resp = ($urandom_range(0, 1) == 1) ? 2'b11 : 2'b10;
      cfg.sub.err_ranges.delete();
      cfg.sub.err_ranges.push_back(r);
      one(s, d, l, c);
      if (c != ErrWrite) `uvm_error("DMA", $sformatf("failed write at %08h: code %0d", at, c))
      cfg.sub.err_ranges.delete();
      if ($urandom_range(0, 1)) begin pick(s, d, l, 40); good(s, d, l); end
    end
  endtask
endclass

class dma_abort_test extends dma_base_test;
  `DMA_TEST_NEW(dma_abort_test)
  int unsigned n_cut, n_late;
  task stimulus();
    repeat (250) begin
      bit [31:0] s, d, l; err_code_e c;
      random_bus();
      pick(s, d, l, ($urandom_range(0, 3) == 0) ? 1500 : 150);   // long ones have bursts left to start
      wr(RegIntEnable, 3);
      go(s, d, l);
      @(cfg.ctl.cb);                  // busy as sampled now
      // mostly inside the transfer, often close to its end
      if ($urandom_range(0, 2) == 0)
        while (cfg.ctl.n_w - env.sb.w0 + cfg.burst_bytes / 4 < l / 4 && cfg.ctl.cb.busy === 1'b1) @(cfg.ctl.cb);
      // or right at it: the APB write takes effect 3 clocks after this loop ends
      if ($urandom_range(0, 3) == 0)
        while (cfg.ctl.n_w - env.sb.w0 + $urandom_range(0, 6) < l / 4 && cfg.ctl.cb.busy === 1'b1) @(cfg.ctl.cb);
      else repeat ($urandom_range(0, (l > 400) ? 400 : l)) @(cfg.ctl.cb);
      do_abort();
      finish(1, c);
      if (c == ErrAbort) n_cut++; else if (c == ErrNone) n_late++;
      else `uvm_error("DMA", $sformatf("code %0d after ABORT", c))
      if ($urandom_range(0, 1)) begin pick(s, d, l, 40); good(s, d, l); end
    end
    `uvm_info("DMA", $sformatf("%0d transfers cut by ABORT, %0d over before it", n_cut, n_late), UVM_LOW)
    if (n_cut < 40 || n_late < 10) `uvm_error("DMA", "the cases this test is for were not reached")
  endtask
endclass

// One word per cycle with memories that never wait
class dma_perf_test extends dma_base_test;
  `DMA_TEST_NEW(dma_perf_test)
  task stimulus();
    for (int unsigned k = 0; k < 3; k++) begin
      int unsigned c0, n; bit [31:0] l = (k == 0) ? 128 : (k == 1) ? 1024 : 8192; err_code_e c;
      wr(RegIntEnable, 3);
      go(cfg.src_base, 32'h4000_0000, l);
      c0 = cfg.ctl.cyc;
      while (cfg.ctl.cb.irq !== 1'b1) @(cfg.ctl.cb);
      n = cfg.ctl.cyc - c0;
      finish(1, c);
      `uvm_info("PERF", $sformatf("%0d words in %0d cycles, START to interrupt", l / 4, n), UVM_LOW)
      if (cfg.max_bursts >= 4 && n > l / 4 + 24)
        `uvm_error("PERF", $sformatf("%0d cycles for %0d words, at most %0d expected", n, l / 4, l / 4 + 24))
    end
  endtask
endclass

// The CPU writes through the mux all the time
class dma_mix_test extends dma_rand_test;
  `DMA_TEST_NEW(dma_mix_test)
  function void configure(); with_cpu = 1; endfunction
endclass

// Heavy CPU traffic: neither side may starve (the mux asserts round robin)
class dma_mix_heavy_test extends dma_base_test;
  `DMA_TEST_NEW(dma_mix_heavy_test)
  function void configure(); with_cpu = 1; cpu_gap = 0; cfg.sub.b_lat_max = 8; endfunction
  task stimulus();
    repeat (30) begin
      bit [31:0] s, d, l;
      pick(s, d, l, 500);
      good(s, d, l);
    end
    if (env.sb.n_cpu < 200) `uvm_error("DMA", $sformatf("only %0d CPU writes", env.sb.n_cpu))
  endtask
endclass

// Everything at once: random errors on both sides, ABORT, CPU traffic
class dma_rand_all_test extends dma_base_test;
  `DMA_TEST_NEW(dma_rand_all_test)
  function void configure(); with_cpu = 1; endfunction
  task stimulus();
    repeat (400) begin
      bit [31:0] s, d, l; err_code_e c;
      bit two = ($urandom_range(0, 5) == 0);      // a write error and an ABORT in one transfer
      random_bus();
      cfg.obi.err_pct = ($urandom_range(0, 3) == 0) ? $urandom_range(1, 5) : 0;
      cfg.sub.err_pct = ($urandom_range(0, 3) == 0) ? $urandom_range(1, 30) : 0;
      if (two) begin cfg.obi.err_pct = 0; cfg.sub.err_pct = 40; end
      pick(s, d, l, ($urandom_range(0, 9) == 0) ? 1500 : 200);
      if ($urandom_range(0, 7) == 0) l ^= 1 << $urandom_range(0, 31);
      wr(RegIntEnable, 3);
      go(s, d, l);
      if (two || $urandom_range(0, 4) == 0) begin
        repeat ($urandom_range(0, 200)) @(cfg.ctl.cb);
        do_abort();
      end
      finish(1, c);
    end
    cfg.obi.err_pct = 0; cfg.sub.err_pct = 0;
    `uvm_info("DMA", $sformatf("two errors: read first %0d, write before ABORT %0d, ABORT before write %0d",
              env.sb.n_first[0], env.sb.n_first[1], env.sb.n_first[2]), UVM_LOW)
    if (env.sb.n_first[0] == 0 || env.sb.n_first[1] == 0 || env.sb.n_first[2] == 0)
      `uvm_error("DMA", "no transfer with two errors in a known order")
  endtask
endclass
