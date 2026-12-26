// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// tb_croc_pcie_soc -- SoC testbench.
//   * croc_vip (Croc's testbench VIP): clocks, reset, JTAG, UART console.
//     The firmware (+binary=<hex>) is loaded into SRAM over JTAG and the core
//     is started as in Croc's tb_croc_soc.
//   * The PCIe link side of the SoC is driven by the Root Complex link agent
//     (pcie_rc_vip_pkg) of the UVM test.
//   * End of code: CORESTATUS bit 0, read from the register (white box), so
//     the UVM test ends through its own phases.
`timescale 1ns / 1ps

module tb_croc_pcie_soc;
  import uvm_pkg::*;
  import tb_croc_pkg::*;
  import soc_uvm_pkg::*;

  localparam int unsigned GpioCount = 16;

  logic rst_n, sys_clk, ref_clk;
  logic jtag_tck, jtag_trst_n, jtag_tms, jtag_tdi, jtag_tdo;
  logic uart_rx, uart_tx;
  logic [GpioCount-1:0] gpio_in, gpio_out, gpio_out_en;
  logic status;

  croc_vip #(
    .GpioCount ( GpioCount )
  ) i_vip (
    .rst_no        ( rst_n       ),
    .sys_clk_o     ( sys_clk     ),
    .ref_clk_o     ( ref_clk     ),
    .jtag_tck_o    ( jtag_tck    ),
    .jtag_trst_no  ( jtag_trst_n ),
    .jtag_tms_o    ( jtag_tms    ),
    .jtag_tdi_o    ( jtag_tdi    ),
    .jtag_tdo_i    ( jtag_tdo    ),
    .uart_rx_o     ( uart_rx     ),
    .uart_tx_i     ( uart_tx     ),
    .gpio_out_en_i ( gpio_out_en ),
    .gpio_out_i    ( gpio_out    ),
    .gpio_in_o     ( gpio_in     )
  );

  pcie_link_if link_if (.clk(sys_clk), .rst_n(rst_n));
  soc_ctl_if   ctl_if  (.clk(sys_clk));

  croc_pcie_soc #(
    .GpioCount ( GpioCount )
  ) i_dut (
    .clk_i         ( sys_clk     ),
    .rst_ni        ( rst_n       ),
    .ref_clk_i     ( ref_clk     ),
    .testmode_i    ( 1'b0        ),
    .status_o      ( status      ),
    .jtag_tck_i    ( jtag_tck    ),
    .jtag_tdi_i    ( jtag_tdi    ),
    .jtag_tdo_o    ( jtag_tdo    ),
    .jtag_tms_i    ( jtag_tms    ),
    .jtag_trst_ni  ( jtag_trst_n ),
    .uart_rx_i     ( uart_rx     ),
    .uart_tx_o     ( uart_tx     ),
    .gpio_i        ( gpio_in     ),
    .gpio_o        ( gpio_out    ),
    .gpio_out_en_o ( gpio_out_en ),

    .pcie_link_up_i       ( link_if.link_up       ),
    .pcie_tx_valid_o      ( link_if.tx_valid      ),
    .pcie_tx_ready_i      ( link_if.tx_ready      ),
    .pcie_tx_data_o       ( link_if.tx_data       ),
    .pcie_tx_sop_o        ( link_if.tx_sop        ),
    .pcie_tx_eop_o        ( link_if.tx_eop        ),
    .pcie_rx_valid_i      ( link_if.rx_valid      ),
    .pcie_rx_ready_o      ( link_if.rx_ready      ),
    .pcie_rx_data_i       ( link_if.rx_data       ),
    .pcie_rx_sop_i        ( link_if.rx_sop        ),
    .pcie_rx_eop_i        ( link_if.rx_eop        ),
    .pcie_fc_ph_limit_i   ( link_if.fc_ph_limit   ),
    .pcie_fc_pd_limit_i   ( link_if.fc_pd_limit   ),
    .pcie_fc_nph_limit_i  ( link_if.fc_nph_limit  ),
    .pcie_fc_npd_limit_i  ( link_if.fc_npd_limit  ),
    .pcie_fc_cplh_limit_i ( link_if.fc_cplh_limit ),
    .pcie_fc_cpld_limit_i ( link_if.fc_cpld_limit ),
    .pcie_fc_inf_i        ( link_if.fc_inf        ),
    .pcie_fc_ph_cons_o    ( link_if.fc_ph_cons    ),
    .pcie_fc_pd_cons_o    ( link_if.fc_pd_cons    ),
    .pcie_fc_nph_cons_o   ( link_if.fc_nph_cons   ),
    .pcie_fc_npd_cons_o   ( link_if.fc_npd_cons   ),
    .pcie_fc_cplh_cons_o  ( link_if.fc_cplh_cons  ),
    .pcie_fc_cpld_cons_o  ( link_if.fc_cpld_cons  ),
    .pcie_fc_ph_alloc_o   ( link_if.fc_ph_alloc   ),
    .pcie_fc_pd_alloc_o   ( link_if.fc_pd_alloc   ),
    .pcie_fc_nph_alloc_o  ( link_if.fc_nph_alloc  ),
    .pcie_fc_npd_alloc_o  ( link_if.fc_npd_alloc  ),
    .pcie_cfg_mem_en_o        (),
    .pcie_cfg_bus_master_en_o (),
    .pcie_err_o               ()
  );

  assign ctl_if.irq     = i_dut.i_user.interrupts_o[0];
  // the host's beats, in front of the mux with the DMA
  assign ctl_if.ib_beat  = i_dut.i_user.mgr_mux_req[0].req && i_dut.i_user.mgr_mux_rsp[0].gnt;
  assign ctl_if.ib_we    = i_dut.i_user.mgr_mux_req[0].a.we;
  assign ctl_if.ib_addr  = i_dut.i_user.mgr_mux_req[0].a.addr;
  assign ctl_if.ib_wdata = i_dut.i_user.mgr_mux_req[0].a.wdata;
  assign ctl_if.ib_be    = i_dut.i_user.mgr_mux_req[0].a.be;
  assign ctl_if.aw_req   = i_dut.i_user.w_awvalid;
  assign ctl_if.both_req = i_dut.i_user.mgr_mux_req[0].req && i_dut.i_user.mgr_mux_req[1].req;
  assign ctl_if.dma_beat = i_dut.i_user.mgr_mux_req[1].req && i_dut.i_user.mgr_mux_rsp[1].gnt;

  // Order across the crossbar: the endpoint has several posted writes on their way
  // and relies on them being done in order (IB_WR_MAX in croc_pcie_user_domain.sv).
  // For SRAM this holds because every bank answers in the cycle after the grant,
  // so no bank can overtake another. A slower bank would need obi_demux to hold
  // the next beat back; it does, but nothing here exercises that.
  localparam logic [31:0] SramBase = 32'h1000_0000, SramMask = 32'hFFFF_E000;
  int unsigned ib_wr_out = 0, ib_obi_out = 0;
  logic        ib_sram_q = 1'b0;
  logic [31:0] ib_last_addr = '0;
  logic        ib_rvalid, x_beat;
  assign x_beat = i_dut.i_user.user_mgr_obi_req_o.req && i_dut.i_user.user_mgr_obi_rsp_i.gnt;
  assign ib_rvalid = i_dut.i_user.user_mgr_obi_rsp_i.rvalid;
  always @(posedge sys_clk) if (rst_n) begin
    logic [31:0] a;
    int unsigned n;
    a = i_dut.i_user.user_mgr_obi_req_o.a.addr;
    if (ib_sram_q && !ib_rvalid)
      $error("[SVA] SRAM did not answer the beat to %08h in the next cycle", ib_last_addr);
    // the mux hands on the host's beats and the DMA's as they are
    for (int m = 0; m < 2; m++)
      if (i_dut.i_user.mgr_mux_req[m].req && i_dut.i_user.mgr_mux_rsp[m].gnt &&
          (!x_beat || (m == 1 && ctl_if.ib_beat) || a != i_dut.i_user.mgr_mux_req[m].a.addr ||
           i_dut.i_user.user_mgr_obi_req_o.a.we    != i_dut.i_user.mgr_mux_req[m].a.we ||
           i_dut.i_user.user_mgr_obi_req_o.a.be    != i_dut.i_user.mgr_mux_req[m].a.be ||
           i_dut.i_user.user_mgr_obi_req_o.a.wdata != i_dut.i_user.mgr_mux_req[m].a.wdata))
        $error("[SVA] OBI mux: beat of input %0d to %08h not the same at the crossbar", m,
               i_dut.i_user.mgr_mux_req[m].a.addr);
    ib_sram_q <= x_beat && (a & SramMask) == SramBase;
    if (x_beat) begin
      if ((a & SramMask) == SramBase && (ib_last_addr & SramMask) == SramBase &&
          a[31:11] != ib_last_addr[31:11] && ib_obi_out != 0)
        ctl_if.n_bank_sw <= ctl_if.n_bank_sw + 1;
      ib_last_addr <= a;
    end
    ib_obi_out <= ib_obi_out + int'(x_beat) - int'(ib_rvalid);
    n = ib_wr_out + int'(i_dut.i_user.m_awvalid && i_dut.i_user.m_awready)
                  - int'(i_dut.i_user.m_bvalid && i_dut.i_user.m_bready);
    ib_wr_out <= n;
    if (n > ctl_if.max_ib_wr) ctl_if.max_ib_wr <= n;
    if (int'(i_dut.i_user.i_pcie.u_ib.wr_ahead) > ctl_if.max_wr_ahead)
      ctl_if.max_wr_ahead <= int'(i_dut.i_user.i_pcie.u_ib.wr_ahead);
  end

  // ---------------------------------------------------------------------------
  // Firmware: load over JTAG, start the core, watch CORESTATUS
  // ---------------------------------------------------------------------------
  string binary_path;

  initial begin
    // +binary=<hex> wins. Otherwise by test: soc_dma_* run the DMA firmware
    if (!$value$plusargs("binary=%s", binary_path)) begin
      string test_name = "", fw_dir = "../../../fw/bin";
      void'($value$plusargs("UVM_TESTNAME=%s", test_name));
      void'($value$plusargs("fw_dir=%s", fw_dir));
      if (test_name.len() >= 7 && test_name.substr(0, 6) == "soc_dma")
           binary_path = {fw_dir, "/pcie_dma_test.hex"};
      else binary_path = {fw_dir, "/pcie_soc_test.hex"};
    end
    #ClkPeriodSys;
    #1us;
    if ($isunknown(jtag_tdo)) $fatal(1, "[JTAG] Output is unknown (X) after reset");
    i_vip.jtag_init();
    i_vip.jtag_load_hex(binary_path);
    $display("@%t | [CORE] Waking core via CLINT msip", $time);
    i_vip.jtag_write_reg32(ClintBaseAddr, 32'h1);
    i_vip.jtag_halt();
    i_vip.jtag_resume();
    ctl_if.fw_running = 1'b1;
  end

  always @(posedge sys_clk) begin
    if (ctl_if.fw_running && !ctl_if.eoc && i_dut.i_croc.i_soc_ctrl.core_status_q[0]) begin
      ctl_if.exit_code <= i_dut.i_croc.i_soc_ctrl.core_status_q[31:1];
      ctl_if.eoc       <= 1'b1;
      $display("@%t | [CORE] end of code, return value 0x%0h", $time,
               i_dut.i_croc.i_soc_ctrl.core_status_q[31:1]);
    end
  end

  // ---------------------------------------------------------------------------
  // UVM
  // ---------------------------------------------------------------------------
  initial begin
    uvm_config_db #(virtual pcie_link_if)::set(null, "uvm_test_top", "link_vif", link_if);
    uvm_config_db #(virtual soc_ctl_if)::set(null, "uvm_test_top", "ctl_vif", ctl_if);
    run_test("soc_smoke_test");
  end

  // +rx_trace_from=<ns> +rx_trace_to=<ns>: print the RX stream (debug)
  longint rx_trace_from = -1, rx_trace_to = -1;
  initial begin
    void'($value$plusargs("rx_trace_from=%d", rx_trace_from));
    void'($value$plusargs("rx_trace_to=%d", rx_trace_to));
  end
  always @(posedge sys_clk)
    if (rx_trace_from >= 0 && $time >= rx_trace_from && $time <= rx_trace_to)
      $display("@%0t RXTRACE v=%b r=%b sop=%b eop=%b d=%08h | lim pd=%0d alloc pd=%0d", $time,
               link_if.rx_valid, link_if.rx_ready, link_if.rx_sop, link_if.rx_eop, link_if.rx_data,
               link_if.fc_pd_limit, link_if.fc_pd_alloc);
  // +ib_trace_from=<ns> +ib_trace_to=<ns>: the inbound path, AXI and OBI (debug)
  longint ib_trace_from = -1, ib_trace_to = -1;
  initial begin
    void'($value$plusargs("ib_trace_from=%d", ib_trace_from));
    void'($value$plusargs("ib_trace_to=%d", ib_trace_to));
  end
  always @(posedge sys_clk)
    if (ib_trace_from >= 0 && $time >= ib_trace_from && $time <= ib_trace_to)
      $display("@%0t IBTRACE aw=%b%b b=%b ar=%b%b r=%b%b | req=%b gnt=%b we=%b rvalid=%b", $time,
               i_dut.i_user.m_awvalid, i_dut.i_user.m_awready, i_dut.i_user.m_bvalid,
               i_dut.i_user.m_arvalid, i_dut.i_user.m_arready, i_dut.i_user.m_rvalid, i_dut.i_user.m_rready,
               i_dut.i_user.user_mgr_obi_req_o.req, i_dut.i_user.user_mgr_obi_rsp_i.gnt,
               i_dut.i_user.user_mgr_obi_req_o.a.we, i_dut.i_user.user_mgr_obi_rsp_i.rvalid);

`ifdef TRACE_WAVE
  initial begin
    $dumpfile("tb_croc_pcie_soc.vcd");
    $dumpvars(0, tb_croc_pcie_soc);
  end
`endif
endmodule
