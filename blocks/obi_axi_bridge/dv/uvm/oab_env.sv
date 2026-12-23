// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_env.sv -- environment of both bridges.
//
//   obi_to_axi4:  o2a_obi (OBI manager agent) -> DUT -> o2a_axi (AXI subordinate agent)
//   axi4_to_obi:  a2o_axi (AXI manager agent) -> DUT -> a2o_obi (OBI subordinate agent)
//   obi_to_apb4:  o2p_obi (OBI manager agent) -> DUT -> o2p_apb (APB subordinate agent)

class oab_env_cfg extends uvm_object;
  `uvm_object_utils(oab_env_cfg)
  oab_obi_cfg o2a_obi, a2o_obi, o2p_obi;
  oab_axi_cfg o2a_axi, a2o_axi;
  oab_apb_cfg o2p_apb;
  int unsigned o2a_max_trans = 4;
  int unsigned a2o_max_trans = 4;
  int unsigned stim_timeout_cycles = 2_000_000;   // watchdog of the stimulus phase
  function new(string name = "oab_env_cfg");
    super.new(name);
    o2a_obi = oab_obi_cfg::type_id::create("o2a_obi");
    a2o_obi = oab_obi_cfg::type_id::create("a2o_obi");
    o2a_axi = oab_axi_cfg::type_id::create("o2a_axi");
    a2o_axi = oab_axi_cfg::type_id::create("a2o_axi");
    o2p_obi = oab_obi_cfg::type_id::create("o2p_obi");
    o2p_apb = oab_apb_cfg::type_id::create("o2p_apb");
    o2p_obi.is_sub = 0; o2p_obi.id_w = 3;
    o2p_apb.mem = oab_mem::type_id::create("o2p_mem");
    o2a_obi.is_sub = 0; o2a_obi.id_w = 3;
    a2o_obi.is_sub = 1; a2o_obi.mem = oab_mem::type_id::create("a2o_mem");
    o2a_axi.is_sub = 1; o2a_axi.mem = oab_mem::type_id::create("o2a_mem");
    a2o_axi.is_sub = 0; a2o_axi.id_w = 4;
  endfunction
endclass

class oab_env extends uvm_env;
  `uvm_component_utils(oab_env)
  oab_env_cfg   cfg;
  oab_obi_agent o2a_obi, a2o_obi, o2p_obi;
  oab_axi_agent o2a_axi, a2o_axi;
  oab_apb_agent o2p_apb;
  oab_o2a_sb    o2a_sb;
  oab_a2o_sb    a2o_sb;
  oab_o2p_sb    o2p_sb;
  oab_coverage  cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(oab_env_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("CFG", "oab_env_cfg not found")
    uvm_config_db #(oab_obi_cfg)::set(this, "o2a_obi", "cfg", cfg.o2a_obi);
    uvm_config_db #(oab_obi_cfg)::set(this, "a2o_obi", "cfg", cfg.a2o_obi);
    uvm_config_db #(oab_axi_cfg)::set(this, "o2a_axi", "cfg", cfg.o2a_axi);
    uvm_config_db #(oab_axi_cfg)::set(this, "a2o_axi", "cfg", cfg.a2o_axi);
    uvm_config_db #(oab_obi_cfg)::set(this, "o2p_obi", "cfg", cfg.o2p_obi);
    uvm_config_db #(oab_apb_cfg)::set(this, "o2p_apb", "cfg", cfg.o2p_apb);
    o2a_obi = oab_obi_agent::type_id::create("o2a_obi", this);
    a2o_obi = oab_obi_agent::type_id::create("a2o_obi", this);
    o2a_axi = oab_axi_agent::type_id::create("o2a_axi", this);
    a2o_axi = oab_axi_agent::type_id::create("a2o_axi", this);
    o2p_obi = oab_obi_agent::type_id::create("o2p_obi", this);
    o2p_apb = oab_apb_agent::type_id::create("o2p_apb", this);
    o2p_sb  = oab_o2p_sb::type_id::create("o2p_sb", this);
    o2a_sb  = oab_o2a_sb::type_id::create("o2a_sb", this);
    a2o_sb  = oab_a2o_sb::type_id::create("a2o_sb", this);
    cov     = oab_coverage::type_id::create("cov", this);
    o2a_sb.max_trans = cfg.o2a_max_trans;
    a2o_sb.max_trans = cfg.a2o_max_trans;
    cov.o2a_max_trans = cfg.o2a_max_trans;
  endfunction

  function void connect_phase(uvm_phase phase);
    o2a_obi.mon.ap.connect(o2a_sb.obi_imp);
    o2a_axi.mon.ap.connect(o2a_sb.axi_imp);
    o2a_axi.mon.acc_ap.connect(o2a_sb.acc_imp);
    a2o_obi.mon.ap.connect(a2o_sb.obi_imp);
    a2o_axi.mon.ap.connect(a2o_sb.axi_imp);
    a2o_axi.mon.acc_ap.connect(a2o_sb.acc_imp);
    a2o_obi.mon.req_ap.connect(a2o_sb.req_imp);
    a2o_sb.obi_mon = a2o_obi.mon;
    o2p_obi.mon.ap.connect(o2p_sb.obi_imp);
    o2p_apb.mon.ap.connect(o2p_sb.apb_imp);
    o2p_apb.mon.ap.connect(cov.o2p_imp);
    o2a_obi.mon.req_ap.connect(cov.o2a_req_imp);
    o2a_obi.mon.ap.connect(cov.o2a_txn_imp);
    a2o_axi.mon.ap.connect(cov.a2o_burst_imp);
    cov.a2o_axi_vif = cfg.a2o_axi.vif;
    cov.a2o_obi_vif = cfg.a2o_obi.vif;
    cov.o2a_obi_mon = o2a_obi.mon;
  endfunction

  // Every transaction answered on both bridges.
  function bit idle();
    return o2a_obi.mon.outstanding() == 0 &&
           o2a_axi.mon.wr_outstanding() == 0 && o2a_axi.mon.rd_outstanding() == 0 &&
           a2o_axi.drv.idle() &&
           a2o_axi.mon.wr_outstanding() == 0 && a2o_axi.mon.rd_outstanding() == 0 &&
           a2o_obi.mon.outstanding() == 0 &&
           o2p_obi.mon.outstanding() == 0;
  endfunction
endclass
