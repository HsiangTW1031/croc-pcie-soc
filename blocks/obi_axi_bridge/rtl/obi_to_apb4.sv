// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// obi_to_apb4 -- OBI subordinate port in (clk_i), APB4 manager port out
// (pclk_i).
//
// pclk_i is clk_i divided by an integer of at least 2 (pclk_gen): the clocks
// are synchronous, so the two sides exchange plain registered signals.
//
// One transfer at a time:
//   clk_i   Idle: gnt = 1; a request is taken into the A registers and
//           busy_q is set until the answer is there
//   pclk_i  PIdle  : busy_q seen -> address, data, psel = 1
//           PSetup : psel = 1, penable = 0                 (one PCLK cycle)
//           PAccess: psel = 1, penable = 1 until pready     (wait states);
//                    the response is registered and done_q toggles
//   clk_i   done_q changed -> rvalid for one cycle, back to Idle
// busy_q falls one clk_i cycle after done_q changed, before the next PCLK
// edge, so the APB side never takes a request twice.
//
// A request can be accepted on a clk_i edge that is also a PCLK edge. busy_q
// and the A registers then change together: that PCLK edge sees none of them
// (the transfer starts one PCLK cycle later) or all of them (it starts now;
// an RTL simulator may show this). Either gives one correct transfer; seeing
// only some of them is what the hold check from clk_i to pclk_i excludes.
// After that edge they are stable until the answer.
//
// pready is looked at in the access phase only, as APB4 says (a subordinate
// may hold it high all the time). pstrb is be on writes and 0 on reads.
// paddr is the low ApbAddrWidth bits of the OBI address, unchanged.
//
// Written for this project instead of PULP's obi_to_apb (obi 6a724da): that
// module leaves the setup phase only when pready is low there, so with a
// subordinate that ties pready high (as the PCIe register block does) it
// never reaches the access phase and never answers
// (docs/verification/vendored_patches.md).
module obi_to_apb4 #(
  parameter obi_pkg::obi_cfg_t ObiCfg       = obi_pkg::ObiDefaultConfig,
  parameter type               obi_req_t    = logic,
  parameter type               obi_rsp_t    = logic,
  parameter int unsigned       ApbAddrWidth = 12,
  parameter logic [2:0]        ApbProt      = 3'b010   // unprivileged, non-secure, data
) (
  input  logic                          clk_i,
  input  logic                          rst_ni,

  // OBI subordinate (clk_i)
  input  obi_req_t                      obi_req_i,
  output obi_rsp_t                      obi_rsp_o,

  // APB4 manager (pclk_i)
  input  logic                          pclk_i,
  output logic [ApbAddrWidth-1:0]       paddr_o,
  output logic [2:0]                    pprot_o,
  output logic                          psel_o,
  output logic                          penable_o,
  output logic                          pwrite_o,
  output logic [ObiCfg.DataWidth-1:0]   pwdata_o,
  output logic [ObiCfg.DataWidth/8-1:0] pstrb_o,
  input  logic                          pready_i,
  input  logic [ObiCfg.DataWidth-1:0]   prdata_i,
  input  logic                          pslverr_i
);

  localparam int unsigned DW  = ObiCfg.DataWidth;
  localparam int unsigned IdW = ObiCfg.IdWidth;

  if (ObiCfg.UseRReady) begin : g_chk_rready
    $fatal(1, "obi_to_apb4: OBI rready is not supported (ObiCfg.UseRReady must be 0)");
  end
  if (ApbAddrWidth < 1 || ApbAddrWidth > ObiCfg.AddrWidth) begin : g_chk_aw
    $fatal(1, "obi_to_apb4: ApbAddrWidth must be 1..%0d (%0d)", ObiCfg.AddrWidth, ApbAddrWidth);
  end

  // ---------------------------------------------------------------------------
  // OBI side, clk_i
  // ---------------------------------------------------------------------------
  logic                    busy_q, rvalid_q, seen_q;
  logic [ApbAddrWidth-1:0] addr_q;
  logic                    we_q;
  logic [DW-1:0]           wdata_q;
  logic [DW/8-1:0]         be_q;
  logic [IdW-1:0]          aid_q;
  logic                    done_q;        // pclk_i: toggles with every answer
  logic                    accept, answer;

  assign accept = !busy_q && obi_req_i.req;
  assign answer = (done_q != seen_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      busy_q   <= 1'b0;
      seen_q   <= 1'b0;
      rvalid_q <= 1'b0;
      addr_q   <= '0;
      we_q     <= 1'b0;
      wdata_q  <= '0;
      be_q     <= '0;
      aid_q    <= '0;
    end else begin
      seen_q   <= done_q;
      rvalid_q <= answer;
      if (answer) busy_q <= 1'b0;
      if (accept) begin
        busy_q  <= 1'b1;
        addr_q  <= obi_req_i.a.addr[ApbAddrWidth-1:0];
        we_q    <= obi_req_i.a.we;
        wdata_q <= obi_req_i.a.wdata;
        be_q    <= obi_req_i.a.be;
        aid_q   <= obi_req_i.a.aid;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // APB side, pclk_i
  // ---------------------------------------------------------------------------
  typedef enum logic [1:0] { PIdle, PSetup, PAccess } pstate_e;
  pstate_e                 pstate_q;
  logic [ApbAddrWidth-1:0] paddr_q;
  logic                    pwrite_q;
  logic [DW-1:0]           pwdata_q;
  logic [DW/8-1:0]         pstrb_q;
  logic [DW-1:0]           rdata_q;
  logic                    err_q;
  logic [IdW-1:0]          rid_q;

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pstate_q <= PIdle;
      paddr_q  <= '0;
      pwrite_q <= 1'b0;
      pwdata_q <= '0;
      pstrb_q  <= '0;
      rdata_q  <= '0;
      err_q    <= 1'b0;
      rid_q    <= '0;
      done_q   <= 1'b0;
    end else begin
      case (pstate_q)
        PIdle: if (busy_q) begin
          paddr_q  <= addr_q;
          pwrite_q <= we_q;
          pwdata_q <= wdata_q;
          pstrb_q  <= we_q ? be_q : '0;
          pstate_q <= PSetup;
        end
        PSetup: pstate_q <= PAccess;
        PAccess: if (pready_i) begin
          rdata_q  <= pwrite_q ? '0 : prdata_i;
          err_q    <= pslverr_i;
          rid_q    <= aid_q;
          done_q   <= !done_q;
          pstate_q <= PIdle;
        end
        default: pstate_q <= PIdle;
      endcase
    end
  end

  assign paddr_o   = paddr_q;
  assign pprot_o   = ApbProt;
  assign psel_o    = (pstate_q != PIdle);
  assign penable_o = (pstate_q == PAccess);
  assign pwrite_o  = pwrite_q;
  assign pwdata_o  = pwdata_q;
  assign pstrb_o   = pstrb_q;

  always_comb begin
    obi_rsp_o         = '0;
    obi_rsp_o.gnt     = !busy_q;
    obi_rsp_o.rvalid  = rvalid_q;
    obi_rsp_o.r.rdata = rdata_q;     // stable: the APB side is idle by now
    obi_rsp_o.r.rid   = rid_q;
    obi_rsp_o.r.err   = err_q;
  end

  // Not used: address bits above the APB address, the optional OBI fields.
  logic unused;
  assign unused = ^{obi_req_i.a.addr, obi_req_i.a.a_optional};
endmodule
