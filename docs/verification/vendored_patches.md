# Differences to the vendored sources

The vendored trees stay byte-identical:

| Tree | Source | Check |
|---|---|---|
| `rtl/soc_platform/croc/` | Croc `76a7693c3e3abbc258d88d06946af5549c982a4a` | `rtl/soc_platform/VENDORED_SOURCE.md` |
| `blocks/pcie_ep/rtl/` | pcie-tl-uvm `71083fa7b451908dab742b12edbb8fbe8afef5ce` | md5 list in `blocks/pcie_ep/VENDORED_SOURCE.md` |
| `blocks/soc_top/dv/vip/pcie_rc/` | pcie-tl-uvm `71083fa` (testbench) | md5 list in its `VENDORED_SOURCE.md` |

Where the SoC needs something else, this project keeps its own file and
`scripts/gen_flists.sh` swaps it into Croc's Bender file list. Nothing is
patched in place.

## Croc files replaced in the SoC

| Croc file | Replaced by | Change |
|---|---|---|
| `rtl/croc_pkg.sv` | `blocks/soc_top/rtl/croc_pkg.sv` | `NumSramBanks` 2 → 4, and two more SRAM rules in `CrocAddrMap` (0x1000_1000–0x1000_2000). Nothing else. |
| `rtl/user_pkg.sv` | `blocks/soc_top/rtl/pcie_soc_pkg.sv` | user address map: PCIe and DMA registers, outbound window, DMA source range, error default |
| `rtl/user_domain.sv` | `blocks/soc_top/rtl/croc_pcie_user_domain.sv` | same OBI ports, plus the PCIe link ports; contains the bridges, the DMA engine and the endpoint |
| `rtl/croc_soc.sv` | `blocks/soc_top/rtl/croc_pcie_soc.sv` | the user domain above and its PCIe ports; `rstgen` and `croc_domain` as in Croc |
| `rtl/croc_chip.sv` | not used | sign-off is on the core without pads (the PCIe link side does not fit Croc's pad ring) |
| `rtl/test/tb_croc_soc.sv` | `blocks/soc_top/dv/tb/tb_croc_pcie_soc.sv` | own UVM testbench; Croc's `croc_vip.sv` and `tb_croc_pkg.sv` are used unchanged |

## PCIe IP files replaced in the SoC

| IP file | Replaced by | Change |
|---|---|---|
| `rtl/pcie_tl_fifo.sv` | `blocks/soc_top/rtl/pcie_tl_fifo.sv`, `pcie_rx_fifo_sram.sv` | same module, parameters and ports; the 2048 × 34 receive FIFO is in SRAM macros, every other FIFO is the original code. Checked with the IP's own UVM environment: `reports/sign_off/simulation/pcie_ip_uvm.txt` |

The firmware (`fw/`) builds with Croc's `crt0.S`, `link.ld` and its UART /
print library, unchanged. `link.ld` already limits the image to 4 KB, the
lower two SRAM banks.

The synthesis and STA scripts in `blocks/soc_top/syn` and `blocks/soc_top/sta`
follow Croc's `yosys/scripts/yosys_synthesis.tcl` and OpenROAD scripts (Apache-2.0),
adapted to the new top; each says so in its header.

## Upstream issue found: PULP `obi_to_apb`

Croc vendors `obi_to_apb` from pulp-platform/obi (`6a724da`). Its state
`tsxn_in_progress <= psel & ~pready` leaves the setup phase only when the
subordinate drives `pready` low there. APB4 lets a subordinate hold `pready`
high all the time (it is looked at in the access phase only); the PCIe
register block does. With such a subordinate the module grants the OBI
request, never raises `penable` and never returns `rvalid`: the core hangs on
its first register access. Seen in simulation (request and grant, no
response). The SoC uses `obi_to_apb4` (`blocks/obi_axi_bridge/rtl/`) instead;
Croc's own peripherals do not use `obi_to_apb`, so Croc is not affected.

## Tool issues found (Verilator 5.052)

Each one was isolated in a small test before the workaround was chosen.

1. **`dist` constraints are solved as hard constraints** and clash with
   inline constraints (`UNSATCONSTR`). Weighted choices in the testbench are
   made procedurally (`pick_len()` in `blocks/obi_axi_bridge/dv/uvm/oab_seq.sv`).
2. **Concurrent assertions sample combinational signals after the clock
   edge's updates.** The interface assertions are clocked on the falling edge.
3. **A clocking-block drive issued some delta cycles after the clocking
   event lands one clock late** (after `try_next_item()` / `item_done()`).
   The OBI manager driver of the bridge testbench and the RX stream of the
   PCIe link driver (`blocks/soc_top/dv/uvm/soc_link_driver.sv`, a factory
   override of the vendored driver) drive the signals directly, 1 ns after a
   clocking event; inputs are still sampled through the clocking blocks.
   In the SoC this showed as a TLP whose first DW was overwritten by its
   second and whose `rx_valid` edge was lost.
4. **A comment that starts with `// Verilator` is read as a
   pragma** (`BADVLTPRAGMA`); a failed build then leaves the previous
   executable in place. The comment was reworded; build output is always
   checked.
