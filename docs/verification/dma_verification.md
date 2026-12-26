# Verification of the DMA engine

## Block level

`blocks/pcie_dma/dv`, run by `scripts/run_regression.sh`. Report:
`reports/sign_off/simulation/dma_regression.txt`.

```
APB tasks ── pcie_dma ─┬─ OBI subordinate agent (source memory)
                       └─ axi4_wr_mux ── AXI4 subordinate agent ("the host")
AXI4 manager agent ("the CPU") ─┘
```

The OBI and AXI4 agents, with their protocol assertions, are those of the
bridges. The scoreboard knows SRC, DST and LEN and checks:

- every source word is read once and in order, and nothing else;
- every burst is exactly the next piece, up to the 128-byte boundary;
- a word is written with the data that was read. A word whose read failed is
  never written, and after the first empty beat all are empty;
- an empty beat, and every error code, has a cause; ABORT with two or more words
  left must end the transfer;
- after an error or ABORT no new bursts start, except those already in the
  registers;
- DONE exactly when all bytes were confirmed; BYTES_DONE; the code is that of the
  first error;
- the CPU's writes pass the mux unchanged and in order.

| test | what it does |
|---|---|
| `dma_smoke_test` | three transfers, one of them the whole 8 KB |
| `dma_regs_test` | reset values, strobes, refused accesses, writes while busy, clear in the cycle in which a transfer ends |
| `dma_align_test` | each of the 32 starts within a burst, with 1 to 70 words |
| `dma_rand_test` | random transfers, random `gnt`, latency, `ready` and B delay |
| `dma_cfg_err_test` | each rule of ERR_CODE 1 alone, at its limit and just inside |
| `dma_rd_err_test`, `dma_wr_err_test` | one failing word or burst at a random place |
| `dma_abort_test` | ABORT at random times, a quarter of them within a few cycles of the last word |
| `dma_perf_test` | one word per cycle plus at most 24 cycles (limit checked in the SoC build only; the smallest needs four cycles per word) |
| `dma_mix_test`, `dma_mix_heavy_test` | the CPU writes through the mux meanwhile |
| `dma_rand_all_test` | errors, ABORT and CPU traffic at once |

12 tests × 5 seeds on two builds: as in the SoC, and the smallest (16-byte bursts,
one at a time, one word read ahead). **120 / 120 PASS.**

## SoC level

`blocks/soc_top/dv/uvm/soc_dma_seqs.sv` with the firmware
`fw/tests/pcie_dma_test.c`. The root-complex model fills SRAM through BAR0 and
gives the firmware a job, the firmware runs the DMA, and the model compares its
host memory, with 40 words on each side of the transfer that must not change.
40 jobs per run; every kind at least once:

- a transfer, by interrupt or by polling; to a 64-bit host address;
- with host reads and writes of SRAM at the same time;
- while the CPU stores to and loads from the host, and with one of those stores
  failing. The test counts the cycles in which both want the write mux;
- a refused configuration (a source beyond SRAM in every run); no ATU window; a transfer that runs out of its window;
- ABORT; bus master switched off before and in the middle of a transfer;
- the source in the firmware's own code (bank 0), compared by the CPU;
- a copy loop of the CPU;
- last, the link goes down in the middle of a transfer.

Each complete transfer must have used one TLP per 128-byte block, and all its
words must have been on the link before the firmware's flag.

`soc_dma_perf_test` measures the rates and fails below 200 MB/s for the DMA alone
and below 100 MB/s while the host writes. Four tests × 10 seeds, part of the SoC
regression.

## Review and fault injection

An independent review of the RTL, the integration and the tests, with every
finding checked by a second reviewer, found no error in the data path. It
changed:

- the registers ignore `paddr[1:0]`, like the PCIe registers: the debug module
  puts the byte offset of a narrow access there;
- the order after DONE is now documented with its limit, a link that goes down;
- two mux assertions that could never fail check the ports instead;
- the scoreboard accepted a DMA that ignored a late ABORT, or that kept on
  starting empty bursts after an error;
- the SoC tests had no CPU store during a transfer, no bus master change and no
  link down in the middle of one;
- the abort test never reached the end of a transfer.

A second review compared the documents, the driver and the scripts with the code.
It corrected this specification in three places (what a link that goes down can
take with it, the causes of ERR_CODE 3, what BYTES_DONE counts) and two tests: the
ABORTs meant for the last word came too late to have an effect, and the SoC test's
weights for the kinds of job did nothing in Verilator.

Fault injection, one at a time (`reports/sign_off/simulation/dma_mutation.txt`):

| mutant | fault | caught by |
|---|---|---|
| D1 | bursts not cut at the 128-byte boundary | scoreboard |
| D2 | reads without room in the data FIFO | RTL assertion `a_df_room` |
| D3 | DONE before the last answer | RTL assertion `a_all_done` |
| D4 | the word of a failed read is written | scoreboard |
| D5 | data goes on after an error | scoreboard |
| D6 | an ABORT near the end is ignored | scoreboard |
| D7 | an interrupt cleared in the cycle in which it is set gets lost | `dma_regs_test` |
| D8 | source window one word too long | RTL assertion `a_src` |
| D9 | BYTES_DONE counts on after a failed burst | scoreboard |
| D10 | the mux is not fair | RTL assertion `a_fair` |
| D11 | an answer goes to both managers | RTL assertion `a_b_expected` |
| D12 | new bursts are started after an error or ABORT | scoreboard |
| D13 | SRC can be written during a transfer | `dma_regs_test` |
| D14 | a later error replaces the code of the first | scoreboard |
| S4 | in the SoC, the DMA interrupt is not connected | `soc_dma_test` (timeout) |
| S5 | in the SoC, the source window reaches beyond the SRAM | `soc_dma_test` (a refused job is carried out) |

D12 and D14 survived at first. The transfers of `dma_abort_test` were so short that
nearly all bursts were already out, and nothing checked which error came first. Now
a quarter of its transfers are up to 6000 bytes long, and the scoreboard compares the
code with the order of the errors at the ports. Every run of `dma_rand_all_test` must
have had such cases. S5 survived at first as well, because the only refused job of that run
had another fault. Now the first refused job of every run has a source outside the SRAM.
