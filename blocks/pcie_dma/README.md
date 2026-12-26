# DMA engine: SRAM → PCIe host

`pcie_dma` reads the SoC's SRAM and writes it to the PCIe host. It makes AXI4
bursts of up to 128 bytes, and the endpoint sends each as one TLP. The CPU alone
gets one word into a TLP. Measured numbers: `docs/verification/bandwidth.md`.

| Module | |
|---|---|
| `rtl/pcie_dma.sv` | engine: OBI reads, data FIFO, AXI4 write bursts, errors |
| `rtl/pcie_dma_regs.sv` | APB4 registers and interrupt |
| `rtl/pcie_dma_pkg.sv` | register offsets and error codes |
| `rtl/axi4_wr_mux.sv` | puts the write channels of the CPU bridge and of the DMA onto the endpoint's S_AXI port |

```
SRAM ── crossbar ── obi_mux ─┬─ axi4_to_obi ◄──── host accesses (M_AXI)
                             └─ pcie_dma ── AXI4 bursts ──┐
CPU ── obi_to_axi4 ──────────────────────────── axi4_wr_mux ── S_AXI ── host
CPU ── APB4 ─┬─ PCIe registers  0x2000_0000
             └─ DMA registers   0x2000_1000
```

It moves data in one direction only. Host → SRAM needs no DMA: the host writes
SRAM itself, at the speed of the link.

## Registers

Base 0x2000_1000, 32 bits wide, byte strobes work. Driver: `fw/include/pcie_dma.h`.

| Offset | Name | Access | Reset | Content |
|---|---|---|---|---|
| 0x00 | ID | RO | 0x5044_4D41 | "PDMA" |
| 0x04 | VERSION | RO | 0x0001_0000 | 1.0 |
| 0x08 | CTRL | W1S | 0 | [0] START, [1] ABORT; reads 0 |
| 0x0C | STATUS | RO | 0 | [0] BUSY, [6:4] ERR_CODE of the last transfer |
| 0x10 | INT_STATUS | W1C | 0 | [0] DONE, [1] ERR |
| 0x14 | INT_ENABLE | RW | 0 | [0] DONE, [1] ERR |
| 0x18 | SRC | RW | 0 | source, an address in SRAM |
| 0x1C | DST | RW | 0 | destination, an address in the PCIe outbound window (0x4000_0000 …), translated by the ATU |
| 0x20 | LEN | RW | 0 | bytes |
| 0x24 | BYTES_DONE | RO | 0 | bytes of the bursts, from the start and without a hole, that went out whole and were answered OKAY. Words of a burst that an error or ABORT cut are not counted, although some may have reached the host |

| ERR_CODE | | |
|---|---|---|
| 0 | none | |
| 1 | configuration | SRC, DST or LEN not a multiple of 4, LEN 0, or the source not entirely in SRAM; nothing was moved |
| 2 | read | OBI error; the bad word and all after it are not sent |
| 3 | write | AXI error: outbound path off (`CTRL.OB_EN` of the PCIe registers), no ATU window, link down, or bus master off |
| 4 | aborted | ABORT came before the last word had left |

- Every START ends with exactly one of DONE and ERR. START clears both.
- The interrupt is the level `INT_STATUS & INT_ENABLE`: `interrupts_o[1]` of the
  user domain, CVE2 fast interrupt 5, **mcause 21**.
- `pslverr`, and no effect: an offset without a register, a write to a
  read-only register, a write to SRC, DST or LEN while BUSY, START while BUSY.
  The CPU takes an access fault.
- ABORT while idle does nothing.

```c
dma_start(src, dst, len);
while (dma_rd(DMA_STATUS) & DMA_STATUS_BUSY) ;
if (DMA_STATUS_CODE(dma_rd(DMA_STATUS)) == DMA_ERR_NONE)
    *host_flag = 1;            /* arrives after the data */
```

## Behaviour

- **Bursts** end at 128-byte boundaries of the destination. Only the first and
  the last can be shorter. So one burst is one TLP, and none crosses 4 KB.
- **Order.** DONE is set after the answer to the last burst. The endpoint
  answers when it has handed the burst to the Transaction Layer, and posted
  TLPs stay in order. A flag that the CPU writes after DONE arrives after the
  data.
- **Link down.** This order holds while the link stays up. When it goes down,
  the posted TLPs that wait in the endpoint for credits are lost although they
  were answered: up to four, two if they are full 128-byte TLPs. To be sure that
  the data has left, a driver reads a word from the host after DONE, because a
  read does not pass the posted writes, and then looks at `INT_STATUS.LINK_DOWN`
  of the PCIe registers. When the bit is set, BYTES_DONE does not count.
- **After an error** no new burst starts. AXI wants every beat of a burst that
  has started, so the rest go out with `wstrb = 0`, and the endpoint sends no
  such word to the host.
- **The source must be SRAM**, checked in hardware. A read from the outbound
  window would wait for a completion of the host. PCIe does not let that
  completion pass the host's posted writes, and those wait for the same OBI port.
- **Sharing.** Croc gives the user domain one manager port, 250 MB/s at
  62.5 MHz. Host accesses and the DMA take turns there, word by word.

## Parameters

| Parameter | In the SoC | |
|---|---|---|
| `BurstBytes` | 128 | the endpoint's maximum payload size |
| `MaxBursts` | 4 | bursts without an answer |
| `FifoDepth` | 8 | words read ahead |
| `SrcBase`, `SrcEnd` | 0x1000_0000, 0x1000_2000 | what may be read |

## Verification

`docs/verification/dma_verification.md`.
