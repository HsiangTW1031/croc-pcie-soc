# SoC verification (`blocks/soc_top/dv`)

`croc_pcie_soc` with the real CPU and software: the test firmware runs on
CVE2 and drives the PCIe endpoint through the bridges, while a PCIe
root-complex (RC) model on the TLP link plays the host. Verilator 5.052,
Accellera uvm-core 2020.3.1.

```
 croc_vip (JTAG) ── load fw, start CVE2 ──┐
                                          ▼
          ┌──────────────── croc_pcie_soc ────────────────┐
          │ CVE2 ─ OBI xbar ─ SRAM / UART / ...           │
          │            └─ user domain: obi_to_apb4 ─┐     │
          │                            obi_to_axi4 ─┤ PCIe│ TLP link   ┌──────────────────────┐
          │      OBI ◄─ axi4_to_obi ◄───────────────┤  EP ├───────────►│ RC model (UVM agent) │
          └─────────────────────────────────────────┴─────┘  + FC      │ enum, host memory,   │
                                                                       │ BAR0 traffic, checks │
                                                                       └──────────────────────┘
```

## Testbench

* `tb/tb_croc_pcie_soc.sv`: Croc's `croc_vip` loads the firmware
  (`pcie_dma_test.hex` for the tests named `soc_dma_*`, else `pcie_soc_test.hex`)
  over JTAG and starts the core. CORESTATUS (`soc_ctrl`) is watched: the
  firmware's return value ends the test.
* RC model: the link agent of the PCIe TL project (`dv/vip/pcie_rc`, copied
  unchanged, see its `VENDORED_SOURCE.md`). It enumerates the function
  (configuration reads/writes, BAR0, bus master enable, MPS / MRRS), answers
  the endpoint's memory reads from a host memory model with completions
  (delays, splitting at the RCB), returns flow-control credits, and applies
  back-pressure on the link.
* `soc_link_driver`: factory override of the RC driver's RX side, which can
  send TLPs without an idle cycle between them
  (Verilator clocking-block timing; `docs/verification/vendored_patches.md`).
* Firmware ↔ RC hand-shake through host memory (`fw/include/soc_test_proto.h`):
  the firmware writes a step code to a mailbox; the RC sequence
  (`uvm/soc_rc_seqs.sv`) waits for each step, checks what the firmware
  did, and answers; a fail code or a timeout ends the test.
* `soc_tlp_sb` (`uvm/soc_env.sv`): every request TLP from the endpoint is
  inside an ATU window, 4-DW header exactly for addresses at or above 4 GB,
  requester ID = captured bus/device/function, length within MPS / MRRS;
  completions carry the right completer ID. Every word the RC writes to BAR0
  must leave `axi4_to_obi` once, in the order sent, with its data and byte
  enables, and an assertion checks that the mux with the DMA hands it to the
  crossbar unchanged. TLP coverage (types, lengths,
  header sizes, first / last BE).

## Firmware test (`fw/tests/pcie_soc_test.c`)

| step | firmware | RC checks / does |
|---|---|---|
| 1 | reads ID and VERSION, waits for memory enable and bus master | enumerates the function |
| 2 | outbound writes (word, half-word, byte) to host memory, reads them back | host memory content |
| 3 | reads a pattern the RC put in host memory | completions, splitting |
| 4 | the same through the 64-bit window (above 4 GB) | 4-DW headers |
| 5 | waits for an inbound block from the RC in its SRAM, checks the sum, copies it to the host | BAR0 writes in random chunks, the copy |
| 6 | load and store outside every ATU window | exception (mcause 5 / 7) and the PCIe interrupt |
| 7 | checks that `IB_ERR_ADDR` is the first word that failed | 1–8 inbound words written to an address with no subordinate, and a read from it: the writes are dropped, the read completes with 0xDEADBEEF; then normal traffic again |
| 8 | checks the counters: inbound writes ≥ 8, errors = 2 | — |

The firmware returns 0 only if every step passed; the RC test passes only
if it saw every step and its own checks passed.

## Tests

| test | RC behaviour |
|---|---|
| `soc_smoke_test`        | RC defaults: 80 % `tx_ready`, completions after 2–40 cycles, half split at 64 B |
| `soc_backpressure_test` | 25 % `tx_ready`, completions after 20–200 cycles, 2 PH / 8 PD / 1 NPH credits returned slowly |
| `soc_fast_link_test`    | no back-pressure, immediate completions, no splitting, no gaps |
| `soc_ib_single_dw_test` | BAR0 traffic in 1-DW TLPs |
| `soc_perf_test`         | fast link; 64 × 128-byte writes, then reads, first to an idle SRAM bank, then to the one the CPU polls; each stream has a lowest bandwidth it must reach (`docs/verification/bandwidth.md`) |
| `soc_order_test`        | fast link; order with several posted writes on their way, see below |
| `soc_rand_test`         | every RC knob drawn from the seed |
| `soc_dma_test`          | 40 DMA jobs of every kind, RC defaults (`docs/verification/dma_verification.md`) |
| `soc_dma_backpressure_test` | the same with the slow RC of `soc_backpressure_test` |
| `soc_dma_rand_test`     | the same, every RC knob drawn from the seed |
| `soc_dma_perf_test`     | bandwidth to the host: CPU, DMA, DMA beside host writes; with lowest allowed values |

**`soc_order_test`.** The endpoint may have eight posted writes on their way.
PCIe asks that a read never passes an earlier write and that writes arrive in
order. The test sends

- 80 times a write with new data and at once a read of its last words, half of
  them across the border between two SRAM banks, and half with a second write in
  between that has some bytes disabled;
- write and read streams at the same time, in different windows;
- the firmware's block, its sum and its magic word with no read in between. As
  soon as the CPU sees the magic, it reads the words sent just before it.

It fails if it did not have at least four writes on their way, ten changes of
the SRAM bank from one cycle to the next and ten partial writes. In this SoC a read never has to wait for a
write: SRAM has answered all of them by the time the endpoint has decoded the
read. The rule in the endpoint that would hold the read back is therefore tested
in the endpoint's own testbench, which has slow subordinates
(`reports/sign_off/simulation/pcie_ip_uvm.txt`). An
assertion in the testbench checks on every run that SRAM answers each inbound
beat in the next cycle, which is why no bank can overtake another.

## Regression

`scripts/run_regression.sh` (`make -C blocks/soc_top/dv regress`):
11 tests × 10 seeds. PASS needs "TEST PASSED" from UVM, firmware return
value 0 in CORESTATUS, and no assertion or Verilator error. Report:
`reports/sign_off/simulation/soc_regression.txt`.

| test | seeds | result |
|---|---|---|
| `soc_smoke_test`        | 1–10 | 10 PASS |
| `soc_backpressure_test` | 1–10 | 10 PASS |
| `soc_fast_link_test`    | 1–10 | 10 PASS |
| `soc_ib_single_dw_test` | 1–10 | 10 PASS |
| `soc_perf_test`         | 1–10 | 10 PASS |
| `soc_order_test`        | 1–10 | 10 PASS |
| `soc_rand_test`         | 1–10 | 10 PASS |
| `soc_dma_test`          | 1–10 | 10 PASS |
| `soc_dma_backpressure_test` | 1–10 | 10 PASS |
| `soc_dma_rand_test`     | 1–10 | 10 PASS |
| `soc_dma_perf_test`     | 1–10 | 10 PASS |
| **total**               |      | **110 / 110 PASS** |
