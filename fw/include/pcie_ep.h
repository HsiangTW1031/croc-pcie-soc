// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_ep.h -- driver for the PCIe endpoint (pcie_tl_axi_top) of croc_pcie_soc.
// Register map: blocks/pcie_ep/rtl/axi/pcie_axi_pkg.sv and pcie_axi_regs.sv.
// SoC map: blocks/soc_top/rtl/pcie_soc_pkg.sv.
#pragma once

#include <stdint.h>

// ---- SoC address map ----
#define PCIE_REGS_BASE      0x20000000u   // APB4 registers (4 KB)
#define PCIE_OB_BASE        0x40000000u   // outbound window (256 MB, through the ATU)
#define PCIE_OB_END         0x50000000u
#define PCIE_IB_SRAM_BASE   0x10001000u   // BAR0 (4 KB) lands here: SRAM banks 2 and 3
#define PCIE_IB_SIZE        0x1000u

// ---- register offsets ----
#define PCIE_ID             0x000
#define PCIE_VERSION        0x004
#define PCIE_CTRL           0x008
#define PCIE_STATUS         0x00C
#define PCIE_INT_STATUS     0x010
#define PCIE_INT_ENABLE     0x014
#define PCIE_OB_ERR_ADDR    0x018
#define PCIE_OB_ERR_INFO    0x01C
#define PCIE_IB_ERR_ADDR    0x020
#define PCIE_IB_ERR_INFO    0x024
#define PCIE_IB_BASE        0x028
#define PCIE_IB_ERR_RDATA   0x02C
#define PCIE_IB_AXI_ATTR    0x030
#define PCIE_CNT_OB_WR_BURST 0x040
#define PCIE_CNT_OB_MWR     0x044
#define PCIE_CNT_OB_RD_BURST 0x048
#define PCIE_CNT_OB_MRD     0x04C
#define PCIE_CNT_OB_CPL     0x050
#define PCIE_CNT_IB_WR      0x054
#define PCIE_CNT_IB_RD      0x058
#define PCIE_CNT_ERR        0x05C
#define PCIE_ATU(n)         (0x100 + 0x20 * (n))
#define PCIE_ATU_CTRL       0x00
#define PCIE_ATU_AXI_BASE   0x04
#define PCIE_ATU_AXI_LIMIT  0x08
#define PCIE_ATU_PCIE_LO    0x0C
#define PCIE_ATU_PCIE_HI    0x10

#define PCIE_ID_VALUE       0x50434158u   // "PCAX"
#define PCIE_VERSION_VALUE  0x00020000u
#define PCIE_ATU_NUM        2             // croc_pcie_user_domain: PcieAtuNum

// CTRL
#define PCIE_CTRL_OB_EN     (1u << 0)
#define PCIE_CTRL_IB_EN     (1u << 1)
#define PCIE_CTRL_MRRS(c)   (((uint32_t)(c) & 7u) << 8)    // 128 << c bytes
#define PCIE_CTRL_CNT_CLR   (1u << 31)

// STATUS
#define PCIE_STATUS_LINK_UP (1u << 0)
#define PCIE_STATUS_MEM_EN  (1u << 1)
#define PCIE_STATUS_BME     (1u << 2)
#define PCIE_STATUS_MPS(s)  (((s) >> 4) & 7u)
#define PCIE_STATUS_OB_IDLE (1u << 8)
#define PCIE_STATUS_IB_IDLE (1u << 9)
#define PCIE_STATUS_CPL_ID(s) ((s) >> 16)

// INT_STATUS / INT_ENABLE bits
#define PCIE_INT_LINK_DOWN       (1u << 0)
#define PCIE_INT_LINK_UP         (1u << 1)
#define PCIE_INT_OB_UNSUP        (1u << 2)
#define PCIE_INT_OB_WR_ATU_MISS  (1u << 3)
#define PCIE_INT_OB_RD_ATU_MISS  (1u << 4)
#define PCIE_INT_OB_WR_NOT_READY (1u << 5)
#define PCIE_INT_OB_RD_NOT_READY (1u << 6)
#define PCIE_INT_OB_RD_UR        (1u << 7)
#define PCIE_INT_OB_RD_CA        (1u << 8)
#define PCIE_INT_OB_RD_POISON    (1u << 9)
#define PCIE_INT_OB_RD_CTO       (1u << 10)
#define PCIE_INT_OB_RD_LINK_ABORT (1u << 11)
#define PCIE_INT_OB_RD_CPL_ERR   (1u << 12)
#define PCIE_INT_IB_WR_ERR       (1u << 13)
#define PCIE_INT_IB_RD_ERR       (1u << 14)
#define PCIE_INT_ALL             0x003FFFFFu

// OB_ERR_INFO / IB_ERR_INFO
#define PCIE_ERR_INFO_VALID      (1u << 0)
#define PCIE_ERR_INFO_WRITE      (1u << 1)
#define PCIE_OB_ERR_CODE(i)      (((i) >> 4) & 0xFu)

// CPU interrupt of the endpoint: interrupts_o[0] of the user domain is
// CVE2 irq_fast_i[4], mcause 16 + 4 (Croc config.h: IRQ_IDMA = 19 is the last
// internal one).
#define IRQ_PCIE            20

// mcause of the exceptions an outbound error ends in
#define MCAUSE_LOAD_ACCESS_FAULT  5
#define MCAUSE_STORE_ACCESS_FAULT 7

static inline uint32_t pcie_rd(uint32_t off) {
    return *(volatile uint32_t *)(PCIE_REGS_BASE + off);
}
static inline void pcie_wr(uint32_t off, uint32_t v) {
    *(volatile uint32_t *)(PCIE_REGS_BASE + off) = v;
}

// Outbound window n: AXI [axi_base, axi_base + size) -> PCIe pcie_base.
// size is a multiple of 4 KB; addresses 4 KB aligned.
void pcie_atu_set(int n, uint32_t axi_base, uint32_t size, uint64_t pcie_base);
void pcie_atu_disable(int n);

// Wait until the link is up and the host enabled the function (Memory Space
// and Bus Master). Returns 0, or -1 after max_polls reads.
int pcie_wait_enabled(uint32_t max_polls);

// Bring-up in the order of the bridge spec: windows (already set by the
// caller), IB_BASE, attributes, MRRS, interrupts, then OB_EN / IB_EN.
void pcie_init(uint32_t ib_base, uint32_t mrrs_code, uint32_t int_enable);

// Clear the error records and INT_STATUS.
void pcie_clear_errors(void);
