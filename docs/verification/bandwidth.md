# Inbound bandwidth

How fast the PCIe host can write to and read from the SoC's SRAM, how the write
path was brought up to the speed of the link, and what limits the rest.

All numbers are at the sign-off clock, 62.5 MHz, measured in simulation by
`soc_perf_test` (10 seeds, `reports/sign_off/simulation/soc_regression.txt`):
64 TLPs of 128 bytes, one directly after the other, on a partner that never
stalls. Bytes are payload. MB/s = 10⁶ bytes per second.

| stream | before | now | gain |
|---|---|---|---|
| host → SRAM, bank not used by the CPU | 35 MB/s | **222 MB/s** | 6.3 × |
| host → SRAM, CPU polls the same bank | 35 MB/s | **205 MB/s** | 5.9 × |
| host ← SRAM, bank not used by the CPU | 47 MB/s | **103 MB/s** | 2.2 × |
| host ← SRAM, CPU polls the same bank | 47 MB/s | **98 MB/s** | 2.1 × |

For comparison, the link: PCIe Gen1 x1 carries 250 MB/s after 8b/10b coding.
A 128-byte write costs 20 more bytes on the wire (framing 2, sequence number 2,
header 12, LCRC 4), so at most 216 MB/s of that is payload. **Host writes now
keep up with a Gen1 x1 link**; if the CPU uses the same SRAM bank at the same
time, they reach 95 % of it. Before, the SoC took one sixth.

222 MB/s is the SoC's own limit. The test sends a TLP every 35 cycles (3 header
and 32 data words), which would be 228 MB/s; the endpoint takes one cycle more
for each.

"Before" is the bridge and the user domain of commit `a2bacd0` under the same
test (3 seeds): 14,330 cycles for 8192 bytes written, now 2,300.

## What was slow

The endpoint's AXI manager port sends every DW as a write transaction of its
own. With one transaction at a time, each word waited for the answer to the one
before:

| cycle | |
|---|---|
| 0 | the endpoint takes the word from the TLP |
| 1 | AW and W on the AXI port |
| 2, 3 | `axi4_to_obi` takes it apart and queues the OBI request |
| 4 | OBI grant at the crossbar |
| 5 | SRAM answers |
| 6 | B on the AXI port |
| 7 | the endpoint may send the next word |

4 bytes every 7 cycles at 62.5 MHz is 35.7 MB/s, which is what was measured.

Bursts would have been one way out. They are not needed: AXI may have many
single-beat transactions on their way, and a stream of those moves one word per
cycle too. The endpoint already supports it, as a parameter. So the IP is
unchanged.

## What was changed

1. **`axi4_to_obi` is a pipeline.** It takes the next transaction in the cycle
   the last beat of the current one leaves, without waiting for an answer
   (`blocks/obi_axi_bridge/README.md`).
2. **`IB_WR_MAX` 1 → 8, `IB_RD_MAX` 2 → 8**, the words the endpoint may have on
   their way. More than the seven cycles of the round trip is enough.
3. **`MaxTrans` of `axi4_to_obi` 2 → 4**, its OBI transactions on their way.
4. **W FIFO of four entries, not two.** The first version reached only 171 MB/s.
   The endpoint raises AW and W together, the W beat then waits two cycles for its
   AW to pass the AW FIFO, and a two-entry FIFO was full in every fourth cycle.
   The block test had not shown it, because its driver treated AW and W as
   independent. `oab_a2o_stream_pair_test` now drives them together; a mutant
   with the two-entry FIFO fails it.

## Is the order still right?

PCIe says that posted writes arrive in order and that a read does not pass an
earlier write. A driver depends on it: it writes data, then a flag.

With one write at a time this is free. With eight it holds only if everything
behind the port keeps the order. The endpoint's documentation asks for exactly
that before `IB_WR_MAX` may be raised. Here:

- all inbound traffic goes through one bridge and one OBI port;
- `axi4_to_obi` sends writes in the order of their AW;
- every SRAM bank answers in the cycle after the grant, so no bank overtakes
  another (a slower one could not either: Croc's `obi_demux` does not switch to
  another subordinate until the current one has answered);
- the endpoint sends a read only after the B of every earlier write.

| what is checked | where | fault it was tried with |
|---|---|---|
| every inbound word reaches the crossbar once and in the order sent | SoC scoreboard, every SoC test | S1: a FIFO of the bridge gives the newer of two entries first |
| SRAM answers every inbound beat in the next cycle | testbench assertion, every SoC test | S2: SRAM answers writes one cycle later |
| a read right after a write; data, then flag, seen by the CPU | `soc_order_test` | |
| a read waits for the earlier writes | the endpoint's own UVM, 49 tests at `IB_WR_MAX = 8` | the wait removed |

Reports: `oab_mutation.txt` and `pcie_ip_uvm.txt` in
`reports/sign_off/simulation/`. In this SoC two rules never have to act:
the one of `obi_demux`, and the last one, because SRAM has answered every write
by the time the endpoint has decoded the read. The first is read from the code,
not tested.

## What limits the rest

- **Host reads, 103 MB/s.** The endpoint handles a read in steps: collect up to
  128 bytes from the bus, then send the completion, then the next. Collecting
  and sending each take a little more than 32 cycles, and they do not overlap,
  which gives about 77 cycles for 128 bytes. The bridge no longer limits this.
  More would need a second completion buffer inside the endpoint.
- **CPU → host.** Every store of the CPU becomes a TLP with one word of payload.
  Writing much data to the host needs a DMA engine with AXI bursts at the
  endpoint, which then become 128-byte TLPs. Croc's optional iDMA alone would not
  do it: it writes over OBI, and `obi_to_axi4` makes every word a transaction of
  its own.
- **A real link** also carries ACK and flow-control packets, and the host adds
  its own gaps. The numbers here are what the SoC can take, not what a system
  would show.
