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

- One burst at a time; AW and AR alternate when both wait.
- FIXED, INCR, WRAP (len 1, 3, 7, 15); sizes 1, 2, 4 bytes. A size wider than
  the bus is answered SLVERR without OBI traffic (write: its W beats are
  dropped).
- Each beat is one OBI transaction on its word: writes with `be = wstrb`,
  reads with the lanes of the beat's size container.
- Requests leave through a two-entry queue, so that the crossbar's `gnt`, which
  comes late in the cycle, reaches no other logic of the bridge.
- OBI requests are pipelined up to `MaxTrans` outstanding. With no OBI
  `rready`, a read beat is issued only if the read data FIFO has room for its
  response, so R back-pressure loses nothing.
- B after the OBI response of the last beat, SLVERR if any beat had an OBI
  error; R per beat, SLVERR for the beats that had one.
- Exclusive accesses are done as normal ones and answered OKAY (= exclusive
  failed, AXI4).
- Restriction: an AR is not taken while an accepted AW still waits for W
  beats, so a manager must deliver the W data of an AW without first needing
  read data. The PCIe endpoint does.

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

`croc_pcie_user_domain.sv`: `obi_to_axi4` and `axi4_to_obi` with `MaxTrans = 2`
and an AXI ID width of 1; `obi_to_apb4` with a 12-bit APB address.

## Verification

`dv/` (UVM, Verilator): `docs/verification/bridge_verification.md`.
Lint: `verilator --lint-only -Wall` on `lint/oab_lint_top.sv`
(`scripts/run_lint.sh`).
