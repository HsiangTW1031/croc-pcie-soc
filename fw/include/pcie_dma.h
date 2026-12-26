// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_dma.h -- driver for the DMA engine (blocks/pcie_dma): SRAM -> PCIe host.
#pragma once

#include <stdint.h>

#define DMA_REGS_BASE       0x20001000u

#define DMA_ID              0x00
#define DMA_VERSION         0x04
#define DMA_CTRL            0x08
#define DMA_STATUS          0x0C
#define DMA_INT_STATUS      0x10
#define DMA_INT_ENABLE      0x14
#define DMA_SRC             0x18
#define DMA_DST             0x1C
#define DMA_LEN             0x20
#define DMA_BYTES_DONE      0x24

#define DMA_ID_VALUE        0x50444D41u   // "PDMA"
#define DMA_VERSION_VALUE   0x00010000u

#define DMA_CTRL_START      (1u << 0)
#define DMA_CTRL_ABORT      (1u << 1)
#define DMA_STATUS_BUSY     (1u << 0)
#define DMA_STATUS_CODE(s)  (((s) >> 4) & 7u)
#define DMA_INT_DONE        (1u << 0)
#define DMA_INT_ERR         (1u << 1)

#define DMA_ERR_NONE        0u
#define DMA_ERR_CFG         1u
#define DMA_ERR_READ        2u
#define DMA_ERR_WRITE       3u
#define DMA_ERR_ABORT       4u

// interrupts_o[1] of the user domain: CVE2 irq_fast_i[5], mcause 16 + 5
#define IRQ_DMA             21

static inline uint32_t dma_rd(uint32_t off) {
    return *(volatile uint32_t *)(DMA_REGS_BASE + off);
}
static inline void dma_wr(uint32_t off, uint32_t v) {
    *(volatile uint32_t *)(DMA_REGS_BASE + off) = v;
}

// src in SRAM, dst in the outbound window (PCIE_OB_BASE, through the ATU), len in
// bytes; all multiples of 4. Not while a transfer runs.
static inline void dma_start(uint32_t src, uint32_t dst, uint32_t len) {
    dma_wr(DMA_SRC, src);
    dma_wr(DMA_DST, dst);
    dma_wr(DMA_LEN, len);
    dma_wr(DMA_CTRL, DMA_CTRL_START);
}
