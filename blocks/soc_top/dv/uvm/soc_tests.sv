// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_tests.sv -- SoC tests. The soc_dma_* tests run
// fw/bin/pcie_dma_test.hex, all others fw/bin/pcie_soc_test.hex (chosen and
// loaded over JTAG by the TB top; +binary=<hex> overrides it), against the Root Complex model; the tests differ in how the RC behaves: link
// back-pressure, completion latency and splitting, flow-control credits,
// TLP sizes towards BAR0.

class soc_base_test extends uvm_test;
  `uvm_component_utils(soc_base_test)

  soc_env     env;
  soc_env_cfg cfg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    cfg = soc_env_cfg::type_id::create("cfg");
    if (!uvm_config_db #(virtual pcie_link_if)::get(this, "", "link_vif", cfg.rc.link_cfg.vif))
      `uvm_fatal("CFG", "link_vif not found")
    if (!uvm_config_db #(virtual soc_ctl_if)::get(this, "", "ctl_vif", cfg.ctl))
      `uvm_fatal("CFG", "ctl_vif not found")
    configure();
    uvm_config_db #(soc_env_cfg)::set(this, "env", "cfg", cfg);
    uvm_config_db #(soc_env_cfg)::set(this, "env.rc.seqr", "soc_cfg", cfg);
    env = soc_env::type_id::create("env", this);
  endfunction

  // RC behaviour of the test
  virtual function void configure();
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    pcie_link_agent_cfg l = cfg.rc.link_cfg;
    `uvm_info("TEST", $sformatf(
      "RC: tx_ready %0d%%, completions %0d..%0d cycles, split %0d%% at %0d B, credits PH %0d PD %0d NPH %0d NPD %0d (inf %b), return %0d..%0d cycles, BAR0 TLPs <= %0d DW",
      l.tx_ready_pct, l.cpl_delay_min, l.cpl_delay_max, l.split_pct, l.rcb_bytes,
      l.init_ph, l.init_pd, l.init_nph, l.init_npd, l.fc_inf, l.credit_ret_min, l.credit_ret_max,
      cfg.ib_max_dw), UVM_LOW)
  endfunction

  task run_phase(uvm_phase phase);
    pcie_rc_enum_seq      enum_s;
    pcie_rc_responder_seq resp_s;
    soc_rc_fw_seq         fw_s;
    phase.raise_objection(this);

    resp_s = pcie_rc_responder_seq::type_id::create("resp_s");
    enum_s = pcie_rc_enum_seq::type_id::create("enum_s");
    fw_s   = soc_rc_fw_seq::type_id::create("fw_s");

    fork : run_all
      begin
        fork
          resp_s.start(env.rc.seqr);           // host memory completer, forever
        join_none
        enum_s.start(env.rc.seqr);             // enumeration: BAR0, MPS, MEM + BME
        fw_s.start(env.rc.seqr);               // the firmware's hand-shake
        wait (cfg.ctl.eoc === 1'b1);
      end
      begin
        #(cfg.timeout_us * 1us);
        `uvm_error("TEST", $sformatf("timeout after %0d us (last firmware step %0d)",
                                     cfg.timeout_us, fw_s.last_step))
      end
    join_any
    disable run_all;

    if (cfg.ctl.eoc === 1'b1) begin
      if (cfg.ctl.exit_code != 0)
        `uvm_error("TEST", $sformatf("firmware returned %0h (number of the first failed check)",
                                     cfg.ctl.exit_code))
      else
        `uvm_info("TEST", "firmware returned 0", UVM_LOW)
    end
    if (fw_s.last_step != STEP_PASS)
      `uvm_error("TEST", $sformatf("the RC saw firmware step %0d, not PASS (%0d)", fw_s.last_step, STEP_PASS))
    `uvm_info("TEST", $sformatf("BAR0: %0d MWr TLPs (%0d DW), %0d MRd TLPs",
                                fw_s.n_ib_wr_tlps, fw_s.n_ib_dw, fw_s.n_ib_rd_tlps), UVM_LOW)
    repeat (20) @(posedge cfg.rc.link_cfg.vif.clk);
    phase.drop_objection(this);
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int unsigned n = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (n == 0) `uvm_info("TEST", "*** TEST PASSED ***", UVM_NONE)
    else        `uvm_info("TEST", $sformatf("*** TEST FAILED *** (%0d errors)", n), UVM_NONE)
  endfunction
endclass : soc_base_test

// Defaults of the RC VIP: 80 % tx_ready, completions after 2..40 cycles,
// half of them split at the 64-byte RCB, infinite completion credits.
class soc_smoke_test extends soc_base_test;
  `uvm_component_utils(soc_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
endclass

// Slow link partner: back-pressure on the SoC's TX, late completions, few
// credits returned slowly (the SoC's TX must wait for UpdateFC).
class soc_backpressure_test extends soc_base_test;
  `uvm_component_utils(soc_backpressure_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    pcie_link_agent_cfg l = cfg.rc.link_cfg;
    l.tx_ready_pct   = 25;
    l.cpl_delay_min  = 20;
    l.cpl_delay_max  = 200;
    l.init_ph        = 2;
    l.init_pd        = 8;
    l.init_nph       = 1;
    l.init_npd       = 1;
    l.credit_ret_min = 20;
    l.credit_ret_max = 120;
    cfg.timeout_us   = 60000;
  endfunction
endclass

// Fast partner: no back-pressure, completions right away, no splitting.
class soc_fast_link_test extends soc_base_test;
  `uvm_component_utils(soc_fast_link_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    pcie_link_agent_cfg l = cfg.rc.link_cfg;
    l.tx_ready_pct   = 100;
    l.cpl_delay_min  = 0;
    l.cpl_delay_max  = 2;
    l.split_pct      = 0;
    l.credit_ret_min = 1;
    l.credit_ret_max = 3;
    cfg.ib_bubbles   = 0;
  endfunction
endclass

// BAR0 traffic in single-DW TLPs: the most TLPs per byte into the inbound path.
class soc_ib_single_dw_test extends soc_base_test;
  `uvm_component_utils(soc_ib_single_dw_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.ib_max_dw = 1;
  endfunction
endclass

// Inbound bandwidth: streams of 128-byte writes and reads on a fast link.
class soc_perf_test extends soc_fast_link_test;
  `uvm_component_utils(soc_perf_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    set_type_override_by_type(soc_rc_fw_seq::get_type(), soc_rc_perf_seq::get_type());
    super.build_phase(phase);
  endfunction
  function void configure();
    super.configure();
    cfg.min_wr_mbps        = 216;     // payload rate of a Gen1 x1 link, 128-byte TLPs
    cfg.min_wr_mbps_shared = 190;
    cfg.min_rd_mbps        = 98;
    cfg.min_rd_mbps_shared = 90;
  endfunction
endclass

// Order of reads and writes with several posted writes on their way.
class soc_order_test extends soc_fast_link_test;
  `uvm_component_utils(soc_order_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    set_type_override_by_type(soc_rc_fw_seq::get_type(), soc_rc_order_seq::get_type());
    super.build_phase(phase);
  endfunction
endclass

// All RC knobs drawn from the seed.
class soc_rand_test extends soc_base_test;
  `uvm_component_utils(soc_rand_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    pcie_link_agent_cfg l = cfg.rc.link_cfg;
    l.tx_ready_pct   = $urandom_range(20, 100);
    l.cpl_delay_min  = $urandom_range(0, 20);
    l.cpl_delay_max  = l.cpl_delay_min + $urandom_range(0, 150);
    l.split_pct      = $urandom_range(0, 100);
    l.rcb_bytes      = ($urandom_range(0, 1) == 1) ? 128 : 64;
    l.init_ph        = $urandom_range(1, 32);
    l.init_pd        = $urandom_range(8, 256);
    l.init_nph       = $urandom_range(1, 16);
    l.init_npd       = $urandom_range(1, 16);
    l.credit_ret_min = $urandom_range(1, 30);
    l.credit_ret_max = l.credit_ret_min + $urandom_range(0, 80);
    cfg.ib_max_dw    = $urandom_range(1, 32);
    cfg.ib_bubbles   = $urandom_range(0, 1);
    cfg.timeout_us   = 60000;
  endfunction
endclass

// -----------------------------------------------------------------------------
// DMA engine (firmware pcie_dma_test.hex, see tb_croc_pcie_soc.sv)
// -----------------------------------------------------------------------------
class soc_dma_test extends soc_base_test;
  `uvm_component_utils(soc_dma_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    set_type_override_by_type(soc_rc_fw_seq::get_type(), soc_rc_dma_seq::get_type());
    super.build_phase(phase);
  endfunction
endclass

// few credits and a link that is often not ready: bursts wait in the endpoint
class soc_dma_backpressure_test extends soc_backpressure_test;
  `uvm_component_utils(soc_dma_backpressure_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    set_type_override_by_type(soc_rc_fw_seq::get_type(), soc_rc_dma_seq::get_type());
    super.build_phase(phase);
  endfunction
endclass

class soc_dma_rand_test extends soc_rand_test;
  `uvm_component_utils(soc_dma_rand_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    set_type_override_by_type(soc_rc_fw_seq::get_type(), soc_rc_dma_seq::get_type());
    super.build_phase(phase);
  endfunction
endclass

class soc_dma_perf_test extends soc_fast_link_test;
  `uvm_component_utils(soc_dma_perf_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    set_type_override_by_type(soc_rc_fw_seq::get_type(), soc_rc_dma_perf_seq::get_type());
    super.build_phase(phase);
  endfunction
  function void configure();
    super.configure();
    cfg.min_dma_mbps        = 200;
    cfg.min_dma_mbps_shared = 100;
  endfunction
endclass
