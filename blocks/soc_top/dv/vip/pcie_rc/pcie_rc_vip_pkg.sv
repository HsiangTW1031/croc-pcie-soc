// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// pcie_rc_vip_pkg -- the Root Complex side of the pcie-tl-uvm testbench
// (link agent, TLP item, configuration objects, RC sequences), reused as the
// PCIe partner of the SoC. The included files are unchanged copies, see
// VENDORED_SOURCE.md. Interfaces: if/pcie_link_if.sv (used), if/pcie_req_if.sv
// and if/pcie_tgt_if.sv (only named by the configuration classes).
package pcie_rc_vip_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  `include "common/pcie_tl_types.sv"
  `include "common/pcie_tlp_item.sv"
  `include "common/pcie_tl_cfg.sv"

  `include "link_agent/pcie_link_sequencer.sv"
  `include "link_agent/pcie_link_driver.sv"
  `include "link_agent/pcie_link_monitor.sv"
  `include "link_agent/pcie_link_agent.sv"

  `include "seq/pcie_rc_seqs.sv"
endpackage : pcie_rc_vip_pkg
