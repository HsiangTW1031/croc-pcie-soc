// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// dma_uvm_pkg -- UVM environment of pcie_dma and axi4_wr_mux. The OBI and AXI4
// agents are those of the bridges (blocks/obi_axi_bridge/dv/uvm).
package dma_uvm_pkg;
  import uvm_pkg::*;
  import oab_uvm_pkg::*;
  import pcie_dma_pkg::*;
  `include "uvm_macros.svh"

  `include "dma_env.sv"
  `include "dma_test.sv"
endpackage
