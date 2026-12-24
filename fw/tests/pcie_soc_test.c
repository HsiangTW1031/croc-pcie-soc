// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_soc_test.c -- SoC test of the PCIe endpoint, run by CVE2 together with
// the Root Complex model of the UVM testbench (fw/include/soc_test_proto.h).
//
//   1  bridge ID / VERSION, wait for the host to enable the function
//   2  outbound: word writes, sub-word writes, read-back (MWr + MRd/CplD)
//   3  outbound: reads of untouched host memory (background pattern)
//   4  outbound: 64-bit PCIe address through window 1 (4DW headers)
//   5  inbound:  RC writes a block to BAR0 (SRAM); firmware checks its sum
//      and copies it to host memory
//   6  outbound error: load outside the windows -> DECERR -> load access
//      fault, plus the OB_RD_ATU_MISS interrupt (IRQ_PCIE)
//   7  inbound error: IB_BASE at an error target; the RC's MWr and MRd end in
//      IB_WR_ERR / IB_RD_ERR interrupts, the read returns IB_ERR_RDATA
//   8  counters
// main() returns 0 when every check passed, else the number of the first
// failed check (the testbench reads it from CORESTATUS).
#include <stdint.h>
#include "util.h"
#include "uart.h"
#include "print.h"
#include "pcie_ep.h"
#include "soc_test_proto.h"

#define OB_WIN0_AXI  PCIE_OB_BASE                    // 0x4000_0000
#define OB_WIN1_AXI  (PCIE_OB_BASE + HOST_WIN0_SIZE) // 0x4001_0000
#define OB_UNMAPPED  0x48000000u                     // inside the region, no window

#define POLL_MAX     200000u

// host address -> CPU address (window 0)
static inline volatile uint32_t *host32(uint32_t host_addr) {
    return (volatile uint32_t *)(OB_WIN0_AXI + (host_addr - HOST_BASE));
}
static inline volatile uint32_t *bar0_32(uint32_t off) {
    return (volatile uint32_t *)(PCIE_IB_SRAM_BASE + off);
}

// ---- trap bookkeeping ----
static volatile uint32_t exc_count, exc_cause, exc_mtval_like;
static volatile uint32_t irq_count, irq_status_seen;

// Exceptions: an outbound access that failed. Skip the faulting instruction
// (RV32I without C: 4 bytes).
void croc_exception_handler(uint32_t cause) {
    uint32_t mepc;
    exc_count++;
    exc_cause = cause;
    asm volatile("csrr %0, mepc" : "=r"(mepc));
    exc_mtval_like = mepc;
    asm volatile("csrw mepc, %0" ::"r"(mepc + 4));
}

void croc_interrupt_handler(uint32_t cause) {
    if (cause == IRQ_PCIE) {
        uint32_t s = pcie_rd(PCIE_INT_STATUS);
        irq_status_seen |= s;
        pcie_wr(PCIE_INT_STATUS, s);          // W1C, level irq drops
        irq_count++;
    }
}

static uint32_t first_fail;

static void check(uint32_t n, int ok, uint32_t detail) {
    if (!ok && first_fail == 0) {
        first_fail = n;
        *host32(HOST_MBOX_ARG) = detail;
        *host32(HOST_MBOX) = STEP_FAIL | n;
        printf("FAIL %x %x\n", n, detail);
    }
}

static void mbox(uint32_t step) {
    if (first_fail == 0) *host32(HOST_MBOX) = step;
}

static int wait_irq(uint32_t bits) {
    for (uint32_t i = 0; i < POLL_MAX; i++)
        if ((irq_status_seen & bits) == bits) return 1;
    return 0;
}

int main(void) {
    // crt0 does not clear .bss and the JTAG loader writes only the image
    first_fail = 0;
    exc_count = exc_cause = exc_mtval_like = 0;
    irq_count = irq_status_seen = 0;

    uart_init();
    printf("pcie_soc_test\n");

    // ---- 1: identification, enumeration by the host ----
    check(0x10, pcie_rd(PCIE_ID) == PCIE_ID_VALUE, pcie_rd(PCIE_ID));
    check(0x11, pcie_rd(PCIE_VERSION) == PCIE_VERSION_VALUE, pcie_rd(PCIE_VERSION));
    check(0x12, pcie_wait_enabled(POLL_MAX) == 0, pcie_rd(PCIE_STATUS));
    if (first_fail) return first_fail;

    pcie_atu_set(0, OB_WIN0_AXI, HOST_WIN0_SIZE, HOST_BASE);
    pcie_atu_set(1, OB_WIN1_AXI, HOST_WIN1_SIZE, HOST_HI_BASE);
    check(0x13, pcie_rd(PCIE_ATU(1) + PCIE_ATU_PCIE_HI) == (uint32_t)(HOST_HI_BASE >> 32), 0);
    pcie_init(PCIE_IB_SRAM_BASE, 0 /* MRRS 128 B */,
              PCIE_INT_OB_RD_ATU_MISS | PCIE_INT_OB_WR_ATU_MISS |
              PCIE_INT_IB_WR_ERR | PCIE_INT_IB_RD_ERR);
    set_interrupt_enable(1, IRQ_PCIE);
    set_global_irq_enable(1);
    printf("enabled, status %x\n", pcie_rd(PCIE_STATUS));

    // ---- 2: outbound writes and read-back ----
    volatile uint32_t *wa = host32(HOST_OB_WR_AREA);
    for (uint32_t i = 0; i < HOST_OB_WR_WORDS; i++) wa[i] = 0xC0DE0000u | (i * 0x0101u);
    for (uint32_t i = 0; i < HOST_OB_WR_WORDS; i++)
        check(0x20, wa[i] == (0xC0DE0000u | (i * 0x0101u)), i);
    // sub-word: bytes into word 0, a half-word into word 1
    volatile uint8_t  *b = (volatile uint8_t *)wa;
    volatile uint16_t *h = (volatile uint16_t *)wa;
    b[1] = 0x5A;
    b[3] = 0xA5;
    h[3] = 0xBEEF;
    check(0x21, wa[0] == ((0xC0DE0000u & 0x00FF00FFu) | 0xA5005A00u), wa[0]);
    check(0x22, wa[1] == (0xBEEF0000u | (0x0101u & 0xFFFFu)), wa[1]);
    check(0x23, b[1] == 0x5A && h[3] == 0xBEEF, 0);

    // ---- 3: reads of untouched host memory ----
    volatile uint32_t *ra = host32(HOST_OB_RD_AREA);
    for (uint32_t i = 0; i < HOST_OB_RD_WORDS; i++) {
        uint32_t exp = host_init_val(HOST_OB_RD_AREA + 4 * i);
        check(0x30, ra[i] == exp, i);
    }

    // ---- 4: 64-bit host address through window 1 ----
    volatile uint32_t *hi = (volatile uint32_t *)OB_WIN1_AXI;
    for (uint32_t i = 0; i < HOST_HI_WORDS; i++) hi[i] = 0x64640000u | i;
    for (uint32_t i = 0; i < HOST_HI_WORDS; i++) check(0x40, hi[i] == (0x64640000u | i), i);
    check(0x41, hi[HOST_HI_WORDS] == host_init_val(HOST_HI_BASE + 4 * HOST_HI_WORDS), 0);
    if (first_fail) return first_fail;

    // ---- 5: inbound block from the RC ----
    *bar0_32(BAR0_MAGIC_OFF) = 0;
    mbox(STEP_IB_READY);
    uint32_t polls = 0;
    while (*bar0_32(BAR0_MAGIC_OFF) != BAR0_MAGIC && polls < POLL_MAX) polls++;
    check(0x50, polls < POLL_MAX, polls);
    if (first_fail) return first_fail;
    // the words sent just before the magic, at once: they must be there already
    uint32_t sum_rc = *bar0_32(BAR0_SUM_OFF);
    uint32_t last   = *bar0_32(BAR0_DATA_OFF + 4 * (BAR0_DATA_WORDS - 1));
    uint32_t sum = 0;
    for (uint32_t i = 0; i < BAR0_DATA_WORDS; i++) sum += *bar0_32(BAR0_DATA_OFF + 4 * i);
    check(0x51, sum == sum_rc, sum);
    check(0x52, last == *bar0_32(BAR0_DATA_OFF + 4 * (BAR0_DATA_WORDS - 1)), last);
    volatile uint32_t *ca = host32(HOST_COPY_AREA);
    for (uint32_t i = 0; i < BAR0_DATA_WORDS; i++) ca[i] = *bar0_32(BAR0_DATA_OFF + 4 * i);
    mbox(STEP_COPY_DONE);
    printf("inbound block ok\n");

    // ---- 6: outbound error: no window -> DECERR -> load access fault ----
    exc_count = 0;
    irq_status_seen = 0;
    uint32_t v = *(volatile uint32_t *)OB_UNMAPPED;
    (void)v;
    check(0x60, exc_count == 1, exc_count);
    check(0x61, exc_cause == MCAUSE_LOAD_ACCESS_FAULT, exc_cause);
    check(0x62, wait_irq(PCIE_INT_OB_RD_ATU_MISS), irq_status_seen);
    check(0x63, pcie_rd(PCIE_OB_ERR_ADDR) == OB_UNMAPPED, pcie_rd(PCIE_OB_ERR_ADDR));
    check(0x64, (pcie_rd(PCIE_OB_ERR_INFO) & (PCIE_ERR_INFO_VALID | PCIE_ERR_INFO_WRITE)) ==
                PCIE_ERR_INFO_VALID, pcie_rd(PCIE_OB_ERR_INFO));
    // and a store: store access fault, OB_WR_ATU_MISS
    exc_count = 0;
    pcie_wr(PCIE_OB_ERR_INFO, PCIE_ERR_INFO_VALID);
    *(volatile uint32_t *)(OB_UNMAPPED + 0x40) = 0x12345678u;
    check(0x65, exc_count == 1 && exc_cause == MCAUSE_STORE_ACCESS_FAULT, exc_cause);
    check(0x66, wait_irq(PCIE_INT_OB_WR_ATU_MISS), irq_status_seen);
    check(0x67, pcie_rd(PCIE_OB_ERR_ADDR) == OB_UNMAPPED + 0x40, pcie_rd(PCIE_OB_ERR_ADDR));
    pcie_clear_errors();

    // ---- 7: inbound errors ----
    irq_status_seen = 0;
    pcie_wr(PCIE_IB_ERR_RDATA, IB_ERR_RDATA_VALUE);
    pcie_wr(PCIE_IB_BASE, IB_ERR_TARGET);
    mbox(STEP_IB_ERR_READY);
    check(0x70, wait_irq(PCIE_INT_IB_WR_ERR | PCIE_INT_IB_RD_ERR), irq_status_seen);
    check(0x71, pcie_rd(PCIE_IB_ERR_ADDR) == IB_ERR_TARGET + BAR0_ERR_OFF, pcie_rd(PCIE_IB_ERR_ADDR));
    pcie_wr(PCIE_IB_BASE, PCIE_IB_SRAM_BASE);
    pcie_clear_errors();
    mbox(STEP_IB_RESTORED);

    // ---- 8: counters ----
    check(0x80, pcie_rd(PCIE_CNT_OB_MWR) >= HOST_OB_WR_WORDS + HOST_HI_WORDS + BAR0_DATA_WORDS,
          pcie_rd(PCIE_CNT_OB_MWR));
    check(0x81, pcie_rd(PCIE_CNT_OB_MRD) >= HOST_OB_WR_WORDS + HOST_OB_RD_WORDS, pcie_rd(PCIE_CNT_OB_MRD));
    check(0x82, pcie_rd(PCIE_CNT_IB_WR) >= BAR0_DATA_WORDS / 32, pcie_rd(PCIE_CNT_IB_WR)); // >= one per TLP
    check(0x83, pcie_rd(PCIE_CNT_ERR) == 2, pcie_rd(PCIE_CNT_ERR));   // the two outbound errors of step 6

    set_global_irq_enable(0);
    mbox(STEP_PASS);
    printf("pcie_soc_test %s\n", first_fail ? "FAIL" : "PASS");
    uart_write_flush();
    return first_fail;
}
