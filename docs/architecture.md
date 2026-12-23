# Architecture

```
                        croc_pcie_soc (sign-off top, no pads)
 ┌────────────────────────────────────────────────────────────────────────────┐
 │ rstgen                                                                     │
 │ ┌──────────────────────── croc_domain (Croc, unchanged) ─────────────────┐ │
 │ │  CVE2 RV32 ── OBI crossbar ── SRAM 4 x 2 KB (IHP macros)               │ │
 │ │  debug (JTAG)      │   ├── peripherals: SoC ctrl, UART, GPIO, timer,   │ │
 │ │  iDMA              │   │   CLINT, boot ROM                             │ │
 │ │                    │   └── user_sbr ───────────────┐   user_mgr ◄──┐   │ │
 │ └────────────────────┼───────────────────────────────┼───────────────┼───┘ │
 │ ┌────────────── croc_pcie_user_domain ───────────────▼───────────────┼───┐ │
 │ │  addr_decode + obi_demux                                           │   │ │
 │ │    0x2000_0000  ── obi_to_apb4 ──► APB4 ─┐                          │   │ │
 │ │    0x4000_0000  ── obi_to_axi4 ──► S_AXI ┤  pcie_tl_axi_top         │   │ │
 │ │    other        ── obi_err_sbr           │  (Transaction Layer +    │   │ │
 │ │                                          │   AXI4 / APB4 bridge)    │   │ │
 │ │                  axi4_to_obi ◄── M_AXI ──┘                         ─┘   │ │
 │ │                  irq ──► interrupts_o[0]                                │ │
 │ └──────────────────────────────────────────┬──────────────────────────────┘ │
 └────────────────────────────────────────────┼────────────────────────────────┘
                     TLP TX/RX streams, flow-control credits, link_up (pins)
```

## Blocks

| Block | Source | Notes |
|---|---|---|
| `croc_domain` and everything in it | Croc `76a7693`, unchanged | `rtl/soc_platform/croc/` |
| `croc_pkg` | Croc copy, 4 SRAM banks instead of 2 | `blocks/soc_top/rtl/croc_pkg.sv` |
| `croc_pcie_soc` | derived from Croc's `croc_soc.sv` | user domain swapped, PCIe pins added |
| `croc_pcie_user_domain` | new | replaces Croc's `user_domain` (same OBI ports) |
| `pcie_soc_pkg` | new | replaces Croc's `user_pkg`: user address map |
| `obi_to_axi4`, `axi4_to_obi`, `obi_to_apb4`, `oab_fifo` | new | `blocks/obi_axi_bridge/` |
| `pcie_tl_axi_top` and below | pcie-tl-uvm `71083fa`, unchanged | `blocks/pcie_ep/` |

`docs/verification/vendored_patches.md` lists every difference to Croc.

## Data paths

**Outbound (CPU → PCIe).** A CPU load or store to 0x4000_0000–0x4FFF_FFFF goes
through the user demux to `obi_to_axi4`, which makes one single-beat AXI4
transaction of it (a byte or half-word load becomes a narrow read, so the
TLP's First DW BE names only those bytes). The bridge's address translation
unit (ATU, 2 windows) maps it to a PCIe address; the TL sends an MWr (posted)
or an MRd and returns the CplD data. An access outside every window gets
DECERR, which `obi_to_axi4` turns into an OBI error: the core takes a load or
store access fault.

**Inbound (PCIe → SoC).** An MWr or MRd to the function's BAR0 (4 KB) becomes
single-beat AXI4 accesses at `IB_BASE + offset` on M_AXI; `axi4_to_obi` puts
them on the crossbar as a manager. Firmware sets `IB_BASE` to 0x1000_1000,
the upper two SRAM banks, so the host reads and writes SRAM. An AXI error
there sets `IB_WR_ERR` / `IB_RD_ERR`; a failed read returns `IB_ERR_RDATA`.

**Registers.** The bridge registers (4 KB at 0x2000_0000) are on APB4 behind
`obi_to_apb4`.

**Interrupt.** The bridge's level interrupt (`INT_STATUS & INT_ENABLE`) is
`interrupts_o[0]` of the user domain, which Croc wires to CVE2 fast interrupt
4: mcause 20 (`IRQ_PCIE` in `fw/include/pcie_ep.h`).

## Clock and reset

One clock: the PCIe TL runs on Croc's system clock (`clk_i`). `rst_ni` goes
through Croc's `rstgen` (synchronous de-assertion), as in `croc_soc`. There is
no PHY and no data link layer: the TL's TLP stream and its flow-control
credit ports are ports of `croc_pcie_soc`, driven in verification by a
TLP-level root-complex agent.

## PCIe endpoint parameters

`croc_pcie_user_domain` instantiates `pcie_tl_axi_top` with:

| Parameter | Value | Why |
|---|---|---|
| `VENDOR_ID` / `DEVICE_ID` | 16'hFEED / 16'hC0C5 | example values, not assigned by PCI-SIG |
| `MPS_SUPPORTED` | 0 (128 B) | smallest buffers |
| `RX_FIFO_DEPTH` | 2048 DW | the TL's minimum: its completion budget check needs `RX_FIFO_DEPTH − 4·(PH+NPH) − 4·(PD+NPD) ≥ 1284` with the default RX credits, and the depth is a power of two |
| `S_AXI_ID_W` / `M_AXI_ID_W` | 1 / 1 | one ID on each side |
| `ATU_NUM` | 2 | outbound windows |
| `OB_WBUF_DW`, `OB_WSEG_DEPTH` | 32, 2 | outbound write buffer |
| `OB_RBUF_DW`, `OB_RSEG_MAX`, `OB_AR_DEPTH` | 256, 2, 2 | outbound read buffer |
| `IB_RD_MAX`, `IB_WR_MAX` | 2, 1 | inbound outstanding |
| `CTO_TICK_CYCLES` | 250 | completion-timeout tick |

The TL's FIFOs are first-word-fall-through with an asynchronous read, so they
are flip-flops after synthesis, not SRAM macros; the 2048-DW receive FIFO
dominates the area (`reports/sign_off/synthesis/`). Moving it into an SRAM
macro would need a change of the IP (registered read), which this project
does not make.

## Bridges

`blocks/obi_axi_bridge/README.md`.
