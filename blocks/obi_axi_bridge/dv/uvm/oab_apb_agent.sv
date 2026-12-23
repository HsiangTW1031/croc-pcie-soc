// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_apb_agent.sv -- APB4 subordinate (responder) driver, monitor, agent.

class oab_apb_item extends uvm_sequence_item;
  `uvm_object_utils(oab_apb_item)
  bit [31:0] addr;
  bit        write;
  bit [31:0] wdata;
  bit [3:0]  strb;
  bit [2:0]  prot;
  bit [31:0] rdata;
  bit        slverr;
  int unsigned waits;
  function new(string name = "oab_apb_item");
    super.new(name);
  endfunction
  function string convert2string();
    return $sformatf("APB %s addr=%03h wdata=%08h strb=%h | rdata=%08h slverr=%0b waits=%0d",
                     write ? "WR" : "RD", addr, wdata, strb, rdata, slverr, waits);
  endfunction
endclass

class oab_apb_cfg extends uvm_object;
  `uvm_object_utils(oab_apb_cfg)
  virtual oab_apb_if vif;
  int unsigned wait_max  = 0;      // wait states per transfer: 0 .. wait_max
  bit          ready_hi  = 1;      // pready held high outside the access phase
  int unsigned err_pct   = 0;
  oab_mem      mem;
  function new(string name = "oab_apb_cfg");
    super.new(name);
  endfunction
endclass

// Responder: in the access phase waits a random number of cycles with pready
// low, then answers from the memory (pslverr: no write, rdata pattern).
class oab_apb_sub_driver extends uvm_component;
  `uvm_component_utils(oab_apb_sub_driver)
  oab_apb_cfg        cfg;
  virtual oab_apb_if vif;
  protected int unsigned wcnt;
  protected bit          in_xfer;   // access phase seen, not yet answered
  int unsigned n_xfer, n_err;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  task run_phase(uvm_phase phase);
    bit rdy;
    vif.pready <= 1'b0; vif.prdata <= '0; vif.pslverr <= 1'b0;
    forever begin
      @(vif.sub_cb);
      if (vif.rst_n !== 1'b1) begin
        in_xfer = 0;
        vif.sub_cb.pready <= 1'b0;
        continue;
      end
      // an access phase this driver never saw a setup phase for
      if (vif.sub_cb.psel && vif.sub_cb.penable && !in_xfer)
        `uvm_error("APB_SUB", $sformatf("%s: access phase without a setup phase (paddr %03h)",
                                        get_full_name(), vif.sub_cb.paddr))
      // a transfer completed at this edge
      if (vif.sub_cb.psel && vif.sub_cb.penable && rdy) in_xfer = 0;
      // the cycle after this edge
      if (vif.sub_cb.psel && !vif.sub_cb.penable) begin
        // setup now: the access phase comes next
        wcnt    = (cfg.wait_max == 0) ? 0 : $urandom_range(0, cfg.wait_max);
        in_xfer = 1;
      end
      if (in_xfer && wcnt == 0) begin
        bit e = (cfg.err_pct != 0) && ($urandom_range(1, 100) <= cfg.err_pct);
        rdy = 1;
        vif.sub_cb.pslverr <= e;
        if (vif.sub_cb.pwrite) begin
          if (!e) cfg.mem.write(vif.sub_cb.paddr, vif.sub_cb.pwdata, vif.sub_cb.pstrb);
          vif.sub_cb.prdata <= 32'h0;
        end else begin
          vif.sub_cb.prdata <= e ? 32'hBAD0_0BAD : cfg.mem.read(vif.sub_cb.paddr);
        end
        n_xfer++;
        if (e) n_err++;
      end else if (in_xfer) begin
        rdy = 0;
        wcnt--;
      end else begin
        rdy = cfg.ready_hi ? ($urandom_range(0, 3) != 0) : 1'b0;   // ignored outside access
        vif.sub_cb.pslverr <= 1'b0;
      end
      vif.sub_cb.pready <= rdy;
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("APB_SUB", $sformatf("%s: %0d transfers (%0d pslverr)", get_full_name(), n_xfer, n_err), UVM_LOW)
  endfunction
endclass

class oab_apb_monitor extends uvm_monitor;
  `uvm_component_utils(oab_apb_monitor)
  virtual oab_apb_if vif;
  uvm_analysis_port #(oab_apb_item) ap;
  protected int unsigned waits;
  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction
  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      if (vif.rst_n !== 1'b1) continue;
      if (vif.mon_cb.psel && vif.mon_cb.penable) begin
        if (vif.mon_cb.pready) begin
          oab_apb_item t = oab_apb_item::type_id::create("apb_mon");
          t.addr = vif.mon_cb.paddr; t.write = vif.mon_cb.pwrite; t.wdata = vif.mon_cb.pwdata;
          t.strb = vif.mon_cb.pstrb; t.prot = vif.mon_cb.pprot;
          t.rdata = vif.mon_cb.prdata; t.slverr = vif.mon_cb.pslverr; t.waits = waits;
          waits = 0;
          ap.write(t);
        end else begin
          waits++;
        end
      end
    end
  endtask
endclass

class oab_apb_agent extends uvm_agent;
  `uvm_component_utils(oab_apb_agent)
  oab_apb_cfg        cfg;
  oab_apb_sub_driver sub;
  oab_apb_monitor    mon;
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(oab_apb_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("CFG", "oab_apb_cfg not found")
    sub = oab_apb_sub_driver::type_id::create("sub", this);
    mon = oab_apb_monitor::type_id::create("mon", this);
    sub.cfg = cfg;
  endfunction
  function void connect_phase(uvm_phase phase);
    sub.vif = cfg.vif;
    mon.vif = cfg.vif;
  endfunction
endclass

// obi_to_apb4: each OBI transaction is one APB transfer, in order.
`uvm_analysis_imp_decl(_apb)
class oab_o2p_sb extends uvm_scoreboard;
  `uvm_component_utils(oab_o2p_sb)
  uvm_analysis_imp_obi #(oab_obi_item, oab_o2p_sb) obi_imp;
  uvm_analysis_imp_apb #(oab_apb_item, oab_o2p_sb) apb_imp;
  int unsigned addr_w = 12;
  bit [2:0]    exp_prot = 3'b010;
  protected oab_obi_item obi_q[$];
  protected oab_apb_item apb_q[$];
  int unsigned n_match, n_err, n_waits;
  function new(string name, uvm_component parent);
    super.new(name, parent);
    obi_imp = new("obi_imp", this);
    apb_imp = new("apb_imp", this);
  endfunction
  function void write_obi(oab_obi_item t); obi_q.push_back(t); match(); endfunction
  function void write_apb(oab_apb_item t); apb_q.push_back(t); match(); endfunction
  protected function void match();
    while (obi_q.size() && apb_q.size()) begin
      oab_obi_item o = obi_q.pop_front();
      oab_apb_item p = apb_q.pop_front();
      bit [31:0] amask = (addr_w >= 32) ? 32'hFFFF_FFFF : ((32'd1 << addr_w) - 1);
      string ctx = {"\n  ", o.convert2string(), "\n  ", p.convert2string()};
      bit ok = 1;
      if (p.write != o.we || p.addr != (o.addr & amask) || p.prot != exp_prot) begin
        `uvm_error("O2P_SB", {"APB transfer does not match the OBI request", ctx}) ok = 0;
      end
      if (o.we && (p.wdata != o.wdata || p.strb != o.be)) begin
        `uvm_error("O2P_SB", {"APB write data / strobes differ", ctx}) ok = 0;
      end
      if (!o.we && p.strb != 0) begin
        `uvm_error("O2P_SB", {"APB read with pstrb != 0", ctx}) ok = 0;
      end
      if (!o.we && o.rdata != p.rdata) begin
        `uvm_error("O2P_SB", {"OBI rdata differs from prdata", ctx}) ok = 0;
      end
      if (o.err != p.slverr) begin
        `uvm_error("O2P_SB", {"OBI err differs from pslverr", ctx}) ok = 0;
      end
      if (ok) n_match++;
      if (o.err) n_err++;
      n_waits += p.waits;
    end
  endfunction
  function void check_phase(uvm_phase phase);
    if (obi_q.size() || apb_q.size())
      `uvm_error("O2P_SB", $sformatf("unmatched at end: %0d OBI, %0d APB", obi_q.size(), apb_q.size()))
  endfunction
  function void report_phase(uvm_phase phase);
    `uvm_info("O2P_SB", $sformatf("obi_to_apb4: %0d transfers matched (%0d pslverr, %0d wait states)",
                                  n_match, n_err, n_waits), UVM_LOW)
  endfunction
endclass
