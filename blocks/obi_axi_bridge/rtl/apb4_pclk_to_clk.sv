// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// apb4_pclk_to_clk -- APB4 on a divided clock in, APB4 on clk_i out, for a
// subordinate whose registers run on clk_i (the PCIe register block).
//
// Without it the subordinate would see each phase of the slow APB for
// several clk_i cycles, and carry out one write several times: a repeated
// write-1-to-clear could clear an interrupt that came in between.
//
// pclk is clk_i divided by an integer of at least 2 and synchronous to it
// (pclk_gen). When the slow side enters its access phase, one complete
// transfer runs on clk_i: a setup cycle, then the access phase with the
// subordinate's own wait states. Its result is registered and s_pready_o
// stays 1 until the slow side has left the access phase. With Div = 4 and a
// subordinate without wait states the slow side sees no wait state.
//
// s_pready_o falls only after s_penable_i has fallen, so it does not matter
// whether the PCLK edge that ends the transfer sees the value from before or
// after the clk_i edge it coincides with.
module apb4_pclk_to_clk #(
  parameter int unsigned AddrWidth = 12,
  parameter int unsigned DataWidth = 32
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  // APB4 subordinate, launched on the divided clock
  input  logic [AddrWidth-1:0]   s_paddr_i,
  input  logic [2:0]             s_pprot_i,
  input  logic                   s_psel_i,
  input  logic                   s_penable_i,
  input  logic                   s_pwrite_i,
  input  logic [DataWidth-1:0]   s_pwdata_i,
  input  logic [DataWidth/8-1:0] s_pstrb_i,
  output logic                   s_pready_o,
  output logic [DataWidth-1:0]   s_prdata_o,
  output logic                   s_pslverr_o,

  // APB4 manager, clk_i
  output logic [AddrWidth-1:0]   m_paddr_o,
  output logic [2:0]             m_pprot_o,
  output logic                   m_psel_o,
  output logic                   m_penable_o,
  output logic                   m_pwrite_o,
  output logic [DataWidth-1:0]   m_pwdata_o,
  output logic [DataWidth/8-1:0] m_pstrb_o,
  input  logic                   m_pready_i,
  input  logic [DataWidth-1:0]   m_prdata_i,
  input  logic                   m_pslverr_i
);

  logic                 access, penable_q, done_q, err_q;
  logic [DataWidth-1:0] rdata_q;

  assign access = s_psel_i && s_penable_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      penable_q <= 1'b0;
      done_q    <= 1'b0;
      err_q     <= 1'b0;
      rdata_q   <= '0;
    end else if (!access) begin
      penable_q <= 1'b0;
      done_q    <= 1'b0;
    end else if (!done_q) begin
      penable_q <= 1'b1;                    // setup cycle done
      if (penable_q && m_pready_i) begin
        penable_q <= 1'b0;
        done_q    <= 1'b1;
        rdata_q   <= m_prdata_i;
        err_q     <= m_pslverr_i;
      end
    end
  end

  // address, data and control are stable: the slow side holds them
  assign m_paddr_o   = s_paddr_i;
  assign m_pprot_o   = s_pprot_i;
  assign m_pwrite_o  = s_pwrite_i;
  assign m_pwdata_o  = s_pwdata_i;
  assign m_pstrb_o   = s_pstrb_i;
  assign m_psel_o    = access && !done_q;
  assign m_penable_o = penable_q;

  assign s_pready_o  = done_q;
  assign s_prdata_o  = rdata_q;
  assign s_pslverr_o = err_q;
endmodule
