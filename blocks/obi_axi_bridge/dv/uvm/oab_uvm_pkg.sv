// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// oab_uvm_pkg -- UVM environment of the OBI <-> AXI4 bridges.
package oab_uvm_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  `include "oab_common.sv"
  `include "oab_obi_agent.sv"
  `include "oab_axi_agent.sv"
  `include "oab_scoreboard.sv"
  `include "oab_apb_agent.sv"
  `include "oab_coverage.sv"
  `include "oab_env.sv"
  `include "oab_seq.sv"
  `include "oab_test.sv"
endpackage
