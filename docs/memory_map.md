# Memory map

CPU view (Croc's crossbar, `blocks/soc_top/rtl/croc_pkg.sv` and
`blocks/soc_top/rtl/pcie_soc_pkg.sv`).

| Start | End (excl.) | Size | Target | Notes |
|---|---|---|---|---|
| 0x0000_0000 | 0x0004_0000 | 256 KB | debug module | Croc |
| 0x0200_0000 | 0x0200_4000 | 16 KB | boot ROM | Croc |
| 0x0204_0000 | 0x0208_0000 | 256 KB | CLINT | Croc |
| 0x0300_0000 | 0x0300_1000 | 4 KB | SoC control | Croc |
| 0x0300_2000 | 0x0300_3000 | 4 KB | UART | Croc |
| 0x0300_5000 | 0x0300_6000 | 4 KB | GPIO | Croc |
| 0x0300_A000 | 0x0300_B000 | 4 KB | OBI timer | Croc |
| 0x0300_B000 | 0x0300_C000 | 4 KB | error subordinate | reserved for Croc's iDMA, which is not built (`iDMAEnable = 0`) |
| 0x1000_0000 | 0x1000_1000 | 4 KB | SRAM banks 0, 1 | code, data, stack (`link.ld`) |
| 0x1000_1000 | 0x1000_2000 | 4 KB | SRAM banks 2, 3 | PCIe BAR0 target (`IB_BASE`) |
| 0x2000_0000 | 0x2000_1000 | 4 KB | PCIe bridge registers | APB4, `fw/include/pcie_ep.h` |
| 0x2000_1000 | 0x2000_2000 | 4 KB | DMA registers | APB4, `fw/include/pcie_dma.h`, `blocks/pcie_dma/README.md` |
| 0x4000_0000 | 0x5000_0000 | 256 MB | PCIe outbound | through the ATU windows |

Other addresses in 0x0000_0000–0x0FFF_FFFF end at Croc's peripheral error
subordinate; addresses in 0x2000_0000–0x7FFF_FFFF outside these three ranges
at the user domain's error subordinate (data 0xBADCAB1E, error response);
anything else at the crossbar's error subordinate.

## PCIe side

| Item | Value |
|---|---|
| BAR0 | 32-bit memory, non-prefetchable, 4 KB → `IB_BASE` + offset |
| Outbound windows used by the SoC test | AXI 0x4000_0000 + 64 KB → PCIe 0x8000_0000; AXI 0x4001_0000 + 4 KB → PCIe 0x1_2345_0000 (64-bit) |

## Bridge registers (offset from 0x2000_0000)

| Offset | Name | Access | Content |
|---|---|---|---|
| 0x000 | ID | RO | 0x5043_4158 ("PCAX") |
| 0x004 | VERSION | RO | 0x0002_0000 |
| 0x008 | CTRL | RW | [0] OB_EN, [1] IB_EN, [10:8] MRRS (128 << n B), [31] CNT_CLR (W1S) |
| 0x00C | STATUS | RO | [0] LINK_UP, [1] MEM_EN, [2] BME, [6:4] MPS, [8] OB_IDLE, [9] IB_IDLE, [31:16] completer ID |
| 0x010 | INT_STATUS | W1C | event bits, below |
| 0x014 | INT_ENABLE | RW | same bits; irq = OR of (INT_STATUS & INT_ENABLE) |
| 0x018 / 0x01C | OB_ERR_ADDR / OB_ERR_INFO | RO / [0] W1C | first outbound error: address; [0] valid, [1] write, [7:4] code, [23:8] ID |
| 0x020 / 0x024 | IB_ERR_ADDR / IB_ERR_INFO | RO / [0] W1C | first inbound error: AXI address; [0] valid, [1] write, [5:4] resp |
| 0x028 | IB_BASE | RW | AXI base of BAR0 (bits [11:0] read 0) |
| 0x02C | IB_ERR_RDATA | RW | data returned for an inbound read that failed |
| 0x030 | IB_AXI_ATTR | RW | [2:0] AxPROT, [7:4] AxCACHE of inbound accesses |
| 0x040–0x05C | counters | RO | OB write bursts, MWr, OB read bursts, MRd, Cpl, IB writes, IB reads, errors |
| 0x100 + 0x20·n | ATU window n | RW | +0 CTRL [0] EN, +4 AXI_BASE, +8 AXI_LIMIT, +C PCIE_BASE_LO, +10 PCIE_BASE_HI |

INT bits: 0 LINK_DOWN, 1 LINK_UP, 2 OB_UNSUP, 3 OB_WR_ATU_MISS, 4 OB_RD_ATU_MISS,
5 OB_WR_NOT_READY, 6 OB_RD_NOT_READY, 7 OB_RD_UR, 8 OB_RD_CA, 9 OB_RD_POISON,
10 OB_RD_CTO, 11 OB_RD_LINK_ABORT, 12 OB_RD_CPL_ERR, 13 IB_WR_ERR, 14 IB_RD_ERR,
15–21 TL errors and further events (`blocks/pcie_ep/rtl/axi/pcie_axi_pkg.sv`).
