# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Give every module a name without '$', '.', '[' or ']' (EQY writes module and
# net names into shell commands and make targets). The same rule on both
# sides keeps gold and gate names equal:
#   obi_to_axi4$croc_pcie_soc.i_user.i_obi_to_axi4 -> obi_to_axi4__i_user_i_obi_to_axi4
proc lec_module_name {m} {
  set n [string map {"$croc_pcie_soc." "__"} $m]
  return [string map {"." "_" "\[" "_" "\]" "_" "$" "_"} $n]
}
proc lec_rename_modules {listfile} {
  yosys tee -q -o $listfile select -list-mod *
  set f [open $listfile r]; set mods [split [string trim [read $f]] "\n"]; close $f
  foreach m $mods {
    set m [string trim $m]
    if {$m eq "" || [string first "\$" $m] < 0} continue
    set n [lec_module_name $m]
    yosys rename "\\$m" $n
    # rename does not touch the instances: retype them
    yosys chtype -map "\\$m" $n
  }
}
