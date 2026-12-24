// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_seq.sv -- sequences.

// OBI requests for obi_to_axi4.
class oab_obi_seq extends uvm_sequence #(oab_obi_item);
  `uvm_object_utils(oab_obi_seq)
  int unsigned n        = 100;
  int unsigned wr_pct   = 50;
  bit [31:0]   base     = 32'h4000_0000;
  bit [31:0]   span     = 32'h0000_0400;   // addresses base .. base+span-1
  bit          b2b      = 0;               // no gaps at all
  int unsigned run_len  = 1;               // same direction for this many requests in a row (1 = random each)

  function new(string name = "oab_obi_seq");
    super.new(name);
  endfunction

  task body();
    bit we = 0;
    for (int unsigned i = 0; i < n; i++) begin
      oab_obi_item t = oab_obi_item::type_id::create($sformatf("obi_%0d", i));
      bit [31:0] off;
      if (run_len <= 1 || i % run_len == 0) we = ($urandom_range(1, 100) <= wr_pct);
      start_item(t);
      off = $urandom_range(0, span - 1);
      if (!t.randomize() with { we == local::we; addr == local::base + local::off; })
        `uvm_fatal("SEQ", "randomize failed")
      if (b2b) t.gap = 0;
      finish_item(t);
    end
  endtask
endclass

// AXI bursts for axi4_to_obi.
class oab_axi_seq extends uvm_sequence #(oab_axi_item);
  `uvm_object_utils(oab_axi_seq)
  int unsigned n          = 50;
  int unsigned wr_pct     = 50;
  bit [31:0]   base       = 32'h1000_0000;
  bit [31:0]   span       = 32'h0000_2000;  // start addresses base .. base+span-1
  bit [2:0]    bursts[$]  = '{3'd0, 3'd1, 3'd2};   // allowed burst types (0 FIXED, 1 INCR, 2 WRAP)
  int unsigned len_max    = 255;
  int unsigned size_min   = 0, size_max = 2;
  int unsigned wide_pct   = 0;               // chance of a size wider than the bus
  bit          zero_dly   = 0;
  bit          single     = 0;               // len 0 only
  bit          fixed_len  = 0;               // every burst len_max long

  function new(string name = "oab_axi_seq");
    super.new(name);
  endfunction

  // Burst length: weighted towards short bursts, every range reached
  // (picked here: Verilator solves "dist" as a hard constraint).
  protected function bit [7:0] pick_len(int unsigned lm, bit [1:0] bt);
    int unsigned r, l;
    if (bt == 2'b10) begin
      bit [7:0] w[$];
      if (lm >= 1)  w.push_back(8'd1);
      if (lm >= 3)  w.push_back(8'd3);
      if (lm >= 7)  w.push_back(8'd7);
      if (lm >= 15) w.push_back(8'd15);
      return w[$urandom_range(0, w.size() - 1)];
    end
    r = $urandom_range(1, 12);
    if (r == 12) return 8'(lm);                     // the longest burst allowed (len 255 by default)
    if      (r <= 3) l = 0;
    else if (r <= 6) l = $urandom_range(1, 3);
    else if (r <= 9) l = $urandom_range(4, 15);
    else if (r == 10) l = $urandom_range(16, 63);
    else              l = $urandom_range(64, 255);
    if (l > lm) l = $urandom_range(0, lm);
    return 8'(l);
  endfunction

  task body();
    for (int unsigned i = 0; i < n; i++) begin
      oab_axi_item t = oab_axi_item::type_id::create($sformatf("axi_%0d", i));
      bit        we   = ($urandom_range(1, 100) <= wr_pct);
      bit [1:0]  bt   = 2'(bursts[$urandom_range(0, bursts.size() - 1)]);
      int unsigned lm = single ? 0 : len_max;
      bit [7:0]  ln   = fixed_len ? 8'(lm) : pick_len(lm, bt);
      start_item(t);
      t.wide_ok = ($urandom_range(1, 100) <= wide_pct);
      if (!t.randomize() with {
            dir == (local::we ? OAB_WRITE : OAB_READ);
            burst == local::bt;
            len == local::ln;
            !wide_ok -> size inside {[local::size_min : local::size_max]};
            addr >= local::base;
            addr <  local::base + local::span;
          })
        `uvm_fatal("SEQ", $sformatf("randomize failed (burst %0d len<=%0d)", bt, lm))
      if (zero_dly) begin
        t.a_dly = 0;
        foreach (t.w_dly[k]) t.w_dly[k] = 0;
      end
      finish_item(t);
    end
  endtask
endclass
