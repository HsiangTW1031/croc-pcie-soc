// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_dma_regs -- APB4 registers of pcie_dma.
//
// No wait states. pslverr, and no effect, for: an offset without a register,
// a write to a read-only register, a write to SRC, DST, LEN or a START while a
// transfer runs. Byte strobes work on the RW registers; the W1S and W1C bits
// are all in byte 0 and need its strobe.
module pcie_dma_regs
  import pcie_dma_pkg::*;
(
  input  logic        clk_i,
  input  logic        rst_ni,

  // APB4 subordinate
  input  logic [11:0] paddr_i,
  input  logic        psel_i,
  input  logic        penable_i,
  input  logic        pwrite_i,
  input  logic [31:0] pwdata_i,
  input  logic [3:0]  pstrb_i,
  output logic        pready_o,
  output logic [31:0] prdata_o,
  output logic        pslverr_o,

  // Engine
  output logic        start_o,       // pulse
  output logic        abort_o,       // pulse, only while busy
  output logic [31:0] src_o,
  output logic [31:0] dst_o,
  output logic [31:0] len_o,
  input  logic        busy_i,
  input  logic        end_i,         // pulse: the transfer is over
  input  err_code_e   err_code_i,    // its result, stays until the next start
  input  logic [31:0] bytes_done_i,

  output logic        irq_o
);

  // word address: the debug module puts the byte offset of a narrow access in
  // paddr[1:0] as well as in the strobes
  logic [11:0] a;
  assign a = {paddr_i[11:2], 2'b00};

  logic        access, wr;
  logic [31:0] wmask;
  logic [1:0]  int_status_q, int_enable_q, w1c;
  logic [31:0] src_q, dst_q, len_q;

  assign access = psel_i && penable_i;
  assign wr     = access && pwrite_i && !pslverr_o;
  for (genvar b = 0; b < 4; b++) begin : gen_wmask
    assign wmask[8*b +: 8] = {8{pstrb_i[b]}};
  end

  assign pready_o = 1'b1;

  always_comb begin
    prdata_o  = '0;
    pslverr_o = 1'b0;
    case (a)
      RegId:        begin prdata_o = DmaIdValue;                              pslverr_o = pwrite_i; end
      RegVersion:   begin prdata_o = DmaVersionValue;                         pslverr_o = pwrite_i; end
      RegCtrl:      pslverr_o = pwrite_i && pstrb_i[0] && pwdata_i[0] && busy_i;
      RegStatus:    begin prdata_o = {25'd0, err_code_i, 3'd0, busy_i};       pslverr_o = pwrite_i; end
      RegIntStatus: prdata_o = {30'd0, int_status_q};
      RegIntEnable: prdata_o = {30'd0, int_enable_q};
      RegSrc:       begin prdata_o = src_q; pslverr_o = pwrite_i && busy_i; end
      RegDst:       begin prdata_o = dst_q; pslverr_o = pwrite_i && busy_i; end
      RegLen:       begin prdata_o = len_q; pslverr_o = pwrite_i && busy_i; end
      RegBytesDone: begin prdata_o = bytes_done_i;                            pslverr_o = pwrite_i; end
      default:      pslverr_o = 1'b1;
    endcase
    if (!access) begin
      prdata_o  = '0;
      pslverr_o = 1'b0;
    end
  end

  assign start_o = wr && (a == RegCtrl) && pstrb_i[0] && pwdata_i[0];
  assign abort_o = wr && (a == RegCtrl) && pstrb_i[0] && pwdata_i[1] && busy_i;
  assign w1c     = (wr && (a == RegIntStatus) && pstrb_i[0]) ? pwdata_i[1:0] : 2'b00;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      int_status_q <= '0;
      int_enable_q <= '0;
      src_q        <= '0;
      dst_q        <= '0;
      len_q        <= '0;
    end else begin
      // A new transfer starts with both bits clear, so that software that
      // polls them cannot take the result of the one before for its own.
      // The end of a transfer wins over a clear in the same cycle.
      if (start_o)    int_status_q <= '0;
      else if (end_i) int_status_q <= (int_status_q & ~w1c) | {err_code_i != ErrNone, err_code_i == ErrNone};
      else            int_status_q <= int_status_q & ~w1c;
      if (wr) begin
        case (a)
          RegIntEnable: int_enable_q <= (int_enable_q & ~wmask[1:0]) | (pwdata_i[1:0] & wmask[1:0]);
          RegSrc:       src_q        <= (src_q & ~wmask) | (pwdata_i & wmask);
          RegDst:       dst_q        <= (dst_q & ~wmask) | (pwdata_i & wmask);
          RegLen:       len_q        <= (len_q & ~wmask) | (pwdata_i & wmask);
          default: ;
        endcase
      end
    end
  end

  assign src_o = src_q;
  assign dst_o = dst_q;
  assign len_o = len_q;

  logic unused;
  assign unused = ^paddr_i[1:0];

  assign irq_o = |(int_status_q & int_enable_q);

endmodule
