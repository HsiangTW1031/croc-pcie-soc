// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_env.sv -- SoC environment: the Root Complex link agent (pcie_rc_vip_pkg),
// a TLP scoreboard that checks what the SoC sends against the outbound
// windows the firmware programs, and functional coverage.

// -----------------------------------------------------------------------------
class soc_env_cfg extends uvm_object;
  `uvm_object_utils(soc_env_cfg)

  pcie_tl_env_cfg     rc;        // RC sequences read it as "env_cfg"
  virtual soc_ctl_if  ctl;

  int unsigned timeout_us   = 20000;   // whole test (simulated time)
  int unsigned mbox_poll    = 40;      // cycles between mailbox polls
  int unsigned ib_max_dw    = 32;      // longest RC MWr / MRd into BAR0
  bit          ib_bubbles   = 1;       // RC inserts valid gaps inside TLPs
  // soc_perf_test: smallest inbound bandwidth accepted (MB/s at 62.5 MHz),
  // 0 = not set, which the sequence refuses
  int unsigned min_dma_mbps, min_dma_mbps_shared;
  // DMA tests: which TLPs to the host belong to the transfer (host address, bytes)
  bit [63:0]   dma_lo;
  int unsigned dma_len;
  int unsigned dma_dw, dma_tlps;       // seen since the sequence cleared them
  int unsigned dma_dw_at_flag;         // ... when HOST_DMA_FLAG was written
  int unsigned dma_c0, dma_c1;         // cycles of the first and last TLP's end
  int unsigned dma_ib0, dma_ib1;       // inbound words granted by then
  int unsigned min_wr_mbps, min_wr_mbps_shared, min_rd_mbps, min_rd_mbps_shared;

  function new(string name = "soc_env_cfg");
    super.new(name);
    rc = pcie_tl_env_cfg::type_id::create("rc");
    // croc_pcie_user_domain parameters of pcie_tl_axi_top
    rc.vendor_id      = 16'hFEED;
    rc.device_id      = 16'hC0C5;
    rc.bar0_size_log2 = 12;
    rc.mps_supported  = 3'd0;          // 128 B
    rc.mps_program    = 3'd0;
    rc.cto_tick_cycles = 63;
    rc.clk_ns          = 50;
    rc.ep_bus         = 8'h01;
    rc.ep_dev         = 5'd0;
    rc.bar0_addr      = 32'hF000_0000;
    rc.link_cfg.host_mem.seed_pattern = HOST_SEED;
  endfunction

  function bit [15:0] ep_id();
    return {rc.ep_bus, rc.ep_dev, 3'd0};
  endfunction
endclass : soc_env_cfg

// -----------------------------------------------------------------------------
// TLP scoreboard
//   DUT -> RC requests: inside an outbound window, 3DW/4DW header as the
//   address needs, length within MPS (writes) / MRRS (reads), requester ID =
//   the ID the RC gave the function, TC 0.
//   DUT -> RC completions: completer ID, successful status except for the
//   reads the test expects to fail.
//   RC -> DUT writes to BAR0: every word reaches the crossbar once, in the order
//   sent, with its data and byte enables. The offset in BAR0 is compared; the
//   upper address bits are IB_BASE, which the firmware changes.
// -----------------------------------------------------------------------------
`uvm_analysis_imp_decl(_dut)
`uvm_analysis_imp_decl(_rc)

typedef struct { bit [31:0] addr, data; bit [3:0] be; } soc_ctl_if_wr_t;

class soc_tlp_sb extends uvm_component;
  `uvm_component_utils(soc_tlp_sb)

  uvm_analysis_imp_dut #(pcie_tlp_item, soc_tlp_sb) dut_imp;
  uvm_analysis_imp_rc  #(pcie_tlp_item, soc_tlp_sb) rc_imp;

  soc_env_cfg cfg;

  int unsigned n_dut_mwr, n_dut_mrd, n_dut_cpl, n_rc_req, n_rc_cpl, n_win1, n_err;
  protected pcie_tlp_kind_e rc_req_kind[bit [7:0]];   // tag -> kind of the RC request

  protected soc_ctl_if_wr_t exp_wr_q[$];              // words of the RC's writes
  int unsigned n_ib_wr;

  // coverage
  pcie_tlp_item cov_t;
  bit           cov_from_dut;

  covergroup cg_tlp;
    option.per_instance = 1;
    cp_dir  : coverpoint cov_from_dut { bins dut = {1}; bins rc = {0}; }
    cp_kind : coverpoint cov_t.kind {
      bins mwr = {TLP_MWR}; bins mrd = {TLP_MRD}; bins cpl = {TLP_CPL}; bins cpld = {TLP_CPLD};
      bins cfg = {TLP_CFGRD0, TLP_CFGWR0};
    }
    cp_hdr  : coverpoint cov_t.is_4dw();
    cp_len  : coverpoint cov_t.len {
      bins one = {1}; bins few = {[2:7]}; bins mid = {[8:31]}; bins max = {32};
    }
    cp_fbe  : coverpoint cov_t.first_be {
      bins full = {4'hF}; bins byte_ = {4'h1, 4'h2, 4'h4, 4'h8}; bins half = {4'h3, 4'hC};
      bins other = default;
    }
    x_dir_kind : cross cp_dir, cp_kind {
      ignore_bins dut_cfg = binsof(cp_dir.dut) && binsof(cp_kind.cfg);
    }
    x_kind_len : cross cp_kind, cp_len {
      ignore_bins cfg_len = binsof(cp_kind.cfg) && !binsof(cp_len.one);
      ignore_bins cpl_len = binsof(cp_kind.cpl) && !binsof(cp_len.one);
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_tlp = new();
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    dut_imp = new("dut_imp", this);
    rc_imp  = new("rc_imp", this);
  endfunction

  protected function void sample(pcie_tlp_item t, bit from_dut);
    cov_t        = t;
    cov_from_dut = from_dut;
    cg_tlp.sample();
  endfunction

  protected function void fail(string msg);
    n_err++;
    `uvm_error("SOC_SB", msg)
  endfunction

  function void write_dut(pcie_tlp_item t);
    sample(t, 1);
    if (t.tc != 0) fail($sformatf("DUT TLP with TC %0d: %s", t.tc, t.convert2string()));
    if (t.kind inside {TLP_MWR, TLP_MRD}) begin
      bit in0 = (t.addr >= HOST_BASE)    && (t.addr < HOST_BASE + HOST_WIN0_SIZE);
      bit in1 = (t.addr >= HOST_HI_BASE) && (t.addr < HOST_HI_BASE + HOST_WIN1_SIZE);
      if (t.kind == TLP_MWR) n_dut_mwr++; else n_dut_mrd++;
      if (t.kind == TLP_MWR) dma_track(t);
      if (in1) n_win1++;
      if (!in0 && !in1)
        fail($sformatf("DUT request outside the outbound windows: %s", t.convert2string()));
      if (t.is_4dw() != (t.addr[63:32] != 0))
        fail($sformatf("DUT request header size does not match its address: %s", t.convert2string()));
      if (t.req_id != cfg.ep_id())
        fail($sformatf("DUT requester ID %04h, expected %04h", t.req_id, cfg.ep_id()));
      if (t.len > 32)
        fail($sformatf("DUT request longer than MPS / MRRS (128 B): %s", t.convert2string()));
    end else if (pcie_tl_util::is_cpl(t.kind)) begin
      bit is_cfg = rc_req_kind.exists(t.tag) && (rc_req_kind[t.tag] inside {TLP_CFGRD0, TLP_CFGWR0});
      n_dut_cpl++;
      // The function captures its bus / device number from the first CfgWr,
      // so a configuration completion may still carry 0.
      if (t.cpl_id != cfg.ep_id() && !(is_cfg && t.cpl_id == 16'h0000))
        fail($sformatf("DUT completer ID %04h, expected %04h: %s", t.cpl_id, cfg.ep_id(), t.convert2string()));
      if (t.req_id != cfg.rc.link_cfg.rc_id)
        fail($sformatf("DUT completion for requester %04h, the RC is %04h", t.req_id, cfg.rc.link_cfg.rc_id));
    end else begin
      fail($sformatf("unexpected DUT TLP: %s", t.convert2string()));
    end
  endfunction

  // for the DMA sequences: progress of the transfer on the link
  protected function void dma_track(pcie_tlp_item t);
    if (t.addr == HOST_DMA_FLAG) cfg.dma_dw_at_flag = cfg.dma_dw;
    if (cfg.dma_len == 0 || t.addr < cfg.dma_lo || t.addr >= cfg.dma_lo + cfg.dma_len) return;
    if (cfg.dma_tlps == 0) begin
      cfg.dma_c0  = cfg.ctl.cycle;
      cfg.dma_ib0 = cfg.ctl.n_ib_beat;
    end
    cfg.dma_c1  = cfg.ctl.cycle;
    cfg.dma_ib1 = cfg.ctl.n_ib_beat;
    cfg.dma_tlps++;
    cfg.dma_dw += t.len;
    if (t.addr + 4 * t.len > cfg.dma_lo + cfg.dma_len || (t.addr % 128) + 4 * t.len > 128)
      fail($sformatf("DMA TLP leaves the transfer or its 128-byte block: %s", t.convert2string()));
  endfunction

  function void write_rc(pcie_tlp_item t);
    sample(t, 0);
    if (pcie_tl_util::is_cpl(t.kind)) n_rc_cpl++;
    else begin
      n_rc_req++;
      rc_req_kind[t.tag] = t.kind;
    end
    if (t.kind == TLP_MWR) begin
      foreach (t.payload[k]) begin
        soc_ctl_if_wr_t w;
        w.addr = (t.addr[31:0] & ((1 << cfg.rc.bar0_size_log2) - 1)) + 4 * k;
        w.data = t.payload[k];
        w.be   = (k == 0) ? t.first_be : (k == t.len - 1) ? t.last_be : 4'hF;
        exp_wr_q.push_back(w);
      end
    end
  endfunction

  protected function void compare_ib_wr();
    while (exp_wr_q.size() != 0 && cfg.ctl.ib_wr_q.size() != 0) begin
      soc_ctl_if_wr_t e = exp_wr_q.pop_front();
      soc_ctl_if_wr_t g;
      g.addr = cfg.ctl.ib_wr_q[0].addr; g.data = cfg.ctl.ib_wr_q[0].data; g.be = cfg.ctl.ib_wr_q[0].be;
      void'(cfg.ctl.ib_wr_q.pop_front());
      n_ib_wr++;
      if ((g.addr & ((1 << cfg.rc.bar0_size_log2) - 1)) != e.addr || g.data != e.data || g.be != e.be)
        fail($sformatf("inbound write %0d at the crossbar is %08h <- %08h/%h, the RC sent offset %03h <- %08h/%h",
                       n_ib_wr, g.addr, g.data, g.be, e.addr, e.data, e.be));
    end
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(negedge cfg.ctl.clk);
      compare_ib_wr();
    end
  endtask

  function void check_phase(uvm_phase phase);
    compare_ib_wr();
    if (exp_wr_q.size() != 0 || cfg.ctl.ib_wr_q.size() != 0)
      fail($sformatf("inbound writes at the end: %0d words of the RC never reached the crossbar, %0d were not sent",
                     exp_wr_q.size(), cfg.ctl.ib_wr_q.size()));
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SOC_SB", $sformatf(
      "DUT->RC: %0d MWr, %0d MRd (%0d through window 1, 64-bit), %0d Cpl | RC->DUT: %0d requests, %0d Cpl | %0d inbound words in order | TLP coverage %0.2f%%",
      n_dut_mwr, n_dut_mrd, n_win1, n_dut_cpl, n_rc_req, n_rc_cpl, n_ib_wr, cg_tlp.get_inst_coverage()), UVM_LOW)
  endfunction
endclass : soc_tlp_sb

// -----------------------------------------------------------------------------
class soc_env extends uvm_env;
  `uvm_component_utils(soc_env)

  soc_env_cfg     cfg;
  pcie_link_agent rc;
  soc_tlp_sb      sb;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(soc_env_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("CFG", "soc_env_cfg not found")
    // RX stream driven without the clocking block (see soc_link_driver.sv)
    set_type_override_by_type(pcie_link_driver::get_type(), soc_link_driver::get_type());
    uvm_config_db #(pcie_link_agent_cfg)::set(this, "rc", "cfg", cfg.rc.link_cfg);
    uvm_config_db #(pcie_tl_env_cfg)::set(this, "rc.seqr", "env_cfg", cfg.rc);
    rc = pcie_link_agent::type_id::create("rc", this);
    sb = soc_tlp_sb::type_id::create("sb", this);
    sb.cfg = cfg;
  endfunction

  function void connect_phase(uvm_phase phase);
    rc.mon.tx_ap.connect(sb.dut_imp);
    rc.mon.rx_ap.connect(sb.rc_imp);
  endfunction
endclass : soc_env
