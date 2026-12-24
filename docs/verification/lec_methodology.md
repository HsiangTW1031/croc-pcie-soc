# Formal LEC (Logic Equivalence Check) Methodology

The LEC proves that the synthesized netlist
(`blocks/soc_top/syn/out/croc_pcie_soc_yosys.v`) implements the RTL that was
verified in simulation. It uses open-source tools only:
[Yosys EQY](https://github.com/YosysHQ/eqy) for the SoC, and Yosys with ABC
for two modules that EQY's SAT strategies handle badly, the address
translation units. It runs with `scripts/run_lec.sh`, and results are
in `reports/sign_off/lec/`.

| file | content |
|---|---|
| `blocks/soc_top/lec/scripts/prep_gold.tcl` | the RTL (gold side), elaborated as the synthesis flow reads it |
| `blocks/soc_top/lec/scripts/prep_gate.tcl` | the netlist (gate side), with functional models of the standard cells |
| `blocks/soc_top/lec/scripts/gold_merges.tcl` | (sourced by `prep_gold.tcl`) the synthesis flow's optimisation passes on a copy of the gold side, to find the registers synthesis merged |
| `blocks/soc_top/lec/scripts/lec_names.py` | gives both sides the same flip-flop names and hides every other internal name |
| `blocks/soc_top/lec/scripts/lec_cec.sh`, `lec_cut.py` | the two address translation units: both sides cut at the flip-flops (if any), combinational check with ABC |
| `blocks/soc_top/lec/croc_pcie_soc_rx.eqy` | EQY run 1: `pcie_tl_rx`, with its receive FIFO |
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
proved: the six SRAM macros are black boxes on both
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
26,408 flip-flops and gate has 25,909; the RTL side still has registers
that synthesis merged, found constant, or found unused and removed. Of
these, 25,901 are paired, 609 of them through an
alias. Another 42 RTL registers are twins paired with a merged survivor.
Any other unpaired flip-flop is not a cut point. It stays inside the partition that reads it,
so its logic is still compared, as sequential logic.

Module names are made safe for EQY's make and shell steps:
`pcie_tl_rx$croc_pcie_soc.i_user.i_pcie.u_tl.u_rx` becomes
`pcie_tl_rx__i_user_i_pcie_u_tl_u_rx`. This is done with both `rename` and
`chtype`, because `rename` alone does not retype the instances.

## Scaling: kept FIFOs and two runs (hierarchical LEC)

In the first version of the SoC the PCIe receive FIFO was 69,632 flip-flops
with a 2048-to-1 read multiplexer, two thirds of all flip-flops. A single EQY
run on that design filled the disk of the build machine. The FIFO is in SRAM
macros now, which are black boxes, and only its control is left to prove. What
was done for it still keeps the check small:

1. **FIFOs and RAMs are kept modules.** `pcie_tl_fifo` and `pcie_axi_ram`
   are in `blocks/soc_top/syn/scripts/kept_modules.tcl`, the hierarchy list
   that synthesis and the LEC share. The FIFO output is then a module port,
   which is a cut point, and the registers behind the FIFO read the port.
   Keeping these modules costs synthesis only the logic sharing across the
   FIFO boundary: the area went up 0.3 %.
2. **The address translation units are proved with ABC, not EQY.**
   `pcie_axi_atu` (`u_atu_rd` and `u_atu_wr`) compares the AXI address with
   every window and adds the offset into the window to the window's 52-bit PCIe
   base. EQY's SAT strategy needed more than 15 minutes for each sum bit from
   bit 10 up, and every higher bit is harder. `lec_cec.sh` proves the whole
   module at once, in under a second:
   - `lec_cut.py` turns the flip-flops of both sides, if there are any, into
     ports, paired by the same names as in EQY.
   - Yosys builds a miter of the two modules and writes it as an AIG. RTL
     don't-care values (`x`) become 0. This refines the RTL, so a proof still
     shows that the netlist implements it.
   - ABC `iprove` (SAT sweeping) proves the miter output constant 0.
   - A self-check runs every time: the `hit` output of the netlist side is
     tied to 0, and ABC must then report SATISFIABLE.
3. **The rest is checked in two EQY runs:**
   - `croc_pcie_soc_rx.eqy` proves `pcie_tl_rx` as the top module, with its
     receive FIFO.
   - `croc_pcie_soc.eqy` proves the whole SoC, with `pcie_tl_rx` and the two
     address translation units as black boxes on both sides, so their output
     pins are free inputs of the partitions that read them.

   EQY tries up to three strategies on each partition:
   - SAT induction, depth 5, with a 120 s limit;
   - ABC PDR on the bit-level model (through SBY), an unbounded proof,
     with a 600 s limit in the `pcie_tl_rx` run and 7,200 s in the SoC run;
   - SBY k-induction with yices, depth 20, with a 600 s limit.

   A partition that none of them proves is reported as not proved in
   `lec_partitions.txt`, and the run goes on. PDR comes before yices
   because of what happened in the first sign-off run. That run had the order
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
   of the parts it treats as black boxes, so together the four checks
   (two ABC, two EQY) cover the whole design. Splitting also keeps the peak memory and disk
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
| `u_atu_rd`, `u_atu_wr` | ABC `iprove` | UNSAT in 0.3 s each, self-check SAT: PASS |
| `pcie_tl_rx` | EQY | 1,484 / 1,484 partitions proved: PASS |
| rest of the SoC | EQY | 16,739 / 16,739 partitions proved: PASS |

- **Total:** 18,223 / 18,223 partitions proved, 18,207 by SAT and 16 by PDR.
- **The 16:** eight bits of the requester's sum of reservations (`rsv_total`,
  three operands added to and subtracted from a 16-bit register), four signals
  of the outbound write bridge, and four response bits of the OBI ports.
- **Time:** 4 min for `pcie_tl_rx`, 2 h 45 min for the rest with 3 jobs while
  simulations ran on the same 4 cores. Peak memory of EQY: 2.5 GB.
- **Continued once:** two bits of `rsv_total` ran out of the 600 s that PDR had
  in the SoC run at first. The limit is now 7,200 s; `eqy -c` ran these two
  again and PDR proved them in 8 and 11 min. The other results are from the
  first run.

Per-partition results are in `lec_partitions.txt`.
