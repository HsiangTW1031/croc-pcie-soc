// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_obi_agent.sv -- OBI manager driver, OBI subordinate (responder)
// driver, OBI monitor, OBI agent.

// -----------------------------------------------------------------------------
// Manager driver: one request at a time on the A channel, back-to-back when
// the next item has no gap; any number of requests may be outstanding.
// -----------------------------------------------------------------------------
class oab_obi_mgr_driver extends uvm_driver #(oab_obi_item);
  `uvm_component_utils(oab_obi_mgr_driver)
  oab_obi_cfg        cfg;
  virtual oab_obi_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // The A channel is driven directly, 1 ns after a rising edge, not through
  // the clocking block: try_next_item() spends delta cycles, after which a
  // clocking-block drive would land one cycle late in Verilator 5.052. gnt is
  // sampled through the clocking block (the value before the edge).
  protected function void drive_idle();
    vif.req   = 1'b0;
    vif.addr  = '0;
    vif.we    = 1'b0;
    vif.be    = '0;
    vif.wdata = '0;
    vif.aid   = '0;
  endfunction

  protected function void drive_req(oab_obi_item t);
    vif.req   = 1'b1;
    vif.addr  = t.addr;
    vif.we    = t.we;
    vif.be    = t.be;
    vif.wdata = t.we ? t.wdata : 32'h0;
    vif.aid   = t.aid & 8'((1 << cfg.id_w) - 1);
  endfunction

  task run_phase(uvm_phase phase);
    oab_obi_item t;
    drive_idle();
    @(posedge vif.rst_n);
    forever begin
      seq_item_port.get_next_item(t);
      @(vif.mgr_cb);                      // align to a rising edge
      // t is the next request: drive it after its gap, then keep going
      // without dropping req while the following item has no gap.
      forever begin
        if (t.gap != 0) begin
          #1 drive_idle();
          repeat (t.gap) @(vif.mgr_cb);
        end
        #1 drive_req(t);
        do @(vif.mgr_cb); while (vif.mgr_cb.gnt !== 1'b1);
        seq_item_port.item_done();
        seq_item_port.try_next_item(t);
        if (t == null) break;
      end
      #1 drive_idle();
    end
  endtask
endclass

// -----------------------------------------------------------------------------
// Subordinate driver: random gnt, in-order responses after a random latency,
// memory model, error injection.
// -----------------------------------------------------------------------------
class oab_obi_sub_driver extends uvm_component;
  `uvm_component_utils(oab_obi_sub_driver)
  oab_obi_cfg        cfg;
  virtual oab_obi_if vif;

  typedef struct {
    bit [31:0]       rdata;
    bit [7:0]        rid;
    bit              err;
    longint unsigned due;
  } rsp_t;
  protected rsp_t rq[$];
  protected longint unsigned cyc;
  int unsigned n_req, n_err;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  protected function bit pick_err(bit [31:0] a);
    foreach (cfg.err_ranges[i])
      if (a >= cfg.err_ranges[i].lo && a <= cfg.err_ranges[i].hi) return 1'b1;
    return (cfg.err_pct != 0) && ($urandom_range(1, 100) <= cfg.err_pct);
  endfunction

  task run_phase(uvm_phase phase);
    bit gnt_en_q;
    vif.gnt_en <= 1'b0; vif.rvalid <= 1'b0; vif.rdata <= '0; vif.rid <= '0; vif.err <= 1'b0;
    forever begin
      @(vif.sub_cb);
      cyc++;
      if (vif.rst_n !== 1'b1) begin
        rq.delete();
        vif.sub_cb.gnt_en <= 1'b0;
        vif.sub_cb.rvalid <= 1'b0;
        continue;
      end
      // a request granted at this edge
      if (vif.sub_cb.req === 1'b1 && vif.sub_cb.gnt === 1'b1) begin
        rsp_t r;
        bit   e = pick_err(vif.sub_cb.addr);
        r.err = e;
        r.rid = vif.sub_cb.aid;
        if (vif.sub_cb.we) begin
          if (!e) cfg.mem.write(vif.sub_cb.addr, vif.sub_cb.wdata, vif.sub_cb.be);
          r.rdata = '0;
        end else begin
          r.rdata = e ? 32'hDEAD_BEEF : cfg.mem.read(vif.sub_cb.addr);
        end
        // responses in order, at least one cycle after gnt
        r.due = cyc + $urandom_range(cfg.lat_min, cfg.lat_max) - 1;
        if (rq.size() != 0 && r.due <= rq[$].due) r.due = rq[$].due + 1;
        rq.push_back(r);
        n_req++;
        if (e) n_err++;
      end
      // response for the cycle after this edge
      if (rq.size() != 0 && rq[0].due <= cyc) begin
        rsp_t r = rq.pop_front();
        vif.sub_cb.rvalid <= 1'b1;
        vif.sub_cb.rdata  <= r.rdata;
        vif.sub_cb.rid    <= r.rid;
        vif.sub_cb.err    <= r.err;
      end else begin
        vif.sub_cb.rvalid <= 1'b0;
      end
      gnt_en_q = (cfg.gnt_pct >= 100) || ($urandom_range(1, 100) <= cfg.gnt_pct);
      vif.sub_cb.gnt_en <= gnt_en_q;
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("OBI_SUB", $sformatf("%s: %0d requests answered (%0d err)",
                                   get_full_name(), n_req, n_err), UVM_LOW)
  endfunction
endclass

// -----------------------------------------------------------------------------
// Monitor: a request is recorded at its gnt, completed by the next rvalid
// (OBI answers in order) and then published on ap.
// -----------------------------------------------------------------------------
class oab_obi_monitor extends uvm_monitor;
  `uvm_component_utils(oab_obi_monitor)
  virtual oab_obi_if vif;
  oab_obi_cfg        cfg;
  uvm_analysis_port #(oab_obi_item) ap;      // completed transactions
  uvm_analysis_port #(oab_obi_item) req_ap;  // requests, at gnt
  protected oab_obi_item pend[$];
  protected longint unsigned cyc;
  int unsigned n_done;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap     = new("ap", this);
    req_ap = new("req_ap", this);
  endfunction

  function int unsigned outstanding();
    return pend.size();
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      cyc++;
      if (vif.rst_n !== 1'b1) begin
        pend.delete();
        continue;
      end
      // the response of the oldest request (a request granted at this same
      // edge cannot be answered at it: rvalid comes at least a cycle later)
      if (vif.mon_cb.rvalid === 1'b1) begin
        if (pend.size() == 0) begin
          `uvm_error("OBI_MON", $sformatf("%s: rvalid without an outstanding request", get_full_name()))
        end else begin
          oab_obi_item t = pend.pop_front();
          t.rdata = vif.mon_cb.rdata;
          t.err   = vif.mon_cb.err;
          t.rid   = vif.mon_cb.rid;
          t.t_rsp = cyc;
          if (t.rid != t.aid)
            `uvm_error("OBI_MON", $sformatf("%s: rid %0d for a request with aid %0d",
                                            get_full_name(), t.rid, t.aid))
          n_done++;
          ap.write(t);
        end
      end
      if (vif.mon_cb.req === 1'b1 && vif.mon_cb.gnt === 1'b1) begin
        oab_obi_item t = oab_obi_item::type_id::create("obi_mon");
        t.we    = vif.mon_cb.we;
        t.addr  = vif.mon_cb.addr;
        t.be    = vif.mon_cb.be;
        t.wdata = vif.mon_cb.wdata;
        t.aid   = vif.mon_cb.aid;
        t.t_req = cyc;
        pend.push_back(t);
        req_ap.write(t);
      end
    end
  endtask

  function void check_phase(uvm_phase phase);
    if (pend.size() != 0)
      `uvm_error("OBI_MON", $sformatf("%s: %0d requests never answered", get_full_name(), pend.size()))
  endfunction
endclass

// -----------------------------------------------------------------------------
class oab_obi_agent extends uvm_agent;
  `uvm_component_utils(oab_obi_agent)
  oab_obi_cfg                       cfg;
  oab_obi_mgr_driver                drv;
  oab_obi_sub_driver                sub;
  uvm_sequencer #(oab_obi_item)     sqr;
  oab_obi_monitor                   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(oab_obi_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("CFG", "oab_obi_cfg not found")
    mon = oab_obi_monitor::type_id::create("mon", this);
    mon.cfg = cfg;
    if (cfg.is_active == UVM_ACTIVE) begin
      if (cfg.is_sub) begin
        sub = oab_obi_sub_driver::type_id::create("sub", this);
        sub.cfg = cfg;
      end else begin
        drv = oab_obi_mgr_driver::type_id::create("drv", this);
        sqr = uvm_sequencer #(oab_obi_item)::type_id::create("sqr", this);
        drv.cfg = cfg;
      end
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    mon.vif = cfg.vif;
    if (sub != null) sub.vif = cfg.vif;
    if (drv != null) begin
      drv.vif = cfg.vif;
      drv.seq_item_port.connect(sqr.seq_item_export);
    end
  endfunction
endclass
