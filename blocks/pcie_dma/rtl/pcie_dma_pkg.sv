// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_dma_pkg -- register map and codes of pcie_dma.
// Bit fields and behaviour: blocks/pcie_dma/README.md.
package pcie_dma_pkg;

  localparam logic [31:0] DmaIdValue      = 32'h5044_4D41;  // "PDMA"
  localparam logic [31:0] DmaVersionValue = 32'h0001_0000;

  // Register offsets
  localparam logic [11:0] RegId        = 12'h000;  // RO
  localparam logic [11:0] RegVersion   = 12'h004;  // RO
  localparam logic [11:0] RegCtrl      = 12'h008;  // W1S [0] START [1] ABORT, reads 0
  localparam logic [11:0] RegStatus    = 12'h00C;  // RO  [0] BUSY [6:4] ERR_CODE
  localparam logic [11:0] RegIntStatus = 12'h010;  // W1C [0] DONE [1] ERR
  localparam logic [11:0] RegIntEnable = 12'h014;  // RW  same bits
  localparam logic [11:0] RegSrc       = 12'h018;  // RW  source, SoC address
  localparam logic [11:0] RegDst       = 12'h01C;  // RW  destination, AXI address
  localparam logic [11:0] RegLen       = 12'h020;  // RW  bytes
  localparam logic [11:0] RegBytesDone = 12'h024;  // RO  bytes confirmed

  // STATUS.ERR_CODE
  typedef enum logic [2:0] {
    ErrNone  = 3'd0,
    ErrCfg   = 3'd1,   // SRC / DST / LEN not allowed, nothing was moved
    ErrRead  = 3'd2,   // OBI error on a read of the source
    ErrWrite = 3'd3,   // AXI error on a write to the destination
    ErrAbort = 3'd4    // stopped by CTRL.ABORT before the end
  } err_code_e;

endpackage
