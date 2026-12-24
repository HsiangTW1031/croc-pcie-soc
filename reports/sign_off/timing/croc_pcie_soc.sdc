# Copyright 2024 ETH Zurich and University of Bologna.
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# Timing constraints of croc_pcie_soc (the SoC core, no pads).
#
# Based on Croc's openroad/src/constraints.sdc and instances.tcl
# (Authors: Philippe Sauter <phsauter@iis.ee.ethz.ch>), Croc 76a7693. Changes
# (Copyright (c) 2026 HsiangTW1031): the top is croc_pcie_soc, so there are
# no pad cells: inputs are driven by a BUFX2, outputs load 15 fF (Croc's
# abc.constr values); the PCIe link ports are constrained like Croc's GPIO
# (30 % of the period each side); the clock period can be set with
# SYS_PERIOD_NS.

#############
## Clocks  ##
#############
if {[info exists ::env(SYS_PERIOD_NS)]} {
  set TCK_SYS $::env(SYS_PERIOD_NS)
} else {
  set TCK_SYS 10.0     ;# 100 MHz, Croc's target
}
set TCK_JTG 25.0
set TCK_RTC 50.0

create_clock -name clk_sys -period $TCK_SYS [get_ports clk_i]
create_clock -name clk_jtg -period $TCK_JTG [get_ports jtag_tck_i]
create_clock -name clk_rtc -period $TCK_RTC [get_ports ref_clk_i]

set_clock_groups -asynchronous -name clk_groups_async \
     -group {clk_rtc} \
     -group {clk_jtg} \
     -group {clk_sys}

set_clock_uncertainty 0.1 [all_clocks]
set_clock_transition  0.2 [all_clocks]

####################################
## Driving cells, loads, fan-out  ##
####################################
set_driving_cell -lib_cell BUFX2 [all_inputs]
set_load 0.015 [all_outputs]
set_max_fanout 16 [current_design]

#####################
## CDC: JTAG / DMI ##
#####################
# As Croc: the DMI CDC paths are false paths through the asynchronous clock
# groups; their delay is still bounded (3 ns) so a change settles in one
# cycle of either clock.
set JTAG i_croc/i_dmi_jtag
foreach dir {req resp} {
  set cdc $JTAG/i_dmi_cdc.i_cdc_$dir
  set nets [get_nets -quiet $cdc/*async_data*]
  if {[llength $nets] == 0} { puts "SDC: no CDC nets under $cdc"; continue }
  set start [get_fanin -to $nets -flat -startpoints_only -only_cells]
  set start [concat $start [get_cells -quiet $cdc/*async*_o*_reg]]
  set end [list]
  foreach cell [get_fanout -from $nets -flat -endpoints_only -only_cells] {
    if {[string match "${cdc}/*" [get_name $cell]]} { lappend end $cell }
  }
  if {[llength $start] && [llength $end]} {
    set_max_delay 3.0 -from $start -to $end -ignore_clock_latency
  }
}

#################
## Reset, test ##
#################
set_input_delay -max [expr $TCK_JTG * 0.10] [get_ports {rst_ni testmode_i}]
set_false_path -hold -from [get_ports {rst_ni testmode_i}]
set_max_delay $TCK_SYS -from [get_ports {rst_ni testmode_i}]

##########
## JTAG ##
##########
set_input_delay  -min -add_delay -clock clk_jtg [expr $TCK_JTG * 0.10] [get_ports {jtag_tdi_i jtag_tms_i}]
set_input_delay  -max -add_delay -clock clk_jtg [expr $TCK_JTG * 0.30] [get_ports {jtag_tdi_i jtag_tms_i}]
set_output_delay -min -add_delay -clock clk_jtg [expr $TCK_JTG * 0.10] [get_ports jtag_tdo_o]
set_output_delay -max -add_delay -clock clk_jtg [expr $TCK_JTG * 0.20] [get_ports jtag_tdo_o]
set_input_delay -max [expr $TCK_JTG * 0.10] [get_ports jtag_trst_ni]
set_false_path -hold -from [get_ports jtag_trst_ni]
set_max_delay $TCK_JTG -from [get_ports jtag_trst_ni]

########################
## GPIO, UART, status ##
########################
set sys_in  [get_ports {gpio_i* uart_rx_i}]
set sys_out [get_ports {gpio_o* gpio_out_en_o* uart_tx_o}]
set_input_delay  -min -add_delay -clock clk_sys [expr $TCK_SYS * 0.10] $sys_in
set_input_delay  -max -add_delay -clock clk_sys [expr $TCK_SYS * 0.30] $sys_in
set_output_delay -min -add_delay -clock clk_sys [expr $TCK_SYS * 0.10] $sys_out
set_output_delay -max -add_delay -clock clk_sys [expr $TCK_SYS * 0.30] $sys_out
set_output_delay -min -add_delay -clock clk_sys [expr $TCK_SYS * 0.10] [get_ports status_o]
set_output_delay -max -add_delay -clock clk_sys [expr $TCK_SYS * 0.10] [get_ports status_o]

###############
## PCIe link ##
###############
# TLP streams, flow-control credits, link_up and status: synchronous to
# clk_i, budgeted like Croc's GPIO.
set pcie_in  [get_ports pcie_*_i*]
set pcie_out [get_ports pcie_*_o*]
set_input_delay  -min -add_delay -clock clk_sys [expr $TCK_SYS * 0.10] $pcie_in
set_input_delay  -max -add_delay -clock clk_sys [expr $TCK_SYS * 0.30] $pcie_in
set_output_delay -min -add_delay -clock clk_sys [expr $TCK_SYS * 0.10] $pcie_out
set_output_delay -max -add_delay -clock clk_sys [expr $TCK_SYS * 0.30] $pcie_out
