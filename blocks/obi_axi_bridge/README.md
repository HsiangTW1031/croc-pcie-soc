# OBI ↔ AXI4 / APB4 bridges

Bridges written for this project, between Croc's OBI (no `rready`,
`UseRReady = 0`; `gnt` may depend on registered state only) and the AXI4 and
APB4 ports of the PCIe endpoint. MIT licensed.

| Module | From → to | Used in the SoC for |
|---|---|---|
| `rtl/obi_to_axi4.sv` | OBI subordinate → AXI4 manager | CPU → PCIe S_AXI (outbound) |
| `rtl/axi4_to_obi.sv` | AXI4 subordinate → OBI manager | PCIe M_AXI → crossbar (inbound) |
| `rtl/obi_to_apb4.sv` | OBI subordinate (`clk_i`) → APB4 manager (`pclk_i`) | CPU → APB bus |
| `rtl/pclk_gen.sv` | `clk_i` ÷ `Div` → `pclk_o` | the APB clock, 62.5 MHz ÷ 6 = 10.4 MHz |
| `rtl/apb4_pclk_to_clk.sv` | APB4 on `pclk` → APB4 on `clk_i` | APB bus → PCIe registers, which run on `clk_i` |
| `rtl/oab_fifo.sv` | register FIFO used by the two AXI bridges | |

## obi_to_axi4

- One OBI transaction = one single-beat AXI4 transaction, INCR, ID `AxiId`,
  `AxCACHE` / `AxPROT` from parameters.
- Write: AW at the word address, size = bus width, one W beat with
  `wstrb = be`.
- Read: a `be` that is one naturally aligned byte or half-word (or word, at
  64 bit) is a **narrow read** of that size at that address (AXI4 A3.4.1), so
  a byte load from a device does not touch the other bytes of the word. Any
  other `be` reads the whole word.
- Order: AXI4 does not order a read against a write, so only one direction
  is outstanding at a time, up to `MaxTrans` transactions; the OBI ID of each
  goes into an order FIFO. `gnt` does not depend on `req` (no combinational
  path through an upstream arbiter).
- Responses: `bready = rready = 1`; each B / R beat becomes one registered OBI
  response, `err = resp[1]` (SLVERR or DECERR).

## axi4_to_obi

```
AW FIFO --+                                    +-- B FIFO --> B
AR FIFO --+--> burst --> request queue --> OBI |
W  FIFO ------ (one beat per cycle)      rsp --+-- R FIFO --> R
                 \--> in-flight queue ---------^
```

- **Pipelined.** The next burst is loaded in the cycle the last beat of the
  current one leaves, without waiting for responses. Single-beat transactions
  therefore run as fast as a long burst: one word per cycle with `MaxTrans ≥ 4`
  and an OBI subordinate that answers in the next cycle. The PCIe endpoint sends
  every DW as a transaction of its own.
- FIXED, INCR, WRAP (len 1, 3, 7, 15); sizes 1, 2, 4 bytes. A size wider than
  the bus is answered SLVERR without OBI traffic (write: its W beats are
  dropped).
- Each beat is one OBI transaction on its word: writes with `be = wstrb`,
  reads with the lanes of the beat's size container.
- **Order.** Writes reach OBI in AW order, reads in AR order. The two directions
  alternate when both wait; AXI gives no order between them. A B is sent after
  OBI has answered the last beat of the write.
- **No overflow.** OBI has no `rready`, so responses cannot be stalled. A beat is
  issued only if its response is sure to find room: beats in flight plus the
  entries of the B FIFO (write) or the R FIFO (read) stay within `MaxTrans`.
- **Timing.** Every ready and every OBI request signal comes from registers. The
  crossbar's `gnt`, which comes late in the cycle, only moves the two-entry
  request queue.
- B is SLVERR if any beat had an OBI error; R is SLVERR for the beats that had
  one.
- Exclusive accesses are done as normal ones and answered OKAY (= exclusive
  failed, AXI4).
- Three restrictions on the manager, all met by the PCIe endpoint. Once a write
  burst is loaded, no read is started until all its W beats have come: the W data
  of an AW must not depend on read data. While a loaded read waits for room in
  the R FIFO, no write is started: taking R data must not depend on a write. While
  a loaded write waits for room in the B FIFO, no read is started: taking B must
  not depend on read data.

## The APB clock

`pclk = clk_i / Div` (`pclk_gen`, `Div` even, 50 % duty cycle, straight from a
flip-flop). The two clocks come from one source, so they are synchronous: the
paths between them are timed by STA (`create_generated_clock`), and no
synchronizer is needed. The modules work with a PCLK edge that comes before or
after the `clk_i` edge it belongs to, as clock trees can make it; the block
UVM runs both, and the case of real hardware in between.

## obi_to_apb4

- `clk_i`: a request is taken while the bridge is idle (`gnt = 1`); `gnt` stays
  0 until its answer is there.
- `pclk_i`: Setup (`psel`) → Access (`psel`, `penable`) until `pready`. The
  response is registered on `pclk_i` and handed back with a toggle.
- `pready` is looked at in the access phase only; `pstrb = be` on writes, 0 on
  reads; `paddr` = low `ApbAddrWidth` bits of the OBI address; `pprot` from a
  parameter.
- Written instead of PULP's `obi_to_apb`, which never completes with a
  subordinate that ties `pready` high (`docs/verification/vendored_patches.md`).

## apb4_pclk_to_clk

- The PCIe register block has one clock, `clk_i`. Connected to the slow APB
  directly, it would see every access phase for `Div` cycles and carry out
  each write `Div` times. Repeating a write-1-to-clear could clear an
  interrupt that arrived in between.
- In the access phase of the slow side this module runs one complete APB
  transfer on `clk_i` and holds the result until the slow side has taken it.
  With `Div = 4` and no wait states behind it, the slow side sees none either.

## Parameters in the SoC

`croc_pcie_user_domain.sv`: `obi_to_axi4` with `MaxTrans = 2`, `axi4_to_obi`
with `MaxTrans = 4`, both with an AXI ID width of 1; `obi_to_apb4` with a 12-bit APB address.

## Verification

`dv/` (UVM, Verilator): `docs/verification/bridge_verification.md`.
Lint: `verilator --lint-only -Wall` on `lint/oab_lint_top.sv`
(`scripts/run_lint.sh`).
