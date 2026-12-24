// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_common.sv -- items, memory model and agent configurations of the
// OBI <-> AXI4 bridge testbench.

typedef enum bit { OAB_READ = 1'b0, OAB_WRITE = 1'b1 } oab_dir_e;

// -----------------------------------------------------------------------------
// Byte-addressed sparse memory. Unwritten bytes read as a pattern of their
// address, so a read of the wrong address shows.
// -----------------------------------------------------------------------------
class oab_mem extends uvm_object;
  `uvm_object_utils(oab_mem)
  protected bit [7:0] bytes[bit [31:0]];

  function new(string name = "oab_mem");
    super.new(name);
  endfunction

  function bit [7:0] rd8(bit [31:0] a);
    if (bytes.exists(a)) return bytes[a];
    return a[7:0] ^ a[15:8] ^ 8'h5A;
  endfunction

  function bit [31:0] read(bit [31:0] a);
    bit [31:0] w = {a[31:2], 2'b00};
    return {rd8(w + 3), rd8(w + 2), rd8(w + 1), rd8(w)};
  endfunction

  function void write(bit [31:0] a, bit [31:0] d, bit [3:0] be);
    bit [31:0] w = {a[31:2], 2'b00};
    for (int i = 0; i < 4; i++)
      if (be[i]) bytes[w + i] = d[8*i +: 8];
  endfunction
endclass

// -----------------------------------------------------------------------------
// OBI transaction
// -----------------------------------------------------------------------------
class oab_obi_item extends uvm_sequence_item;
  `uvm_object_utils(oab_obi_item)
  rand bit          we;
  rand bit [31:0]   addr;
  rand bit [3:0]    be;
  rand bit [31:0]   wdata;
  rand bit [7:0]    aid;
  rand int unsigned gap;           // idle cycles before the request (driver)
  bit [31:0]        rdata;
  bit               err;
  bit [7:0]         rid;
  longint unsigned  t_req, t_rsp;  // cycle of gnt / rvalid (monitor)

  constraint c_gap  { gap dist { 0 := 6, [1:3] := 3, [4:12] := 1 }; }
  // reads too: obi_to_axi4 turns an aligned byte / half-word read into a
  // narrow AXI read
  constraint c_be   { be dist { 4'hF := 6, [4'h1:4'hE] := 3, 4'h0 := 1 }; }

  function new(string name = "oab_obi_item");
    super.new(name);
  endfunction

  function string convert2string();
    return $sformatf("OBI %s addr=%08h be=%h wdata=%08h aid=%0d | rdata=%08h err=%0b rid=%0d",
                     we ? "WR" : "RD", addr, be, wdata, aid, rdata, err, rid);
  endfunction
endclass

// -----------------------------------------------------------------------------
// AXI4 burst (one item = one write burst with its B, or one read burst)
// -----------------------------------------------------------------------------
class oab_axi_item extends uvm_sequence_item;
  `uvm_object_utils(oab_axi_item)
  rand oab_dir_e    dir;
  rand bit [7:0]    id;
  rand bit [31:0]   addr;
  rand bit [7:0]    len;
  rand bit [2:0]    size;
  rand bit [1:0]    burst;
  rand bit [31:0]   data[];        // per beat (write: from manager; read: from subordinate)
  rand bit [3:0]    strb[];        // per write beat
  bit [1:0]         resp[];        // read: per beat; write: resp[0] = B
  bit               last[];        // read: rlast per beat (monitor)
  bit [3:0]         cache;
  bit [2:0]         prot;
  bit               lock;
  // timing knobs (manager driver)
  rand int unsigned a_dly;         // cycles before AW / AR valid
  rand int unsigned w_dly[];       // cycles before each W beat
  longint unsigned  t_acc;         // cycle of the AW / AR handshake (monitor)
  int unsigned      serial;        // acceptance order (monitor)

  bit               wide_ok;       // 1: size may exceed the 32-bit bus (bad-size tests)

  constraint c_legal {
    wide_ok -> size inside {[3:7]};
    !wide_ok -> size <= 2;
    burst != 2'b11;
    burst == 2'b10 -> len inside {1, 3, 7, 15};
    burst == 2'b10 -> (addr & ((32'd1 << size) - 1)) == 0;
    // an INCR burst stays inside a 4 KB page (A3.4.1), counted from its
    // aligned start; FIXED never moves and a WRAP container is aligned to its
    // own size (at most 16 x 4 bytes), so neither can cross
    burst == 2'b01 ->
      (32'(addr[11:0] & ~((12'd1 << size) - 1)) + ((32'(len) + 1) << size)) <= 32'h1000;
  }
  constraint c_arrays {
    data.size() == 32'(len) + 1;
    strb.size() == ((dir == OAB_WRITE) ? 32'(len) + 1 : 0);
    w_dly.size() == ((dir == OAB_WRITE) ? 32'(len) + 1 : 0);
  }
  constraint c_dly { a_dly dist { 0 := 6, [1:4] := 3, [5:20] := 1 };
                     foreach (w_dly[i]) w_dly[i] dist { 0 := 8, [1:3] := 2 }; }

  function new(string name = "oab_axi_item");
    super.new(name);
  endfunction

  function int unsigned beats();
    return 32'(len) + 1;
  endfunction

  // Lanes that beat k of this burst may use (A3.4.3, 32-bit bus): the size
  // container of the beat address, from the address up (an unaligned beat
  // starts in the middle of its container).
  function bit [3:0] lanes(int unsigned k);
    bit [31:0] a   = beat_addr(k);
    bit [31:0] nb  = 32'd1 << size;
    bit [31:0] al  = a & ~(nb - 1);
    bit [3:0]  m   = 4'((1 << nb) - 1) << al[1:0];
    bit [3:0]  lo  = 4'hF << a[1:0];
    return m & lo;
  endfunction

  // Address of beat k (A3.4.1).
  function bit [31:0] beat_addr(int unsigned k);
    bit [31:0] nb = 32'd1 << size;
    bit [31:0] al = addr & ~(nb - 1);
    if (burst == 2'b00) return addr;
    if (burst == 2'b10) begin
      bit [31:0] wsz = nb * beats();
      bit [31:0] lo  = addr & ~(wsz - 1);
      return lo + ((addr - lo + k * nb) % wsz);
    end
    return (k == 0) ? addr : al + k * nb;
  endfunction

  function void post_randomize();
    if (dir == OAB_WRITE)
      foreach (strb[k]) strb[k] &= lanes(k);
  endfunction

  function string convert2string();
    return $sformatf("AXI %s id=%0d addr=%08h len=%0d size=%0d burst=%0d resp0=%0d",
                     dir == OAB_WRITE ? "WR" : "RD", id, addr, len, size, burst,
                     resp.size() ? resp[0] : 2'd0);
  endfunction
endclass

// -----------------------------------------------------------------------------
// Ready / latency behaviour of a responder
// -----------------------------------------------------------------------------
class oab_err_range extends uvm_object;
  `uvm_object_utils(oab_err_range)
  bit [31:0] lo, hi;
  bit [1:0]  resp = 2'b10;     // AXI: SLVERR / DECERR; OBI: any non-zero = err
  function new(string name = "oab_err_range");
    super.new(name);
  endfunction
endclass

class oab_obi_cfg extends uvm_object;
  `uvm_object_utils(oab_obi_cfg)
  virtual oab_obi_if     vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  bit                    is_sub;          // 1: subordinate agent (responder)
  int unsigned           id_w = 1;        // valid aid bits (manager driver)
  // subordinate behaviour
  int unsigned           gnt_pct   = 100; // chance of gnt_en per cycle
  int unsigned           lat_min   = 1;   // response latency after gnt (cycles, >= 1)
  int unsigned           lat_max   = 1;
  int unsigned           err_pct   = 0;   // random err responses
  oab_err_range          err_ranges[$];
  oab_mem                mem;
  function new(string name = "oab_obi_cfg");
    super.new(name);
  endfunction
endclass

class oab_axi_cfg extends uvm_object;
  `uvm_object_utils(oab_axi_cfg)
  virtual oab_axi_if     vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  bit                    is_sub;          // 1: subordinate agent (responder)
  int unsigned           id_w = 1;
  // manager behaviour
  int unsigned           bready_pct = 100;
  int unsigned           rready_pct = 100;
  int unsigned           max_out    = 4;  // outstanding bursts per direction
  bit                    aw_w_pair  = 0;  // manager: single-beat writes, AW and W raised together,
                                          //   the next write only when both are taken (as the PCIe
                                          //   endpoint's M_AXI does); change it only
                                          //   while no write is on its way
  // subordinate behaviour
  int unsigned           awready_pct = 100;
  int unsigned           wready_pct  = 100;
  int unsigned           arready_pct = 100;
  int unsigned           b_lat_min = 0, b_lat_max = 0;   // after the last W / AW
  int unsigned           r_lat_min = 0, r_lat_max = 0;   // after AR
  int unsigned           err_pct = 0;
  bit [1:0]              err_resp = 2'b10;
  oab_err_range          err_ranges[$];
  oab_mem                mem;
  function new(string name = "oab_axi_cfg");
    super.new(name);
  endfunction
endclass
