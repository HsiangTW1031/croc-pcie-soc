// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_obi_if -- one OBI port (no rready, as Croc), flat signals.
//   mgr_cb : the OBI manager agent drives the A channel
//   sub_cb : the OBI subordinate agent drives gnt_en and the R channel
//   mon_cb : monitors
// gnt itself is assigned in the testbench top: for a port answered by the
// subordinate agent gnt = req & gnt_en (grant in the same cycle is possible,
// never without a request); for a port answered by a DUT it is the DUT's.
// ID fields are 8 bits; the testbench connects the low bits.
interface oab_obi_if (input logic clk, input logic rst_n);
  logic        req;
  logic        gnt;
  logic        gnt_en;
  logic [31:0] addr;
  logic        we;
  logic [3:0]  be;
  logic [31:0] wdata;
  logic [7:0]  aid;
  logic        rvalid;
  logic [31:0] rdata;
  logic [7:0]  rid;
  logic        err;

  clocking mgr_cb @(posedge clk);
    default input #1 output #1;
    output req, addr, we, be, wdata, aid;
    input  gnt, rvalid, rdata, rid, err;
  endclocking

  clocking sub_cb @(posedge clk);
    default input #1 output #1;
    input  req, gnt, addr, we, be, wdata, aid;
    output gnt_en, rvalid, rdata, rid, err;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1;
    input req, gnt, addr, we, be, wdata, aid, rvalid, rdata, rid, err;
  endclocking

`ifndef OAB_NO_SVA
  // Sampled at the falling edge: the testbench drives 1 ns after the rising
  // edge and the DUTs change at it, so every signal is stable there
  // (Verilator samples concurrent assertions after the rising-edge updates).
  // OBI: once req is high it stays high, with the A channel unchanged, until gnt.
  a_req_hold : assert property (@(negedge clk) disable iff (!rst_n)
    (req && !gnt) |=> (req && $stable(addr) && $stable(we) && $stable(be) &&
                       $stable(wdata) && $stable(aid)))
    else $error("[SVA] OBI request withdrawn or changed before gnt");
  a_no_x : assert property (@(negedge clk) disable iff (!rst_n)
    !$isunknown({req, gnt, rvalid}))
    else $error("[SVA] OBI handshake signal is X");
  a_no_x_a : assert property (@(negedge clk) disable iff (!rst_n)
    req |-> !$isunknown({addr, we, be, aid}))
    else $error("[SVA] OBI A channel is X during a request");
  a_no_x_r : assert property (@(negedge clk) disable iff (!rst_n)
    rvalid |-> !$isunknown({rdata, rid, err}))
    else $error("[SVA] OBI R channel is X during rvalid");
`endif
endinterface
