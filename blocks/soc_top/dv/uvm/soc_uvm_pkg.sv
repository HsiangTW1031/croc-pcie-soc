// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_uvm_pkg -- UVM environment of croc_pcie_soc.
package soc_uvm_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import pcie_rc_vip_pkg::*;

  `include "soc_proto.svh"
  `include "soc_link_driver.sv"
  `include "soc_env.sv"
  `include "soc_rc_seqs.sv"
  `include "soc_dma_seqs.sv"
  `include "soc_tests.sv"
endpackage : soc_uvm_pkg
