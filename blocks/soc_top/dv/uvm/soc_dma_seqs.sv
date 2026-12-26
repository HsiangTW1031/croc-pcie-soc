// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_dma_seqs.sv -- Root Complex side of fw/tests/pcie_dma_test.c. The RC fills
// SRAM through BAR0, gives the firmware one job after the other, and compares
// its host memory: the data of the transfer, and the words around it.

class soc_rc_dma_seq extends soc_rc_perf_seq;
  `uvm_object_utils(soc_rc_dma_seq)

  int unsigned n_jobs = 40;

  localparam int unsigned DataWords = 'hF80 / 4;     // BAR0 below the result words
  localparam bit [31:0]   Win0      = 32'h4000_0000, Win1 = 32'h4001_0000;
  localparam bit [31:0]   NoWin     = 32'h4800_0000;
  localparam int unsigned Guard     = 40;            // words checked before and after

  protected bit [31:0]  img[DataWords];              // what BAR0 holds
  protected bit [31:0]  seq_no = 1;
  protected bit [31:0]  r_code, r_int, r_bytes, r_pint, r_irqs, r_cpu;
  int unsigned n_ok, n_err[8], n_with_traffic, n_cut, n_bme_mid, n_bad_cfg;

  typedef enum { JOB_DMA, JOB_TRAFFIC, JOB_READ_BACK, JOB_COPY, JOB_BAD_CFG, JOB_NO_WINDOW,
                 JOB_RUNS_OUT, JOB_ABORT, JOB_BME_OFF, JOB_WIN1, JOB_CPU, JOB_CPU_FAULT, JOB_BME_MID } job_e;

  function new(string name = "soc_rc_dma_seq");
    super.new(name);
  endfunction

  protected function bit [63:0] host_of(bit [31:0] axi);
    return (axi >= Win1) ? HOST_HI_BASE + (axi - Win1) : HOST_BASE + (axi - Win0);
  endfunction
  protected function bit [31:0] host_rd(bit [63:0] a);
    return ecfg.link_cfg.host_mem.read(a);
  endfunction
  protected function void bad(string s);
    `uvm_error("DMA", $sformatf("job %0d: %s", seq_no, s))
  endfunction

  // new random data in words [w, w + n) of BAR0
  protected task fill(int unsigned w, int unsigned n);
    bit [31:0] d[$];
    for (int unsigned i = 0; i < n; i++) begin
      img[w + i] = $urandom();
      d.push_back(img[w + i]);
    end
    bar0_write(4 * w, d);
  endtask

  protected task post(bit [31:0] op, src, dst, len, arg);
    bit [31:0] d[$] = {op, src, dst, len, arg};
    scfg.dma_dw = 0; scfg.dma_tlps = 0; scfg.dma_dw_at_flag = 0;
    scfg.dma_lo = host_of(dst); scfg.dma_len = len;
    bar0_write(DMA_JOB_OP, d);
    d = {seq_no};
    bar0_write(DMA_JOB_SEQ, d);
  endtask

  protected task result(bit no_flag);
    bit [31:0] d[$];
    if (no_flag) begin
      do begin
        repeat (200) @(posedge ecfg.link_cfg.vif.clk);
        bar0_read(DMA_RES_SEQ, 1, d);
      end while (d[0] != seq_no && !fw_gone());
    end else begin
      while (host_rd(HOST_DMA_FLAG) != seq_no && !fw_gone())
        repeat (scfg.mbox_poll) @(posedge ecfg.link_cfg.vif.clk);
      bar0_read(DMA_RES_SEQ, 1, d);
      if (d[0] != seq_no) bad("flag at the host, but no result in SRAM");
    end
    bar0_read(DMA_RES_CODE, 6, d);
    {r_code, r_int, r_bytes, r_pint, r_irqs, r_cpu} = {d[0], d[1], d[2], d[3], d[4], d[5]};
  endtask

  // the firmware reported a failure or ended
  protected function bit fw_gone();
    bit [31:0] m = mbox();
    if ((m & 32'hFFFF_0000) == STEP_FAIL || scfg.ctl.eoc === 1'b1) begin
      if (!fw_failed) `uvm_error("DMA", $sformatf("firmware stopped in job %0d: mailbox %08h, detail %08h",
                                                  seq_no, m, host_rd(HOST_MBOX_ARG)))
      fw_failed = 1;
    end
    return fw_failed;
  endfunction

  // bus master enable on or off (memory space stays on)
  protected task set_bme(bit on);
    bit [2:0] sts;
    cfg_wr(10'd1, on ? 32'h6 : 32'h2, sts);
    if (sts != PCIE_CPL_SC) bad($sformatf("CfgWr0 of Command: status %0d", sts));
  endtask

  // host traffic to words [w, w + n) of BAR0 until done is set
  bit done;
  protected task traffic(int unsigned w, int unsigned n);
    bit [31:0] rd[$];
    int unsigned k = 0;
    do begin
      int unsigned m = $urandom_range(1, (n < 64) ? n : 64);
      int unsigned at = w + $urandom_range(0, n - m);
      fill(at, m);
      if ($urandom_range(0, 1) == 1) begin
        bar0_read(4 * at, m, rd);
        foreach (rd[i]) if (rd[i] != img[at + i]) bad($sformatf("BAR0 word %0d %08h, written %08h", at + i, rd[i], img[at + i]));
      end
      k++;
    end while (!done || k < 2);
  endtask

  protected task one(job_e j);
    int unsigned w = 0, n;                 // source: word in BAR0, number of words
    bit [31:0]   dst, src, len, op = DMA_OP_DMA, arg = $urandom_range(0, 1);
    bit [31:0]   exp_code = 0, exp_pint = 0, exp_bytes;
    bit [63:0]   h;
    bit [31:0]   old_mem[int], data[$];
    int unsigned half = 0;
    case ($urandom_range(0, 4))
      0:       n = $urandom_range(1, 8);
      1:       n = 32 * $urandom_range(1, 8);
      default: n = $urandom_range(1, 400);
    endcase
    // with traffic: the transfer in one half of BAR0, the traffic in the other
    if (j == JOB_TRAFFIC) begin
      half = $urandom_range(0, 1);
      n = $urandom_range(100, 480);
      w = half * 512 + $urandom_range(0, (half ? DataWords - 512 : 512) - n);
    end else w = $urandom_range(0, DataWords - n);
    dst = Win0 + 'h3000 + 4 * $urandom_range(0, 'h2C00);
    if ($urandom_range(0, 1) == 1) dst[6:0] = 0;
    src = PCIE_IB_SRAM_BASE + 4 * w;
    len = 4 * n;
    exp_bytes = len;
    case (j)
      JOB_WIN1: begin                      // 64-bit host address, 4DW headers
        dst = Win1 + 4 * $urandom_range(0, 1023 - n);
      end
      JOB_READ_BACK: begin                 // the firmware's own code, in SRAM bank 0
        op  = DMA_OP_READ_BACK;
        n   = $urandom_range(16, 80);
        len = 4 * n; exp_bytes = len;
        src = 32'h1000_0000 + 4 * $urandom_range(64, 300);
      end
      JOB_COPY: begin
        op = DMA_OP_CPU_COPY;
        n  = 4 * $urandom_range(4, 20);
        w  = $urandom_range(0, DataWords - n);
        src = PCIE_IB_SRAM_BASE + 4 * w; len = 4 * n; exp_bytes = len;
      end
      JOB_BAD_CFG: begin
        exp_code = 1; exp_bytes = 0;
        n_bad_cfg++;                                  // the first one tests the source window
        case ($urandom_range((n_bad_cfg == 1) ? 4 : 0, 5))
          0: src |= 2;
          1: dst |= 1;
          2: len |= 3;
          3: len = 0;
          4: src = 32'h1000_2000 - len + 4;           // one word too far
          5: src = Win0 + 'h100;                      // the outbound window itself
        endcase
      end
      JOB_NO_WINDOW: begin
        dst = NoWin + 4 * $urandom_range(0, 1000);
        exp_code = 3; exp_bytes = 0; exp_pint = 32'h8;             // OB_WR_ATU_MISS
      end
      JOB_RUNS_OUT: begin                             // over the end of window 1
        n = $urandom_range(80, 400); w = $urandom_range(0, DataWords - n);
        src = PCIE_IB_SRAM_BASE + 4 * w; len = 4 * n;
        exp_bytes = 4 * $urandom_range(1, n - 40);
        dst = Win1 + HOST_WIN1_SIZE - exp_bytes;
        exp_code = 3; exp_pint = 32'h8;
      end
      JOB_ABORT: begin
        op  = DMA_OP_ABORT;
        n   = $urandom_range(100, 600); w = $urandom_range(0, DataWords - n);
        src = PCIE_IB_SRAM_BASE + 4 * w; len = 4 * n; exp_bytes = len;
        arg |= $urandom_range(0, 150) << 16;
      end
      JOB_BME_OFF: begin
        exp_code = 3; exp_bytes = 0; exp_pint = 32'h20;            // OB_WR_NOT_READY
        arg |= DMA_ARG_NO_FLAG;
      end
      JOB_CPU, JOB_CPU_FAULT: begin                   // the CPU writes to the host meanwhile
        n = $urandom_range(300, 700); w = $urandom_range(0, DataWords - n);
        src = PCIE_IB_SRAM_BASE + 4 * w; len = 4 * n; exp_bytes = len;
        arg |= DMA_ARG_CPU;
        if (j == JOB_CPU_FAULT) begin arg |= DMA_ARG_CPU_FAULT; exp_pint = 32'h8; end
      end
      JOB_BME_MID: begin                              // bus master off in the middle
        n = $urandom_range(400, 800); w = $urandom_range(0, DataWords - n);
        src = PCIE_IB_SRAM_BASE + 4 * w; len = 4 * n; exp_bytes = len;
        arg |= DMA_ARG_NO_FLAG;
      end
      default: ;
    endcase
    fill(w, n);
    h = host_of(dst);
    for (int i = -int'(Guard); i < int'(n + Guard); i++) old_mem[i] = host_rd(h + 4 * i);
    for (int unsigned i = 0; i < n && j != JOB_READ_BACK; i++) data.push_back(img[w + i]);
    if (j == JOB_BME_OFF) set_bme(0);

    done = 0;
    fork
      begin
        post(op, src, dst, len, arg);
        result(arg[1]);
        done = 1;
      end
      if (j == JOB_TRAFFIC) begin
        n_with_traffic++;
        traffic(half ? 0 : 512, half ? 512 : DataWords - 512);
      end
      if (j == JOB_BME_MID) begin
        int unsigned t = $urandom_range(1, 4);
        while (scfg.dma_tlps < t && !fw_gone()) @(posedge ecfg.link_cfg.vif.clk);
        set_bme(0);
      end
    join
    if (fw_failed) return;
    if (j inside {JOB_BME_OFF, JOB_BME_MID}) set_bme(1);

    // ---- the result ----
    if (j == JOB_ABORT && r_code == 4) begin
      n_cut++;
      exp_code = 4;
      if (r_bytes >= len || r_bytes % 4 != 0) bad($sformatf("aborted with BYTES_DONE %0d of %0d", r_bytes, len));
      exp_bytes = r_bytes;
    end
    if (j == JOB_BME_MID && r_code == 3) begin
      n_bme_mid++;
      exp_code = 3; exp_pint = 32'h20;
      if (r_bytes >= len || r_bytes % 4 != 0) bad($sformatf("bus master off with BYTES_DONE %0d of %0d", r_bytes, len));
      exp_bytes = r_bytes;
    end
    if (r_code != exp_code || r_bytes != exp_bytes)
      bad($sformatf("%s src %08h dst %08h len %0d: code %0d, %0d bytes done; expected %0d, %0d",
                    j.name(), src, dst, len, r_code, r_bytes, exp_code, exp_bytes));
    if (op != DMA_OP_CPU_COPY && (r_int != (exp_code ? 2 : 1) || r_irqs != (arg[0] ? 0 : 1)))
      bad($sformatf("INT_STATUS %0h, %0d interrupts, polling %0b", r_int, r_irqs, arg[0]));
    if ((r_pint & 32'h7FFC) != exp_pint) bad($sformatf("PCIe INT_STATUS %08h, expected %08h", r_pint, exp_pint));
    // ---- the host memory ----
    begin
      int unsigned stop_at = (exp_code == 4 || j == JOB_BME_MID) ? n : exp_bytes / 4;
      bit          ended = 0;
      for (int i = -int'(Guard); i < int'(n + Guard); i++) begin
        bit [31:0] g = host_rd(h + 4 * i);
        // the read-back of the CPU has compared these
        if (j == JOB_READ_BACK && i >= 0 && i < int'(n)) continue;
        if (i < 0 || i >= int'(stop_at)) begin
          if (g != old_mem[i]) bad($sformatf("host word %0d of %0d changed: %08h -> %08h", i, n, old_mem[i], g));
        end else if (i < int'(exp_bytes / 4) || !ended) begin
          // after ABORT more words than BYTES_DONE may have left, without a hole
          if (g != data[i]) begin
            if (i >= int'(exp_bytes / 4) && g == old_mem[i]) ended = 1;
            else bad($sformatf("host word %0d of %0d is %08h, source %08h", i, n, g, data[i]));
          end
        end else if (g != old_mem[i]) bad($sformatf("host word %0d written behind a hole", i));
      end
    end
    if (arg[2]) begin                      // the CPU's own words
      if (r_cpu < 16) bad($sformatf("only %0d stores of the CPU", r_cpu));
      for (int unsigned k = (r_cpu > HOST_CPU_WORDS) ? r_cpu - HOST_CPU_WORDS : 0; k < r_cpu; k++)
        if (host_rd(HOST_CPU_AREA + 4 * (k % HOST_CPU_WORDS)) != {seq_no[15:0], k[15:0]})
          bad($sformatf("store %0d of the CPU is not at the host: %08h", k, host_rd(HOST_CPU_AREA + 4 * (k % HOST_CPU_WORDS))));
    end
    // ---- on the link ----
    if (exp_code == 0 && op != DMA_OP_CPU_COPY) begin
      int unsigned t = (dst % 128 + len + 127) / 128;
      if (scfg.dma_tlps != t) bad($sformatf("%0d TLPs, %0d expected (one per 128-byte block)", scfg.dma_tlps, t));
      if (scfg.dma_dw_at_flag != n)
        bad($sformatf("the flag arrived after %0d of %0d words", scfg.dma_dw_at_flag, n));
      n_ok++;
    end
    n_err[exp_code]++;
    seq_no++;
  endtask

  // The link goes down inside a transfer and stays down. The firmware checks the DMA
  // and ends without a word to the host.
  protected task link_down();
    int unsigned t = $urandom_range(1, 6);
    bit [31:0]   dst = Win0 + 'h5000;
    fill(0, 900);
    post(DMA_OP_LINK_DOWN, PCIE_IB_SRAM_BASE, dst, 3600, 0);
    while (scfg.dma_tlps < t && scfg.ctl.eoc !== 1'b1) @(posedge ecfg.link_cfg.vif.clk);
    repeat ($urandom_range(0, 60)) @(posedge ecfg.link_cfg.vif.clk);
    ecfg.link_cfg.vif.drv_cb.link_up <= 1'b0;
    `uvm_info("DMA", $sformatf("link down after %0d TLPs", scfg.dma_tlps), UVM_LOW)
    wait (scfg.ctl.eoc === 1'b1);
    for (int unsigned i = 0; i < scfg.dma_dw; i++)
      if (host_rd(host_of(dst) + 4 * i) != img[i]) bad($sformatf("host word %0d differs before link down", i));
    if (scfg.dma_tlps >= 29) bad("the transfer was over before the link went down");
    if (scfg.ctl.exit_code == 0) last_step = STEP_PASS;
  endtask

  protected task finish_fw();
    post(DMA_OP_END, 0, Win0, 0, 0);
    wait_step(STEP_PASS);
  endtask

  protected task start_fw();
    if (!uvm_config_db #(soc_env_cfg)::get(p_sequencer, "", "soc_cfg", scfg))
      `uvm_fatal("CFG", "soc_cfg not found")
    wait_step(STEP_DMA_READY);
  endtask

  task body();
    job_e all[$] = {JOB_DMA, JOB_TRAFFIC, JOB_READ_BACK, JOB_COPY, JOB_BAD_CFG, JOB_NO_WINDOW,
                    JOB_RUNS_OUT, JOB_ABORT, JOB_BME_OFF, JOB_WIN1, JOB_CPU, JOB_CPU_FAULT, JOB_BME_MID};
    // the rest at random, a kind as often as it is listed here (Verilator ignores the
    // weights of "dist" when there are this few values)
    job_e pool[$] = {JOB_DMA, JOB_DMA, JOB_DMA, JOB_DMA, JOB_DMA, JOB_DMA, JOB_TRAFFIC, JOB_TRAFFIC, JOB_TRAFFIC,
                     JOB_TRAFFIC, JOB_TRAFFIC, JOB_TRAFFIC, JOB_CPU, JOB_CPU, JOB_CPU, JOB_CPU, JOB_CPU, JOB_ABORT,
                     JOB_ABORT, JOB_ABORT, JOB_ABORT, JOB_WIN1, JOB_WIN1, JOB_RUNS_OUT, JOB_RUNS_OUT, JOB_BAD_CFG,
                     JOB_BAD_CFG, JOB_BME_MID, JOB_BME_MID, JOB_READ_BACK, JOB_COPY, JOB_NO_WINDOW, JOB_BME_OFF,
                     JOB_CPU_FAULT};
    start_fw();
    if (fw_failed) return;
    all.shuffle();                         // every kind at least once
    for (int unsigned i = 0; i < n_jobs && !fw_failed; i++) begin
      one((i < all.size()) ? all[i] : pool[$urandom_range(0, pool.size() - 1)]);
    end
    if (fw_failed) return;
    `uvm_info("DMA", $sformatf("%0d jobs: %0d transfers complete, %0d refused, %0d write errors, %0d of the ABORTs cut a transfer; %0d with host traffic, %0d cycles with host and DMA at the SRAM port, %0d with CPU and DMA at the write mux; bus master off cut %0d",
              seq_no - 1, n_ok, n_err[1], n_err[3], n_cut, n_with_traffic, scfg.ctl.n_shared, scfg.ctl.n_aw_both, n_bme_mid), UVM_LOW)
    if (scfg.ctl.n_aw_both < 20) `uvm_error("DMA", "CPU and DMA never met at the write mux")
    if (scfg.ctl.n_shared < 20) `uvm_error("DMA", "host and DMA never met at the SRAM port")
    link_down();
  endtask
endclass : soc_rc_dma_seq

// -----------------------------------------------------------------------------
// SRAM -> host bandwidth on a fast link: the CPU's copy loop, the DMA, and the DMA
// while the host writes to SRAM at full speed. From the end of the first TLP to
// the end of the last, over the payload after the first.
// -----------------------------------------------------------------------------
class soc_rc_dma_perf_seq extends soc_rc_dma_seq;
  `uvm_object_utils(soc_rc_dma_perf_seq)

  function new(string name = "soc_rc_dma_perf_seq");
    super.new(name);
  endfunction

  protected task measure(string what, bit [31:0] op, int unsigned n, int unsigned first_dw, int unsigned min_mbps,
                         bit with_host = 0);
    bit [31:0]   dst = Win0 + 'h4000;
    int unsigned host_dw;
    fill(0, n);
    done = 0;
    fork
      begin
        if (with_host) repeat (150) @(posedge ecfg.link_cfg.vif.clk);   // the stream is running
        post(op, PCIE_IB_SRAM_BASE, dst, 4 * n, 0);
        result(0);
      end
      if (with_host) for (int unsigned i = 0; i < 160 && !done; i++) wr_one('h800, 'h20 + i / 8, i % 8);
      begin
        while (host_rd(HOST_DMA_FLAG) != seq_no && !fw_gone()) @(posedge ecfg.link_cfg.vif.clk);
        done = 1;
      end
    join
    if (fw_failed) return;
    for (int unsigned i = 0; i < n; i++)
      if (host_rd(host_of(dst) + 4 * i) != img[i]) bad($sformatf("host word %0d differs", i));
    if (r_code != 0) bad($sformatf("code %0d", r_code));
    report(what, scfg.dma_dw - first_dw, scfg.dma_c1 - scfg.dma_c0, min_mbps);
    if (with_host) report("  ... and the host's writes", scfg.dma_ib1 - scfg.dma_ib0, scfg.dma_c1 - scfg.dma_c0, 90);
    seq_no++;
  endtask

  task body();
    start_fw();
    if (fw_failed) return;
    measure("SRAM to host, CPU copies",  DMA_OP_CPU_COPY, 480, 1,  1);
    measure("SRAM to host, DMA",         DMA_OP_DMA,      512, 32, scfg.min_dma_mbps);
    measure("SRAM to host, DMA, host writes", DMA_OP_DMA, 512, 32, scfg.min_dma_mbps_shared, 1);
    if (!fw_failed) finish_fw();
  endtask
endclass : soc_rc_dma_perf_seq
