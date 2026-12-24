# Bridge verification (`blocks/obi_axi_bridge`)

The bridges of the user domain, verified together in one UVM
testbench (`blocks/obi_axi_bridge/dv`), Verilator 5.052 with Accellera
uvm-core 2020.3.1.

| bridge | role in the SoC | DUT parameters (default build) |
|---|---|---|
| `obi_to_axi4`  | CVE2 → PCIe outbound (S_AXI)   | 32-bit, AXI ID 4 bits (SoC: 1), MaxTrans 4 |
| `axi4_to_obi`  | PCIe inbound (M_AXI) → Croc's crossbar | 32-bit, AXI ID 4 bits (SoC: 1), MaxTrans 4 |
| `obi_to_apb4`, `pclk_gen` | CVE2 → APB bus on PCLK | 12-bit address, PCLK = clk ÷ 4 (÷ 6 in m2, as in the SoC) |
| `apb4_pclk_to_clk` | APB bus on PCLK → PCIe registers on `clk` | in the m2 and m1 builds |

## Testbench

```
          OBI mgr agent ──► obi_to_axi4 ──► AXI sub agent (memory model, errors, wait states)
          AXI mgr agent ──► axi4_to_obi ──► OBI sub agent (memory model, errors, gnt/rvalid delays)
          OBI mgr agent ──► obi_to_apb4 ──► APB sub agent (wait states, pslverr)            m4
                            obi_to_apb4 ──► apb4_pclk_to_clk ──► APB sub agent            m2, m1
```

* **Agents** (`uvm/oab_*_agent.sv`): an OBI manager / subordinate, an AXI4
  manager / subordinate and an APB4 subordinate, each with a monitor.
  Delays, error rates and back-pressure come from per-test configuration.
* **Scoreboards** (`uvm/oab_scoreboard.sv`):
  * `o2a_sb`: every OBI request has one AXI transaction with the same
    address footprint (a byte or half-word load is a narrow AXI read of that
    size at that offset; other reads and all writes are full words), data,
    strobes and response; error responses become `obi err`.
  * `a2o_sb`: every AXI burst (INCR, FIXED, WRAP, narrow sizes) becomes the
    expected OBI beat sequence; read data and write data per byte lane;
    SLVERR on an error beat; bursts with an unsupported size are answered
    with SLVERR and no OBI access. It also checks that the bridge never has
    more OBI requests outstanding than its `MaxTrans`.
  * `o2p_sb`: one APB transfer per OBI request, address, data, strobes,
    `pslverr` → `obi err`.
* **Interface assertions** (`if/*.sv`): AXI valid/payload stability until
  handshake on all five channels, APB setup → access order, `psel`
  rising only into a setup phase, access phase ending only on `pready`,
  `penable` never without `psel`, read strobes zero, OBI request stability
  until `gnt`, no X on any handshake or payload in use. Sampled
  `@(negedge clk)` (Verilator samples concurrent assertions after the edge;
  see `vendored_patches.md`), except on the PCLK port in front of
  `apb4_pclk_to_clk`: its `pready` settles in the second half of the PCLK
  cycle, so it is sampled at the rising edge. So is the APB agent's port in
  the m1 build, where the early PCLK edges fall just before a `clk` edge.
* **Coverage** (`uvm/oab_coverage.sv`): request kinds × byte enables, read
  footprints (byte / half-word / word), outstanding depth (empty / mid /
  full against `MaxTrans`), request spacing, AXI burst type × size,
  direction × length range (up to 256 beats), handshake orders, APB wait states and errors.
* **Watchdog**: every test's stimulus runs under a timeout
  (`stim_timeout_cycles`); a hang is a `UVM_FATAL`, not a silent end.

## Tests

| test | what it does |
|---|---|
| `oab_smoke_test`            | a few transfers through each bridge |
| `oab_o2a_rand_test`         | random OBI reads / writes, all byte enables |
| `oab_o2a_outstanding_test`  | back-to-back requests, slow AXI: fills `MaxTrans` |
| `oab_o2a_err_test`          | AXI SLVERR / DECERR responses |
| `oab_a2o_incr_test`         | INCR bursts, all lengths |
| `oab_a2o_fixed_wrap_test`   | FIXED and WRAP bursts |
| `oab_a2o_narrow_test`       | 8- and 16-bit beats, unaligned starts |
| `oab_a2o_bad_size_test`     | beat size above the bus width |
| `oab_a2o_err_test`          | OBI errors inside bursts |
| `oab_a2o_backpressure_test` | slow `bready` / `rready`, slow OBI |
| `oab_a2o_long_test`         | 256-beat bursts, 4 KB boundary |
| `oab_o2p_rand_test`         | random APB transfers, wait states, `pslverr` |
| `oab_rand_all_test`         | all three bridges at once, everything random |

## Regression

`scripts/run_regression.sh` (`make -C blocks/obi_axi_bridge/dv regress_all`):
13 tests × 5 seeds on three builds, which differ in `MaxTrans` of the two
AXI bridges, 4 (default), 2 (the SoC's value) and 1 (no pipelining), and in
the APB clock.
Report: `reports/sign_off/simulation/oab_regression.txt`.

| build | runs | result |
|---|---|---|
| m4 (MaxTrans 4; PCLK ÷ 4, late edges, APB agent on PCLK) | 65 | 65 PASS |
| m2 (as in the SoC: MaxTrans 2; PCLK ÷ 6, `apb4_pclk_to_clk`, APB agent on `clk`; edges as in hardware) | 65 | 65 PASS |
| m1 (corners: MaxTrans 1; PCLK ÷ 2, early edges, `apb4_pclk_to_clk`) | 65 | 65 PASS |

**The APB clock.** The scoreboard matches one APB transfer to each OBI
transaction, so a transfer that is carried out twice, or lost, is an error.
Every PCLK edge belongs to a `clk` edge, and the builds differ in which value
the two sides sample from each other there:

| `PCLK_EDGE` | PCLK edge | PCLK registers see | `clk` registers see |
|---|---|---|---|
| 0 (m2) | same time | old `clk` values | old PCLK values |
| 1 (m4) | 1 ns late | **new** `clk` values | old PCLK values |
| 2 (m1) | 2 ns early | old `clk` values | **new** PCLK values |

Case 0 is the hardware: the hold checks of STA guarantee it. Case 1 is what an
RTL simulation of a divided clock does, the SoC testbench's too. The bridges
must work with all three; the testbench checks at every edge that it really
gives the case it was built for.

Coverage of `oab_rand_all_test`, seed 1, m4: cg_o2a_txn 100 %, cg_o2a_req
100 %, cg_a2o_burst 98.15 %, cg_a2o_hs 100 %, cg_o2p 100 %. The missing
bin, 1 of 54, is a WRAP burst with a size above the bus width. The test does
not generate it, and the bin is an `ignore_bins`, which Verilator still counts.

## Review and fault injection

* An adversarial review of the RTL and the testbench raised 14 findings,
  all confirmed, none of them a functional RTL bug: coverage bins that
  could not be hit, checks that were missing (APB setup phase, W beats left
  over, OBI outstanding limit), the 4 KB constraint, the 256-beat length,
  a stimulus watchdog. All were fixed. One review point became a design
  change: byte and half-word loads are now narrow AXI reads (`arsize`
  below the bus width), so a read never touches bytes it did not ask for.
  `axi4_to_obi` serialises AW and AR (one burst at a time); this is
  documented in its header and in `blocks/obi_axi_bridge/README.md`.
* Mutation check (`reports/sign_off/simulation/oab_mutation.txt`): 12 faults
  injected one at a time into the RTL; every one made the regression fail.

  | mutant | fault | caught by |
  |---|---|---|
  | M1 | WRAP burst addressed as INCR | A2O scoreboard (beat address) |
  | M2 | read data FIFO space not reserved before a read | RTL assertion `a_rf_room` |
  | M3 | AXI error response bit 0 taken as OBI `err` | O2A scoreboard |
  | M4 | reads and writes outstanding at the same time | O2A scoreboard, RTL assertion |
  | M5 | APB `pstrb` not zero on reads | APB interface assertion |
  | M6 | narrow AXI beat issued with all byte enables | A2O scoreboard |
  | M7 | APB transfer completed in the setup phase | APB interface assertion |
  | M8 | OBI error not reflected in `bresp` | A2O scoreboard |
  | M9 | `apb4_pclk_to_clk` does not stop after the transfer (a write would run again) | APB interface assertion |
  | M10 | `obi_to_apb4` takes a new request before the answer | OBI monitor (`rid`) |
  | M11 | `apb4_pclk_to_clk` answers before the transfer is done | APB interface assertion |
  | M12 | `axi4_to_obi` drops a queued request without `gnt` | OBI interface assertion (request held until `gnt`) |

  Three more in the SRAM receive FIFO (`blocks/soc_top/dv/rx_fifo`): an entry
  that overtakes older ones, a queue that overflows, a wrong flag group. The
  random test finds each.
## Lint

`scripts/run_lint.sh`: `verilator --lint-only -Wall` on the bridges,
no warning (`reports/sign_off/lint/bridges_lint.txt`; waivers in
`blocks/obi_axi_bridge/lint/waiver.vlt`).
