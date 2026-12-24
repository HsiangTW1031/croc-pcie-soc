# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Delay of every clock domain crossing that cdc_check.py found, on the placed
# design with its clock trees (blocks/soc_top/sta/work/croc_pcie_soc_cts.odb
# from scripts/run_sta.sh placed; estimated wires, tt corner).
#
# The constraints bound these paths with set_max_delay; this script measures
# them against what the handshake needs: a bus must have settled when the
# synchronized request lets it through. The request is launched with the bus and takes n flip-flops; the
# capturing edge is the one after the last of them, so at least n capture
# clock periods after the launch.
#
# Reads work/pairs_netlist.txt: bus or `sync`, stages, source domain,
# capture domain, source, destination.
# Run from blocks/soc_top/cdc:  openroad -exit scripts/sta_cdc.tcl
set root [file normalize ../../..]
set pdk  $root/rtl/soc_platform/croc/ihp13/pdk/lib
set out  work/cdc_delay.txt
read_liberty $pdk/ez130_8t_tt_1p20v_25c.lib
foreach f [lsort [glob $pdk/RM_IHPSG13_1P_*_typ_1p20V_25C.lib]] { read_liberty $f }
read_db $root/blocks/soc_top/sta/work/croc_pcie_soc_cts.odb
set env(SYS_PERIOD_NS) 16
read_sdc $root/blocks/soc_top/constraints/croc_pcie_soc.sdc
set_wire_rc -clock  -layer Metal3
set_wire_rc -signal -layer Metal3
estimate_parasitics -placement
set_propagated_clock [all_clocks]
set period(sys)  [get_property [get_clocks clk_sys] period]
set period(jtag) [get_property [get_clocks clk_jtg] period]

# instance names without hierarchy separators and escapes
foreach i [[ord::get_db_block] getInsts] {
  set n [$i getName]
  set inst([string map {/ . \\ {}} $n]) $n
}
set f [open work/pairs_netlist.txt]
while {[gets $f line] >= 0} {
  lassign [split $line "\t"] bus stages from to src dst
  if {$from ne "sys" && $from ne "jtag"} { continue }   ;# ports: input delays
  if {$bus eq "sync"} { set bus "requests and acknowledges $from -> $to" }
  set key [list $bus $from $to]
  if {![info exists n_st($key)]} { lappend order $key; set n_st($key) $stages }
  if {$stages < $n_st($key)} { set n_st($key) $stages }
  foreach {v x} [list S $src D $dst] {
    if {![info exists inst($x)]} { puts "sta_cdc: $x not in the placed design"; exit 1 }
    set ${v}($key,$inst($x)) 1
  }
}
close $f

proc cells {v key} {
  upvar #0 $v a
  set l {}
  foreach k [array names a] {
    if {[string first "$key," $k] == 0} { lappend l [get_cells [string range $k [string length "$key,"] end]] }
  }
  return $l
}
set o [open $out w]
puts $o "# Delay of the clock domain crossings, placed design after clock tree synthesis, tt corner"
puts $o "# (scripts/run_cdc.sh, blocks/soc_top/cdc/scripts/sta_cdc.tcl; JTAG [format %g $period(jtag)] ns, system [format %g $period(sys)] ns)"
puts $o "# allowed: synchronizer stages of the request x capture clock period"
puts $o [format "%-62s %7s %7s %11s %9s %9s  %s" crossing sources sinks constrained "delay ns" allowed result]
set bad 0
foreach key $order {
  lassign $key bus from to
  set s [cells S $key]; set d [cells D $key]
  # sinks that a constraint of the SDC covers
  set c {}
  foreach p [find_timing_paths -from $s -to $d -path_delay max -group_path_count 100000 -endpoint_path_count 1] {
    lappend c [get_full_name [get_property $p endpoint]]
  }
  set c [llength [lsort -unique $c]]
  # the delay itself (clock-to-Q, wires, gates, setup time)
  set_max_delay 1000 -ignore_clock_latency -reset_path -from $s -to $d
  set p [find_timing_paths -from $s -to $d -path_delay max -group_path_count 1]
  set delay [expr {1000.0 - [get_property [lindex $p 0] slack]}]
  if {[string match requests* $bus]} {
    # one bit per synchronizer: no bus to wait for; it must arrive before the
    # next change, which waits for the other side
    set allow $period($to)
  } else {
    set allow [expr {$n_st($key) * $period($to)}]
  }
  set r [expr {$delay < $allow ? "ok" : "TOO SLOW"}]
  if {$r ne "ok"} { incr bad }
  puts $o [format "%-62s %7d %7d %11d %9.2f %9.2f  %s" "$bus" [llength $s] [llength $d] $c $delay $allow $r]
}
puts $o "result: [expr {$bad ? "FAIL" : "PASS"}]"
close $o
puts [read [open $out]]
