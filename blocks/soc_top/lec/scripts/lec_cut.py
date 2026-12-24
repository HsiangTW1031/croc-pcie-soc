#!/usr/bin/env python3
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
"""Cut one module of the LEC designs at its flip-flops, for a combinational
equivalence check.

Reads a module from gold.il and gate.il (written by lec_names.py) and writes
it again with every flip-flop cell removed:
  Q pin  -> new input port  \\cutq.<register>
  D pin  -> new output port \\cutd.<register>
  C, R   -> new output ports \\cutc / \\cutr.<register>, active high (an
            inverter is added for a negative-polarity pin: the RTL side has
            $_DFF_PN0_ with R = rst_n, the netlist's cell model $_DFF_PP0_
            with R = !RB)
  reset value -> new output port \\cutv.<register>, a constant
<register> is the name lec_names.py pairs the flip-flops by (the cell name
on both sides), so the two cut modules have the same ports, and equal
outputs mean equal next-state behaviour of every flip-flop.

usage: lec_cut.py <module> gold.il gate.il cut_gold.il cut_gate.il
"""
import re
import sys

FF_TYPE_RE = re.compile(r'^\$_\S*(DFF|LATCH)\S*$')
# the flip-flop kinds this flow produces: $_DFF_<C>_ and $_DFF_<C><R><V>_
DFF_RE = re.compile(r'^\$_DFF_([NP])(?:([NP])([01]))?_$')
GOLD_REG_RE = re.compile(r'^\\(.*)_reg$')
GATE_REG_RE = re.compile(r'^\$flatten\\(.*)_reg\.\$auto\$liberty')


def norm(name):
    return re.sub(r'\[(\d+)\]$', r'_\1_', name)


def read_module(path, mod):
    out, inside = [], False
    with open(path) as f:
        for line in f:
            if not inside:
                if line.rstrip() == f'module \\{mod}':
                    inside = True
                continue
            if line.rstrip() == 'end':
                return out
            out.append(line)
    sys.exit(f'lec_cut: module {mod} not in {path}')


def cut(lines, reg_re):
    body, wires, conns, regs = [], [], [], []
    ninv, nport = 0, 0

    def port(kind, name):
        nonlocal nport
        nport += 1
        wires.append(f'  wire {kind} {nport} {name}\n')

    def out_port(name, sig, invert):
        nonlocal ninv
        port('output', name)
        if invert:
            ninv += 1
            w = f'$lec$cutinv${ninv}'
            wires.append(f'  wire {w}\n')
            conns.append(f'  cell $_NOT_ $lec$cutnot${ninv}\n    connect \\A {sig}\n'
                         f'    connect \\Y {w}\n  end\n')
            sig = w
        conns.append(f'  connect {name} {sig}\n')
    i = 0
    while i < len(lines):
        line = lines[i]
        m = re.match(r'^  cell (\S+) (\S+)\s*$', line)
        if m and FF_TYPE_RE.match(m.group(1)):
            r = reg_re.match(m.group(2))
            reg = norm(r.group(1)) if r else m.group(2).lstrip('\\$')
            regs.append(reg)
            k = DFF_RE.match(m.group(1))
            if not k:
                sys.exit(f'lec_cut: flip-flop kind {m.group(1)} ({m.group(2)}) not handled')
            pol = {'C': k.group(1), 'R': k.group(2)}
            if k.group(3) is not None:
                out_port(f'\\cutv.{reg}', f"1'{k.group(3)}", False)
            # drop attributes written just before the cell
            while body and body[-1].startswith('  attribute '):
                body.pop()
            i += 1
            while lines[i].strip() != 'end':
                c = re.match(r'^    connect \\(\S+) (.+?)\s*$', lines[i])
                if c:
                    pin, sig = c.group(1), c.group(2)
                    if pin == 'Q':
                        port('input', f'\\cutq.{reg}')
                        conns.append(f'  connect {sig} \\cutq.{reg}\n')
                    else:
                        out_port(f'\\cut{pin.lower()}.{reg}', sig, pol.get(pin) == 'N')
                i += 1
            i += 1
            continue
        body.append(line)
        i += 1
    # ports: renumber after the module's own ports
    nports = sum(1 for x in body if re.match(r'^  wire .*\b(input|output|inout) \d+ ', x))
    wires = [re.sub(r'(input|output) (\d+) ', lambda m: f'{m.group(1)} {nports + int(m.group(2))} ', w)
             for w in wires]
    return wires + body + conns, regs


def main():
    mod, gold_il, gate_il, gold_out, gate_out = sys.argv[1:6]
    regs = {}
    for side, src, dst, reg_re in (('gold', gold_il, gold_out, GOLD_REG_RE),
                                   ('gate', gate_il, gate_out, GATE_REG_RE)):
        lines, regs[side] = cut(read_module(src, mod), reg_re)
        with open(dst, 'w') as f:
            f.write(f'module \\{mod}\n')
            f.writelines(lines)
            f.write('end\n')
    g, t = set(regs['gold']), set(regs['gate'])
    print(f'lec_cut: {mod}: gold {len(g)} / gate {len(t)} flip-flops, '
          f'{len(g & t)} with the same name')
    if g != t:
        for x in sorted(g - t)[:10]:
            print(f'  only in gold: {x}')
        for x in sorted(t - g)[:10]:
            print(f'  only in gate: {x}')
        sys.exit(1)


if __name__ == '__main__':
    main()
