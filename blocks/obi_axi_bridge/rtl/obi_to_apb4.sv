// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// obi_to_apb4 -- OBI subordinate port in, APB4 manager port out.
//
// One transfer at a time:
//   Idle   : gnt = 1; a request is taken into the A registers
//   Setup  : psel = 1, penable = 0                      (one cycle)
//   Access : psel = 1, penable = 1 until pready          (wait states)
// The response (rdata = prdata, err = pslverr) is registered and comes the
// cycle after pready; in that same cycle the bridge is back in Idle and can
// take the next request, so back-to-back transfers take three cycles each.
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

  // OBI subordinate
  input  obi_req_t                      obi_req_i,
  output obi_rsp_t                      obi_rsp_o,

  // APB4 manager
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

  typedef enum logic [1:0] { Idle, Setup, Access } state_e;
  state_e state_q;

  logic [ApbAddrWidth-1:0] addr_q;
  logic                    we_q;
  logic [DW-1:0]           wdata_q;
  logic [DW/8-1:0]         be_q;
  logic [IdW-1:0]          aid_q;

  logic                    rvalid_q, err_q;
  logic [DW-1:0]           rdata_q;
  logic [IdW-1:0]          rid_q;

  logic accept, done;
  assign accept = (state_q == Idle) && obi_req_i.req;
  assign done   = (state_q == Access) && pready_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q  <= Idle;
      addr_q   <= '0;
      we_q     <= 1'b0;
      wdata_q  <= '0;
      be_q     <= '0;
      aid_q    <= '0;
      rvalid_q <= 1'b0;
      err_q    <= 1'b0;
      rdata_q  <= '0;
      rid_q    <= '0;
    end else begin
      rvalid_q <= done;
      case (state_q)
        Idle: if (accept) begin
          addr_q  <= obi_req_i.a.addr[ApbAddrWidth-1:0];
          we_q    <= obi_req_i.a.we;
          wdata_q <= obi_req_i.a.wdata;
          be_q    <= obi_req_i.a.be;
          aid_q   <= obi_req_i.a.aid;
          state_q <= Setup;
        end
        Setup:  state_q <= Access;
        Access: if (pready_i) begin
          rdata_q <= we_q ? '0 : prdata_i;
          err_q   <= pslverr_i;
          rid_q   <= aid_q;
          state_q <= Idle;
        end
        default: state_q <= Idle;
      endcase
    end
  end

  assign paddr_o   = addr_q;
  assign pprot_o   = ApbProt;
  assign psel_o    = (state_q != Idle);
  assign penable_o = (state_q == Access);
  assign pwrite_o  = we_q;
  assign pwdata_o  = wdata_q;
  assign pstrb_o   = we_q ? be_q : '0;

  always_comb begin
    obi_rsp_o         = '0;
    obi_rsp_o.gnt     = (state_q == Idle);
    obi_rsp_o.rvalid  = rvalid_q;
    obi_rsp_o.r.rdata = rdata_q;
    obi_rsp_o.r.rid   = rid_q;
    obi_rsp_o.r.err   = err_q;
  end

  // Not used: address bits above the APB address, the optional OBI fields.
  logic unused;
  assign unused = ^{obi_req_i.a.addr, obi_req_i.a.a_optional};
endmodule
