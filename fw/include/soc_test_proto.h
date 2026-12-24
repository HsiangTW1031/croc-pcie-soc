// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_test_proto.h -- the hand-shake between the firmware on CVE2 and the
// Root Complex model of the SoC testbench (blocks/soc_top/dv/uvm/soc_proto_pkg.sv
// holds the same values: keep the two in step).
//
// The firmware writes step codes to a mailbox in host memory, through the
// outbound window; the RC model polls its host memory model for them. The RC
// answers through BAR0, that is in SRAM (PCIE_IB_SRAM_BASE).
#pragma once

// ---- host (PCIe) addresses ----
#define HOST_BASE          0x80000000u          // window 0: AXI 0x4000_0000, 64 KB
#define HOST_WIN0_SIZE     0x00010000u
#define HOST_HI_BASE       0x0000000123450000ull // window 1: AXI 0x4001_0000, 4 KB, 64-bit address
#define HOST_WIN1_SIZE     0x00001000u

#define HOST_MBOX          (HOST_BASE + 0x0000u) // step code
#define HOST_MBOX_ARG      (HOST_BASE + 0x0004u) // argument / failure detail
#define HOST_OB_WR_AREA    (HOST_BASE + 0x0100u) // firmware writes (64 words + sub-word)
#define HOST_OB_WR_WORDS   64
#define HOST_OB_RD_AREA    (HOST_BASE + 0x1000u) // untouched: background pattern
#define HOST_OB_RD_WORDS   32
#define HOST_COPY_AREA     (HOST_BASE + 0x2000u) // copy of the inbound block
#define HOST_HI_WORDS      16                    // written / read through window 1

#define HOST_SEED          0xA5A50000u           // pcie_mem_model seed of the host memory

// Background pattern of the RC host memory (pcie_mem_model::init_val)
static inline uint32_t host_init_val(uint64_t byte_addr) {
    uint64_t dw = byte_addr >> 2;
    uint32_t swp = (uint32_t)(((dw & 0xFFFFu) << 16) | ((dw >> 16) & 0xFFFFu));
    return HOST_SEED ^ swp ^ (uint32_t)(dw >> 16);
}

// ---- BAR0 (= SRAM at PCIE_IB_SRAM_BASE) layout used by the RC ----
#define BAR0_DATA_OFF      0x000u                // RC block, BAR0_DATA_WORDS words
#define BAR0_DATA_WORDS    256
#define BAR0_SUM_OFF       0xFF8u                // sum of the block
#define BAR0_MAGIC_OFF     0xFFCu                // RC writes BAR0_MAGIC last
#define BAR0_MAGIC         0x600DF00Du
#define BAR0_ERR_OFF       0x010u                // offset the RC uses in the error step

// ---- mailbox step codes (firmware -> RC) ----
#define STEP_IB_READY      0x00000001u   // firmware set up, RC may write BAR0
#define STEP_COPY_DONE     0x00000002u   // BAR0 block copied to HOST_COPY_AREA
#define STEP_IB_ERR_READY  0x00000003u   // IB_BASE points at an error target: RC sends
                                         //   MWr(s) and one MRd to BAR0_ERR_OFF
#define STEP_IB_RESTORED   0x00000004u   // IB_BASE restored
#define STEP_PASS          0x00000005u   // firmware checks passed (main returns 0)
#define STEP_FAIL          0xFA110000u   // | check number; MBOX_ARG holds a detail

#define IB_ERR_TARGET      0x08000000u   // Croc periph decoder default: error subordinate
#define IB_ERR_RDATA_VALUE 0xDEADBEEFu   // data of an inbound read that failed
