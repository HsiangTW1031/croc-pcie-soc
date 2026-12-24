// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_rc_seqs.sv -- Root Complex side of the firmware test
// (fw/tests/pcie_soc_test.c, protocol in fw/include/soc_test_proto.h).
//
// The firmware leaves step codes in a host-memory mailbox, through the
// outbound window; this sequence polls the RC's host memory model for them
// and answers through BAR0, which the SoC maps to SRAM.

class soc_rc_fw_seq extends pcie_rc_base_seq;
  `uvm_object_utils(soc_rc_fw_seq)

  soc_env_cfg scfg;

  // results, for the test
  int unsigned n_ib_wr_tlps, n_ib_rd_tlps, n_ib_dw;
  bit          fw_failed;
  bit [31:0]   fw_fail_code, fw_fail_arg;
  bit [31:0]   last_step;

  bit          read_back = 1;    // read the block back before its sum and magic

  protected bit [31:0] blk[BAR0_DATA_WORDS];

  function new(string name = "soc_rc_fw_seq");
    super.new(name);
  endfunction

  // ---------------------------------------------------------------------------
  protected function bit [31:0] mbox();
    return ecfg.link_cfg.host_mem.read(HOST_MBOX);
  endfunction

  // Wait until the firmware posts `step`. Returns 0 if it reported a failure
  // or main() returned first.
  protected task wait_step(bit [31:0] step);
    forever begin
      bit [31:0] m = mbox();
      if (m == step) begin
        last_step = step;
        `uvm_info("RC_FW", $sformatf("firmware step %0d", step), UVM_LOW)
        return;
      end
      if ((m & 32'hFFFF_0000) == STEP_FAIL) begin
        fw_failed    = 1;
        fw_fail_code = m;
        fw_fail_arg  = ecfg.link_cfg.host_mem.read(HOST_MBOX_ARG);
        `uvm_error("RC_FW", $sformatf("firmware check %0h failed (detail %08h) while the RC waited for step %0d",
                                      m[15:0], fw_fail_arg, step))
        return;
      end
      if (scfg.ctl.eoc === 1'b1) begin
        fw_failed = 1;
        `uvm_error("RC_FW", $sformatf("firmware ended (code %0d) while the RC waited for step %0d",
                                      scfg.ctl.exit_code, step))
        return;
      end
      repeat (scfg.mbox_poll) @(posedge ecfg.link_cfg.vif.clk);
    end
  endtask

  // BAR0 accesses split into TLPs of random length (1..ib_max_dw DW),
  // none crossing the 4 KB BAR
  protected task bar0_write(int unsigned off, bit [31:0] data[$]);
    int unsigned i = 0;
    while (i < data.size()) begin
      int unsigned n = $urandom_range(1, scfg.ib_max_dw);
      bit [31:0]   d[];
      if (n > data.size() - i) n = data.size() - i;
      d = new[n];
      foreach (d[k]) d[k] = data[i + k];
      mem_wr(ecfg.bar0_addr + off + 4 * i, d, 4'hF, 4'hF, scfg.ib_bubbles && ($urandom_range(0, 1) == 1), 0);
      n_ib_wr_tlps++;
      n_ib_dw += n;
      i += n;
    end
  endtask

  protected task bar0_read(int unsigned off, int unsigned words, output bit [31:0] data[$]);
    int unsigned i = 0;
    data.delete();
    while (i < words) begin
      int unsigned n = $urandom_range(1, scfg.ib_max_dw);
      bit [31:0]   d[$];
      bit [2:0]    sts;
      if (n > words - i) n = words - i;
      mem_rd(ecfg.bar0_addr + off + 4 * i, n, d, sts);
      n_ib_rd_tlps++;
      if (sts != PCIE_CPL_SC)
        `uvm_error("RC_FW", $sformatf("BAR0 read at %03h: completion status %0d", off + 4 * i, sts))
      if (d.size() != n)
        `uvm_error("RC_FW", $sformatf("BAR0 read at %03h: %0d DW back, %0d asked", off + 4 * i, d.size(), n))
      foreach (d[k]) data.push_back(d[k]);
      i += n;
    end
  endtask

  // Runs when the firmware has set up the inbound path and waits for the block.
  // It may use BAR0 except the words of the block's sum and magic.
  protected virtual task before_block();
  endtask

  // ---------------------------------------------------------------------------
  task body();
    bit [31:0] rd[$];
    bit [31:0] wr[$];
    bit [31:0] sum = 0;

    if (!uvm_config_db #(soc_env_cfg)::get(p_sequencer, "", "soc_cfg", scfg))
      `uvm_fatal("CFG", "soc_cfg not found")

    // ---- step 5: inbound block ----
    wait_step(STEP_IB_READY);
    if (fw_failed) return;
    before_block();
    foreach (blk[i]) begin
      blk[i] = $urandom();
      wr.push_back(blk[i]);
      sum += blk[i];
    end
    bar0_write(BAR0_DATA_OFF, wr);
    if (read_back) begin
      bar0_read(BAR0_DATA_OFF, BAR0_DATA_WORDS, rd);
      foreach (blk[i])
        if (i < rd.size() && rd[i] != blk[i])
          `uvm_error("RC_FW", $sformatf("BAR0 word %0d read back %08h, written %08h", i, rd[i], blk[i]))
    end
    wr.delete(); wr.push_back(sum);
    bar0_write(BAR0_SUM_OFF, wr);
    wr.delete(); wr.push_back(BAR0_MAGIC);
    bar0_write(BAR0_MAGIC_OFF, wr);

    wait_step(STEP_COPY_DONE);
    if (fw_failed) return;
    foreach (blk[i]) begin
      bit [31:0] h = ecfg.link_cfg.host_mem.read(HOST_COPY_AREA + 4 * i);
      if (h != blk[i])
        `uvm_error("RC_FW", $sformatf("firmware copy word %0d in host memory %08h, expected %08h", i, h, blk[i]))
    end

    // ---- step 7: inbound errors (IB_BASE points at an error target) ----
    wait_step(STEP_IB_ERR_READY);
    if (fw_failed) return;
    // several words, so that writes fail while others are on their way; the
    // firmware expects the address of the first one in IB_ERR_ADDR
    wr.delete();
    repeat ($urandom_range(1, 8)) wr.push_back($urandom());
    bar0_write(BAR0_ERR_OFF, wr);
    begin
      bit [31:0] d[$];
      bit [2:0]  sts;
      mem_rd(ecfg.bar0_addr + BAR0_ERR_OFF, 1, d, sts);
      // the bridge completes the read with IB_ERR_RDATA (and raises IB_RD_ERR)
      if (sts != PCIE_CPL_SC || d.size() != 1 || d[0] != IB_ERR_RDATA_VALUE)
        `uvm_error("RC_FW", $sformatf("failed inbound read: status %0d data %p, expected SC %08h",
                                      sts, d, IB_ERR_RDATA_VALUE))
    end

    // ---- after the firmware restored IB_BASE: inbound works again ----
    wait_step(STEP_IB_RESTORED);
    if (fw_failed) return;
    wr.delete(); wr.push_back(32'h0BAD_C0DE ^ blk[0]);
    bar0_write('h20, wr);
    bar0_read('h20, 1, rd);
    if (rd.size() != 1 || rd[0] != wr[0])
      `uvm_error("RC_FW", $sformatf("inbound after recovery: read %p, wrote %08h", rd, wr[0]))

    wait_step(STEP_PASS);
  endtask
endclass : soc_rc_fw_seq

// -----------------------------------------------------------------------------
// Bandwidth of the inbound path: streams of 128-byte TLPs to and from SRAM,
// without gaps, as fast as the credits of the endpoint allow.
//   write  from the first to the last word granted at the crossbar
//   read   from the first MRd to the last DW of the completions
// Bank 2 of the SRAM is idle; the firmware polls a word in bank 3 meanwhile.
// -----------------------------------------------------------------------------
class soc_rc_perf_seq extends soc_rc_fw_seq;
  `uvm_object_utils(soc_rc_perf_seq)

  localparam int unsigned TlpDw   = 32;
  localparam int unsigned ClkKhz  = 62500;      // sign-off clock, for the MB/s in the log
  int unsigned n_tlp    = 64;
  int unsigned n_rd_out = 8;                    // MRd in flight

  function new(string name = "soc_rc_perf_seq");
    super.new(name);
  endfunction

  protected function void report(string what, int unsigned dw, int unsigned cycles, int unsigned min_mbps);
    int unsigned mbps = (longint'(dw) * 4 * ClkKhz) / (longint'(cycles) * 1000);
    `uvm_info("PERF", $sformatf("%-28s %0d bytes in %0d cycles: %0d MB/s at %0d.%0d MHz",
              what, dw * 4, cycles, mbps, ClkKhz / 1000, (ClkKhz % 1000) / 100), UVM_LOW)
    if (min_mbps == 0)
      `uvm_error("PERF", {what, ": no limit set"})
    if (mbps < min_mbps)
      `uvm_error("PERF", $sformatf("%s: %0d MB/s, at least %0d expected", what, mbps, min_mbps))
  endfunction

  protected function bit [31:0] pat(int unsigned salt, int unsigned dw);
    return (32'h9E37_79B9 * (dw + 1)) ^ {salt[7:0], 24'h0};
  endfunction

  // TLP j of a 1 KB window, without gaps
  protected task wr_one(int unsigned off, int unsigned salt, int unsigned j);
    pcie_tlp_item t = mk(TLP_MWR, "stream_wr");
    t.addr        = ecfg.bar0_addr + off + j * TlpDw * 4;
    t.len         = TlpDw;
    t.first_be    = 4'hF;
    t.last_be     = 4'hF;
    t.payload     = new[TlpDw];
    foreach (t.payload[k]) t.payload[k] = pat(salt, j * TlpDw + k);
    t.bubbles     = 0;
    t.ep          = 0;
    t.idle_cycles = 0;
    send(t);
  endtask

  // n_tlp MWr over a 1 KB window; every pass over the window has its own data
  protected task wr_stream(string what, int unsigned off, int unsigned salt, int unsigned min_mbps);
    int unsigned c0 = 0, n0;
    n0 = scfg.ctl.n_ib_beat;
    fork
      for (int unsigned i = 0; i < n_tlp; i++) wr_one(off, salt + i / 8, i % 8);
      begin
        while (scfg.ctl.n_ib_beat == n0) @(posedge ecfg.link_cfg.vif.clk);
        c0 = scfg.ctl.last_ib_beat;
        while (scfg.ctl.n_ib_beat - n0 < n_tlp * TlpDw) @(posedge ecfg.link_cfg.vif.clk);
      end
    join
    report(what, n_tlp * TlpDw, scfg.ctl.last_ib_beat - c0 + 1, min_mbps);
  endtask

  protected task rd_one(int unsigned addr, int unsigned salt, int unsigned dw);
    bit [31:0] d[$];
    bit [2:0]  sts;
    mem_rd(addr, TlpDw, d, sts);
    if (sts != PCIE_CPL_SC || d.size() != TlpDw)
      `uvm_error("PERF", $sformatf("read at %08h: status %0d, %0d DW", addr, sts, d.size()))
    foreach (d[k])
      if (d[k] != pat(salt, dw + k))
        `uvm_error("PERF", $sformatf("read at %08h DW %0d: %08h, expected %08h", addr, k, d[k], pat(salt, dw + k)))
  endtask

  protected task rd_stream(string what, int unsigned off, int unsigned salt, int unsigned min_mbps);
    int unsigned c0;
    semaphore    slots = new(n_rd_out);
    c0 = scfg.ctl.cycle;
    for (int unsigned i = 0; i < n_tlp; i++) begin
      automatic int unsigned j = i % 8;
      slots.get();
      fork begin
        rd_one(ecfg.bar0_addr + off + j * TlpDw * 4, salt, j * TlpDw);
        slots.put();
      end join_none
      #0;
    end
    slots.get(n_rd_out);
    report(what, n_tlp * TlpDw, scfg.ctl.cycle - c0, min_mbps);
  endtask

  protected virtual task before_block();
    int unsigned last = (n_tlp - 1) / 8;
    wr_stream("write, SRAM bank idle",   'h400, 'h10, scfg.min_wr_mbps);
    rd_stream("read, SRAM bank idle",    'h400, 'h10 + last, scfg.min_rd_mbps);
    wr_stream("write, CPU polls the bank", 'h800, 'h40, scfg.min_wr_mbps_shared);
    rd_stream("read, CPU polls the bank",  'h800, 'h40 + last, scfg.min_rd_mbps_shared);
  endtask
endclass : soc_rc_perf_seq

// -----------------------------------------------------------------------------
// Producer / consumer order with several posted writes on their way
// (IB_WR_MAX = 8). PCIe: a read must not pass an earlier write, and writes
// arrive in the order they were sent.
//   1  an MWr with new data, at once an MRd of its last words; often the MWr
//      crosses from one SRAM bank into the next
//   2  write and read streams at the same time, in different windows
//   3  (body) the firmware's block, its sum and its magic word without a read
//      in between: when the CPU sees the magic, the data must be there
// -----------------------------------------------------------------------------
class soc_rc_order_seq extends soc_rc_perf_seq;
  `uvm_object_utils(soc_rc_order_seq)
  int unsigned n_raw = 80;
  int unsigned n_part;                          // MWr with some bytes disabled

  localparam int unsigned BankOff = 'h800;      // BAR0 offset of the next bank

  function new(string name = "soc_rc_order_seq");
    super.new(name);
    read_back = 0;
  endfunction

  protected task read_after_write();
    int unsigned n   = $urandom_range(1, 32);
    int unsigned m   = $urandom_range(1, (n < 8) ? n : 8);
    int unsigned off;
    bit [31:0]   d[] = new[n];
    bit [31:0]   r[$];
    bit [2:0]    sts;
    if (n > 1 && $urandom_range(0, 1) == 1) off = BankOff - 4 * $urandom_range(1, n - 1);
    else                                    off = 4 * $urandom_range(0, (BAR0_SUM_OFF / 4) - n);
    foreach (d[k]) d[k] = $urandom();
    mem_wr(ecfg.bar0_addr + off, d, 4'hF, 4'hF, 0, 0);
    // half the time a second MWr over it, which leaves some bytes as they are
    if ($urandom_range(0, 1) == 1) begin
      bit [31:0] p[] = new[n];
      bit [3:0]  fbe = 4'($urandom_range(1, 14)), lbe = 4'hF >> $urandom_range(0, 3);
      if (n > 1) fbe = 4'hF << $urandom_range(1, 3);   // must be contiguous here
      foreach (p[k]) p[k] = $urandom();
      mem_wr(ecfg.bar0_addr + off, p, fbe, lbe, 0, 0);
      foreach (d[k]) begin
        bit [3:0] be = (k == 0) ? fbe : (k == n - 1) ? lbe : 4'hF;
        for (int b = 0; b < 4; b++) if (be[b]) d[k][8*b +: 8] = p[k][8*b +: 8];
      end
      n_part++;
    end
    mem_rd(ecfg.bar0_addr + off + 4 * (n - m), m, r, sts);
    if (sts != PCIE_CPL_SC || r.size() != m)
      `uvm_error("ORDER", $sformatf("read after write at %03h: status %0d, %0d DW", off, sts, r.size()))
    foreach (r[k])
      if (r[k] != d[n - m + k])
        `uvm_error("ORDER", $sformatf("read passed the write before it: offset %03h is %08h, written %08h",
                                      off + 4 * (n - m + k), r[k], d[n - m + k]))
  endtask

  // writes into window w while window r is read
  protected task both_ways(int unsigned w, int unsigned w_salt, int unsigned r, int unsigned r_salt);
    fork
      for (int unsigned i = 0; i < 32; i++) wr_one(w, w_salt, i % 8);
      for (int unsigned i = 0; i < 16; i++)
        rd_one(ecfg.bar0_addr + r + (i % 8) * TlpDw * 4, r_salt, (i % 8) * TlpDw);
    join
  endtask

  protected virtual task before_block();
    repeat (n_raw) read_after_write();
    for (int unsigned j = 0; j < 8; j++) wr_one('h400, 'h70, j);
    both_ways('h800, 'h71, 'h400, 'h70);
    both_ways('h400, 'h72, 'h800, 'h71);
    for (int unsigned j = 0; j < 8; j++) rd_one(ecfg.bar0_addr + 'h400 + j * TlpDw * 4, 'h72, j * TlpDw);
    `uvm_info("ORDER", $sformatf("%0d reads after writes, %0d of them after a partial one; at most %0d writes without B, a read waited for up to %0d, %0d bank changes under way",
              n_raw, n_part, scfg.ctl.max_ib_wr, scfg.ctl.max_wr_ahead, scfg.ctl.n_bank_sw), UVM_LOW)
    // max_wr_ahead stays 0 here: SRAM has answered every write by the time the
    // endpoint has decoded the read behind it. Its own testbench has slow
    // subordinates and covers the rule that holds the read back.
    if (scfg.ctl.max_ib_wr < 4 || scfg.ctl.n_bank_sw < 10 || n_part < 10)
      `uvm_error("ORDER", "the cases this test is for were not reached")
  endtask
endclass : soc_rc_order_seq
