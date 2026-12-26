// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_soc_pkg -- address map and settings of the PCIe user domain.
// It replaces Croc's user_pkg (rtl/soc_platform/croc/rtl/user_pkg.sv) for
// this SoC; docs/memory_map.md is the readable form.
//
//   0x2000_0000 .. 0x2000_0FFF  PCIe bridge registers (APB4, 4 KB)
//   0x2000_1000 .. 0x2000_1FFF  DMA registers (the same APB, 4 KB)
//   0x4000_0000 .. 0x4FFF_FFFF  PCIe outbound window (AXI4 S_AXI; the ATU
//                               windows inside it map to PCIe addresses)
//   rest of 0x2000_0000 .. 0x7FFF_FFFF: error subordinate
//
// Inbound: the PCIe BAR0 (4 KB) lands at IB_BASE, which firmware sets to the
// upper 4 KB of SRAM (PcieIbBase).
`include "obi/typedef.svh"

package pcie_soc_pkg;

  typedef enum bit [1:0] {
    UserError    = 0,
    UserPcieRegs = 1,
    UserPcieOb   = 2
  } user_demux_outputs_e;

  localparam bit [31:0] PcieRegsBase = 32'h2000_0000;
  localparam bit [31:0] PcieRegsEnd  = 32'h2000_2000;   // PCIe 4 KB, DMA 4 KB
  localparam bit [31:0] PcieObBase   = 32'h4000_0000;
  localparam bit [31:0] PcieObEnd    = 32'h5000_0000;
  localparam bit [31:0] PcieIbBase   = 32'h1000_1000;   // SRAM banks 2-3

  localparam croc_pkg::addr_map_rule_t [1:0] UserAddrMap = '{
    '{ idx: UserPcieRegs, start_addr: PcieRegsBase, end_addr: PcieRegsEnd },
    '{ idx: UserPcieOb,   start_addr: PcieObBase,   end_addr: PcieObEnd   }
  };

  localparam int unsigned NumDemuxSbr = $size(UserAddrMap) + 1;

  // External interrupt line of the PCIe bridge (croc_domain: interrupts_i[0],
  // which the core sees as fast interrupt 4, mcause 20).
  localparam int unsigned PcieIrqIdx = 0;
  // The DMA's: interrupts_i[1], fast interrupt 5, mcause 21.
  localparam int unsigned DmaIrqIdx  = 1;

  // What the DMA may read: all of SRAM, nothing else (blocks/pcie_dma).
  localparam bit [31:0] DmaSrcBase = 32'h1000_0000;
  localparam bit [31:0] DmaSrcEnd  = DmaSrcBase +
      32'(croc_pkg::NumSramBanks * croc_pkg::SramBankNumWords * 4);

endpackage
