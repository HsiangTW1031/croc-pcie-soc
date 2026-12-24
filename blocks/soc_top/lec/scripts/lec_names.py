#!/usr/bin/env python3
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
"""Give the state elements of both LEC sides the same names, hide the rest.

EQY pairs the two designs by net name and proves each partition between
paired nets. This script makes the pairing points exactly the flip-flops and
the ports:

* every flip-flop output gets the name `lecq.<register>`; <register> comes
  from the cell name, which both sides derive the same way (the synthesis
  flow's `rename -wire -suffix _reg`, repeated in prep_gold.tcl). Both sides
  also have the same flip-flop polarity (prep_gold.tcl legalises to the two
  flip-flop kinds dfflibmap used), so a register whose reset value is 1 is
  an inverted flip-flop on both sides and pairs with its inverted twin;
* where the netlist's register name differs from the RTL side's (the
  synthesis flow kept another of the names the flattened net had), the RTL
  register takes the netlist's name if that name was one of its aliases
  before the clean-up (gold_aliases.il);
* every other public net name, except ports, is made private, so that EQY
  never cuts the logic at a combinational net ABC was free to restructure;
* an output port is driven through a buffer from a private net, which the
  module's own logic reads: the port is compared, but it is not a cut point
  for that logic (one side may read the port net, the other the flip-flop
  behind it);
* a register that synthesis merged with another one (same next state, same
  reset value) exists twice in the RTL and once in the netlist. The RTL
  twin is paired with the surviving netlist register: the netlist net gets
  the twin's name as a second name, and EQY compares the twin's next state
  with the survivor's. The merges are found by running the synthesis flow's
  optimisation passes on a copy of the RTL side (gold_opt.il): registers
  whose nets end up connected, directly or through an RTL alias, were
  merged;
* every input pin of a submodule cell is driven through a buffer from a
  private net, read by nothing else: EQY cuts the module at submodule input
  pins, and logic that read the pin's net (one side may share it, the other
  not) would see a free input there instead of its function; this also
  covers an input port wired straight to a pin, which EQY cannot partition.

usage: lec_names.py gold_aliases.il gold_raw.il gate_raw.il gold.il gate.il report.txt [gold_opt.il]
"""
import re
import sys
from collections import defaultdict

MOD_RE = re.compile(r'^module (\S+)\s*$')
WIRE_RE = re.compile(r'^  wire (.*?)(\S+)\s*$')
CELL_RE = re.compile(r'^  cell (\S+) (\S+)\s*$')
CONN_RE = re.compile(r'^    connect \\Q (\S+)\s*$')
MCONN_RE = re.compile(r'^  connect (.*)$')
FF_TYPE_RE = re.compile(r'^\$_\S*(DFF|LATCH)\S*$')
GATE_REG_RE = re.compile(r'^\$flatten\\(.*)_reg\.\$auto\$liberty')
GOLD_REG_RE = re.compile(r'^\\(.*)_reg$')
TOK_RE = re.compile(r"\\\S+|\$\S+|\d+'[01xz]+|[{}]")


def norm(name):
    # a port bit keeps its bracket until the last `splitnets -ports`
    return re.sub(r'\[(\d+)\]$', r'_\1_', name)


def lec_module_name(m):
    # same rule as scripts/rename_modules.tcl
    m = m.replace('$croc_pcie_soc.', '__')
    for c in '.[]$':
        m = m.replace(c, '_')
    return m


def read_modules(path):
    """module name (unescaped) -> list of lines (without the module/end lines)"""
    mods, order, cur = {}, [], None
    head = []
    with open(path) as f:
        for line in f:
            if cur is None:
                m = MOD_RE.match(line)
                if m:
                    cur = m.group(1)[1:] if m.group(1).startswith('\\') else m.group(1)
                    mods[cur] = {'attrs': head, 'lines': []}
                    order.append(cur)
                    head = []
                elif line.startswith('attribute'):
                    head.append(line)
                continue
            if line.rstrip() == 'end':
                cur = None
                continue
            mods[cur]['lines'].append(line)
    return mods, order


def scan(lines, reg_re):
    """wires {name: 'in'|'out'|''}, flip-flops [(register, Q token)],
    pins of submodule cells [(cell type, cell name, pin, signal)]"""
    wires, ffs, sub_pins = {}, [], []
    ff_reg, in_ff, in_sub, cell = None, False, False, None
    for line in lines:
        if m := WIRE_RE.match(line):
            opts, name = m.group(1), m.group(2)
            o = opts.split()
            wires[name] = 'out' if ('output' in o or 'inout' in o) else ('in' if 'input' in o else '')
            continue
        if m := CELL_RE.match(line):
            in_ff = bool(FF_TYPE_RE.match(m.group(1)))
            in_sub = not m.group(1).startswith('$')
            cell = (m.group(1), m.group(2))
            r = reg_re.match(m.group(2)) if in_ff else None
            ff_reg = norm(r.group(1)) if r else None
            continue
        if in_sub and line.startswith('    connect '):
            _, pin, sig = line.strip().split(' ', 2)
            sub_pins.append((cell[0], cell[1], pin, sig))
        if in_ff and ff_reg and (m := CONN_RE.match(line)):
            ffs.append((ff_reg, m.group(1)))
            ff_reg = None
    return wires, ffs, sub_pins


def alias_classes(path):
    """module -> {name: frozenset of its aliases} (names normalised)"""
    out = {}
    mods, _ = read_modules(path)
    for mod, d in mods.items():
        parent = {}

        def find(x):
            while parent[x] != x:
                parent[x] = parent[parent[x]]
                x = parent[x]
            return x
        for line in d['lines']:
            m = MCONN_RE.match(line)
            if not m:
                continue
            toks = [t for t in TOK_RE.findall(m.group(1)) if t not in '{}']
            if len(toks) % 2:
                continue
            h = len(toks) // 2
            for a, b in zip(toks[:h], toks[h:]):
                if "'" in a or "'" in b or not a.startswith('\\') or not b.startswith('\\'):
                    continue
                a, b = norm(a[1:]), norm(b[1:])
                parent.setdefault(a, a)
                parent.setdefault(b, b)
                ra, rb = find(a), find(b)
                if ra != rb:
                    parent[ra] = rb
        groups = defaultdict(set)
        for x in list(parent):
            groups[find(x)].add(x)
        out[lec_module_name(mod)] = {x: frozenset(g) for g in groups.values() for x in g}
    return out


def rewrite(mods, order, names_of, out_path):
    """names_of(mod) -> (rename map token->token, extra lines, declarations
    kept, new signal of submodule pins {(cell, pin): wire})"""
    with open(out_path, 'w') as f:
        f.write('autoidx 100000000\n')
        for mod in order:
            d = mods[mod]
            ren, extra, keep_decl, pin_sig = names_of(mod)
            for a in d['attrs']:
                f.write(a)
            f.write(f'module \\{mod}\n')
            # new wires first: RTLIL wants a wire declared before its use
            for x in extra:
                if x.startswith('  wire '):
                    f.write(x)
            cell = None
            for line in d['lines']:
                if m := CELL_RE.match(line):
                    cell = m.group(2)
                elif line.startswith('  ') and not line.startswith('   '):
                    cell = None
                if cell is not None and line.startswith('    connect '):
                    pin = line.split()[1]
                    if (cell, pin) in pin_sig:
                        f.write(f'    connect {pin} {pin_sig[(cell, pin)]}\n')
                        continue
                if ren and ('\\' in line):
                    lead = line[:len(line) - len(line.lstrip(' '))]
                    toks = line.strip().split(' ')
                    if toks[0] == 'wire':
                        if toks[-1] not in keep_decl:
                            toks[-1] = ren.get(toks[-1], toks[-1])
                            line = lead + ' '.join(toks) + '\n'
                    elif toks[0] == 'connect':
                        # in a cell (indent 4) the first name is the cell's
                        # port, not a wire of this module
                        first = 2 if len(lead) == 4 else 1
                        toks = toks[:first] + [ren.get(t, t) for t in toks[first:]]
                        line = lead + ' '.join(toks) + '\n'
                f.write(line)
            for x in extra:
                if not x.startswith('  wire '):
                    f.write(x)
            f.write('end\n')


def merged_twins(gff, gnames, tregs, aliases, merged):
    """{RTL register the netlist lacks: the paired register it was merged
    into}. Names are joined across the RTL's own aliases (gold_aliases.il)
    and the nets connected in the optimised copy (gold_opt.il); a group with
    exactly one paired register gives its unpaired members as twins."""
    parent = {}

    def find(x):
        parent.setdefault(x, x)
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x
    for classes in (aliases, merged):
        for n, c in classes.items():
            for o in c:
                a, b = find(n), find(o)
                if a != b:
                    parent[a] = b
    groups = {}
    for r, q in gff:
        groups.setdefault(find(r), []).append(gnames[q])
    twins = {}
    for regs in groups.values():
        kept = [r for r in regs if r in tregs]
        if len(regs) > 1 and len(kept) == 1:
            twins.update({r: kept[0] for r in regs if r not in tregs})
    return twins


def main():
    alias_il, gold_raw, gate_raw, gold_out, gate_out, report = sys.argv[1:7]
    aliases = alias_classes(alias_il)
    merges = alias_classes(sys.argv[7]) if len(sys.argv) > 7 else {}
    gold, gorder = read_modules(gold_raw)
    gate, torder = read_modules(gate_raw)
    # one-bit input ports of every module, for the pins of submodule cells
    pin_in = {}
    for mods in (gold, gate):
        for mod, d in mods.items():
            if mod in pin_in:
                continue
            pin_in[mod] = set()
            for line in d['lines']:
                if (m := WIRE_RE.match(line)) and 'input' in m.group(1).split() \
                        and 'width' not in m.group(1).split():
                    pin_in[mod].add(m.group(2))

    stats = []
    plan = {'gold': {}, 'gate': {}}
    for mod in gorder:
        if any('blackbox' in a for a in gold[mod]['attrs']):
            continue  # SRAM macros: nothing inside to name
        gw, gff, gsub = scan(gold[mod]['lines'], GOLD_REG_RE)
        if mod in gate:
            tw, tff, tsub = scan(gate[mod]['lines'], GATE_REG_RE)
        else:
            tw, tff, tsub = {}, [], set()
        tregs = {r for r, _ in tff}
        cls = aliases.get(mod, {})
        gnames, renamed = {}, 0
        for r, q in gff:
            name = r
            if r not in tregs:
                cand = sorted((cls.get(r, frozenset()) & tregs) - {x for x, _ in gff})
                if len(cand) == 1:
                    name, renamed = cand[0], renamed + 1
            gnames[q] = name
        gused = set(gnames.values())
        paired = len(gused & tregs)
        # registers merged by the synthesis flow: an RTL register the netlist
        # lacks, whose net ends up connected to a paired one in the optimised
        # copy (directly or through an RTL alias), is paired with that one
        twins = merged_twins(gff, gnames, tregs, cls, merges.get(mod, {}))
        tq = {r: q for r, q in tff}
        stats.append((mod, len(gff), len(tff), paired, renamed, len(twins)))
        for side, wires, sub_pins, names in (('gold', gw, gsub, list(gnames.items())),
                                             ('gate', tw, tsub,
                                              [(q, r) for r, q in tff] +
                                              [(tq[s], t) for t, s in sorted(twins.items())])):
            ren, extra, seen, pin_sig = {}, [], set(), {}
            idx = 0
            keep_decl = set()
            for w, port in wires.items():
                if w.startswith('\\') and not port:
                    idx += 1
                    ren[w] = f'$lec$hidden${idx}'
                elif port == 'out':
                    # the module's logic reads a private copy; the port is
                    # only driven, through a buffer, so that it is compared
                    # but never used as a cut point inside the module
                    idx += 1
                    inner = f'$lec$out${idx}'
                    ren[w] = inner
                    keep_decl.add(w)
                    extra.append(f'  wire {inner}\n')
                    # keep: opt_clean would otherwise fold the buffer away
                    extra.append('  attribute \\keep 1\n')
                    extra.append(f'  cell $_BUF_ $lec$outbuf${idx}\n')
                    extra.append(f'    connect \\A {inner}\n')
                    extra.append(f'    connect \\Y {w}\n')
                    extra.append('  end\n')
            # submodule input pins: each through its own buffer
            for ctype, cname, pin, sig in sub_pins:
                if pin not in pin_in.get(ctype.lstrip('\\'), ()):
                    continue                      # output, or wider than one bit
                if sig[0] not in '\\$':           # constant
                    continue
                idx += 1
                inner = f'$lec$pin${idx}'
                pin_sig[(cname, pin)] = inner
                extra.append(f'  wire {inner}\n')
                extra.append('  attribute \\keep 1\n')
                extra.append(f'  cell $_BUF_ $lec$pinbuf${idx}\n')
                extra.append(f'    connect \\A {ren.get(sig, sig)}\n')
                extra.append(f'    connect \\Y {inner}\n')
                extra.append('  end\n')
            for q, r in names:
                lname = f'\\lecq.{r}'
                if lname in seen or lname in wires:
                    continue
                seen.add(lname)
                extra.append(f'  wire {lname}\n')
                extra.append(f'  connect {lname} {ren.get(q, q)}\n')
            plan[side][mod] = (ren, extra, keep_decl, pin_sig)

    empty = ({}, [], set(), {})
    rewrite(gold, gorder, lambda m: plan['gold'].get(m, empty), gold_out)
    rewrite(gate, torder, lambda m: plan['gate'].get(m, empty), gate_out)

    with open(report, 'w') as f:
        f.write('# state elements per module: RTL (gold) / netlist (gate) flip-flops,\n')
        f.write('# paired by name, RTL registers renamed to the netlist name via an alias;\n')
        f.write('# twins: RTL registers synthesis merged into another one, paired with the survivor\n')
        f.write(f'{"module":70s} {"gold":>7s} {"gate":>7s} {"paired":>7s} {"alias":>6s} {"twins":>6s}\n')
        tg = tt = tp = tr = tm = 0
        for mod, g, t, p, r, n in stats:
            f.write(f'{mod:70s} {g:7d} {t:7d} {p:7d} {r:6d} {n:6d}\n')
            tg, tt, tp, tr, tm = tg + g, tt + t, tp + p, tr + r, tm + n
        f.write(f'{"total":70s} {tg:7d} {tt:7d} {tp:7d} {tr:6d} {tm:6d}\n')
    print(f'lec_names: gold {tg} / gate {tt} flip-flops, {tp} paired ({tr} through an alias),'
          f' {tm} RTL twins of a merged register')


if __name__ == '__main__':
    main()
