# Formal LEC (Logic Equivalence Check) Methodology

The LEC proves that the synthesized netlist
(`blocks/soc_top/syn/out/croc_pcie_soc_yosys.v`) implements the RTL that was
verified in simulation. It uses open-source tools only:
[Yosys EQY](https://github.com/YosysHQ/eqy) for the SoC, and Yosys with ABC
for three modules that EQY's SAT strategies handle badly: the PCIe receive
FIFO and the two address translation units. It runs with `scripts/run_lec.sh`, and results are
in `reports/sign_off/lec/`.

| file | content |
|---|---|
| `blocks/soc_top/lec/scripts/prep_gold.tcl` | the RTL (gold side), elaborated as the synthesis flow reads it |
| `blocks/soc_top/lec/scripts/prep_gate.tcl` | the netlist (gate side), with functional models of the standard cells |
| `blocks/soc_top/lec/scripts/gold_merges.tcl` | (sourced by `prep_gold.tcl`) the synthesis flow's optimisation passes on a copy of the gold side, to find the registers synthesis merged |
| `blocks/soc_top/lec/scripts/lec_names.py` | gives both sides the same flip-flop names and hides every other internal name |
| `blocks/soc_top/lec/scripts/lec_cec.sh`, `lec_cut.py` | the 2048-word receive FIFO and the two address translation units: both sides cut at the flip-flops, combinational check with ABC |
| `blocks/soc_top/lec/croc_pcie_soc_rx.eqy` | EQY run 1: `pcie_tl_rx`, with the receive FIFO as a black box |
| `blocks/soc_top/lec/croc_pcie_soc.eqy` | EQY run 2: the rest of the SoC, with `pcie_tl_rx` as a black box |
| `blocks/soc_top/lec/scripts/lec_report.py` | per-partition results → `lec_partitions.txt`, `lec_counts.txt` |

## What EQY proves

EQY pairs nets of the two designs by name. It cuts both designs at the
paired nets into small *partitions* and proves each partition equivalent,
for every input sequence and from any start state:

- `sat` strategy: Yosys SAT, induction depth 5;
- `pdr` strategy (first fall-back): ABC's PDR through SymbiYosys, an
  unbounded proof;
- `sby` strategy (second fall-back): SymbiYosys with yices, induction
  depth 20.

A partition passes if any strategy proves it. The design passes only if
every partition passes. Partitions that contain only SRAM macros are not
proved: the four `RM_IHPSG13_1P_512x32` macros are black boxes on both
sides, and only their pins are compared.

The method makes the cut points **exactly the flip-flops and the module
ports**. All combinational logic between them is compared as a whole. This
means ABC can restructure the logic freely and the proof still holds,
because no internal net of the logic is assumed to correspond to anything
on the other side.

## Preparing the gold side (RTL)

`prep_gold.tcl` must reach the same structure as the synthesis flow
(`blocks/soc_top/syn/scripts/yosys_synth.tcl`), but without optimising the
logic:

1. **Same front end.** It reads the same file list (`soc_syn.f`) with the
   same `read_slang` options and keeps the same module hierarchy
   (`blocks/soc_top/syn/scripts/kept_modules.tcl` is shared with
   synthesis). Using a different front end or file list would elaborate a
   different design.
2. **Same structural steps.** These are `proc`, `memory -nomap` /
   `memory_map` (the FIFOs become flip-flop arrays, as in synthesis) and
   `flatten` of the modules that are not kept.
3. **Same register names.** `opt_clean -purge` keeps one name per net,
   chosen by the same rule as in synthesis. Flip-flops are made 1-bit
   (`simplemap`, `splitnets`) and are named `<register>_reg`, like
   `rename -wire -suffix _reg` in the synthesis flow.
4. **Same flip-flop kinds.** `dfflibmap` used only `DFFQX1` (no reset) and
   `DFFRQX1` (asynchronous reset to 0). A register that resets to 1 is
   therefore an *inverted* `DFFRQX1` in the netlist, with inverters on D and
   Q. `dfflegalize -cell $_DFF_P_ x -cell $_DFF_PN0_ x` builds the same
   inverted flip-flop on the gold side, so the two sides store the same
   value in every flip-flop. Before that, `opt_dff -nodffe -nosdff` turns
   slang's async-load flip-flops (`$aldff` with a constant) into async-reset
   flip-flops, as synthesis does. Initial values are removed, since the
   netlist has none.

## Preparing the gate side (netlist)

`prep_gate.tcl` reads the netlist with `keep_hierarchy` on every module. It
reads the standard cells as functional models
(`read_liberty -ignore_miss_func`) and the SRAMs as black boxes
(`read_liberty -lib`). The library cells are then flattened into their
logic. Their internal pin names (`*_reg.Q`, `IQ`) are tagged and hidden, so
they cannot clash with the RTL names.

## Names: `lec_names.py`

EQY matches by name. A plain run therefore matches far too much (every
combinational net that happens to keep its name) and far too little
(registers that the two flows name differently). `lec_names.py` fixes both
problems:

- Every flip-flop output gets the name `lecq.<register>`, taken from the
  flip-flop cell name.
- Some RTL registers have a different name in the netlist, because the
  synthesis flow kept another of the net's names. Those registers take the
  netlist name when that name was one of their aliases before clean-up
  (`gold_aliases.il`).
- Every other non-port name is made private. Otherwise EQY would cut at a
  combinational net that ABC had restructured. This produced false
  `UNKNOWN` results during bring-up.
- Each output port is driven through a `keep` buffer from a private net.
  The port is compared, but the logic inside the module is not cut at it.
  Without this, one side reading the port and the other reading the
  flip-flop behind it would break the proof.
- Every one-bit input pin of a submodule cell is driven through its own
  `keep` buffer, and nothing else reads that buffer's output. EQY cuts a
  module at the input pins of its submodules. If the module's other logic
  read a pin's net, it would see a free input there instead of the net's
  function. This happened in bring-up: the netlist computed the length
  FIFO's `wr_en` from the receive FIFO's `wr_en` net (`… && rx_eop`), the
  RTL did not, and EQY reported both nets as different. The same rule
  covers an input port wired straight to a submodule pin, which EQY cannot
  partition at all (its output would be its own input). An example is the
  upper bits of `ib_base` into the inbound write queue of `pcie_axi_ib`.
- A register that synthesis merged with another one is paired with the
  survivor. `opt_merge` merges two flip-flops with the same next state and
  the same reset value, so the RTL has both and the netlist one. Examples
  are bits 0 and 1 of `hdr_len` in `pcie_tl_rx` (it holds 3 or 4), and
  CVE2's duplicate instruction register for the ALU (`instr_rdata_alu_id_o`,
  merged with `instr_rdata_id_o`). The netlist net of the survivor gets the
  twin's `lecq.` name as a second name. EQY then matches both RTL registers
  with the one netlist register and proves the twin's next state equal to
  the survivor's, an inductive step like every other register.

  Bring-up shows why this is needed. Without it, the twin sat inside every
  partition that read it, starting from reset, and was compared against a
  free input. This gave 88 false failures in `pcie_tl_rx`, and in the core
  more than 300 partitions that neither SAT nor SBY could close.
  `gold_merges.tcl` finds the merges. It runs the synthesis flow's
  optimisation passes on a copy of the RTL side, on multi-bit registers as
  synthesis does. Registers whose nets end up connected, directly or
  through an RTL alias, were merged. The copy is used only for this; EQY
  proves against the unoptimised RTL. The design has 42 twins.

The pairing report is `reports/sign_off/lec/lec_ff_pairing.txt`. Gold has
95,397 flip-flops and gate has 94,898; the RTL side still has registers
that synthesis merged, found constant, or found unused and removed. Of
these, 94,890 are paired: 94,218 by the same name and 672 through an
alias. Another 42 RTL registers are twins paired with a merged survivor.
Any other unpaired flip-flop is not a cut point. It stays inside the partition that reads it,
so its logic is still compared, as sequential logic.

Module names are made safe for EQY's make and shell steps:
`pcie_tl_rx$croc_pcie_soc.i_user.i_pcie.u_tl.u_rx` becomes
`pcie_tl_rx__i_user_i_pcie_u_tl_u_rx`. This is done with both `rename` and
`chtype`, because `rename` alone does not retype the instances.

## Scaling: kept FIFOs and two runs (hierarchical LEC)

`pcie_tl_rx` holds the PCIe receive FIFO: 2048 words of 34 bits, i.e. 69,632
flip-flops, which is two thirds of the flip-flops in the SoC. The FIFO reads
first-word-fall-through (`dout = mem[rptr]`), so its read port is a
2048-to-1 multiplexer.

The first netlist flattened the FIFO into `pcie_tl_rx`, and this caused two
problems:

- Every register whose next state depends on the FIFO output carried the
  whole multiplexer in its partition. Each such partition was about 80 MB
  of files, and more than a thousand registers read the FIFO.
- A single-run attempt filled the disk of the build machine. EQY's
  partition database reached 14 GB and its log 1.8 GB.

Two changes make the check scale:

1. **FIFOs and RAMs are kept modules.** `pcie_tl_fifo` and `pcie_axi_ram`
   are in `blocks/soc_top/syn/scripts/kept_modules.tcl`, the hierarchy list
   that synthesis and the LEC share. The FIFO output is then a module port,
   which is a cut point, and the registers behind the FIFO read the port.
   Keeping these modules costs synthesis only the logic sharing across the
   FIFO boundary: the area went up 0.3 %.
2. **The receive FIFO is proved with ABC, not EQY.** Inside the FIFO the
   netlist's 34 read-data bits share one decoder of the read pointer.
   That decoder has no names to match, so EQY puts all of it into every
   read-data partition. Each of the 34 partitions then holds the whole
   34-bit, 2048-to-1 multiplexer: 2 × 69,632 inputs, about 4.4 million SAT
   variables. Yosys SAT ran out of memory on it.

   `lec_cec.sh` proves this one module another way:
   - `lec_cut.py` removes every flip-flop from both sides. Its Q becomes an
     input port `cutq.<register>`. Its D, clock and reset become output
     ports, with the clock and reset made active-high (the RTL side has
     `$_DFF_PN0_` with `R = rst_n`, the cell model has `$_DFF_PP0_` with
     `R = !RB`). The reset value becomes a constant output. Registers are
     paired by the same names as in EQY.
   - Yosys builds a miter of the two cut modules, pairing ports by name,
     and writes it as an AIG. RTL don't-care values (`x`) become 0. This
     refines the RTL, so a proof still shows that the netlist implements
     it.
   - ABC `iprove` (SAT sweeping) proves the miter output constant 0:
     UNSATISFIABLE means no input and no flip-flop state makes the two
     sides differ.
   - A self-check runs every time: one D input of the netlist side is tied
     to 0, and ABC must then report SATISFIABLE. This shows that the check
     can see a difference.

   This is the same proof EQY makes per partition (each next-state function
   and output, with the flip-flops as cut points), done for the whole module
   at once.

   The two address translation units of the outbound bridge
   (`pcie_axi_atu`, `u_atu_rd` and `u_atu_wr`) go the same way. They have
   no flip-flops: each compares the AXI address with every window and adds
   the offset into the window to the window's 52-bit PCIe base. EQY's SAT strategy needed more than 15 minutes for each sum bit
   from bit 10 up, and every higher bit is harder. ABC proves each unit in
   under a second. Their self-check ties the `hit` output of the netlist
   side to 0, because there is no flip-flop to tie.
3. **The rest is checked in two EQY runs:**
   - `croc_pcie_soc_rx.eqy` proves `pcie_tl_rx` as the top module, with its
     receive FIFO as a black box.
   - `croc_pcie_soc.eqy` proves the whole SoC, with `pcie_tl_rx` and the two
     address translation units as black boxes on both sides, so their output
     pins are free inputs of the partitions that read them.

   EQY tries up to three strategies on each partition:
   - SAT induction, depth 5, with a 120 s limit;
   - ABC PDR on the bit-level model (through SBY), an unbounded proof,
     with a 600 s limit;
   - SBY k-induction with yices, depth 20, with a 600 s limit.

   A partition that none of them proves is reported as not proved in
   `lec_partitions.txt`, and the run goes on. PDR comes before yices
   because of what happened in the sign-off run. That run had the order
   SAT, yices, PDR, and on 15 sequential partitions yices stopped with
   an internal SMT encoding error ("argument is not a bit-vector term"),
   after which SBY did not always return. Those partitions were finished
   with `eqy -c` (continue in the same workdir), where PDR proved all 15
   and every other result came from EQY's cache. The 15 are sequential
   because they read RTL registers that synthesis found constant and
   removed, which therefore have no pair:
   - in the outbound write bridge, bits 0–4 of the max-payload size in
     DW, which is always a multiple of 32;
   - in the requester, one bit of each per-tag reservation;
   - in the Croc and user domains, the ID FIFOs of the OBI error
     subordinates.

   This is sound because the black-boxed modules are kept modules:
   synthesis did not flatten them, so their ports are the same in the RTL
   and in the netlist. Each check proves its own part, given equal outputs
   of the parts it treats as black boxes, so together the five checks
   (three ABC, two EQY) cover the whole design. Splitting also keeps the peak memory and disk
   use of each run lower. `run_lec.sh` deletes each run's partition
   database once the run ends and keeps the per-partition results
   (`strategies/*/status`).

## What is proven, and what is not

- **Proven:** every paired flip-flop's next-state function and every
  output port, as a function of the paired flip-flops and input ports, for
  all values. Most partitions are combinational, so the proof does not
  depend on reset. Partitions that contain unpaired flip-flops (registers
  that synthesis found constant) are sequential, and PDR or SBY proves
  them as sequential logic. In those
  partitions the RTL flip-flops start undefined and the netlist
  flip-flops start at any value. The netlist must equal the RTL wherever
  the RTL value is defined, which in practice means from reset on. That
  is the assumption synthesis itself makes when it removes a constant
  register.
- **Not proven by LEC:**
  - the SRAM macros' contents (black boxes);
  - timing (see the STA reports);
  - the `tc_clk_*` clock cells' behaviour beyond their Liberty functions.
  The RTL's own correctness is the job of simulation
  (`docs/verification/*_verification.md`).

## Results

`reports/sign_off/lec/lec_summary.txt`, from `scripts/run_lec.sh`:

| check | method | result |
|---|---|---|
| `u_rx_fifo` (69,656 flip-flops) | ABC `iprove`, cut at flip-flops | UNSAT in 420 s, self-check SAT: PASS |
| `u_atu_rd`, `u_atu_wr` | ABC `iprove` | UNSAT in 0.3 s each, self-check SAT: PASS |
| `pcie_tl_rx` | EQY, 1,005 partitions | 1,005 proved by SAT: PASS |
| rest of the SoC | EQY, 16,779 partitions | 16,764 by SAT, 15 by PDR: PASS |

- **Total:** 17,784 partitions, all proved; none failed, none unknown.
- **Run time:** 2 h 15 min for the full run, plus 17 min for the `eqy -c`
  step.
- **Peak memory:** 3.5 GB for EQY, 1.2 GB for preparing the gold side.

Per-partition results are in `lec_partitions.txt`.
