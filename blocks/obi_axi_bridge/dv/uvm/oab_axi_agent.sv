// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_axi_agent.sv -- AXI4 manager driver, AXI4 subordinate (responder)
// driver, AXI4 monitor, AXI4 agent.

// -----------------------------------------------------------------------------
// Manager driver. Each item is queued on its channels at once (item_done
// returns immediately); one thread per channel then drives AW, W and AR in
// item order, with the item's delays. bready / rready are random per cycle.
// At most cfg.max_out bursts of one direction are outstanding.
// -----------------------------------------------------------------------------
class oab_axi_mgr_driver extends uvm_driver #(oab_axi_item);
  `uvm_component_utils(oab_axi_mgr_driver)
  oab_axi_cfg        cfg;
  virtual oab_axi_if vif;

  protected oab_axi_item aw_q[$], w_q[$], ar_q[$];
  protected int unsigned wr_out, rd_out;   // queued or outstanding, not yet answered

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function bit idle();
    return wr_out == 0 && rd_out == 0;
  endfunction

  task run_phase(uvm_phase phase);
    vif.awvalid <= 1'b0; vif.wvalid <= 1'b0; vif.arvalid <= 1'b0;
    vif.bready  <= 1'b0; vif.rready <= 1'b0;
    vif.awid <= '0; vif.awaddr <= '0; vif.awlen <= '0; vif.awsize <= '0; vif.awburst <= '0;
    vif.awlock <= 1'b0; vif.awcache <= '0; vif.awprot <= '0; vif.awqos <= '0;
    vif.wdata <= '0; vif.wstrb <= '0; vif.wlast <= 1'b0;
    vif.arid <= '0; vif.araddr <= '0; vif.arlen <= '0; vif.arsize <= '0; vif.arburst <= '0;
    vif.arlock <= 1'b0; vif.arcache <= '0; vif.arprot <= '0; vif.arqos <= '0;
    @(posedge vif.rst_n);
    @(vif.mgr_cb);
    fork
      get_items();
      drive_aw();
      drive_w();
      drive_aw_w_pair();
      drive_ar();
      drive_ready();
    join_none
  endtask

  protected task get_items();
    oab_axi_item t;
    forever begin
      seq_item_port.get_next_item(t);
      if (t.dir == OAB_WRITE) begin
        while (wr_out >= cfg.max_out) @(vif.mgr_cb);
        wr_out++;
        aw_q.push_back(t);
        w_q.push_back(t);
      end else begin
        while (rd_out >= cfg.max_out) @(vif.mgr_cb);
        rd_out++;
        ar_q.push_back(t);
      end
      seq_item_port.item_done();
    end
  endtask

  protected task drive_aw();
    oab_axi_item t;
    forever begin
      while (aw_q.size() == 0 || cfg.aw_w_pair) @(vif.mgr_cb);
      t = aw_q.pop_front();
      repeat (t.a_dly) @(vif.mgr_cb);
      vif.mgr_cb.awid    <= t.id & 8'((1 << cfg.id_w) - 1);
      vif.mgr_cb.awaddr  <= t.addr;
      vif.mgr_cb.awlen   <= t.len;
      vif.mgr_cb.awsize  <= t.size;
      vif.mgr_cb.awburst <= t.burst;
      vif.mgr_cb.awlock  <= t.lock;
      vif.mgr_cb.awcache <= t.cache;
      vif.mgr_cb.awprot  <= t.prot;
      vif.mgr_cb.awqos   <= 4'd0;
      vif.mgr_cb.awvalid <= 1'b1;
      do @(vif.mgr_cb); while (vif.mgr_cb.awready !== 1'b1);
      vif.mgr_cb.awvalid <= 1'b0;
    end
  endtask

  int unsigned n_pairs;               // writes driven this way

  protected task drive_aw_w_pair();
    oab_axi_item t;
    forever begin
      bit aw_v, w_v;
      while (aw_q.size() == 0 || !cfg.aw_w_pair) @(vif.mgr_cb);
      n_pairs++;
      t = aw_q.pop_front();
      void'(w_q.pop_front());
      vif.mgr_cb.awid    <= t.id & 8'((1 << cfg.id_w) - 1);
      vif.mgr_cb.awaddr  <= t.addr;
      vif.mgr_cb.awlen   <= t.len;
      vif.mgr_cb.awsize  <= t.size;
      vif.mgr_cb.awburst <= t.burst;
      vif.mgr_cb.awlock  <= t.lock;
      vif.mgr_cb.awcache <= t.cache;
      vif.mgr_cb.awprot  <= t.prot;
      vif.mgr_cb.wdata   <= t.data[0];
      vif.mgr_cb.wstrb   <= t.strb[0];
      vif.mgr_cb.wlast   <= 1'b1;
      aw_v = 1; w_v = 1;
      while (aw_v || w_v) begin
        vif.mgr_cb.awvalid <= aw_v;
        vif.mgr_cb.wvalid  <= w_v;
        @(vif.mgr_cb);
        if (vif.mgr_cb.awready === 1'b1) aw_v = 0;
        if (vif.mgr_cb.wready  === 1'b1) w_v  = 0;
      end
      vif.mgr_cb.awvalid <= 1'b0;
      vif.mgr_cb.wvalid  <= 1'b0;
    end
  endtask

  // W beats may go out before their AW (A3.3.1): the DUT is allowed to wait.
  protected task drive_w();
    oab_axi_item t;
    forever begin
      while (w_q.size() == 0 || cfg.aw_w_pair) @(vif.mgr_cb);
      t = w_q.pop_front();
      for (int unsigned k = 0; k < t.beats(); k++) begin
        if (t.w_dly[k] != 0) begin
          vif.mgr_cb.wvalid <= 1'b0;
          repeat (t.w_dly[k]) @(vif.mgr_cb);
        end
        vif.mgr_cb.wdata  <= t.data[k];
        vif.mgr_cb.wstrb  <= t.strb[k];
        vif.mgr_cb.wlast  <= (k == t.beats() - 1);
        vif.mgr_cb.wvalid <= 1'b1;
        do @(vif.mgr_cb); while (vif.mgr_cb.wready !== 1'b1);
      end
      if (w_q.size() == 0) vif.mgr_cb.wvalid <= 1'b0;
    end
  endtask

  protected task drive_ar();
    oab_axi_item t;
    forever begin
      while (ar_q.size() == 0) @(vif.mgr_cb);
      t = ar_q.pop_front();
      repeat (t.a_dly) @(vif.mgr_cb);
      vif.mgr_cb.arid    <= t.id & 8'((1 << cfg.id_w) - 1);
      vif.mgr_cb.araddr  <= t.addr;
      vif.mgr_cb.arlen   <= t.len;
      vif.mgr_cb.arsize  <= t.size;
      vif.mgr_cb.arburst <= t.burst;
      vif.mgr_cb.arlock  <= t.lock;
      vif.mgr_cb.arcache <= t.cache;
      vif.mgr_cb.arprot  <= t.prot;
      vif.mgr_cb.arqos   <= 4'd0;
      vif.mgr_cb.arvalid <= 1'b1;
      do @(vif.mgr_cb); while (vif.mgr_cb.arready !== 1'b1);
      vif.mgr_cb.arvalid <= 1'b0;
    end
  endtask

  // ready for B / R, and the bookkeeping of outstanding bursts
  protected task drive_ready();
    bit bready_q, rready_q;
    forever begin
      @(vif.mgr_cb);
      if (bready_q && vif.mgr_cb.bvalid === 1'b1 && wr_out != 0) wr_out--;
      if (rready_q && vif.mgr_cb.rvalid === 1'b1 && vif.mgr_cb.rlast === 1'b1 && rd_out != 0) rd_out--;
      bready_q = (cfg.bready_pct >= 100) || ($urandom_range(1, 100) <= cfg.bready_pct);
      rready_q = (cfg.rready_pct >= 100) || ($urandom_range(1, 100) <= cfg.rready_pct);
      vif.mgr_cb.bready <= bready_q;
      vif.mgr_cb.rready <= rready_q;
    end
  endtask
endclass

// -----------------------------------------------------------------------------
// Subordinate driver: random ready per channel, memory model, B / R after a
// random latency, in order (bursts of all IDs answered in arrival order,
// which AXI allows), error injection per burst.
// -----------------------------------------------------------------------------
class oab_axi_sub_driver extends uvm_component;
  `uvm_component_utils(oab_axi_sub_driver)
  oab_axi_cfg        cfg;
  virtual oab_axi_if vif;

  protected oab_axi_item aw_pend[$];           // AW taken, W beats missing
  protected bit [31:0]   wb_data[$];
  protected bit [3:0]    wb_strb[$];
  protected oab_axi_item b_q[$];
  protected longint unsigned b_due[$];
  protected oab_axi_item r_q[$];
  protected longint unsigned r_due[$];
  protected int unsigned r_beat;
  protected longint unsigned cyc;
  protected bit awready_q, wready_q, arready_q, bvalid_q, rvalid_q;
  int unsigned n_wr, n_rd, n_err;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  protected function bit [1:0] pick_resp(bit [31:0] a);
    foreach (cfg.err_ranges[i])
      if (a >= cfg.err_ranges[i].lo && a <= cfg.err_ranges[i].hi) return cfg.err_ranges[i].resp;
    if (cfg.err_pct != 0 && $urandom_range(1, 100) <= cfg.err_pct) return cfg.err_resp;
    return 2'b00;
  endfunction

  protected function bit rnd(int unsigned pct);
    return (pct >= 100) || ($urandom_range(1, 100) <= pct);
  endfunction

  task run_phase(uvm_phase phase);
    vif.awready <= 1'b0; vif.wready <= 1'b0; vif.arready <= 1'b0;
    vif.bvalid <= 1'b0; vif.bid <= '0; vif.bresp <= '0;
    vif.rvalid <= 1'b0; vif.rid <= '0; vif.rdata <= '0; vif.rresp <= '0; vif.rlast <= 1'b0;
    forever begin
      @(vif.sub_cb);
      cyc++;
      if (vif.rst_n !== 1'b1) begin
        aw_pend.delete(); wb_data.delete(); wb_strb.delete();
        b_q.delete(); b_due.delete(); r_q.delete(); r_due.delete();
        r_beat = 0; awready_q = 0; wready_q = 0; arready_q = 0; bvalid_q = 0; rvalid_q = 0;
        vif.sub_cb.awready <= 1'b0; vif.sub_cb.wready <= 1'b0; vif.sub_cb.arready <= 1'b0;
        vif.sub_cb.bvalid <= 1'b0; vif.sub_cb.rvalid <= 1'b0;
        continue;
      end
      sample();
      commit();
      drive();
    end
  endtask

  protected function void sample();
    if (awready_q && vif.sub_cb.awvalid === 1'b1) begin
      oab_axi_item t = oab_axi_item::type_id::create("sub_wr");
      t.dir = OAB_WRITE; t.id = vif.sub_cb.awid; t.addr = vif.sub_cb.awaddr;
      t.len = vif.sub_cb.awlen; t.size = vif.sub_cb.awsize; t.burst = vif.sub_cb.awburst;
      aw_pend.push_back(t);
    end
    if (wready_q && vif.sub_cb.wvalid === 1'b1) begin
      wb_data.push_back(vif.sub_cb.wdata);
      wb_strb.push_back(vif.sub_cb.wstrb);
    end
    if (arready_q && vif.sub_cb.arvalid === 1'b1) begin
      oab_axi_item t = oab_axi_item::type_id::create("sub_rd");
      bit [1:0] e;
      t.dir = OAB_READ; t.id = vif.sub_cb.arid; t.addr = vif.sub_cb.araddr;
      t.len = vif.sub_cb.arlen; t.size = vif.sub_cb.arsize; t.burst = vif.sub_cb.arburst;
      e = pick_resp(t.addr);
      t.data = new[t.beats()];
      t.resp = new[t.beats()];
      foreach (t.data[k]) begin
        t.data[k] = (e == 2'b00) ? cfg.mem.read(t.beat_addr(k)) : 32'hBAD0_BAD0;
        t.resp[k] = e;
      end
      if (e != 2'b00) n_err++;
      n_rd++;
      r_q.push_back(t);
      r_due.push_back(cyc + $urandom_range(cfg.r_lat_min, cfg.r_lat_max));
    end
    if (bvalid_q && vif.sub_cb.bready === 1'b1) begin
      void'(b_q.pop_front());
      void'(b_due.pop_front());
      bvalid_q = 0;
    end
    if (rvalid_q && vif.sub_cb.rready === 1'b1) begin
      rvalid_q = 0;
      r_beat++;
      if (r_beat == r_q[0].beats()) begin
        void'(r_q.pop_front());
        void'(r_due.pop_front());
        r_beat = 0;
      end
    end
  endfunction

  // A write takes effect once its AW and all its W beats are in.
  protected function void commit();
    while (aw_pend.size() != 0 && wb_data.size() >= aw_pend[0].beats()) begin
      oab_axi_item t = aw_pend.pop_front();
      bit [1:0] e = pick_resp(t.addr);
      t.data = new[t.beats()];
      t.strb = new[t.beats()];
      foreach (t.data[k]) begin
        t.data[k] = wb_data.pop_front();
        t.strb[k] = wb_strb.pop_front();
        if (e == 2'b00) cfg.mem.write(t.beat_addr(k), t.data[k], t.strb[k]);
      end
      t.resp = new[1];
      t.resp[0] = e;
      if (e != 2'b00) n_err++;
      n_wr++;
      b_q.push_back(t);
      b_due.push_back(cyc + $urandom_range(cfg.b_lat_min, cfg.b_lat_max));
    end
  endfunction

  protected task drive();
    if (!bvalid_q && b_q.size() != 0 && b_due[0] <= cyc) begin
      vif.sub_cb.bid   <= b_q[0].id;
      vif.sub_cb.bresp <= b_q[0].resp[0];
      bvalid_q = 1;
    end
    vif.sub_cb.bvalid <= bvalid_q;
    if (!rvalid_q && r_q.size() != 0 && r_due[0] <= cyc) begin
      vif.sub_cb.rid   <= r_q[0].id;
      vif.sub_cb.rdata <= r_q[0].data[r_beat];
      vif.sub_cb.rresp <= r_q[0].resp[r_beat];
      vif.sub_cb.rlast <= (r_beat + 1 == r_q[0].beats());
      rvalid_q = 1;
    end
    vif.sub_cb.rvalid <= rvalid_q;
    // ready: random; a ready that was high and saw no valid may drop again
    awready_q = rnd(cfg.awready_pct);
    wready_q  = rnd(cfg.wready_pct);
    arready_q = rnd(cfg.arready_pct);
    vif.sub_cb.awready <= awready_q;
    vif.sub_cb.wready  <= wready_q;
    vif.sub_cb.arready <= arready_q;
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("AXI_SUB", $sformatf("%s: %0d writes, %0d reads, %0d error responses",
                                   get_full_name(), n_wr, n_rd, n_err), UVM_LOW)
  endfunction
endclass

// -----------------------------------------------------------------------------
// Monitor. Publishes
//   acc_ap : each AW / AR at its handshake (serial = acceptance order)
//   ap     : each completed burst: a write with its W data and B, a read with
//            all its R beats. Writes match B by ID in order, reads match R
//            by ID in order.
// It also checks wlast / rlast positions.
// -----------------------------------------------------------------------------
class oab_axi_monitor extends uvm_monitor;
  `uvm_component_utils(oab_axi_monitor)
  virtual oab_axi_if vif;
  oab_axi_cfg        cfg;
  uvm_analysis_port #(oab_axi_item) ap;
  uvm_analysis_port #(oab_axi_item) acc_ap;

  protected oab_axi_item aw_wait_w[$];   // AW seen, W beats incomplete
  protected bit [31:0]   w_data[$];
  protected bit [3:0]    w_strb[$];
  protected bit          w_last[$];
  protected oab_axi_item wr_wait_b[$];   // writes waiting for their B
  protected oab_axi_item rd_wait[$];     // reads waiting for R beats
  protected longint unsigned cyc;
  protected int unsigned serial;
  int unsigned n_wr, n_rd;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap     = new("ap", this);
    acc_ap = new("acc_ap", this);
  endfunction

  function int unsigned wr_outstanding();
    return aw_wait_w.size() + wr_wait_b.size();
  endfunction
  function int unsigned rd_outstanding();
    return rd_wait.size();
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      cyc++;
      if (vif.rst_n !== 1'b1) begin
        aw_wait_w.delete(); w_data.delete(); w_strb.delete(); w_last.delete();
        wr_wait_b.delete(); rd_wait.delete();
        continue;
      end
      // B before AW / W of the same edge: a B can only answer an earlier write
      if (vif.mon_cb.bvalid === 1'b1 && vif.mon_cb.bready === 1'b1) on_b();
      if (vif.mon_cb.rvalid === 1'b1 && vif.mon_cb.rready === 1'b1) on_r();
      if (vif.mon_cb.awvalid === 1'b1 && vif.mon_cb.awready === 1'b1) begin
        oab_axi_item t = oab_axi_item::type_id::create("mon_wr");
        t.dir = OAB_WRITE; t.id = vif.mon_cb.awid; t.addr = vif.mon_cb.awaddr;
        t.len = vif.mon_cb.awlen; t.size = vif.mon_cb.awsize; t.burst = vif.mon_cb.awburst;
        t.lock = vif.mon_cb.awlock; t.cache = vif.mon_cb.awcache; t.prot = vif.mon_cb.awprot;
        t.t_acc = cyc; t.serial = serial++;
        aw_wait_w.push_back(t);
        acc_ap.write(t);
      end
      if (vif.mon_cb.wvalid === 1'b1 && vif.mon_cb.wready === 1'b1) begin
        w_data.push_back(vif.mon_cb.wdata);
        w_strb.push_back(vif.mon_cb.wstrb);
        w_last.push_back(vif.mon_cb.wlast);
      end
      if (vif.mon_cb.arvalid === 1'b1 && vif.mon_cb.arready === 1'b1) begin
        oab_axi_item t = oab_axi_item::type_id::create("mon_rd");
        t.dir = OAB_READ; t.id = vif.mon_cb.arid; t.addr = vif.mon_cb.araddr;
        t.len = vif.mon_cb.arlen; t.size = vif.mon_cb.arsize; t.burst = vif.mon_cb.arburst;
        t.lock = vif.mon_cb.arlock; t.cache = vif.mon_cb.arcache; t.prot = vif.mon_cb.arprot;
        t.t_acc = cyc; t.serial = serial++;
        t.data = new[0]; t.resp = new[0]; t.last = new[0];
        rd_wait.push_back(t);
        acc_ap.write(t);
      end
      // attach W beats to writes in AW order
      while (aw_wait_w.size() != 0 && w_data.size() >= aw_wait_w[0].beats()) begin
        oab_axi_item t = aw_wait_w.pop_front();
        t.data = new[t.beats()];
        t.strb = new[t.beats()];
        foreach (t.data[k]) begin
          bit l;
          t.data[k] = w_data.pop_front();
          t.strb[k] = w_strb.pop_front();
          l = w_last.pop_front();
          if (l != (k == t.beats() - 1))
            `uvm_error("AXI_MON", $sformatf("%s: wlast=%0b on beat %0d of %0d (%s)",
                                            get_full_name(), l, k, t.beats(), t.convert2string()))
        end
        wr_wait_b.push_back(t);
      end
    end
  endtask

  protected function void on_b();
    bit [7:0] id = vif.mon_cb.bid;
    foreach (wr_wait_b[i]) begin
      if (wr_wait_b[i].id == id) begin
        oab_axi_item t = wr_wait_b[i];
        wr_wait_b.delete(i);
        t.resp = new[1];
        t.resp[0] = vif.mon_cb.bresp;
        n_wr++;
        ap.write(t);
        return;
      end
    end
    `uvm_error("AXI_MON", $sformatf("%s: B id=%0d without a complete write of that ID",
                                    get_full_name(), id))
  endfunction

  protected function void on_r();
    bit [7:0] id = vif.mon_cb.rid;
    foreach (rd_wait[i]) begin
      if (rd_wait[i].id == id) begin
        oab_axi_item t = rd_wait[i];
        int unsigned n = t.data.size();
        t.data = new[n + 1](t.data);
        t.resp = new[n + 1](t.resp);
        t.last = new[n + 1](t.last);
        t.data[n] = vif.mon_cb.rdata;
        t.resp[n] = vif.mon_cb.rresp;
        t.last[n] = vif.mon_cb.rlast;
        if (t.last[n] != (n + 1 == t.beats()))
          `uvm_error("AXI_MON", $sformatf("%s: rlast=%0b on beat %0d of %0d (%s)",
                                          get_full_name(), t.last[n], n, t.beats(), t.convert2string()))
        if (n + 1 == t.beats() || t.last[n]) begin
          rd_wait.delete(i);
          n_rd++;
          ap.write(t);
        end
        return;
      end
    end
    `uvm_error("AXI_MON", $sformatf("%s: R id=%0d without an outstanding read of that ID",
                                    get_full_name(), id))
  endfunction

  function void check_phase(uvm_phase phase);
    if (aw_wait_w.size() || wr_wait_b.size() || rd_wait.size())
      `uvm_error("AXI_MON", $sformatf("%s: bursts never completed: %0d wait W, %0d wait B, %0d wait R",
                                      get_full_name(), aw_wait_w.size(), wr_wait_b.size(), rd_wait.size()))
    // W beats accepted that no AW accounts for
    if (w_data.size())
      `uvm_error("AXI_MON", $sformatf("%s: %0d W beat(s) accepted without an AW", get_full_name(), w_data.size()))
  endfunction
endclass

// -----------------------------------------------------------------------------
class oab_axi_agent extends uvm_agent;
  `uvm_component_utils(oab_axi_agent)
  oab_axi_cfg                   cfg;
  oab_axi_mgr_driver            drv;
  oab_axi_sub_driver            sub;
  uvm_sequencer #(oab_axi_item) sqr;
  oab_axi_monitor               mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(oab_axi_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("CFG", "oab_axi_cfg not found")
    mon = oab_axi_monitor::type_id::create("mon", this);
    mon.cfg = cfg;
    if (cfg.is_active == UVM_ACTIVE) begin
      if (cfg.is_sub) begin
        sub = oab_axi_sub_driver::type_id::create("sub", this);
        sub.cfg = cfg;
      end else begin
        drv = oab_axi_mgr_driver::type_id::create("drv", this);
        sqr = uvm_sequencer #(oab_axi_item)::type_id::create("sqr", this);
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
