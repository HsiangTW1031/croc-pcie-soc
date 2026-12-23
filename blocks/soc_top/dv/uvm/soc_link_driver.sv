// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// soc_link_driver -- the RC link driver of pcie_rc_vip_pkg with its RX
// stream (RC -> SoC) driven straight on the interface signals instead of
// through the clocking block. Installed with a factory override by soc_env;
// the vendored driver stays unchanged.
//
// Why: with Verilator 5.052, a clocking-block drive issued a few delta
// cycles after the clocking event (here: after item_done / get_next_item)
// lands one clock late. The first DW of a TLP that follows another TLP with
// no idle cycle is then overwritten by the second one, and the rx_valid
// edge is lost (seen as a truncated TLP with a payload DW as its header).
// Here every RX drive is a blocking assignment 1 ns after a clocking event,
// and rx_ready is still sampled through the clocking block (#1step), so the
// handshake is the same as before. tx_ready and the credit limits are left
// to the vendored threads (a late tx_ready or UpdateFC is harmless).
class soc_link_driver extends pcie_link_driver;
  `uvm_component_utils(soc_link_driver)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  task run_phase(uvm_phase phase);
    reset_signals();
    @(posedge vif.rst_n);
    repeat (cfg.link_up_delay) @(vif.drv_cb);
    vif.drv_cb.link_up <= 1'b1;
    @(vif.drv_cb);
    fork
      drive_tlps_direct();
      drive_tx_ready();
      return_credits();
    join
  endtask

  protected task drive_tlps_direct();
    pcie_tlp_item t;
    bit [31:0]    dw[$];
    forever begin
      seq_item_port.get_next_item(t);
      @(vif.drv_cb);
      repeat (t.idle_cycles) @(vif.drv_cb);
      wait_for_credits(t);                  // returns at a clocking event
      t.pack_dw(dw);
      `uvm_info("LINK_DRV", $sformatf("RC -> DUT : %s", t.convert2string()), UVM_HIGH)
      for (int i = 0; i < dw.size(); i++) begin
        if (t.bubbles && i > 0 && $urandom_range(0, 3) == 0) begin
          #1;
          vif.rx_valid = 1'b0;
          repeat ($urandom_range(1, 3)) @(vif.drv_cb);
        end
        #1;
        vif.rx_valid = 1'b1;
        vif.rx_data  = dw[i];
        vif.rx_sop   = (i == 0);
        vif.rx_eop   = (i == dw.size() - 1);
        do @(vif.drv_cb); while (vif.drv_cb.rx_ready !== 1'b1);
      end
      #1;
      vif.rx_valid = 1'b0;
      vif.rx_sop   = 1'b0;
      vif.rx_eop   = 1'b0;
      seq_item_port.item_done();
    end
  endtask
endclass : soc_link_driver
