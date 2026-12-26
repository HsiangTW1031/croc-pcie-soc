# Architecture

![croc_pcie_soc block diagram](images/architecture.svg)

- **Left, `croc_domain`:** Croc as it comes, with 4 SRAM banks instead of 2.
  Croc's optional iDMA is not built (`iDMAEnable = 0` in `croc_pkg`).
- **Right, `croc_pcie_user_domain`:** the CPU reaches the PCIe registers at
  0x2000_0000 and the PCIe outbound window at 0x4000_0000 through the user
  demux. The PCIe host reaches the SRAM through `axi4_to_obi`. The DMA engine
  reads the SRAM through the same manager port and writes to the host through
  the same endpoint port as the CPU.
- **Not drawn:** the reset generator (`rstgen`), the clock, test and `status_o` pins, the
  register slice (`obi_cut`) at the entrance of the user domain, the
  PCIe status pins (`pcie_cfg_*`, `pcie_err_o`), and the error subordinates of
  `croc_domain`.

## Blocks

| Block | Source | Notes |
|---|---|---|
| `croc_domain` and everything in it | Croc `76a7693`, unchanged | `rtl/soc_platform/croc/` |
| `croc_pkg` | Croc copy, 4 SRAM banks instead of 2 | `blocks/soc_top/rtl/croc_pkg.sv` |
| `croc_pcie_soc` | derived from Croc's `croc_soc.sv` | user domain swapped, PCIe pins added |
| `croc_pcie_user_domain` | new | replaces Croc's `user_domain` (same OBI ports) |
| `pcie_soc_pkg` | new | replaces Croc's `user_pkg`: user address map |
| `obi_to_axi4`, `axi4_to_obi`, `obi_to_apb4`, `pclk_gen`, `apb4_pclk_to_clk`, `oab_fifo` | new | `blocks/obi_axi_bridge/` |
| `pcie_dma`, `axi4_wr_mux` | new | `blocks/pcie_dma/` |
| `pcie_tl_axi_top` and below, except `pcie_tl_fifo` | pcie-tl-uvm `71083fa`, unchanged | `blocks/pcie_ep/` |
| `pcie_tl_fifo`, `pcie_rx_fifo_sram` | new | same ports as the IP's FIFO; the receive FIFO in SRAM (`blocks/soc_top/rtl/`) |

`docs/verification/vendored_patches.md` lists every difference to Croc.

## Data paths

**Outbound (CPU → PCIe).** A CPU load or store to 0x4000_0000–0x4FFF_FFFF goes
through a register slice (one cycle) and the user demux to `obi_to_axi4`, which makes one single-beat AXI4
transaction of it (a byte or half-word load becomes a narrow read, so the
TLP's First DW BE names only those bytes). The bridge's address translation
unit (ATU, 2 windows) maps it to a PCIe address; the TL sends an MWr (posted)
or an MRd and returns the CplD data. An access outside every window gets
DECERR, which `obi_to_axi4` turns into an OBI error: the core takes a load or
store access fault.

**DMA (SRAM → PCIe).** `pcie_dma` reads SRAM word by word over OBI and writes
AXI4 bursts of up to 128 bytes; each becomes one MWr. `axi4_wr_mux` gives the
endpoint's write channels to the CPU and the DMA in turns, burst by burst; reads
come from the CPU only. Firmware sets source, destination, length and starts it
(`blocks/pcie_dma/README.md`).

**Inbound (PCIe → SoC).** An MWr or MRd to the function's BAR0 (4 KB) becomes
single-beat AXI4 accesses at `IB_BASE + offset` on M_AXI; `axi4_to_obi` puts
them on the crossbar as a manager. Firmware sets `IB_BASE` to 0x1000_1000,
the upper two SRAM banks, so the host reads and writes SRAM. An AXI error
there sets `IB_WR_ERR` / `IB_RD_ERR`; a failed read returns `IB_ERR_RDATA`.

**Registers.** The PCIe registers (4 KB at 0x2000_0000) and the DMA registers
(4 KB at 0x2000_1000) are reached over APB4 at 10.4 MHz: `obi_to_apb4` turns a CPU access into one APB transfer on
`pclk`, and `apb4_pclk_to_clk` hands it to the register blocks, which run on
`clk_i`, as exactly one transfer there. Address bit 12 selects the block.

**Interrupt.** The bridge's level interrupt (`INT_STATUS & INT_ENABLE`) is
`interrupts_o[0]` of the user domain, which Croc wires to CVE2 fast interrupt
4: mcause 20 (`IRQ_PCIE` in `fw/include/pcie_ep.h`). The DMA's is `interrupts_o[1]`,
fast interrupt 5: mcause 21 (`IRQ_DMA` in `fw/include/pcie_dma.h`).

## Clocks and reset

| Clock | Source | Frequency | Used by |
|---|---|---|---|
| `clk_i` | pin | 62.5 MHz (sign-off) | CPU, crossbar, SRAM, peripherals, bridges, PCIe |
| `pclk` | `clk_i` ÷ 6 (`pclk_gen`) | 10.4 MHz | the APB bus between `obi_to_apb4` and `apb4_pclk_to_clk` |
| `jtag_tck_i` | pin | 40 MHz (constraint) | JTAG TAP and its half of the DMI CDC |
| `ref_clk_i` | pin | 20 MHz (constraint) | sampled by the CLINT as its time base; clocks no register |

`pclk` is synchronous to `clk_i`. The three pins are asynchronous to each
other; every crossing is listed and checked in
`docs/verification/cdc_methodology.md`.

The PCIe TL runs on `clk_i`. `rst_ni` goes through Croc's `rstgen`
(synchronous de-assertion), as in `croc_soc`. There is no PHY and no data link
layer: the TL's TLP stream, its flow-control credit ports and `link_up` are
ports of `croc_pcie_soc`, **synchronous to `clk_i`**, driven in verification by
a TLP-level root-complex agent. A real link layer has its own clock; it would
need a clock crossing outside of this SoC core, or the TL moved to that clock
with the crossing on its AXI4 and APB4 ports.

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
| `IB_RD_MAX`, `IB_WR_MAX` | 8, 8 | inbound words on their way, reads and writes: more than the 7 cycles one takes through `axi4_to_obi` and back. Posted writes stay in order because everything behind M_AXI is reached through one OBI port (`docs/verification/bandwidth.md`) |
| `CTO_TICK_CYCLES` | 63 | completion-timeout tick: 1 µs at 62.5 MHz |

The TL's FIFOs are first-word-fall-through with an asynchronous read, so they
are flip-flops after synthesis. The receive FIFO, 2048 words of 34 bits, is the
exception: `blocks/soc_top/rtl/pcie_tl_fifo.sv` takes the place of the IP's
FIFO module and builds this one from two single-port SRAM macros
(`pcie_rx_fifo_sram.sv`), with one write and one read per cycle. The IP's own
files are unchanged.

## Why 62.5 MHz

The TL moves 4 bytes per cycle. PCIe Gen1 x1 carries 250 MB/s after 8b/10b
coding, which is 62.5 MHz. This is the rate of the TLP interface. Host writes
into SRAM keep up with a Gen1 x1 link while the CPU uses other SRAM banks. Host reads get about half of it, because the IP
collects a whole completion before it sends it. What the CPU sends is one word
per TLP; the DMA engine fills TLPs and keeps up with the link too
(`docs/verification/bandwidth.md`).

## Bridges and DMA

`blocks/obi_axi_bridge/README.md`, `blocks/pcie_dma/README.md`.
