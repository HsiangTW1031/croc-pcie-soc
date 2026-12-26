# CDC (Clock Domain Crossing) and RDC Methodology

How the clock and reset domain crossings of `croc_pcie_soc` were found and
checked. Everything runs with `scripts/run_cdc.sh`; results are in
`reports/sign_off/cdc/`, the summary in `cdc_summary.txt`.

There is no commercial CDC tool here (SpyGlass, Questa CDC), and the
open-source tools have no CDC pass. This project checks the crossings in four
ways, each of which sees something the others cannot:

| part | question | how |
|---|---|---|
| structure | Where are the crossings, and is each one built correctly? | `cdc_check.py` on the RTL **and** on the synthesized netlist |
| delay | Does a bus settle before the other side reads it? | OpenROAD, placed design |
| simulation | Does the protocol survive metastability, skew, any clock ratio, resets? | random test of the CDC block with a metastability model |
| SoC | Does the whole path work with it? | firmware loaded over JTAG, PCIe smoke test |

## 1. Clocks

| Clock | Source | Constraint | Registers | Relation |
|---|---|---|---|---|
| `clk_sys` | pin `clk_i` | 16 ns (sign-off) | 27,217 in the RTL, 6 SRAM macros | |
| `clk_apb` | `clk_i` ÷ 6, `pclk_gen` | generated clock, 96 ns | 84 of those | **synchronous** to `clk_sys` |
| `clk_jtg` | pin `jtag_tck_i` | 25 ns | 289 (one on the falling edge: TDO) | asynchronous |
| `clk_rtc` | pin `ref_clk_i` | 50 ns | none | asynchronous |

The APB clock comes out of a flip-flop on `clk_i`, so every edge of it has a
fixed relation to an edge of `clk_i`. The paths between the two are ordinary
timed paths and need no synchronizer. "Slower" does not mean "asynchronous".

`ref_clk_i` clocks nothing. The CLINT samples it as data to count time.

The PCIe link pins are defined to be synchronous to `clk_i`
(`docs/architecture.md`). They have no synchronizers. A PHY or a data link
layer on its own clock must not be connected to them directly.

## 2. The crossings

`cdc_check.py` is not told where the crossings are. It traces the clock of
every flip-flop and SRAM to its pin, traces every data and reset pin back to
its sources, and lists each one that depends on another domain or on an
asynchronous pin.

| from → to | what | circuit | where |
|---|---|---|---|
| `ref_clk_i` → sys | 1 bit | 2-stage synchronizer, then edge detection | `i_clint` |
| `uart_rx_i` → sys | 1 bit | 2-stage synchronizer; the loopback multiplexer is in front of it | `i_uart` |
| `gpio_i` → sys | 16 × 1 bit | 2-stage synchronizer each | `i_gpio` |
| jtag → sys | DMI request, 41 bits | 2-phase handshake, 3-stage synchronizers | `dmi_cdc.i_cdc_req` |
| sys → jtag | DMI response, 34 bits | 2-phase handshake, 3-stage synchronizers | `dmi_cdc.i_cdc_resp` |
| both ways | clear phase, 4 × 2 bits | 4-phase handshake, 2-stage synchronizers | `cdc_reset_ctrlr` in each |
| `rst_ni` → sys | reset | asserted at once, released through 4 stages | `i_rstgen` |

That is 30 synchronizers and 6 buses, all in Croc's code. **The bridges and
the PCIe endpoint add no crossing.**

## 3. Structure: `cdc_check.py`

### Rules

A **single bit** must go, without any logic, into the first of at least two
flip-flops in a row on the same clock edge, and nothing else may read the
stages before the last. Logic in front is accepted only if the asynchronous
bit has a single path through it and every other input is in the capturing
domain, so that it cannot glitch by itself. This happens once, at the UART
loopback multiplexer.

A **bus** cannot be synchronized bit by bit: the bits would arrive in
different cycles. It needs a request that is synchronized and tells the other
side when to read. For every bus the script proves with a SAT solver (z3), on
the gates:

| proof | statement |
|---|---|
| hold | While the qualifier is 0, the bus cannot reach the D pin, **not even as a glitch** (three-valued evaluation with the bus at X) |
| enter | The capturing side starts to look at the bus only after the synchronized request |
| stable | The bus is clocked to a new value only when the protocol allows it |
| never | The register states that "stable" leaves out cannot be reached |
| open | The bus does get through when the qualifier is 1, so "hold" is not trivially true |

It also checks that the qualifier really is the synchronized request launched
next to the bus, and that the acknowledge comes back from that receiver.

Further rules: one source must not feed two synchronizers; synchronized
signals that meet in one cone need a written reason; every reset pin must come
from a reset synchronizer or have a written reason; every port needs a domain.
All reasons are in `blocks/soc_top/cdc/scripts/cdc_config.py`.

### Why also on the netlist

Synthesis may break a correct CDC. It can merge or duplicate registers of a
synchronizer, move logic in front of it, or build a hold multiplexer that has
the right function but glitches. The netlist run finds the crossings again
from scratch in the standard cells.

### Is the checker itself any good?

Each run on the RTL breaks the design in 16 ways, for example one
synchronizer stage less, a bus captured without its request, a hold path with
the same function that can glitch, a clock gated by logic. Each fault must be
reported **by the rule meant for it**. All 16 are.

An independent review read the checker for designs that it would wrongly pass
and found six holes: a sender that acknowledges itself, a stage on the
inverted clock, a clock gated by the divided clock, synchronizers meeting at an
output pin, an SRAM output as a source, and asynchronous resets of a bus
register. None of the first five occurs in this design; the last one is the
residual risk in section 7. All six are closed now, and four of them are among
the 16 faults.

## 4. Delay and constraints

### A constraint error found on the way

Croc's constraints cut the three clocks with `set_clock_groups -asynchronous`
and set a 3 ns `set_max_delay` on the CDC cells. In OpenSTA the clock groups
win. The limit was therefore **never checked on a path between the clocks**.
It did apply to paths inside one clock that share the cells: the setup slack
of +0.016 ns that this project reported before was such a path, `clk_sys` to
`clk_sys`, and not a real limit.

`blocks/soc_top/constraints/croc_pcie_soc.sdc` now does not cut `clk_sys` from
`clk_jtg`. Every path between them has a maximum delay:

- 5 ns for requests, acknowledges and the DMI words;
- one period of the capturing clock for everything else. This is for the clear
  phases, which reach hundreds of registers through logic.

Hold is not checked between the two; it has no meaning there.

### What the handshake needs

A bus and its request are launched together. The request needs *n* flip-flops
to get through, and the bus is read at the edge after that, so the bus has at
least *n* periods of the capturing clock to settle. `sta_cdc.tcl` measures the
real delay of every crossing on the placed design and compares
(`cdc_delay.txt`):

| crossing | capturing registers | under a constraint | longest delay | allowed |
|---|---|---|---|---|
| requests and acknowledges sys → jtag | 6 | 6 | 0.46 ns | 25.00 ns |
| requests and acknowledges jtag → sys | 6 | 6 | 0.67 ns | 16.00 ns |
| DMI request data (2-phase) | 41 | 41 | 0.81 ns | 48.00 ns |
| DMI request channel, clear phase half a → b (4-phase) | 598 | 598 | 4.88 ns | 32.00 ns |
| DMI request channel, clear phase half b → a (4-phase) | 52 | 52 | 2.81 ns | 50.00 ns |
| DMI response data (2-phase) | 34 | 34 | 0.72 ns | 75.00 ns |
| DMI response channel, clear phase half a → b (4-phase) | 86 | 86 | 3.49 ns | 50.00 ns |
| DMI response channel, clear phase half b → a (4-phase) | 45 | 45 | 2.92 ns | 32.00 ns |

With the old constraints the same query found no constrained path at all.

## 5. Simulation: `tb_dmi_cdc.sv`

An RTL simulation always samples the old value at a clock edge, so it never
shows a CDC bug. This test makes the bad cases happen:

- **Metastability** (`sync_meta.sv`): if the input of a synchronizer changes
  within 0.5 ns of the clock edge, the first stage settles at random to the
  old or the new value.
- **Skew** (`cdc_wire.sv`): every bit between the domains is late by its own
  random delay, up to the 5 ns of the constraints. A request can overtake its
  data.
- **Clock ratios** from 1:16 to 16:1, equal and almost equal periods, and
  jitter, new in every round.
- **Events** while items are in flight: TAP clear, TRST, system reset, and a
  clear together with a reset.

Checked: every item arrives once, in order and unchanged; after an event
nothing older than the event arrives, and the channel works again.

| 20 seeds | |
|---|---|
| clock pairs | 1,200 |
| requests | 52,506 |
| samples settled at random | 9,021, in 12 synchronizers, at least 152 in each |
| errors | 0 |

The same test on four broken copies of the CDC must fail, and does:

| fault | what the test sees |
|---|---|
| receiver uses the request without its synchronizer | words mixed from old and new bits |
| sender does not wait for the acknowledge | words overwritten |
| channel not isolated during a clear | old items after the clear |
| clear request of the other side ignored | the channel hangs |

## 6. The SoC with metastable synchronizers

The SoC testbench is built with `sync_meta.sv` in place of `sync.sv`, for three
pairs of clock periods. The whole firmware is loaded over JTAG, through the DMI
CDC, and then the PCIe smoke test runs.

| clocks | system clock | TCK | samples settled at random | result |
|---|---|---|---|---|
| equal | 50 ns | 50 ns | 3,168 | PASS |
| fast TCK | 50 ns | 17 ns | 105 | PASS |
| slow TCK | 25 ns | 131 ns | 150 | PASS |

The simulated system clock is not the 16 ns of the sign-off. What matters for
a crossing in simulation is the ratio of the two periods; the delays at 16 ns
are checked in section 4.

## 7. Resets

- **System:** `rst_ni` is asserted asynchronously and released through a
  4-stage synchronizer. The registers on the APB clock use the same reset. The
  first APB clock edge comes three `clk_i` cycles after the release.
- **JTAG:** `jtag_trst_ni` resets the TCK registers directly. IEEE 1149.1 has
  the probe hold TMS at 1 while it releases TRST. The checker computes which
  registers can change at the first TCK edge after that: 11. Six are first
  stages of synchronizers. The others are single bits, for which one cycle
  later does no harm; the reasons are in the report.
- **One side reset, the other running:** `cdc_reset_ctrlr` isolates and clears
  both sides in step. The simulation does this with 299 TRST and 588 system
  reset events.

### Known residual risk

The reset of one side sets its clear phase to the first step at once. If a
**second** reset (or TRST) comes while an earlier clear sequence is still
running, the 2-bit phase can change just as the other side reads it. The
window is a few cycles inside a sequence of at most 52 periods of the slower
clock. The possible result is one lost debug access, from which `dmihardreset`
recovers. It cannot create a false one. It exists only in the debug path, in
Croc's unmodified code, and is not covered by the proofs or by the simulation.
A probe avoids it by not pulsing TRST again within that time.

## 8. What this does not show

- **Mean time between failures.** The process data for it (metastability time
  constants of the flip-flops) is not in the PDK. The stage counts, 2 to 4, are
  the usual ones for these frequencies.
- **Software use of the GPIOs.** Each pin is synchronized by itself. Software
  that reads several pins as one number may see them change in different
  cycles.
- **Signals that meet after a further register.** The convergence rule looks at
  one cone at a time.
- **Test mode.** The checks run with `testmode_i = 0`.

## Reproduce

```bash
scripts/run_cdc.sh
```

`structure` needs the netlist of `scripts/run_synth.sh`, and `delay` the
checkpoint of `scripts/run_sta.sh placed`. One part alone:

```bash
scripts/run_cdc.sh structure
```
