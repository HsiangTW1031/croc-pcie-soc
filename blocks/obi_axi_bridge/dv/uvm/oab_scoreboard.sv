// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_scoreboard.sv -- the two scoreboards.
//
// oab_o2a_sb (obi_to_axi4): every OBI transaction is one single-beat AXI
//   transaction; both sides complete in the same order (one direction is
//   outstanding at a time and AXI keeps order within a direction). Checks the
//   AXI attributes, the data both ways and the response mapping
//   (OBI err = resp[1]). From the AXI handshakes it also checks that reads
//   and writes are never outstanding together and that at most MaxTrans are.
//
// oab_a2o_sb (axi4_to_obi): writes reach OBI in AW order and reads in AR
//   order, so the OBI writes belong to the accepted write bursts in that
//   order, and the OBI reads to the read bursts: len+1 each, none for a burst
//   whose size is wider than the bus. How the two directions mix is free, but
//   the beats of one burst stay together. When a burst completes on AXI (B, or its last R beat) its OBI beats
//   are compared with the beats AXI4 says it has (address, byte enables,
//   data), and the AXI response with the OBI err bits.

`uvm_analysis_imp_decl(_obi)
`uvm_analysis_imp_decl(_axi)
`uvm_analysis_imp_decl(_acc)
`uvm_analysis_imp_decl(_req)

class oab_o2a_sb extends uvm_scoreboard;
  `uvm_component_utils(oab_o2a_sb)
  uvm_analysis_imp_obi #(oab_obi_item, oab_o2a_sb) obi_imp;
  uvm_analysis_imp_axi #(oab_axi_item, oab_o2a_sb) axi_imp;
  uvm_analysis_imp_acc #(oab_axi_item, oab_o2a_sb) acc_imp;

  int unsigned   max_trans = 4;
  bit [3:0]      exp_cache = 4'b0000;
  bit [2:0]      exp_prot  = 3'b010;

  protected oab_obi_item obi_q[$];
  protected oab_axi_item axi_q[$];
  protected int unsigned wr_out, rd_out;   // AXI: accepted, not yet completed
  int unsigned n_match, n_wr, n_rd, n_narrow_rd, n_err_rsp;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    obi_imp = new("obi_imp", this);
    axi_imp = new("axi_imp", this);
    acc_imp = new("acc_imp", this);
  endfunction

  function void write_acc(oab_axi_item t);
    if (t.dir == OAB_WRITE) begin
      if (rd_out != 0)
        `uvm_error("O2A_SB", $sformatf("AW accepted while %0d reads are outstanding: %s", rd_out, t.convert2string()))
      wr_out++;
    end else begin
      if (wr_out != 0)
        `uvm_error("O2A_SB", $sformatf("AR accepted while %0d writes are outstanding: %s", wr_out, t.convert2string()))
      rd_out++;
    end
    if (wr_out + rd_out > max_trans)
      `uvm_error("O2A_SB", $sformatf("%0d AXI transactions outstanding, MaxTrans is %0d", wr_out + rd_out, max_trans))
  endfunction

  function void write_axi(oab_axi_item t);
    if (t.dir == OAB_WRITE) wr_out--; else rd_out--;
    axi_q.push_back(t);
    match();
  endfunction

  function void write_obi(oab_obi_item t);
    obi_q.push_back(t);
    match();
  endfunction

  protected function void match();
    while (obi_q.size() != 0 && axi_q.size() != 0) begin
      oab_obi_item o = obi_q.pop_front();
      oab_axi_item a = axi_q.pop_front();
      compare(o, a);
    end
  endfunction

  protected function void compare(oab_obi_item o, oab_axi_item a);
    string ctx = $sformatf("\n  %s\n  %s", o.convert2string(), a.convert2string());
    bit ok = 1;
    if ((a.dir == OAB_WRITE) != o.we) begin
      `uvm_error("O2A_SB", {"direction differs", ctx}) ok = 0;
    end
    begin
      // expected footprint: writes are word-sized (wstrb = be); a read whose
      // be is one aligned byte or half-word is a narrow read of it
      bit [31:0] exp_addr = {o.addr[31:2], 2'b00};
      bit [2:0]  exp_size = 3'd2;
      if (!o.we) begin
        case (o.be)
          4'b0001: begin exp_size = 0; exp_addr[1:0] = 2'd0; end
          4'b0010: begin exp_size = 0; exp_addr[1:0] = 2'd1; end
          4'b0100: begin exp_size = 0; exp_addr[1:0] = 2'd2; end
          4'b1000: begin exp_size = 0; exp_addr[1:0] = 2'd3; end
          4'b0011: begin exp_size = 1; exp_addr[1:0] = 2'd0; end
          4'b1100: begin exp_size = 1; exp_addr[1:0] = 2'd2; end
          default: ;
        endcase
      end
      if (a.addr != exp_addr || a.size != exp_size) begin
        `uvm_error("O2A_SB", $sformatf("AXI address/size %08h/%0d, expected %08h/%0d%s",
                                       a.addr, a.size, exp_addr, exp_size, ctx)) ok = 0;
      end
      if (!o.we && exp_size != 2) n_narrow_rd++;
    end
    if (a.len != 0 || a.burst != 2'b01 || a.id != 0) begin
      `uvm_error("O2A_SB", {"AXI transaction is not single-beat INCR ID 0", ctx}) ok = 0;
    end
    if (a.lock || a.cache != exp_cache || a.prot != exp_prot) begin
      `uvm_error("O2A_SB", $sformatf("AXI attributes lock=%0b cache=%h prot=%h, expected 0/%h/%h%s",
                                     a.lock, a.cache, a.prot, exp_cache, exp_prot, ctx)) ok = 0;
    end
    if (o.we) begin
      if (a.data[0] != o.wdata || a.strb[0] != o.be) begin
        `uvm_error("O2A_SB", $sformatf("W beat %08h/%h, OBI wrote %08h/%h%s",
                                       a.data[0], a.strb[0], o.wdata, o.be, ctx)) ok = 0;
      end
    end else begin
      if (o.rdata != a.data[0]) begin
        `uvm_error("O2A_SB", $sformatf("OBI rdata %08h, AXI rdata %08h%s", o.rdata, a.data[0], ctx)) ok = 0;
      end
    end
    if (o.err != a.resp[0][1]) begin
      `uvm_error("O2A_SB", $sformatf("OBI err %0b for AXI resp %0d%s", o.err, a.resp[0], ctx)) ok = 0;
    end
    if (ok) n_match++;
    if (o.we) n_wr++; else n_rd++;
    if (o.err) n_err_rsp++;
  endfunction

  function void check_phase(uvm_phase phase);
    if (obi_q.size() || axi_q.size())
      `uvm_error("O2A_SB", $sformatf("unmatched at end: %0d OBI, %0d AXI", obi_q.size(), axi_q.size()))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("O2A_SB", $sformatf("obi_to_axi4: %0d transactions matched (%0d writes, %0d reads of which %0d narrow, %0d error responses)",
                                  n_match, n_wr, n_rd, n_narrow_rd, n_err_rsp), UVM_LOW)
  endfunction
endclass

// -----------------------------------------------------------------------------
class oab_a2o_sb extends uvm_scoreboard;
  `uvm_component_utils(oab_a2o_sb)
  uvm_analysis_imp_obi #(oab_obi_item, oab_a2o_sb) obi_imp;
  uvm_analysis_imp_axi #(oab_axi_item, oab_a2o_sb) axi_imp;
  uvm_analysis_imp_acc #(oab_axi_item, oab_a2o_sb) acc_imp;
  uvm_analysis_imp_req #(oab_obi_item, oab_a2o_sb) req_imp;   // OBI grants
  oab_obi_monitor obi_mon;                                    // its outstanding count
  int unsigned    max_trans = 4;
  int unsigned    max_seen;

  typedef oab_obi_item obi_list_t[$];
  // one queue per direction, index = OBI we
  protected oab_axi_item acc_q[2][$];         // accepted, OBI beats still to come
  protected obi_list_t   cur_beats[2];        // OBI beats of acc_q[d][0] so far
  protected obi_list_t   beats_of[int unsigned];   // serial -> its OBI beats (complete)
  int unsigned n_bursts, n_beats, n_wr, n_rd, n_bad, n_err_bursts;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    obi_imp = new("obi_imp", this);
    axi_imp = new("axi_imp", this);
    acc_imp = new("acc_imp", this);
    req_imp = new("req_imp", this);
  endfunction

  // axi4_to_obi keeps at most MaxTrans OBI transactions outstanding
  function void write_req(oab_obi_item t);
    int unsigned n = (obi_mon != null) ? obi_mon.outstanding() : 0;   // includes this one
    if (n > max_seen) max_seen = n;
    if (n > max_trans)
      `uvm_error("A2O_SB", $sformatf("%0d OBI transactions outstanding, MaxTrans is %0d", n, max_trans))
  endfunction

  protected function int unsigned exp_beats(oab_axi_item t);
    return (t.size > 2) ? 0 : t.beats();
  endfunction

  // Close the head burst(s) whose OBI beats are all in.
  protected function void settle();
    for (int d = 0; d < 2; d++)
      while (acc_q[d].size() != 0 && cur_beats[d].size() == exp_beats(acc_q[d][0])) begin
        beats_of[acc_q[d][0].serial] = cur_beats[d];
        cur_beats[d].delete();
        void'(acc_q[d].pop_front());
      end
  endfunction

  function void write_acc(oab_axi_item t);
    acc_q[t.dir == OAB_WRITE].push_back(t);
    settle();
  endfunction

  function void write_obi(oab_obi_item t);
    settle();
    if (acc_q[t.we].size() == 0) begin
      `uvm_error("A2O_SB", {"OBI transaction that no accepted AXI burst explains: ", t.convert2string()})
      return;
    end
    if (cur_beats[!t.we].size() != 0)
      `uvm_error("A2O_SB", {"OBI transaction in the middle of a burst of the other direction: ", t.convert2string()})
    cur_beats[t.we].push_back(t);
    settle();
  endfunction

  // Lanes of the size container that holds beat address a (read byte enables).
  protected function bit [3:0] size_lanes(bit [31:0] a, bit [2:0] size);
    bit [31:0] nb = 32'd1 << size;
    bit [31:0] al = a & ~(nb - 1);
    return 4'((1 << nb) - 1) << al[1:0];
  endfunction

  function void write_axi(oab_axi_item t);
    obi_list_t ob;
    bit        any_err = 0;
    bit        bad = (t.size > 2);
    string     ctx = {"\n  ", t.convert2string()};
    settle();
    if (!beats_of.exists(t.serial)) begin
      `uvm_error("A2O_SB", {"AXI burst completed before all its OBI beats were seen", ctx})
      return;
    end
    ob = beats_of[t.serial];
    beats_of.delete(t.serial);
    n_bursts++;
    if (bad) n_bad++;
    if (t.dir == OAB_WRITE) n_wr++; else n_rd++;
    n_beats += ob.size();
    foreach (ob[k]) begin
      bit [31:0] ba = t.beat_addr(k);
      bit [3:0]  ebe = (t.dir == OAB_WRITE) ? t.strb[k] : size_lanes(ba, t.size);
      if (ob[k].we != (t.dir == OAB_WRITE) || ob[k].addr != {ba[31:2], 2'b00} || ob[k].be != ebe)
        `uvm_error("A2O_SB", $sformatf("beat %0d: OBI %s addr=%08h be=%h, expected %s addr=%08h be=%h%s",
                                       k, ob[k].we ? "WR" : "RD", ob[k].addr, ob[k].be,
                                       (t.dir == OAB_WRITE) ? "WR" : "RD", {ba[31:2], 2'b00}, ebe, ctx))
      if (t.dir == OAB_WRITE && ob[k].wdata != t.data[k])
        `uvm_error("A2O_SB", $sformatf("beat %0d: OBI wdata %08h, AXI W %08h%s", k, ob[k].wdata, t.data[k], ctx))
      if (t.dir == OAB_READ) begin
        if (t.data[k] != ob[k].rdata)
          `uvm_error("A2O_SB", $sformatf("beat %0d: R data %08h, OBI rdata %08h%s", k, t.data[k], ob[k].rdata, ctx))
        if (t.resp[k] != (ob[k].err ? 2'b10 : 2'b00))
          `uvm_error("A2O_SB", $sformatf("beat %0d: rresp %0d for OBI err %0b%s", k, t.resp[k], ob[k].err, ctx))
      end
      any_err |= ob[k].err;
    end
    if (t.dir == OAB_WRITE) begin
      bit [1:0] eb = (bad || any_err) ? 2'b10 : 2'b00;
      if (t.resp[0] != eb)
        `uvm_error("A2O_SB", $sformatf("bresp %0d, expected %0d (bad size %0b, OBI err %0b)%s",
                                       t.resp[0], eb, bad, any_err, ctx))
    end else if (bad) begin
      foreach (t.resp[k])
        if (t.resp[k] != 2'b10 || t.data[k] != 0)
          `uvm_error("A2O_SB", $sformatf("beat %0d of a bad-size read: rresp %0d data %08h, expected SLVERR / 0%s",
                                         k, t.resp[k], t.data[k], ctx))
    end
    if (bad || any_err) n_err_bursts++;
  endfunction

  function void check_phase(uvm_phase phase);
    settle();
    if (acc_q[0].size() || acc_q[1].size() || cur_beats[0].size() || cur_beats[1].size() || beats_of.num())
      `uvm_error("A2O_SB", $sformatf("left at end: %0d bursts waiting for OBI beats, %0d loose beats, %0d bursts not completed on AXI",
                                     acc_q[0].size() + acc_q[1].size(), cur_beats[0].size() + cur_beats[1].size(), beats_of.num()))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("A2O_SB", $sformatf("axi4_to_obi: %0d bursts (%0d writes, %0d reads, %0d bad size, %0d with error), %0d OBI beats, at most %0d OBI outstanding (MaxTrans %0d)",
                                  n_bursts, n_wr, n_rd, n_bad, n_err_bursts, n_beats, max_seen, max_trans), UVM_LOW)
  endfunction
endclass
