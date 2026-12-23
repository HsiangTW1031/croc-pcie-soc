// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_ep.c -- driver for the PCIe endpoint of croc_pcie_soc (see pcie_ep.h).
#include "pcie_ep.h"

void pcie_atu_set(int n, uint32_t axi_base, uint32_t size, uint64_t pcie_base) {
    uint32_t w = PCIE_ATU(n);
    pcie_wr(w + PCIE_ATU_CTRL, 0);                      // off while it changes
    pcie_wr(w + PCIE_ATU_AXI_BASE, axi_base);
    pcie_wr(w + PCIE_ATU_AXI_LIMIT, axi_base + size - 1);
    pcie_wr(w + PCIE_ATU_PCIE_LO, (uint32_t)pcie_base);
    pcie_wr(w + PCIE_ATU_PCIE_HI, (uint32_t)(pcie_base >> 32));
    pcie_wr(w + PCIE_ATU_CTRL, 1);
}

void pcie_atu_disable(int n) {
    pcie_wr(PCIE_ATU(n) + PCIE_ATU_CTRL, 0);
}

int pcie_wait_enabled(uint32_t max_polls) {
    const uint32_t need = PCIE_STATUS_LINK_UP | PCIE_STATUS_MEM_EN | PCIE_STATUS_BME;
    for (uint32_t i = 0; i < max_polls; i++)
        if ((pcie_rd(PCIE_STATUS) & need) == need) return 0;
    return -1;
}

void pcie_clear_errors(void) {
    pcie_wr(PCIE_OB_ERR_INFO, PCIE_ERR_INFO_VALID);
    pcie_wr(PCIE_IB_ERR_INFO, PCIE_ERR_INFO_VALID);
    pcie_wr(PCIE_INT_STATUS, PCIE_INT_ALL);
}

void pcie_init(uint32_t ib_base, uint32_t mrrs_code, uint32_t int_enable) {
    pcie_wr(PCIE_IB_BASE, ib_base);
    pcie_wr(PCIE_IB_AXI_ATTR, 0x2);                     // prot: non-secure data, cache: 0
    pcie_wr(PCIE_CTRL, PCIE_CTRL_MRRS(mrrs_code));
    pcie_clear_errors();
    pcie_wr(PCIE_INT_ENABLE, int_enable);
    pcie_wr(PCIE_CTRL, PCIE_CTRL_MRRS(mrrs_code) | PCIE_CTRL_OB_EN | PCIE_CTRL_IB_EN);
}
