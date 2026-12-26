// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// dma_env.sv -- environment of the DMA block test.
//
//   dma_ctl_if (APB) -> pcie_dma -- obi: OBI subordinate agent, the source memory
//                           \-- axi4_wr_mux -- sub: AXI4 subordinate agent, "the host"
//   cpu: AXI4 manager agent -----/              (ID 1: DMA, ID 0: cpu)

class dma_env_cfg extends uvm_object;
  `uvm_object_utils(dma_env_cfg)
  virtual dma_ctl_if ctl;
  oab_obi_cfg  obi;
  oab_axi_cfg  sub, cpu;
  int unsigned burst_bytes = 128;
  int unsigned max_bursts  = 4;
  bit [31:0]   src_base = 32'h1000_0000, src_end = 32'h1000_2000;
  function new(string name = "dma_env_cfg");
    super.new(name);
    obi = oab_obi_cfg::type_id::create("obi");
    sub = oab_axi_cfg::type_id::create("sub");
    cpu = oab_axi_cfg::type_id::create("cpu");
    obi.is_sub = 1; obi.mem = oab_mem::type_id::create("src_mem");
    sub.is_sub = 1; sub.mem = oab_mem::type_id::create("host_mem");
    cpu.is_sub = 0; cpu.id_w = 1;
  endfunction
endclass

`uvm_analysis_imp_decl(_rd)
`uvm_analysis_imp_decl(_rdreq)
`uvm_analysis_imp_decl(_wr)
`uvm_analysis_imp_decl(_acc)
`uvm_analysis_imp_decl(_cpu)

// -----------------------------------------------------------------------------
// Scoreboard. begin_xfer() at START, end_xfer() with what the registers say.
//   reads   every word of the source once, in order; none outside a transfer
//   bursts  exactly the next piece of the destination, up to the boundary
//   beats   full strobes and the word that OBI returned, or no strobe at all.
//           Once a beat is empty all after it are. Empty beats need a reason: a
//           failed read of that very word or an earlier one, a failed B, or ABORT.
//           A word whose read failed must never be written.
//   result  DONE exactly when every byte arrived; an error code only with its cause;
//           BYTES_DONE = the bursts confirmed before the first that was not
//   mux     the CPU's writes come out unchanged and in order, with ID 0
// -----------------------------------------------------------------------------
class dma_sb extends uvm_scoreboard;
  `uvm_component_utils(dma_sb)
  uvm_analysis_imp_rd    #(oab_obi_item, dma_sb) rd_imp;
  uvm_analysis_imp_rdreq #(oab_obi_item, dma_sb) rdreq_imp;
  uvm_analysis_imp_wr    #(oab_axi_item, dma_sb) wr_imp;
  uvm_analysis_imp_acc   #(oab_axi_item, dma_sb) acc_imp;
  uvm_analysis_imp_cpu   #(oab_axi_item, dma_sb) cpu_imp;
  dma_env_cfg cfg;

  // current transfer
  bit          active, legal;
  bit [31:0]   src, dst;
  int unsigned words;
  int unsigned n_req, n_rsp, n_beat, n_burst_acc, acc_words;
  bit [31:0]   rdata[$];
  bit          rerr[$];
  bit          saw_rerr, saw_werr, saw_abort, killed, broken;
  int unsigned acc_after, done_words;
  // ABORT: words not accepted yet when the write of CTRL completed. One of them can
  // be in the W register; with two or more the transfer must end with ErrAbort.
  bit          abort_eff;
  int unsigned w0, left_at_abort, req_at_abort, n_full;
  // Which error came first, where the ports show it: an empty beat with no other cause,
  // or a failed B clearly before or after the ABORT (cycles).
  bit          read_first;
  int unsigned c_abort, c_werr, n_first[3];

  oab_axi_item cpu_q[$], cpu_out_q[$];

  // statistics and coverage
  int unsigned n_xfer, n_done, n_err, n_word, n_empty, n_cpu;
  int unsigned n_code[8];
  int unsigned c_len_w, c_dst_off, c_src_off;
  err_code_e   c_code;
  bit          c_partial;

  covergroup cg_xfer;
    option.per_instance = 1;
    // shapes count only when data moved
    cp_len : coverpoint c_len_w iff (c_code == ErrNone) {
      bins one = {1}; bins few = {[2:7]}; bins below = {[8:31]}; bins burst = {32};
      bins two = {[33:64]}; bins many = {[65:511]}; bins big = {[512:2048]};
    }
    cp_dst : coverpoint c_dst_off iff (c_code == ErrNone) { bins aligned = {0}; bins mid = {[1:30]}; bins last = {31}; }
    cp_src : coverpoint c_src_off iff (c_code == ErrNone) { bins zero = {0}; bins odd = {[1:31]}; }
    cp_code: coverpoint c_code {
      bins ok = {ErrNone}; bins cfg_ = {ErrCfg}; bins rd = {ErrRead}; bins wr = {ErrWrite}; bins ab = {ErrAbort};
    }
    x_len_dst  : cross cp_len, cp_dst;
  endgroup
  covergroup cg_err;
    option.per_instance = 1;
    cp_code : coverpoint c_code { bins rd = {ErrRead}; bins wr = {ErrWrite}; bins ab = {ErrAbort}; }
    cp_part : coverpoint c_partial { bins nothing = {0}; bins some = {1}; }   // bytes confirmed before
    x_code_part : cross cp_code, cp_part;
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    rd_imp    = new("rd_imp", this);
    rdreq_imp = new("rdreq_imp", this);
    wr_imp    = new("wr_imp", this);
    acc_imp   = new("acc_imp", this);
    cpu_imp   = new("cpu_imp", this);
    cg_xfer   = new();
    cg_err    = new();
  endfunction

  protected function void bad(string s);
    `uvm_error("DMA_SB", s)
  endfunction

  function void begin_xfer(bit [31:0] s, bit [31:0] d, bit [31:0] l);
    longint unsigned e = longint'(s) + longint'(l);
    src = s; dst = d; words = l / 4;
    legal = (s[1:0] == 0) && (d[1:0] == 0) && (l[1:0] == 0) && (l != 0) &&
            (s >= cfg.src_base) && (e <= longint'(cfg.src_end));
    active = 1;
    n_req = 0; n_rsp = 0; n_beat = 0; n_burst_acc = 0; acc_words = 0;
    rdata.delete(); rerr.delete();
    saw_rerr = 0; saw_werr = 0; saw_abort = 0; killed = 0; broken = 0;
    acc_after = 0; done_words = 0;
    abort_eff = 0; left_at_abort = 0; n_full = 0; read_first = 0;
    w0 = cfg.ctl.n_w;
  endfunction

  function void abort_written();
    if (active) saw_abort = 1;
  endfunction
  // right after the edge at which the APB write completed
  function void abort_done();
    if (!active || !legal) return;
    abort_eff     = 1;
    c_abort       = cfg.ctl.cyc;
    left_at_abort = words - (cfg.ctl.n_w - w0);
    req_at_abort  = n_req;
  endfunction

  function void write_rdreq(oab_obi_item t);
    if (!active || !legal) bad({"read without a legal transfer: ", t.convert2string()});
    else begin
      if (n_req >= words) bad({"more words read than asked for: ", t.convert2string()});
      if (t.we || t.be != 4'hF || t.addr != src + 4 * n_req)
        bad($sformatf("read %0d should be of %08h: %s", n_req, src + 4 * n_req, t.convert2string()));
    end
    n_req++;
    // two in the request queue
    if (abort_eff && left_at_abort >= 2 && n_req > req_at_abort + 2) bad("reads go on after ABORT");
  endfunction

  function void write_rd(oab_obi_item t);
    rdata.push_back(t.rdata);
    rerr.push_back(t.err);
    if (t.err) saw_rerr = 1;
    n_rsp++;
  endfunction

  // AW accepted at the subordinate
  function void write_acc(oab_axi_item t);
    int unsigned n, room;
    if (t.dir != OAB_WRITE) begin bad({"unexpected read: ", t.convert2string()}); return; end
    if (t.id == 0) return;
    if (!active || !legal) begin bad({"burst without a legal transfer: ", t.convert2string()}); return; end
    room = (cfg.burst_bytes - ((dst + 4 * acc_words) % cfg.burst_bytes)) / 4;
    n    = (words - acc_words < room) ? words - acc_words : room;
    if (acc_words >= words || t.addr != dst + 4 * acc_words || t.beats() != n || t.size != 2 || t.burst != 2'b01)
      bad($sformatf("burst %0d should be %0d words at %08h: %s", n_burst_acc, n, dst + 4 * acc_words, t.convert2string()));
    acc_words += t.beats();
    n_burst_acc++;
    // One may wait in the DMA's AW register and one in the mux; a third is accepted at the
    // edge of the B that shows the error. Empty beats show a failed read.
    if ((saw_werr || killed || (abort_eff && left_at_abort >= 2)) && ++acc_after > 3)
      bad("new bursts are started after an error or ABORT");
  endfunction

  // burst complete, with its B
  function void write_wr(oab_axi_item t);
    bit whole = 1;
    if (t.id == 0) begin
      cpu_out_q.push_back(t);
      match_cpu();
      return;
    end
    foreach (t.data[k]) begin
      int unsigned i = n_beat++;
      if (t.strb[k] == 4'hF) begin
        if (killed) bad($sformatf("word %0d written after an empty beat", i));
        if (i >= rdata.size()) bad($sformatf("word %0d written, not read yet", i));
        else if (rerr[i])          bad($sformatf("word %0d written, its read failed", i));
        else if (rdata[i] != t.data[k])
          bad($sformatf("word %0d is %08h, read %08h", i, t.data[k], rdata[i]));
        n_word++; n_full++;
      end else if (t.strb[k] == 4'h0) begin
        bit cause = saw_werr || saw_abort;
        foreach (rerr[j]) if (j <= i && rerr[j]) cause = 1;
        if (!cause) bad($sformatf("word %0d not written for no reason", i));
        if (!killed && !saw_werr && !saw_abort) read_first = 1;
        killed = 1; whole = 0;
        n_empty++;
      end else bad($sformatf("word %0d has strobes %h", i, t.strb[k]));
    end
    if (t.resp[0][1] && !saw_werr) begin saw_werr = 1; c_werr = cfg.ctl.cyc; end
    if (t.resp[0][1] || !whole) broken = 1;
    if (!broken) done_words += t.beats();
  endfunction

  function void end_xfer(bit done, bit err, err_code_e code, bit [31:0] bytes_done);
    bit all_there = legal && (done_words == words);
    if (!active) begin bad("end of a transfer that was not started"); return; end
    if (done == err)            bad($sformatf("DONE %0b and ERR %0b at the end", done, err));
    if (done != (code == ErrNone)) bad($sformatf("DONE %0b with code %0d", done, code));
    if (done && !all_there)     bad($sformatf("DONE, but %0d of %0d words confirmed", done_words, words));
    if (err  &&  all_there)     bad($sformatf("code %0d, but every word was confirmed", code));
    if (bytes_done != 4 * done_words)
      bad($sformatf("BYTES_DONE %0d, %0d expected", bytes_done, 4 * done_words));
    case (code)
      ErrNone:  if (saw_werr || !legal) bad("DONE after an error");
      ErrCfg:   if (legal)      bad("refused, but the transfer is legal");
      ErrRead:  if (!saw_rerr)  bad("ErrRead without a failed read");
      ErrWrite: if (!saw_werr)  bad("ErrWrite without a failed write");
      ErrAbort: if (!saw_abort) bad("ErrAbort without ABORT");
      default:  bad("unknown code");
    endcase
    if (abort_eff && left_at_abort >= 2) begin
      if (code == ErrNone) bad($sformatf("ABORT ignored with %0d words left", left_at_abort));
      if (n_full > words - left_at_abort + 1)
        bad($sformatf("%0d words written, %0d were out at ABORT", n_full, words - left_at_abort));
    end
    // the code is that of the first error
    if (legal && read_first) begin
      if (saw_werr || saw_abort) n_first[0]++;
      if (code != ErrRead) bad($sformatf("code %0d, but the failed read was first", code));
    end
    if (legal && saw_werr && abort_eff && !read_first) begin
      if (c_werr + 3 < c_abort) begin
        n_first[1]++;
        if (code == ErrAbort) bad("ErrAbort, but the failed write was first");
      end else if (c_abort + 3 < c_werr && left_at_abort >= 2) begin
        n_first[2]++;
        if (code == ErrWrite) bad("ErrWrite, but the ABORT was first");
      end
    end
    if (!legal && code != ErrCfg) bad($sformatf("illegal transfer ended with code %0d", code));
    if (n_req != n_rsp) bad($sformatf("over with %0d of %0d reads answered", n_rsp, n_req));
    if (n_beat != acc_words) bad($sformatf("over with %0d of %0d beats sent", n_beat, acc_words));
    active = 0;
    n_xfer++;
    if (done) n_done++; else n_err++;
    n_code[code]++;
    c_len_w = words; c_dst_off = (dst % 128) / 4; c_src_off = (src % 128) / 4; c_code = code;
    c_partial = (done_words != 0);
    cg_xfer.sample();
    cg_err.sample();
  endfunction

  // ---- the mux's other manager ----
  function void write_cpu(oab_axi_item t);
    cpu_q.push_back(t);
    match_cpu();
  endfunction
  protected function void match_cpu();
    while (cpu_q.size() != 0 && cpu_out_q.size() != 0) begin
      oab_axi_item a = cpu_q.pop_front(), b = cpu_out_q.pop_front();
      if (a.addr != b.addr || a.len != b.len || a.data != b.data || a.strb != b.strb ||
          a.cache != b.cache || a.prot != b.prot || a.resp[0] != b.resp[0])
        bad({"CPU write changed by the mux:\n  ", a.convert2string(), "\n  ", b.convert2string()});
      n_cpu++;
    end
  endfunction

  function void check_phase(uvm_phase phase);
    if (active) bad("a transfer did not end");
    if (cpu_q.size() != 0 || cpu_out_q.size() != 0)
      bad($sformatf("CPU writes left over: %0d in, %0d out", cpu_q.size(), cpu_out_q.size()));
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("DMA_SB", $sformatf("%0d transfers: %0d DONE, %0d errors (cfg %0d, read %0d, write %0d, abort %0d) | %0d words compared, %0d empty beats | %0d CPU writes through the mux",
      n_xfer, n_done, n_err, n_code[1], n_code[2], n_code[3], n_code[4], n_word, n_empty, n_cpu), UVM_LOW)
    `uvm_info("DMA_COV", $sformatf("cg_xfer %0.2f%%, cg_err %0.2f%%",
      cg_xfer.get_inst_coverage(), cg_err.get_inst_coverage()), UVM_LOW)
  endfunction
endclass

class dma_env extends uvm_env;
  `uvm_component_utils(dma_env)
  dma_env_cfg   cfg;
  oab_obi_agent obi;
  oab_axi_agent sub, cpu;
  dma_sb        sb;
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(dma_env_cfg)::get(this, "", "cfg", cfg)) `uvm_fatal("CFG", "dma_env_cfg not found")
    uvm_config_db #(oab_obi_cfg)::set(this, "obi", "cfg", cfg.obi);
    uvm_config_db #(oab_axi_cfg)::set(this, "sub", "cfg", cfg.sub);
    uvm_config_db #(oab_axi_cfg)::set(this, "cpu", "cfg", cfg.cpu);
    obi = oab_obi_agent::type_id::create("obi", this);
    sub = oab_axi_agent::type_id::create("sub", this);
    cpu = oab_axi_agent::type_id::create("cpu", this);
    sb  = dma_sb::type_id::create("sb", this);
    sb.cfg = cfg;
  endfunction
  function void connect_phase(uvm_phase phase);
    obi.mon.ap.connect(sb.rd_imp);
    obi.mon.req_ap.connect(sb.rdreq_imp);
    sub.mon.ap.connect(sb.wr_imp);
    sub.mon.acc_ap.connect(sb.acc_imp);
    cpu.mon.ap.connect(sb.cpu_imp);
  endfunction
endclass
