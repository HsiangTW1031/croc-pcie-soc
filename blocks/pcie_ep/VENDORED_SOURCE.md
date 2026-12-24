# Vendored: PCIe Transaction Layer endpoint from pcie-tl-uvm

| | |
|---|---|
| Source | https://github.com/HsiangTW1031/pcie-tl-uvm |
| Commit | `71083fa7b451908dab742b12edbb8fbe8afef5ce` |
| License | MIT (same author) |
| Changes | none: the files below are byte-identical copies of `rtl/` |

The SoC instantiates `pcie_tl_axi_top` (Transaction Layer + AXI4 / APB4
bridge) in `blocks/soc_top/rtl/croc_pcie_user_domain.sv`, with the parameters
listed in `docs/architecture.md`. One file here is not used:
`pcie_tl_fifo.sv`, see `docs/verification/vendored_patches.md`. The IP was verified in its own repository
(UVM, VCS and Verilator); here it is verified again inside the SoC
(`blocks/soc_top/dv`).

| File here | md5 |
|---|---|
| `rtl/axi/pcie_axi_atu.sv` | `444c264fce17f7d7cd93889898af257e` |
| `rtl/axi/pcie_axi_ib.sv` | `a5a2625e32228ad9cdc9fb53a080ac71` |
| `rtl/axi/pcie_axi_ob_arb.sv` | `c3a0ef78f21c981e63553d0714a8b008` |
| `rtl/axi/pcie_axi_ob_rd.sv` | `3edcfa33214708c33f170fd52920d428` |
| `rtl/axi/pcie_axi_ob_wr.sv` | `cc49b7211e62b5ab19865bd82935ddfc` |
| `rtl/axi/pcie_axi_pkg.sv` | `6d620729d9f292e7fc5d745522413e36` |
| `rtl/axi/pcie_axi_ram.sv` | `5993a5d67f8902e0a13b8ee49ea69da5` |
| `rtl/axi/pcie_axi_regs.sv` | `e15c8737ecccbcb04acbb17154d5d363` |
| `rtl/axi/pcie_tl_axi_top.sv` | `bd61a97b2866324aecc1613eec7086f9` |
| `rtl/pcie_tl_cfg_space.sv` | `5708627b0825f069341410116dea4b6b` |
| `rtl/pcie_tl_completer.sv` | `2093ebf2b65a17cc5d9cd1ca9685cb70` |
| `rtl/pcie_tl_fifo.sv` | `2606e6b2760da26fe71374227a02207d` |
| `rtl/pcie_tl_pkg.sv` | `a94db47d462ccaaf3e0bfbe48e409be9` |
| `rtl/pcie_tl_requester.sv` | `2a745245998e5b1a743ac4dba03f3d95` |
| `rtl/pcie_tl_rx.sv` | `272c3469a102499badf2a320d1108c0b` |
| `rtl/pcie_tl_top.sv` | `569b88cd9c3b247b54d2c10d19f528ba` |
| `rtl/pcie_tl_tx.sv` | `2c75af698f09ef7e7e56601e7a4f4358` |
