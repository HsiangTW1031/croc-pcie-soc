// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_coverage.sv -- functional coverage of both bridges.
//   cg_o2a_txn   obi_to_axi4: direction x byte enables x response, read
//                footprint (narrow byte / half-word, whole word)
//   cg_o2a_req   obi_to_axi4: request spacing, outstanding depth at grant
//                (relative to MaxTrans), direction changes. A depth >= MaxTrans
//                or a spacing below 2 cycles (the bridge's minimum) is reported
//                as an error, not covered.
//   cg_a2o_burst axi4_to_obi: burst type x length x size, unaligned start,
//                WRAP lengths, response
//   cg_o2p       obi_to_apb4: direction x pslverr x wait states
//   cg_a2o_hs    axi4_to_obi, per cycle: AW and AR waiting together, a W beat
//                taken before its AW, R / B back-pressure, OBI gnt stall, OBI
//                requests back to back
//   cg_a2o_pipe  axi4_to_obi, inside: bursts loaded without a gap in all
//                direction changes, each direction going first when both wait,
//                beats held for room in the B or R FIFO, a too wide beat
//                waiting for the beats in flight, every queue full

`uvm_analysis_imp_decl(_cv_o2a_req)
`uvm_analysis_imp_decl(_cv_o2a_txn)
`uvm_analysis_imp_decl(_cv_a2o_burst)
`uvm_analysis_imp_decl(_cv_o2p)

class oab_coverage extends uvm_component;
  `uvm_component_utils(oab_coverage)
  uvm_analysis_imp_cv_o2a_req   #(oab_obi_item, oab_coverage) o2a_req_imp;
  uvm_analysis_imp_cv_o2a_txn   #(oab_obi_item, oab_coverage) o2a_txn_imp;
  uvm_analysis_imp_cv_a2o_burst #(oab_axi_item, oab_coverage) a2o_burst_imp;
  uvm_analysis_imp_cv_o2p       #(oab_apb_item, oab_coverage) o2p_imp;

  virtual oab_axi_if a2o_axi_vif;     // axi4_to_obi S_AXI port
  virtual oab_obi_if a2o_obi_vif;     // axi4_to_obi OBI port
  virtual oab_a2o_int_if a2o_int_vif; // states of its pipeline
  oab_obi_monitor    o2a_obi_mon;     // for the outstanding count

  // sample values
  protected bit          cv_we, cv_err, cv_switch;
  protected int unsigned cv_be_kind, cv_rd_fp, cv_spacing, cv_depth;
  int unsigned           o2a_max_trans = 4;   // set by the env
  protected bit          prev_we;
  protected longint unsigned prev_t_req;
  protected bit          cv_dir;
  protected bit [1:0]    cv_burst, cv_resp;
  protected bit [7:0]    cv_blen;
  protected int unsigned cv_len_bin, cv_size_bin;
  protected bit          cv_unaligned;

  covergroup cg_o2a_txn;
    option.per_instance = 1;
    cp_we:  coverpoint cv_we;
    cp_be:  coverpoint cv_be_kind { bins full = {0}; bins partial = {1}; bins none = {2}; }
    cp_err: coverpoint cv_err;
    // read footprint: 0 byte, 1 half-word (narrow AXI reads), 2 whole word
    // (be = F or 0), 3 other partial be (read as a whole word)
    cp_rd_fp: coverpoint cv_rd_fp iff (!cv_we) { bins byte_ = {0}; bins half = {1};
                                                 bins word = {2}; bins other = {3}; }
    x_we_be:  cross cp_we, cp_be;
    x_we_err: cross cp_we, cp_err;
  endgroup

  covergroup cg_o2a_req;
    option.per_instance = 1;
    cp_spacing: coverpoint cv_spacing { bins b2b = {2}; bins short_gap = {[3:5]}; bins long_gap = {[6:$]}; }
    // 0: nothing outstanding, 1: between, 2: this grant fills MaxTrans.
    // With MaxTrans <= 2 bin "mid" cannot be hit (coverage is judged on the
    // default MaxTrans = 4 build).
    cp_depth:   coverpoint cv_depth { bins empty = {0}; bins mid = {1}; bins fills = {2}; }
    cp_switch:  coverpoint cv_switch { bins same = {0}; bins change = {1}; }
  endgroup

  covergroup cg_a2o_burst;
    option.per_instance = 1;
    cp_dir:   coverpoint cv_dir;
    cp_burst: coverpoint cv_burst { bins fixed = {0}; bins incr = {1}; bins wrap = {2}; }
    cp_len:   coverpoint cv_len_bin { bins one = {0}; bins two_four = {1}; bins five_16 = {2};
                                      bins to_255 = {3}; bins max = {4}; }
    cp_size:  coverpoint cv_size_bin { bins b1 = {0}; bins b2 = {1}; bins b4 = {2}; bins too_wide = {3}; }
    cp_unal:  coverpoint cv_unaligned;
    cp_wrap:  coverpoint cv_blen iff (cv_burst == 2'b10) { bins w2 = {1}; bins w4 = {3}; bins w8 = {7}; bins w16 = {15}; }
    cp_resp:  coverpoint cv_resp { bins okay = {0}; bins slverr = {2}; }
    x_dir_burst: cross cp_dir, cp_burst;
    x_burst_size: cross cp_burst, cp_size { ignore_bins wrap_wide = binsof(cp_burst) intersect {2} &&
                                                                       binsof(cp_size) intersect {3}; }
    x_dir_len: cross cp_dir, cp_len;
    x_dir_resp: cross cp_dir, cp_resp;
  endgroup

  covergroup cg_o2p with function sample(bit wr, bit err, int unsigned waits);
    option.per_instance = 1;
    cp_wr:    coverpoint wr;
    cp_err:   coverpoint err;
    cp_waits: coverpoint waits { bins none = {0}; bins few = {[1:3]}; bins many = {[4:$]}; }
    x_all:    cross cp_wr, cp_err, cp_waits;
  endgroup

  covergroup cg_a2o_hs with function sample(bit aw_ar_wait, bit w_first, bit r_bp, bit b_bp,
                                            bit gnt_stall, bit obi_b2b);
    option.per_instance = 1;
    cp_aw_ar:  coverpoint aw_ar_wait { bins hit = {1}; }
    cp_w_first: coverpoint w_first   { bins hit = {1}; }
    cp_r_bp:   coverpoint r_bp       { bins hit = {1}; }
    cp_b_bp:   coverpoint b_bp       { bins hit = {1}; }
    cp_gnt:    coverpoint gnt_stall  { bins hit = {1}; }
    cp_b2b:    coverpoint obi_b2b    { bins hit = {1}; }
  endgroup

  covergroup cg_a2o_pipe with function sample(bit load, bit we, bit prev_we, bit b2b, bit both,
                                              bit wr_blocked, bit rd_blocked, bit wide_waits,
                                              bit rq_full, bit wf_full, bit aw_full, bit ar_full);
    option.per_instance = 1;
    // previous direction, this one (1 = write), loaded back to back
    cp_change: coverpoint {prev_we, we} iff (load && b2b) { bins rd_rd = {0}; bins rd_wr = {1};
                                                            bins wr_rd = {2}; bins wr_wr = {3}; }
    cp_wins:   coverpoint we iff (load && both) { bins rd = {0}; bins wr = {1}; }
    cp_wr_blk: coverpoint wr_blocked { bins hit = {1}; }
    cp_rd_blk: coverpoint rd_blocked { bins hit = {1}; }
    cp_wide:   coverpoint wide_waits { bins hit = {1}; }
    cp_rq:     coverpoint rq_full    { bins hit = {1}; }
    cp_wf:     coverpoint wf_full    { bins hit = {1}; }
    cp_aw:     coverpoint aw_full    { bins hit = {1}; }
    cp_ar:     coverpoint ar_full    { bins hit = {1}; }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    if (!uvm_config_db #(virtual oab_a2o_int_if)::get(this, "", "a2o_int_vif", a2o_int_vif))
      `uvm_fatal("CFG", "a2o_int_vif not found")
    o2a_req_imp   = new("o2a_req_imp", this);
    o2a_txn_imp   = new("o2a_txn_imp", this);
    a2o_burst_imp = new("a2o_burst_imp", this);
    o2p_imp       = new("o2p_imp", this);
    cg_o2p        = new();
    cg_o2a_txn   = new();
    cg_o2a_req   = new();
    cg_a2o_burst = new();
    cg_a2o_hs    = new();
    cg_a2o_pipe  = new();
  endfunction

  function void write_cv_o2a_req(oab_obi_item t);
    int unsigned depth;
    cv_spacing = (prev_t_req == 0) ? 99 : int'(t.t_req - prev_t_req);
    depth      = (o2a_obi_mon != null) ? o2a_obi_mon.outstanding() - 1 : 0;  // the new one is counted
    if (depth >= o2a_max_trans)
      `uvm_error("O2A_COV", $sformatf("grant with %0d already outstanding, MaxTrans %0d", depth, o2a_max_trans))
    if (cv_spacing < 2)
      `uvm_error("O2A_COV", $sformatf("grants %0d cycle(s) apart, the bridge needs at least 2", cv_spacing))
    cv_depth   = (depth == 0) ? 0 : (depth + 1 >= o2a_max_trans) ? 2 : 1;
    cv_switch  = (prev_t_req != 0) && (t.we != prev_we);
    prev_t_req = t.t_req;
    prev_we    = t.we;
    cg_o2a_req.sample();
  endfunction

  function void write_cv_o2a_txn(oab_obi_item t);
    cv_we      = t.we;
    cv_err     = t.err;
    cv_be_kind = (t.be == 4'hF) ? 0 : (t.be == 4'h0) ? 2 : 1;
    cv_rd_fp   = (t.be inside {4'h1, 4'h2, 4'h4, 4'h8}) ? 0 :
                 (t.be inside {4'h3, 4'hC})             ? 1 :
                 (t.be inside {4'hF, 4'h0})             ? 2 : 3;
    cg_o2a_txn.sample();
  endfunction

  function void write_cv_a2o_burst(oab_axi_item t);
    bit [31:0] nb = 32'd1 << t.size;
    cv_dir       = (t.dir == OAB_WRITE);
    cv_burst     = t.burst;
    cv_blen      = t.len;
    cv_resp      = 2'b00;
    foreach (t.resp[k]) if (t.resp[k] != 2'b00) cv_resp = t.resp[k];
    cv_len_bin   = (t.len == 0) ? 0 : (t.len <= 3) ? 1 : (t.len <= 15) ? 2 : (t.len < 255) ? 3 : 4;
    cv_size_bin  = (t.size > 2) ? 3 : t.size;
    cv_unaligned = (t.size <= 2) && ((t.addr & (nb - 1)) != 0);
    cg_a2o_burst.sample();
  endfunction

  function void write_cv_o2p(oab_apb_item t);
    cg_o2p.sample(t.write, t.slverr, t.waits);
  endfunction

  task run_phase(uvm_phase phase);
    bit prev_obi_hs;
    int w_ahead = 0;                  // W beats taken minus beats of the AWs taken
    if (a2o_axi_vif == null || a2o_obi_vif == null) return;
    forever begin
      bit aw_ar, w_first, r_bp, b_bp, gstall, b2b, obi_hs;
      @(a2o_axi_vif.mon_cb);
      if (a2o_axi_vif.rst_n !== 1'b1) continue;
      aw_ar   = a2o_axi_vif.mon_cb.awvalid && a2o_axi_vif.mon_cb.arvalid;
      if (a2o_axi_vif.mon_cb.awvalid && a2o_axi_vif.mon_cb.awready) w_ahead -= int'(a2o_axi_vif.mon_cb.awlen) + 1;
      if (a2o_axi_vif.mon_cb.wvalid && a2o_axi_vif.mon_cb.wready)   w_ahead += 1;
      w_first = (w_ahead > 0);
      r_bp    = a2o_axi_vif.mon_cb.rvalid && !a2o_axi_vif.mon_cb.rready;
      b_bp    = a2o_axi_vif.mon_cb.bvalid && !a2o_axi_vif.mon_cb.bready;
      gstall  = a2o_obi_vif.mon_cb.req && !a2o_obi_vif.mon_cb.gnt;
      obi_hs  = a2o_obi_vif.mon_cb.req && a2o_obi_vif.mon_cb.gnt;
      b2b     = obi_hs && prev_obi_hs;
      prev_obi_hs = obi_hs;
      cg_a2o_hs.sample(aw_ar, w_first, r_bp, b_bp, gstall, b2b);
      cg_a2o_pipe.sample(a2o_int_vif.mon_cb.load, a2o_int_vif.mon_cb.load_we, a2o_int_vif.mon_cb.prev_we,
                         a2o_int_vif.mon_cb.b2b, a2o_int_vif.mon_cb.both, a2o_int_vif.mon_cb.wr_blocked,
                         a2o_int_vif.mon_cb.rd_blocked, a2o_int_vif.mon_cb.wide_waits,
                         a2o_int_vif.mon_cb.rq_full, a2o_int_vif.mon_cb.wf_full,
                         a2o_int_vif.mon_cb.aw_full, a2o_int_vif.mon_cb.ar_full);
    end
  endtask

  function real total();
    return (cg_o2a_txn.get_inst_coverage() + cg_o2a_req.get_inst_coverage() +
            cg_a2o_burst.get_inst_coverage() + cg_a2o_hs.get_inst_coverage() +
            cg_a2o_pipe.get_inst_coverage() + cg_o2p.get_inst_coverage()) / 6.0;
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf({"functional coverage",
                                "\n  cg_o2a_txn   %6.2f %%", "\n  cg_o2a_req   %6.2f %%",
                                "\n  cg_a2o_burst %6.2f %%", "\n  cg_a2o_hs    %6.2f %%",
                                "\n  cg_a2o_pipe  %6.2f %%", "\n  cg_o2p       %6.2f %%"},
                               cg_o2a_txn.get_inst_coverage(), cg_o2a_req.get_inst_coverage(),
                               cg_a2o_burst.get_inst_coverage(), cg_a2o_hs.get_inst_coverage(),
                               cg_a2o_pipe.get_inst_coverage(), cg_o2p.get_inst_coverage()), UVM_LOW)
  endfunction
endclass
