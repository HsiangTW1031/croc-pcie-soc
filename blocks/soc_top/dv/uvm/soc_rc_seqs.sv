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
    foreach (blk[i]) begin
      blk[i] = $urandom();
      wr.push_back(blk[i]);
      sum += blk[i];
    end
    bar0_write(BAR0_DATA_OFF, wr);
    bar0_read(BAR0_DATA_OFF, BAR0_DATA_WORDS, rd);
    foreach (blk[i])
      if (i < rd.size() && rd[i] != blk[i])
        `uvm_error("RC_FW", $sformatf("BAR0 word %0d read back %08h, written %08h", i, rd[i], blk[i]))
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
    wr.delete(); wr.push_back(32'hCAFE_0001);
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
