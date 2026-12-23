// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_axi_if -- one AXI4 port, 32-bit data, 8-bit ID fields (the testbench
// connects the low bits).
//   mgr_cb : AXI manager agent      sub_cb : AXI subordinate agent
//   mon_cb : monitors
// Protocol assertions (AXI4 A3.2.1): a VALID stays high with its payload
// unchanged until READY; no X on a payload while VALID.
interface oab_axi_if (input logic clk, input logic rst_n);
  logic [7:0]  awid;   logic [31:0] awaddr; logic [7:0] awlen; logic [2:0] awsize;
  logic [1:0]  awburst; logic awlock; logic [3:0] awcache; logic [2:0] awprot; logic [3:0] awqos;
  logic        awvalid, awready;
  logic [31:0] wdata;  logic [3:0] wstrb; logic wlast; logic wvalid, wready;
  logic [7:0]  bid;    logic [1:0] bresp; logic bvalid, bready;
  logic [7:0]  arid;   logic [31:0] araddr; logic [7:0] arlen; logic [2:0] arsize;
  logic [1:0]  arburst; logic arlock; logic [3:0] arcache; logic [2:0] arprot; logic [3:0] arqos;
  logic        arvalid, arready;
  logic [7:0]  rid;    logic [31:0] rdata; logic [1:0] rresp; logic rlast; logic rvalid, rready;

  clocking mgr_cb @(posedge clk);
    default input #1 output #1;
    output awid, awaddr, awlen, awsize, awburst, awlock, awcache, awprot, awqos, awvalid;
    input  awready;
    output wdata, wstrb, wlast, wvalid;
    input  wready;
    input  bid, bresp, bvalid;
    output bready;
    output arid, araddr, arlen, arsize, arburst, arlock, arcache, arprot, arqos, arvalid;
    input  arready;
    input  rid, rdata, rresp, rlast, rvalid;
    output rready;
  endclocking

  clocking sub_cb @(posedge clk);
    default input #1 output #1;
    input  awid, awaddr, awlen, awsize, awburst, awvalid;
    output awready;
    input  wdata, wstrb, wlast, wvalid;
    output wready;
    output bid, bresp, bvalid;
    input  bready;
    input  arid, araddr, arlen, arsize, arburst, arvalid;
    output arready;
    output rid, rdata, rresp, rlast, rvalid;
    input  rready;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1;
    input awid, awaddr, awlen, awsize, awburst, awlock, awcache, awprot, awqos, awvalid, awready;
    input wdata, wstrb, wlast, wvalid, wready;
    input bid, bresp, bvalid, bready;
    input arid, araddr, arlen, arsize, arburst, arlock, arcache, arprot, arqos, arvalid, arready;
    input rid, rdata, rresp, rlast, rvalid, rready;
  endclocking

`ifndef OAB_NO_SVA
  // Sampled at the falling edge: the testbench drives 1 ns after the rising
  // edge and the DUTs change at it, so every signal is stable there
  // (Verilator samples concurrent assertions after the rising-edge updates).
  a_aw_hold : assert property (@(negedge clk) disable iff (!rst_n)
    (awvalid && !awready) |=> (awvalid && $stable({awid, awaddr, awlen, awsize, awburst,
                                                   awlock, awcache, awprot, awqos})))
    else $error("[SVA] AW changed or withdrawn before awready");
  a_w_hold : assert property (@(negedge clk) disable iff (!rst_n)
    (wvalid && !wready) |=> (wvalid && $stable({wdata, wstrb, wlast})))
    else $error("[SVA] W changed or withdrawn before wready");
  a_b_hold : assert property (@(negedge clk) disable iff (!rst_n)
    (bvalid && !bready) |=> (bvalid && $stable({bid, bresp})))
    else $error("[SVA] B changed or withdrawn before bready");
  a_ar_hold : assert property (@(negedge clk) disable iff (!rst_n)
    (arvalid && !arready) |=> (arvalid && $stable({arid, araddr, arlen, arsize, arburst,
                                                   arlock, arcache, arprot, arqos})))
    else $error("[SVA] AR changed or withdrawn before arready");
  a_r_hold : assert property (@(negedge clk) disable iff (!rst_n)
    (rvalid && !rready) |=> (rvalid && $stable({rid, rdata, rresp, rlast})))
    else $error("[SVA] R changed or withdrawn before rready");
  a_no_x_hs : assert property (@(negedge clk) disable iff (!rst_n)
    !$isunknown({awvalid, awready, wvalid, wready, bvalid, bready,
                 arvalid, arready, rvalid, rready}))
    else $error("[SVA] AXI handshake signal is X");
  a_no_x_aw : assert property (@(negedge clk) disable iff (!rst_n)
    awvalid |-> !$isunknown({awid, awaddr, awlen, awsize, awburst}))
    else $error("[SVA] AW payload is X");
  a_no_x_w : assert property (@(negedge clk) disable iff (!rst_n)
    wvalid |-> !$isunknown({wstrb, wlast}))
    else $error("[SVA] W control is X");
  a_no_x_b : assert property (@(negedge clk) disable iff (!rst_n)
    bvalid |-> !$isunknown({bid, bresp}))
    else $error("[SVA] B payload is X");
  a_no_x_ar : assert property (@(negedge clk) disable iff (!rst_n)
    arvalid |-> !$isunknown({arid, araddr, arlen, arsize, arburst}))
    else $error("[SVA] AR payload is X");
  a_no_x_r : assert property (@(negedge clk) disable iff (!rst_n)
    rvalid |-> !$isunknown({rid, rresp, rlast}))
    else $error("[SVA] R control is X");
  // No VALID during reset (A3.1.2).
  a_rst_valid : assert property (@(negedge clk)
    !rst_n |-> !(awvalid || wvalid || bvalid || arvalid || rvalid))
    else $error("[SVA] AXI VALID high during reset");
`endif
endinterface
