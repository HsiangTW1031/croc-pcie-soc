// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_dma_test.c -- SoC test of the DMA engine. After the bring-up the firmware
// does the jobs that the Root Complex model writes to BAR0 (fw/include/soc_test_proto.h):
// DMA transfers with interrupt or polling, transfers that must fail, ABORT, and a
// copy loop of the CPU for comparison. The RC model checks the host memory.
// main() returns 0, or the number of the first failed check.
#include <stdint.h>
#include "util.h"
#include "uart.h"
#include "print.h"
#include "pcie_ep.h"
#include "pcie_dma.h"
#include "soc_test_proto.h"

#define OB_WIN0_AXI  PCIE_OB_BASE
#define OB_WIN1_AXI  (PCIE_OB_BASE + HOST_WIN0_SIZE)
#define OB_UNMAPPED  0x48000000u
#define POLL_MAX     2000000u

static inline volatile uint32_t *host32(uint32_t a) {
    return (volatile uint32_t *)(OB_WIN0_AXI + (a - HOST_BASE));
}
static inline volatile uint32_t *bar0_32(uint32_t off) {
    return (volatile uint32_t *)(PCIE_IB_SRAM_BASE + off);
}

static volatile uint32_t irqs, irq_int, bad_trap;
static uint32_t first_fail;

void croc_exception_handler(uint32_t cause) {
    uint32_t mepc;
    bad_trap = cause;
    asm volatile("csrr %0, mepc" : "=r"(mepc));
    asm volatile("csrw mepc, %0" ::"r"(mepc + 4));
}

void croc_interrupt_handler(uint32_t cause) {
    if (cause == IRQ_DMA) {
        uint32_t s = dma_rd(DMA_INT_STATUS);
        dma_wr(DMA_INT_STATUS, s);
        irq_int |= s;
        irqs++;
    }
}

static void check(uint32_t n, int ok, uint32_t detail) {
    if (!ok && first_fail == 0) {
        first_fail = n;
        *host32(HOST_MBOX_ARG) = detail;
        *host32(HOST_MBOX) = STEP_FAIL | n;
        printf("FAIL %x %x\n", n, detail);
    }
}

// the loop a driver without a DMA engine would use
static void cpu_copy(uint32_t src, uint32_t dst, uint32_t len) {
    volatile uint32_t *s = (volatile uint32_t *)src, *d = (volatile uint32_t *)dst;
    volatile uint32_t *e = s + len / 4;
    while (s < e) {
        uint32_t a = s[0], b = s[1], c = s[2], f = s[3];
        d[0] = a; d[1] = b; d[2] = c; d[3] = f;
        s += 4; d += 4;
    }
}

// Stores, and now and then a load, at the host while the DMA writes there too.
// At least 16 stores; returns how many.
static uint32_t cpu_beside(uint32_t seq, uint32_t arg) {
    volatile uint32_t *h = host32(HOST_CPU_AREA);
    uint32_t k = 0;
    while (k < 16 || (k < 5000 && (dma_rd(DMA_STATUS) & DMA_STATUS_BUSY))) {
        h[k % HOST_CPU_WORDS]       = (seq << 16) | k;
        h[(k + 1) % HOST_CPU_WORDS] = (seq << 16) | (k + 1);
        h[(k + 2) % HOST_CPU_WORDS] = (seq << 16) | (k + 2);
        h[(k + 3) % HOST_CPU_WORDS] = (seq << 16) | (k + 3);
        if (k == 4) {
            if (arg & DMA_ARG_CPU_FAULT) {
                *(volatile uint32_t *)OB_UNMAPPED = 0;
                check(0x50, bad_trap == MCAUSE_STORE_ACCESS_FAULT, bad_trap);
                bad_trap = 0;
            }
            uint32_t v = h[(k + 1) % HOST_CPU_WORDS];
            check(0x51, v == ((seq << 16) | (k + 1)), v);
        }
        k += 4;
    }
    return k;
}

// The link goes down in the middle of a transfer and stays down.
static void link_down(uint32_t src, uint32_t dst, uint32_t len) {
    uint32_t polls = 0;
    dma_wr(DMA_INT_ENABLE, DMA_INT_DONE | DMA_INT_ERR);
    for (int i = 0; i < 2 && first_fail == 0; i++) {     // the second starts without a link
        irqs = irq_int = 0;
        dma_start(src, dst, len);
        while (irqs == 0 && polls < POLL_MAX) polls++;
        if (irqs != 1 || irq_int != DMA_INT_ERR) first_fail = 0x60 + i;
        else if (dma_rd(DMA_STATUS) != (DMA_ERR_WRITE << 4)) first_fail = 0x62 + i;
        else if (dma_rd(DMA_BYTES_DONE) >= (i ? 1 : len)) first_fail = 0x64 + i;
        else if (!(pcie_rd(PCIE_INT_STATUS) & PCIE_INT_LINK_DOWN)) first_fail = 0x66 + i;
    }
    bad_trap = 0;
    *host32(HOST_MBOX) = 0;
    if (first_fail == 0 && bad_trap != MCAUSE_STORE_ACCESS_FAULT) first_fail = 0x68;
}

int main(void) {
    first_fail = 0;
    irqs = irq_int = bad_trap = 0;
    uart_init();
    printf("pcie_dma_test\n");

    check(0x10, dma_rd(DMA_ID) == DMA_ID_VALUE, dma_rd(DMA_ID));
    check(0x11, dma_rd(DMA_VERSION) == DMA_VERSION_VALUE, dma_rd(DMA_VERSION));
    check(0x12, pcie_rd(PCIE_ID) == PCIE_ID_VALUE, pcie_rd(PCIE_ID));  // paddr[12]: two blocks
    check(0x13, pcie_wait_enabled(POLL_MAX) == 0, pcie_rd(PCIE_STATUS));
    if (first_fail) return first_fail;

    pcie_atu_set(0, OB_WIN0_AXI, HOST_WIN0_SIZE, HOST_BASE);
    pcie_atu_set(1, OB_WIN1_AXI, HOST_WIN1_SIZE, HOST_HI_BASE);
    pcie_init(PCIE_IB_SRAM_BASE, 0, 0);
    // an offset without a register: bus error, and nothing else
    (void)*(volatile uint32_t *)(DMA_REGS_BASE + 0x40);
    check(0x14, bad_trap == MCAUSE_LOAD_ACCESS_FAULT, bad_trap);
    bad_trap = 0;
    dma_wr(DMA_INT_STATUS, DMA_INT_DONE | DMA_INT_ERR);
    set_interrupt_enable(1, IRQ_DMA);
    set_global_irq_enable(1);
    *bar0_32(DMA_JOB_SEQ) = 0;
    *bar0_32(DMA_RES_SEQ) = 0;
    *host32(HOST_MBOX) = STEP_DMA_READY;

    for (uint32_t seq = 1; first_fail == 0; seq++) {
        while (*bar0_32(DMA_JOB_SEQ) != seq) ;
        uint32_t op = *bar0_32(DMA_JOB_OP), src = *bar0_32(DMA_JOB_SRC);
        uint32_t dst = *bar0_32(DMA_JOB_DST), len = *bar0_32(DMA_JOB_LEN);
        uint32_t arg = *bar0_32(DMA_JOB_ARG);
        uint32_t code = 0, bytes = 0, polls = 0, beside = 0;
        if (op == DMA_OP_END) break;
        if (op == DMA_OP_LINK_DOWN) {
            link_down(src, dst, len);
            set_global_irq_enable(0);
            return first_fail;                     // the host cannot be told
        }
        irqs = irq_int = 0;

        if (op == DMA_OP_CPU_COPY) {
            cpu_copy(src, dst, len);
            bytes = len;
        } else {
            dma_wr(DMA_INT_ENABLE, (arg & DMA_ARG_POLL) ? 0 : (DMA_INT_DONE | DMA_INT_ERR));
            dma_start(src, dst, len);
            if (op == DMA_OP_ABORT) {
                for (uint32_t i = 0; i < (arg >> 16); i++) asm volatile("nop");
                dma_wr(DMA_CTRL, DMA_CTRL_ABORT);
            }
            if (arg & DMA_ARG_CPU) beside = cpu_beside(seq, arg);
            if (arg & DMA_ARG_POLL) {
                while ((dma_rd(DMA_STATUS) & DMA_STATUS_BUSY) && polls < POLL_MAX) polls++;
                irq_int = dma_rd(DMA_INT_STATUS);
                dma_wr(DMA_INT_STATUS, irq_int);
            } else {
                while (irqs == 0 && polls < POLL_MAX) polls++;
            }
            check(0x20, polls < POLL_MAX, dma_rd(DMA_STATUS));
            uint32_t st = dma_rd(DMA_STATUS);
            check(0x21, (st & DMA_STATUS_BUSY) == 0, st);
            check(0x22, dma_rd(DMA_INT_STATUS) == 0, dma_rd(DMA_INT_STATUS));
            code  = DMA_STATUS_CODE(st);
            bytes = dma_rd(DMA_BYTES_DONE);
            if (op == DMA_OP_READ_BACK && code == 0)
                for (uint32_t i = 0; i < len; i += 4) {
                    uint32_t h = *(volatile uint32_t *)(dst + i);
                    check(0x30, h == *(volatile uint32_t *)(src + i), src + i);
                }
        }
        check(0x40, bad_trap == 0, bad_trap);

        uint32_t pint = pcie_rd(PCIE_INT_STATUS);
        pcie_clear_errors();
        *bar0_32(DMA_RES_CODE)     = code;
        *bar0_32(DMA_RES_INT)      = irq_int;
        *bar0_32(DMA_RES_BYTES)    = bytes;
        *bar0_32(DMA_RES_PCIE_INT) = pint;
        *bar0_32(DMA_RES_IRQS)     = irqs;
        *bar0_32(DMA_RES_CPU)      = beside;
        *bar0_32(DMA_RES_SEQ)      = seq;
        if (!(arg & DMA_ARG_NO_FLAG)) *host32(HOST_DMA_FLAG) = seq;
    }

    set_global_irq_enable(0);
    if (first_fail == 0) *host32(HOST_MBOX) = STEP_PASS;
    printf("pcie_dma_test %s\n", first_fail ? "FAIL" : "PASS");
    uart_write_flush();
    return first_fail;
}
