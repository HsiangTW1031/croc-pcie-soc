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
# SYS_PERIOD_NS; the APB clock is a generated clock; the JTAG CDC is
# constrained in another way (see there).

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

# APB clock: clk_i / 6, from a flip-flop (pclk_gen). Synchronous to clk_sys,
# so the paths between the two are ordinary timed paths.
create_generated_clock -name clk_apb -source [get_ports clk_i] -divide_by 6 \
     [get_pins -of_objects [get_cells i_user/i_pclk_gen/*pclk*_reg] -filter "name == Q"]

# The three input clocks are asynchronous to each other. ref_clk_i ends in a
# synchronizer and starts no path. The paths between clk_sys and clk_jtg are
# not cut but bounded, see "CDC: JTAG / DMI" below.
set_clock_groups -asynchronous -name clk_groups_async \
     -group {clk_rtc} \
     -group {clk_jtg clk_sys clk_apb}

set_clock_uncertainty 0.1 [all_clocks]
set_clock_transition  0.2 [all_clocks]

####################################
## Driving cells, loads, fan-out  ##
####################################
set_driving_cell -lib_cell BUFX2 [all_inputs]
set_load 0.015 [all_outputs]
# Fan-out as such is no limit of the library; slew and capacitance are, and
# they stay as they are. 16 (Croc) made long chains of small buffers.
set_max_fanout 32 [current_design]

#####################
## CDC: JTAG / DMI ##
#####################
# clk_sys and clk_jtg are asynchronous; every path between them is in Croc's
# dmi_cdc (proved by scripts/run_cdc.sh). Croc's constraints cut the two
# clocks with set_clock_groups and set a maximum delay on the CDC cells; in
# OpenSTA the clock groups win, so that delay was never checked on a path
# between the clocks, only on paths inside one clock that share the cells.
# Here the clocks are not cut. Clock latency is ignored: the clocks have no
# common edge, only the delay of the path itself matters.
# - any path between the clocks: one period of the capturing clock. The
#   clear phases of cdc_reset_ctrlr reach many registers through logic; they
#   are used two capture edges after their launch at the earliest;
# - requests, acknowledges and the DMI words: CDC_MAX ns, so that a word has
#   settled long before its request is through the 3-stage synchronizer.
set CDC_MAX 5.0
set_max_delay $TCK_SYS -ignore_clock_latency -from [get_clocks clk_jtg] -to [get_clocks clk_sys]
set_max_delay $TCK_JTG -ignore_clock_latency -from [get_clocks clk_sys] -to [get_clocks clk_jtg]
set_false_path -hold -from [get_clocks clk_jtg] -to [get_clocks clk_sys]
set_false_path -hold -from [get_clocks clk_sys] -to [get_clocks clk_jtg]
set CDC i_croc/i_dmi_jtag/i_dmi_cdc.i_cdc
foreach {cells to} [list \
    "${CDC}_req/i_src/async_*_o*_reg ${CDC}_resp/i_dst/async_ack_o_reg \
     ${CDC}_req/i_cdc_reset_ctrlr/i_cdc_reset_ctrlr_half_a/*/async_*_o_reg \
     ${CDC}_resp/i_cdc_reset_ctrlr/i_cdc_reset_ctrlr_half_b/*/async_*_o_reg"  clk_sys \
    "${CDC}_resp/i_src/async_*_o*_reg ${CDC}_req/i_dst/async_ack_o_reg \
     ${CDC}_req/i_cdc_reset_ctrlr/i_cdc_reset_ctrlr_half_b/*/async_*_o_reg \
     ${CDC}_resp/i_cdc_reset_ctrlr/i_cdc_reset_ctrlr_half_a/*/async_*_o_reg"  clk_jtg] {
  set from [list]
  foreach c $cells { set from [concat $from [get_cells $c]] }
  if {[llength $from] == 0} { puts "SDC: no CDC cells for $to"; continue }
  set_max_delay $CDC_MAX -ignore_clock_latency -from $from -to [get_clocks $to]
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
