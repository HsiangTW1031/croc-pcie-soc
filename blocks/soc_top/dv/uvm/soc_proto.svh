// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_proto.svh -- the firmware / Root Complex hand-shake. Same values as
// fw/include/soc_test_proto.h: keep the two in step.

localparam bit [63:0] HOST_BASE        = 64'h0000_0000_8000_0000;  // ATU window 0 (64 KB)
localparam int        HOST_WIN0_SIZE   = 'h1_0000;
localparam bit [63:0] HOST_HI_BASE     = 64'h0000_0001_2345_0000;  // ATU window 1 (4 KB)
localparam int        HOST_WIN1_SIZE   = 'h1000;

localparam bit [63:0] HOST_MBOX        = HOST_BASE + 'h0000;
localparam bit [63:0] HOST_MBOX_ARG    = HOST_BASE + 'h0004;
localparam bit [63:0] HOST_OB_WR_AREA  = HOST_BASE + 'h0100;
localparam int        HOST_OB_WR_WORDS = 64;
localparam bit [63:0] HOST_COPY_AREA   = HOST_BASE + 'h2000;
localparam bit [31:0] HOST_SEED        = 32'hA5A5_0000;

localparam int        BAR0_DATA_OFF    = 'h000;
localparam int        BAR0_DATA_WORDS  = 256;
localparam int        BAR0_SUM_OFF     = 'hFF8;
localparam int        BAR0_MAGIC_OFF   = 'hFFC;
localparam bit [31:0] BAR0_MAGIC       = 32'h600D_F00D;
localparam int        BAR0_ERR_OFF     = 'h010;

localparam bit [31:0] STEP_IB_READY     = 32'h0000_0001;
localparam bit [31:0] STEP_COPY_DONE    = 32'h0000_0002;
localparam bit [31:0] STEP_IB_ERR_READY = 32'h0000_0003;
localparam bit [31:0] STEP_IB_RESTORED  = 32'h0000_0004;
localparam bit [31:0] STEP_PASS         = 32'h0000_0005;
localparam bit [31:0] STEP_FAIL         = 32'hFA11_0000;   // | check number

localparam bit [31:0] IB_ERR_TARGET      = 32'h0800_0000;
localparam bit [31:0] IB_ERR_RDATA_VALUE = 32'hDEAD_BEEF;
localparam bit [31:0] PCIE_IB_SRAM_BASE  = 32'h1000_1000;

// pcie_dma_test.c
localparam int        DMA_JOB_OP       = 'hFC0;     // then SRC, DST, LEN, ARG
localparam int        DMA_JOB_SEQ      = 'hFFC;
localparam int        DMA_RES_CODE     = 'hF80;     // then INT, BYTES, PCIE_INT, IRQS, CPU
localparam int        DMA_RES_SEQ      = 'hF9C;
localparam bit [63:0] HOST_CPU_AREA    = HOST_BASE + 'h1800;
localparam int        HOST_CPU_WORDS   = 64;
localparam bit [63:0] HOST_DMA_FLAG    = HOST_BASE + 'h0010;
localparam bit [31:0] DMA_OP_DMA       = 1;
localparam bit [31:0] DMA_OP_ABORT     = 2;
localparam bit [31:0] DMA_OP_CPU_COPY  = 3;
localparam bit [31:0] DMA_OP_READ_BACK = 4;
localparam bit [31:0] DMA_OP_END       = 5;
localparam bit [31:0] DMA_ARG_POLL     = 1;
localparam bit [31:0] DMA_ARG_NO_FLAG  = 2;
localparam bit [31:0] DMA_ARG_CPU      = 4;
localparam bit [31:0] DMA_ARG_CPU_FAULT = 8;
localparam bit [31:0] DMA_OP_LINK_DOWN = 6;
localparam bit [31:0] STEP_DMA_READY   = 32'h0000_0011;
