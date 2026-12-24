#!/usr/bin/env python3
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
"""Structural clock- and reset-domain-crossing check of croc_pcie_soc.

It works on a flattened design (Yosys JSON): the RTL as gates, or the
synthesized netlist. Nothing is assumed about where the crossings are: the
clock of every flip-flop and SRAM is traced to its port, the sources of every
data and reset pin are traced back, and each pin that sees another clock
domain, or an asynchronous port, is a crossing. Every crossing must fall into
one of two classes, or it is a violation:

  SYNC  one flip-flop (or port) drives, through nothing but buffers and
        inverters, the first of at least two flip-flops in a row, and nothing
        but the next one reads the output of each stage before the last.
        Gates in front of the first stage are accepted only if every other
        input is in the capturing domain and the asynchronous bit has a single
        path through them (no glitch of its own); they are reported;
  DATA  a bus that a synchronized request qualifies (config: BUSES), with
        three proofs by SAT (z3) over the gates:
        hold   while a bus's qualifier is 0, its bits cannot reach the D pin
               even as a glitch (ternary evaluation, those bits X);
        stable the launching registers are clocked to a new value only under the condition the
               protocol gives (config: `change`), in every state except the
               ones the config excludes (`never`), and those are proved
               unreachable: no clock edge leads there, and right after reset
               the launching registers keep their value. An asynchronous reset
               of the launching registers is outside of this proof: it needs a
               reason in the config, which is printed;
        enter  where the qualifier is also a state of the capturing side, that
               state is entered only with the synchronized request at 1;
        open   with the qualifier 1 the bus does get through (the first proof
               is not vacuous);
        and the qualifier must be the end of a SYNC crossing found above whose
        source is the request launched next to the bus; the acknowledge the
        sender waits for must be the receiver's, through another one.

Clocks divided from another one by a register (config: DIVIDED) are
synchronous to it and belong to its domain; STA times the paths between them.

Further rules:
  fanout       one asynchronous source must not feed two synchronizers;
  convergence  synchronized signals from different sources that meet in one
               cone are listed and need a reason in the config (signals that
               meet only after a further register are not searched for);
  reset        every reset pin is either a synchronizer output in its own
               domain, or a port with a reason in the config;
  release      registers released by an unsynchronized reset: which of them
               can change at the first clock edge after it;
  ports        every port needs a domain in the config, and every output may
               depend only on its own domain.

usage: cdc_check.py <design.json> <report> [--cells cells.json] [--self-test]
Exit code 0: no violation (and, with --self-test, every mutant was caught).
"""
import argparse
import collections
import itertools
import json
import multiprocessing
import re
import subprocess
import sys
import time

import cdc_config as cfg

sys.setrecursionlimit(100000)
X = 'x'
Gate = collections.namedtuple('Gate', 'type ins out name')
FF_RE = re.compile(r'^\$_DFF_([NP])(?:([NP])([01]))?_$')
UNARY = {'$_BUF_': 0, '$_NOT_': 1}


class FF:
    def clk_name(self, d):
        return sorted(n for n, _ in d.roots(self.clk))

    __slots__ = 'name clk edge d rst rst_low rst_val q falling dom'.split()

    def __init__(self, name, clk, edge, d, rst, rst_low, rst_val, q):
        self.name, self.clk, self.edge, self.d, self.q = name, clk, edge, d, q
        self.rst, self.rst_low, self.rst_val = rst, rst_low, rst_val
        self.dom = None
        self.falling = None            # real edge at the clock's source


# ----------------------------------------------------------------- the design
class Design:
    def __init__(self, path, cells_path=None):
        js = json.load(open(path))
        mod = js['modules'][cfg.TOP]
        lib = {}
        if cells_path:
            cj = json.load(open(cells_path))['modules']
            lib = {n: self.compile_cell(m) for n, m in cj.items()}
        self.ports = {}                       # bit -> (port, direction)
        self.port_bits = {}
        for p, d in mod['ports'].items():
            bits = d['bits']
            self.port_bits[p] = (d['direction'], bits)
            for i, b in enumerate(bits):
                n = p if len(bits) == 1 else f'{p}[{i}]'
                if d['direction'] == 'input':
                    self.ports[b] = n
        self.gates, self.driver = [], {}      # bit -> gate index
        self.ffs, self.ffq = [], {}           # Q bit -> flip-flop
        self.macros = []                      # (name, type, clk, [in], [out])
        self.macroq = {}
        self.libc = lib
        for name, c in mod['cells'].items():
            self.add_cell(name, c['type'], c['connections'], lib)
        self.index()

    @staticmethod
    def compile_cell(m):
        """standard cell -> ('ff', ...) or ('comb', {out: gates})"""
        ports = {p: d['bits'][0] for p, d in m['ports'].items()}
        dirs = {p: d['direction'] for p, d in m['ports'].items()}
        gates = [(c['type'], c['connections']) for c in m['cells'].values()]
        return dict(ports=ports, dirs=dirs, gates=gates)

    def add_cell(self, name, typ, con, lib):
        m = FF_RE.match(typ)
        if m:
            rst = con['R'][0] if m.group(2) else None
            self.add_ff(FF(name, con['C'][0], m.group(1), con['D'][0], rst,
                           m.group(2) == 'N', int(m.group(3) or 0), con['Q'][0]))
        elif typ.startswith('$_'):
            pins = [p for p in 'ABCDS' if p in con]
            self.add_gate(Gate(typ, tuple(con[p][0] for p in pins), con['Y'][0], name))
        elif typ in lib:
            self.expand(name, lib[typ], con)
        elif cfg.MACRO_RE.match(typ):
            ck = [p for p in con if re.fullmatch(cfg.MACRO_CLK, p)][0]
            ins = [(p, b) for p, bs in con.items() if p not in cfg.MACRO_OUT and p != ck for b in bs]
            outs = [b for p in cfg.MACRO_OUT for b in con.get(p, [])]
            i = len(self.macros)
            self.macros.append((name, typ, con[ck][0], ins, outs))
            for b in outs:
                self.macroq[b] = i
        else:
            sys.exit(f'cdc_check: cell type {typ} ({name}) not handled')

    def expand(self, name, cell, con):
        """a standard cell as its gates; internal nets get private names"""
        nets = {}
        for want in ('output', 'input'):      # an input wins: see below
            for p, b in cell['ports'].items():
                if cell['dirs'][p] == want:
                    nets[b] = con[p][0] if con.get(p) else (name, p)
        inputs = {b for p, b in cell['ports'].items() if cell['dirs'][p] == 'input'}
        for p, b in cell['ports'].items():
            # tie cells and buffers: the output is a constant or an input net
            if cell['dirs'][p] == 'output' and con.get(p) and (isinstance(b, str) or b in inputs):
                self.add_gate(Gate('$_BUF_', (b if isinstance(b, str) else nets[b],), con[p][0], name))

        def net(b):
            return b if isinstance(b, str) else nets.setdefault(b, (name, b))
        ffs = [(t, c) for t, c in cell['gates'] if FF_RE.match(t)]
        used = {b for t, c in cell['gates'] for p, bs in c.items() if p not in 'YQ' for b in bs} \
            | set(cell['ports'].values())
        for t, c in cell['gates']:
            m = FF_RE.match(t)
            if m:
                if c['Q'][0] not in cell['ports'].values():
                    if len(ffs) == 1:
                        sys.exit(f'cdc_check: flip-flop cell of {name} not understood')
                    continue                  # the cell model's copy for QN
                q = net(c['Q'][0])
                rst = net(c['R'][0]) if m.group(2) else None
                self.add_ff(FF(name, net(c['C'][0]), m.group(1), net(c['D'][0]), rst,
                               m.group(2) == 'N', int(m.group(3) or 0), q))
            else:
                y = net(c['Y'][0])
                if isinstance(y, tuple) and c['Y'][0] not in used:
                    continue
                pins = [p for p in 'ABCDS' if p in c]
                self.add_gate(Gate(t, tuple(net(c[p][0]) for p in pins), y, name))

    def add_ff(self, f):
        self.ffq[f.q] = f
        self.ffs.append(f)

    def add_gate(self, g):
        self.driver[g.out] = len(self.gates)
        self.gates.append(g)

    def index(self):
        """constants with the static pins at their value, relevant gate
        inputs, loads, domains"""
        self.const = {'0': 0, '1': 1, 'x': X, 'z': X}
        for b, n in self.ports.items():
            if n in cfg.STATIC:
                self.const[b] = cfg.STATIC[n]
        self.propagate_constants()
        self.loads = collections.defaultdict(list)
        for i, g in enumerate(self.gates):
            if g.out in self.const:
                continue
            for b in self.live_ins(g):
                self.loads[b].append(('gate', i))
        for f in self.ffs:
            self.loads[f.d].append(('ff', f))
            self.loads[f.clk].append(('clk', f))
            if f.rst is not None:
                self.loads[f.rst].append(('rst', f))
        for i, m in enumerate(self.macros):
            for p, b in m[3]:
                self.loads[b].append(('macro', i))
            self.loads[m[2]].append(('clk', i))
        for p, (d, bits) in self.port_bits.items():
            if d == 'output':
                for b in bits:
                    self.loads[b].append(('port', p))
        self.trace_clocks()
        self.masks()

    def propagate_constants(self):
        fan = collections.defaultdict(list)
        for i, g in enumerate(self.gates):
            for b in g.ins:
                fan[b].append(i)
        todo = [i for i, g in enumerate(self.gates) if any(b in self.const for b in g.ins)]
        while todo:
            g = self.gates[todo.pop()]
            if g.out in self.const:
                continue
            v = ev(g.type, [self.const.get(b, X) for b in g.ins])
            if v != X:
                self.const[g.out] = v
                todo += fan[g.out]

    def live_ins(self, g):
        """inputs that can matter, given the constants"""
        if not any(b in self.const for b in g.ins):
            return g.ins
        if g.type in ('$_MUX_', '$_NMUX_'):
            a, b, s = g.ins
            sv = self.const.get(s, X)
            r = (a,) if sv == 0 else (b,) if sv == 1 else g.ins
        else:
            r = g.ins
        return tuple(b for b in r if b not in self.const)

    # ---- clocks and domains
    def roots(self, bit):
        """(source, inverted) pairs of a clock or single-fan-in net"""
        out, seen, todo = set(), set(), [(bit, 0)]
        while todo:
            b, inv = todo.pop()
            if (b, inv) in seen or b in self.const:
                continue
            seen.add((b, inv))
            if b in self.driver:
                g = self.gates[self.driver[b]]
                n = inv ^ (g.type in ('$_NOT_', '$_NAND_', '$_NOR_', '$_NMUX_'))
                todo += [(i, n) for i in self.live_ins(g)]
            else:
                out.add((self.source_name(b), inv))
        return out

    def source_name(self, b):
        if b in self.ports:
            return self.ports[b]
        if b in self.ffq:
            return self.ffq[b].name
        if b in self.macroq:
            return self.macros[self.macroq[b]][0]
        return f'undriven {b}'

    def trace_clocks(self):
        memo, self.clock_errors = {}, []
        self.divided = collections.Counter()  # flip-flops on generated clocks

        def dom(bit, who):
            if bit not in memo:
                r = self.roots(bit)       # exactly one source, or no clock
                memo[bit] = (self.clock_dom(next(iter(r))[0]) if len(r) == 1 else None, r)
            d, r = memo[bit]
            if d is None:
                self.clock_errors.append((who, sorted(n for n, _ in r)))
            for n, _ in r:
                if n not in cfg.CLOCKS:
                    self.divided[d, n] += 1
            return d
        for f in self.ffs:
            f.dom = dom(f.clk, f.name)
            f.falling = (f.edge == 'N') ^ any(i for _, i in memo[f.clk][1])
        self.macro_dom = [dom(m[2], m[0]) for m in self.macros]

    @staticmethod
    def clock_dom(name):
        """domain of a clock source: a clock port, or a register that the
        config names as a divider of one (synchronous to it, timed by STA)"""
        for pat, parent, _ in cfg.DIVIDED:
            if re.fullmatch(pat, name):
                return parent
        return cfg.CLOCKS.get(name)

    def port_dom(self, name):
        base = name.split('[')[0]
        if base in cfg.CLOCKS:
            return cfg.CLOCKS[base]
        for pat, d in cfg.INPUTS:
            if re.fullmatch(pat, base):
                return d
        return 'unknown'

    def leaf_dom(self, b):
        if b in self.ports:
            return self.port_dom(self.ports[b])
        if b in self.ffq:
            return self.ffq[b].dom
        if b in self.macroq:
            return self.macro_dom[self.macroq[b]]
        return 'undriven'

    def masks(self):
        """bit -> frozenset of the domains it can depend on"""
        self.mask = {}
        inter = {}
        for g in self.gates:
            stack = [g.out]
            while stack:
                b = stack[-1]
                if b in self.mask:
                    stack.pop()
                    continue
                if b in self.const:
                    self.mask[b] = frozenset()
                    stack.pop()
                    continue
                if b not in self.driver:
                    self.mask[b] = frozenset([self.leaf_dom(b)])
                    stack.pop()
                    continue
                ins = self.live_ins(self.gates[self.driver[b]])
                need = [i for i in ins if i not in self.mask]
                if need:
                    if len(stack) > 200000:
                        sys.exit('cdc_check: combinational loop')
                    stack += need
                    continue
                s = frozenset().union(*[self.mask[i] for i in ins])
                self.mask[b] = inter.setdefault(s, s)
                stack.pop()

    def dommask(self, b):
        if b in self.const:
            return frozenset()
        return self.mask.get(b) or frozenset([self.leaf_dom(b)])

    def cone(self, bit, inside=None):
        """leaves (source bits) and gate indices, inputs first; with `inside`,
        a net outside that set is a leaf"""
        leaves, order, seen = [], [], set()
        stack = [(bit, False)]
        while stack:
            b, done = stack.pop()
            if done:
                order.append(self.driver[b])
                continue
            if b in seen or b in self.const:
                continue
            seen.add(b)
            if b in self.driver and (inside is None or b in inside):
                stack.append((b, True))
                stack += [(i, False) for i in self.live_ins(self.gates[self.driver[b]])]
            else:
                leaves.append(b)
        return leaves, order

    def forward(self, bits):
        """nets that depend on the bits through gates"""
        seen, todo = set(), list(bits)
        while todo:
            b = todo.pop()
            if b not in seen:
                seen.add(b)
                todo += [self.gates[i].out for k, i in self.loads[b] if k == 'gate']
        return seen

    def widen(self, bit, inside, levels):
        """`inside` plus what feeds it in the cone of bit, some levels back"""
        got = set(inside)
        new = {b for gi in self.cone(bit, inside)[1] for b in self.live_ins(self.gates[gi])}
        for _ in range(levels):
            new = {b for b in new if b in self.driver and b not in got}
            got |= new
            new = {i for b in new for i in self.live_ins(self.gates[self.driver[b]])}
        return got

    def back(self, bit):
        """through buffers and inverters only: (source bit, inverted)"""
        inv = 0
        while bit in self.driver and self.gates[self.driver[bit]].type in UNARY:
            g = self.gates[self.driver[bit]]
            inv ^= UNARY[g.type]
            bit = g.ins[0]
        return bit, inv

    def fwd(self, bit):
        """the pins a net reaches through buffers and inverters only"""
        out, todo = [], [bit]
        while todo:
            for k, i in self.loads[todo.pop()]:
                if k == 'gate' and self.gates[i].type in UNARY:
                    todo.append(self.gates[i].out)
                else:
                    out.append((k, i))
        return out

    def ff(self, pattern):
        """the one flip-flop whose name matches"""
        r = [f for f in self.ffs if re.fullmatch(pattern, f.name)]
        return r[0] if len(r) == 1 else None


def ev(t, v):
    """ternary gate evaluation"""
    if t == '$_BUF_':
        return v[0]
    if t == '$_NOT_':
        return X if v[0] == X else 1 - v[0]
    neg = t in ('$_NAND_', '$_NOR_', '$_XNOR_', '$_NMUX_')
    if t in ('$_AND_', '$_NAND_', '$_ANDNOT_'):
        a, b = v
        b = ev('$_NOT_', [b]) if t == '$_ANDNOT_' else b
        r = 0 if 0 in (a, b) else X if X in (a, b) else 1
    elif t in ('$_OR_', '$_NOR_', '$_ORNOT_'):
        a, b = v
        b = ev('$_NOT_', [b]) if t == '$_ORNOT_' else b
        r = 1 if 1 in (a, b) else X if X in (a, b) else 0
    elif t in ('$_XOR_', '$_XNOR_'):
        r = X if X in v else v[0] ^ v[1]
    elif t in ('$_MUX_', '$_NMUX_'):
        a, b, s = v
        r = a if s == 0 else b if s == 1 else X
    else:
        sys.exit(f'cdc_check: gate {t} not handled')
    return X if r == X else r ^ neg


# ---------------------------------------------------------------- SAT with z3
class Sat:
    """Boolean / dual-rail encoding of cones; one z3 run answers many queries"""

    def __init__(self):
        self.lines, self.queries = [], []
        self.n = 0

    def new(self, expr):
        self.n += 1
        self.lines.append(f'(define-fun n{self.n} () Bool {expr})')
        return f'n{self.n}'

    def var(self):
        self.n += 1
        self.lines.append(f'(declare-const n{self.n} Bool)')
        return f'n{self.n}'

    def cone(self, d, bits, x_leaves, env=None, inside=None):
        """{bit: (can be 1, can be 0)}; leaves in x_leaves are X"""
        env = {} if env is None else env
        for bit in bits:
            leaves, order = d.cone(bit, inside)
            for b in leaves:
                if b not in env:
                    if b in x_leaves:
                        env[b] = ('true', 'true')
                    else:
                        v = self.var()
                        env[b] = (v, f'(not {v})')
            for gi in order:
                g = d.gates[gi]
                if g.out not in env:
                    env[g.out] = self.gate(g.type, [self.val(d, env, b) for b in g.ins])
            if bit not in env:
                env[bit] = self.val(d, env, bit)
        return env

    @staticmethod
    def val(d, env, b):
        if b in d.const:
            c = d.const[b]
            return ('true', 'true') if c == X else ('true', 'false') if c else ('false', 'true')
        # a leaf the mux constants made irrelevant
        return env.get(b, ('true', 'true'))

    def gate(self, t, v):
        inv = lambda p: (p[1], p[0])
        if t == '$_BUF_':
            return v[0]
        if t == '$_NOT_':
            return inv(v[0])
        def and_(a, b):
            return self.new(f'(and {a[0]} {b[0]})'), self.new(f'(or {a[1]} {b[1]})')
        if t in ('$_AND_', '$_NAND_', '$_ANDNOT_'):
            r = and_(v[0], inv(v[1]) if t == '$_ANDNOT_' else v[1])
        elif t in ('$_OR_', '$_NOR_', '$_ORNOT_'):
            r = inv(and_(inv(v[0]), v[1] if t == '$_ORNOT_' else inv(v[1])))
        elif t in ('$_XOR_', '$_XNOR_'):
            a, b = v
            r = (self.new(f'(or (and {a[0]} {b[1]}) (and {a[1]} {b[0]}))'),
                 self.new(f'(or (and {a[0]} {b[0]}) (and {a[1]} {b[1]}))'))
        elif t in ('$_MUX_', '$_NMUX_'):
            a, b, s = v
            sx = self.new(f'(and {s[0]} {s[1]})')
            r = (self.new(f'(or {sx} (and {s[1]} {a[0]}) (and {s[0]} {b[0]}))'),
                 self.new(f'(or {sx} (and {s[1]} {a[1]}) (and {s[0]} {b[1]}))'))
        else:
            sys.exit(f'cdc_check: gate {t} not handled')
        return inv(r) if t in ('$_NAND_', '$_NOR_', '$_XNOR_', '$_NMUX_') else r

    def ask(self, expr):
        """register `is there an assignment with expr`; returns its index"""
        self.queries.append(expr)
        return len(self.queries) - 1

    def z3(self, queries):
        tac = '(check-sat-using (then simplify propagate-values solve-eqs elim-uncnstr tseitin-cnf sat))'
        s = '\n'.join(self.lines) + '\n' + '\n'.join(
            f'(push)\n(assert {q})\n{tac}\n(pop)' for q in queries)
        r = subprocess.run(['z3', '-in', '-T:900'], input=s, capture_output=True, text=True)
        res = r.stdout.split()
        if len(res) != len(queries) or set(res) - {'sat', 'unsat'}:
            sys.exit('cdc_check: z3 failed: ' + r.stdout[:300] + r.stderr[:300])
        return res

    def solve(self, want):
        """answers to all queries. Those that should be unsat are asked as one
        disjunction first; only if that is satisfiable, one by one"""
        out = [None] * len(self.queries)
        neg = [i for i, w in enumerate(want) if w == 'unsat']
        pos = [i for i, w in enumerate(want) if w == 'sat']
        for i, r in zip(pos, self.z3([self.queries[i] for i in pos]) if pos else []):
            out[i] = r

        # singly, in a few batches
        if neg and self.z3([f'(or {" ".join(self.queries[i] for i in neg)} false)'])[0] == 'unsat':
            for i in neg:
                out[i] = 'unsat'
        else:
            for i, r in zip(neg, self.z3([self.queries[i] for i in neg]) if neg else []):
                out[i] = r
        return out


# ------------------------------------------------------------------ the check
class Check:
    def __init__(self, d):
        self.d, self.viol, self.sync, self.data = d, [], [], []
        self.notes = collections.defaultdict(list)
        self.stat = {}

    def v(self, rule, what):
        self.viol.append((rule, what))

    def run(self, only=None):
        """all rules, or (self-test) one rule and what it needs"""
        d = self.d
        for who, r in d.clock_errors:
            self.v('clock', f'{who}: clock from {r}')
        for dom, n in d.divided:
            f = d.ff(re.escape(n))
            if dom is not None and (f is None or f.dom != dom or {x for x, _ in d.roots(f.clk)} - set(cfg.CLOCKS)):
                self.v('clock', f'{n} divides a clock of {dom} but is not clocked by it')
        self.find()
        self.check_sync()
        self.quit_early = only is not None
        for rule, check in (('data', self.check_data), ('fanout', self.check_fanout),
                            ('convergence', self.check_convergence), ('reset', self.check_resets),
                            ('ports', self.check_outputs)):
            if only in (None, rule):
                check()
        return self

    def find(self):
        """all pins that depend on another domain or an asynchronous port"""
        d = self.d
        self.cross = []
        for f in d.ffs:
            foreign = d.dommask(f.d) - {f.dom}
            if foreign:
                leaves, _ = d.cone(f.d)
                src = [b for b in leaves if d.leaf_dom(b) != f.dom]
                self.cross.append((f, src))
        for i, m in enumerate(d.macros):
            for p, b in m[3]:
                foreign = d.dommask(b) - {d.macro_dom[i]}
                if foreign:
                    self.v('macro', f'{m[0]}.{p} depends on {sorted(foreign)}')

    def chain(self, f):
        """flip-flops in a row from f; stops where the output is used"""
        d, c = self.d, [f]
        while True:
            lo = d.fwd(c[-1].q)
            if len(lo) == 1 and lo[0][0] == 'ff' and lo[0][1].dom == f.dom \
                    and lo[0][1].falling == f.falling and lo[0][1].clk_name(d) == f.clk_name(d) \
                    and lo[0][1] not in c:
                c.append(lo[0][1])
            else:
                return c

    def check_sync(self):
        d = self.d
        self.rest = []
        self.gated = {}
        for f, src in self.cross:
            s = src[0]
            if len(src) > 1 or self.bus_of(s):
                self.rest.append((f, src))
                continue
            what = f'{d.source_name(s)} ({d.leaf_dom(s)}) -> {f.name} ({f.dom})'
            if s not in d.ffq and s not in d.ports:
                self.v('sync', f'{what}: the source is not a flip-flop or a port')
                continue
            if d.back(f.d)[0] != s:
                n = self.paths(f.d, s)
                if n != 1:
                    self.v('sync', f'{what}: {n} paths through logic, can glitch')
                    continue
                self.gated[f.name] = sorted({d.source_name(b) for b in d.cone(f.d)[0]} - {d.source_name(s)})
            c = self.chain(f)
            if len(c) < cfg.MIN_STAGES:
                self.v('sync', f'{what}: {len(c)} flip-flop(s) before the value is used, {cfg.MIN_STAGES} needed')
                continue
            self.sync.append((s, c))
        self.sync_ends = {c[-1].name: (s, c) for s, c in self.sync}

    def bus_of(self, bit):
        n = self.d.source_name(bit)
        return next((b for b in cfg.BUSES if re.fullmatch(b['src'], n)), None)

    def paths(self, bit, s):
        """number of paths from s to bit"""
        d = self.d
        cnt = {s: 1}
        for gi in d.cone(bit)[1]:
            g = d.gates[gi]
            cnt[g.out] = sum(cnt.get(b, 0) for b in d.live_ins(g))
        return cnt.get(bit, 0)

    def check_data(self):
        """crossings that are not plain synchronizers: buses + qualifiers"""
        d, sat, pend, res = self.d, Sat(), [], {}
        self.buses, regs, qual, env = {}, {}, {}, {}
        for b in cfg.BUSES:
            r = {k: d.ff(p) for k, (p, _) in b['regs'].items()}
            miss = [b['regs'][k][0] for k, f in r.items() if f is None]
            if miss:
                self.v('data', f'{b["name"]}: register not found {miss}')
                continue
            regs[b['name']], self.buses[b['name']] = r, (set(), [])
            for f in r.values():
                if f.q not in env:
                    x = sat.var()
                    env[f.q] = (x, f'(not {x})')
            qual[b['name']] = sat.new(b['qual'].format(**{k: self.logical(b, k, f, env[f.q][0])
                                                          for k, f in r.items()}))
            end = r[b['synced']]
            if end.name not in self.sync_ends:
                self.v('data', f'{b["name"]}: qualifier {end.name} is not the end of a synchronizer')
            elif self.sync_ends[end.name][0] != r[b['req']].q:
                self.v('data', f'{b["name"]}: qualifier comes from '
                               f'{d.source_name(self.sync_ends[end.name][0])}, not from the request of the bus')
            # the way back: the sender waits for this receiver
            if r['ack'].name not in self.sync_ends or self.sync_ends[r['ack'].name][0] != r['ack_src'].q:
                self.v('data', f'{b["name"]}: the acknowledge the sender sees, {r["ack"].name}, '
                               f'is not {r["ack_src"].name} through a synchronizer')
        # every leaf of a bus from another domain: any stable value if its
        # qualifier is 1, else X. In its own domain the same register is an
        # ordinary one, so each capturing domain has its own encoding
        good, envs = [], collections.defaultdict(lambda: dict(env))
        for f, src in self.rest:
            by = [(s, self.bus_of(s)) for s in src]
            if any(b is None or b['name'] not in self.buses for _, b in by):
                self.v('data', f'{f.name} ({f.dom}): logic on asynchronous '
                               f'{sorted({d.source_name(s) for s, b in by if b is None})[:4]} without a known qualifier')
                continue
            fenv = envs[f.dom]
            for s, b in by:
                if s not in fenv:
                    x, q = sat.var(), qual[b['name']]
                    fenv[s] = (sat.new(f'(or {x} (not {q}))'), sat.new(f'(or (not {x}) (not {q}))'))
                self.buses[b['name']][0].add(s)
            for n in {b['name'] for _, b in by}:
                self.buses[n][1].append(f)
            good.append((f, sorted({b['name'] for _, b in by})))
        # First with every net that neither a bus nor a qualifier reaches as a
        # free variable: quick, and more freedom only makes a proof stronger.
        # A flip-flop that fails this is tried again with more and more of its
        # cone, in the end all of it.
        region = d.forward([s for v in self.buses.values() for s in v[0]] +
                           [f.q for v in regs.values() for f in v.values()])
        quick, qs, qenv = Sat(), [], {k: dict(v) for k, v in envs.items()}
        quick.lines, quick.n = list(sat.lines), sat.n
        for f, names in good:
            e = quick.cone(d, [f.d], (), qenv[f.dom], region)[f.d]
            qs.append(quick.ask(f'(and {e[0]} {e[1]})'))
        qres = quick.solve(['unsat'] * len(qs))
        full = [g for g, q in zip(good, qs) if qres[q] != 'unsat']
        done = [g for g, q in zip(good, qs) if qres[q] == 'unsat']
        for f, names in full:
            if self.quit_early and 'sat' in res.values():
                break
            for levels in (3, 8, 16, None):
                one, e1 = Sat(), dict(envs[f.dom])
                one.lines, one.n = list(sat.lines), sat.n
                e = one.cone(d, [f.d], (), e1, levels and d.widen(f.d, region, levels))[f.d]
                one.ask(f'(and {e[0]} {e[1]})')
                ok = one.solve(['unsat'])[0] == 'unsat'
                if ok:
                    break
            pend.append((None, len(pend), 'hold', names, f))
            res[None, len(pend) - 1] = 'unsat' if ok else 'sat'
        proto = Sat()                         # the protocol proofs, on their own
        for b in cfg.BUSES:
            n = b['name']
            if n not in self.buses:
                continue
            srcs, dsts = self.buses[n]
            if not srcs:
                self.v('config', f'bus {n}: no such crossing in the design')
                continue
            r = regs[n]
            # open: with the qualifier 1 and the bus X, a D is X
            e2 = {}
            for f in r.values():
                x = proto.var()
                e2[f.q] = (x, f'(not {x})')
            q1 = b['qual'].format(**{k: self.logical(b, k, f, e2[f.q][0]) for k, f in r.items()})
            f = min(dsts[:200], key=lambda f: len(d.cone(f.d)[1]))
            e = proto.cone(d, [f.d], srcs, e2)[f.d]
            pend.append((proto, proto.ask(f'(and {q1} {e[0]} {e[1]})'), 'open', [n], None))
            # stable: next state of the launching side, all states
            e3 = {}
            def st(f):
                proto.cone(d, [f.d], (), e3)
                if f.q not in e3:
                    x = proto.var()
                    e3[f.q] = (x, f'(not {x})')
                return e3[f.q][0], e3[f.d][0]
            side = {k: f for k, f in r.items() if f.dom == d.leaf_dom(next(iter(srcs)))}
            now = {k: self.logical(b, k, f, st(f)[0]) for k, f in side.items()}
            nxt = {k: self.logical(b, k, f, st(f)[1]) for k, f in side.items()}
            never = b.get('never')
            excl = f'(not {never.format(**now)})' if never else 'true'
            cond = b['change'].format(**now, **{k + '_n': v for k, v in nxt.items()})
            for s in sorted(srcs, key=str):
                q, dn = st(d.ffq[s])
                pend.append((proto, proto.ask(f'(and {excl} (xor {q} {dn}) (not {cond}))'), 'stable', [n], d.ffq[s]))
            if b.get('enter'):
                side = {k: f for k, f in r.items() if f.dom != d.ffq[next(iter(srcs))].dom}
                e4 = {}
                for f in side.values():
                    proto.cone(d, [f.d], (), e4)
                    if f.q not in e4:
                        x = proto.var()
                        e4[f.q] = (x, f'(not {x})')
                kw = {k: self.logical(b, k, f, e4[f.q][0]) for k, f in side.items()}
                kw.update({k + '_n': self.logical(b, k, f, e4[f.d][0]) for k, f in side.items()})
                pend.append((proto, proto.ask(b['enter'].format(**kw)), 'enter', [n], None))
            rst = [d.ffq[s] for s in srcs if d.ffq[s].rst is not None]
            if rst and not b.get('async_reset'):
                self.v('data', f'{n}: {rst[0].name} has an asynchronous reset, which can change the bus at any '
                               f'time: needs a reason in the config')
            if never:
                pend.append((proto, proto.ask(never.format(**nxt)), 'never', [n], None))
                val = self.reset_state(d.ffq[next(iter(srcs))].dom, {})
                for s in srcs:
                    f = d.ffq[s]
                    if f.rst is None or val(f.d) != f.rst_val:
                        self.v('data', f'{n}: {f.name} can change right after reset')
        mine = [p for p in pend if p[0] is proto]         # in the order asked
        for p, a in zip(mine, proto.solve(['sat' if p[2] == 'open' else 'unsat' for p in mine])):
            res[proto, p[1]] = a
        cnt = collections.Counter((n, 'hold', True) for _, names in done for n in names)
        for sv, i, kind, names, f in pend:
            want = 'sat' if kind == 'open' else 'unsat'
            for n in names:
                cnt[(n, kind, res[sv, i] == want)] += 1
            if res[sv, i] != want:
                n = ', '.join(names)
                self.v('data', {
                    'hold': f'{n}: {f and f.name} can see the asynchronous bus while its qualifier is 0',
                    'open': f'{n}: the qualifier never lets the bus through (vacuous check)',
                    'enter': f'{n}: the capturing side can start to look at the bus without a synchronized request',
                    'never': f'{n}: a state the config calls unreachable can be reached',
                    'stable': f'{n}: {f and f.name} can change outside the protocol'}[kind])
        self.proofs = cnt

    @staticmethod
    def logical(b, k, f, v):
        """the RTL value of a register; synthesis stores one that resets to 1
        inverted, in a flip-flop that resets to 0"""
        return v if b['regs'][k][1] == f.rst_val else f'(not {v})'

    def reset_state(self, dom, inputs):
        """ternary value of a net right after the reset of a domain"""
        d, val, memo = self.d, {}, {}
        for f in d.ffs:
            if f.dom == dom and f.rst is not None:
                val[f.q] = f.rst_val
        for b, n in d.ports.items():
            if n in inputs:
                val[b] = inputs[n]

        def leaf(b):
            return d.const[b] if b in d.const else memo[b] if b in memo else val.get(b, X)

        def value(bit):
            for gi in d.cone(bit)[1]:
                g = d.gates[gi]
                if g.out not in memo:
                    memo[g.out] = ev(g.type, [leaf(b) for b in g.ins])
            return leaf(bit)
        return value

    def check_fanout(self):
        first = collections.defaultdict(list)
        for s, c in self.sync:
            first[s].append(c)
        for s, cs in first.items():
            if len(cs) > 1:
                self.v('fanout', f'{self.d.source_name(s)} feeds {len(cs)} synchronizers: '
                                 f'{[c[0].name for c in cs][:4]}')

    def check_convergence(self):
        """which synchronizers meet in one cone"""
        d = self.d
        endq = {c[-1].q: (s, c) for s, c in self.sync}
        groups = collections.defaultdict(list)
        tag, stack = {}, []
        # forward: nets that carry each synchronizer output
        for q in endq:
            seen, todo = set(), [q]
            while todo:
                b = todo.pop()
                if b in seen:
                    continue
                seen.add(b)
                for k, i in d.loads[b]:
                    if k == 'gate':
                        todo.append(d.gates[i].out)
                    elif k in ('ff', 'rst'):
                        tag.setdefault((k, i.name), set()).add(q)
                    elif k == 'macro':
                        tag.setdefault((k, d.macros[i][0]), set()).add(q)
                    elif k == 'port':
                        tag.setdefault((k, i), set()).add(q)
        for (k, n), qs in tag.items():
            if len(qs) > 1:
                groups[frozenset(endq[q][1][-1].name for q in qs)].append(n)
        self.conv = []
        for names, pins in groups.items():
            why = [r for pat, r in cfg.CONVERGE if all(re.fullmatch(pat, n) for n in names)]
            self.conv.append((sorted(names), pins, why[0] if why else None))
            if not why:
                self.v('convergence', f'{sorted(names)[:4]} meet at {pins[:2]}')

    def check_resets(self):
        d = self.d
        self.resets = collections.defaultdict(list)
        for f in d.ffs:
            if f.rst is None:
                self.resets[(f.dom, 'none')].append(f)
            else:
                src = tuple(sorted(n for n, _ in d.roots(f.rst)))
                self.resets[(f.dom, src)].append(f)
        self.release = []
        for (dom, src), fs in self.resets.items():
            if src == 'none':
                continue
            rule = [r for r in cfg.RESETS if r['dom'] == dom and len(src) == 1 and re.fullmatch(r['src'], src[0])]
            if not rule:
                self.v('reset', f'{len(fs)} {dom} flip-flops, e.g. {fs[0].name}, reset by {src}: not in the config')
                continue
            r = rule[0]
            if r.get('only') and any(not re.fullmatch(r['only'], f.name) for f in fs):
                bad = [f.name for f in fs if not re.fullmatch(r['only'], f.name)]
                self.v('reset', f'{len(bad)} {dom} flip-flops reset by {src[0]} directly, e.g. {bad[0]}')
            if r.get('sync'):
                last = d.ff(re.escape(src[0]))
                n = self.reset_chain(last)
                if n < cfg.MIN_STAGES:
                    self.v('reset', f'{src[0]}: reset synchronizer of {n} stage(s)')
                self.notes['reset'].append(f'{dom}: {len(fs)} flip-flops, from {src[0]}, a {n}-stage reset synchronizer')
            else:
                self.notes['reset'].append(f'{dom}: {len(fs)} flip-flops, directly from {src[0]}: {r["why"]}')
            if r.get('release'):
                self.release_check(dom, fs, r)

    def reset_chain(self, f):
        """stages of a reset synchronizer: constant 1 shifted in"""
        d, n = self.d, 0
        while f is not None:
            n += 1
            b, inv = d.back(f.d)
            if b in d.const:
                return n if d.const[b] ^ inv ^ f.rst_val else 0
            g = d.ffq.get(b)
            if g is None or g.dom != f.dom or g.falling != f.falling:
                return 0
            f = g
        return 0

    def release_check(self, dom, fs, r):
        """state right after the reset: which D differs from the reset value"""
        value = self.reset_state(dom, r['release'])
        for f in fs:
            v = value(f.d)
            if v != f.rst_val:
                self.release.append((f, v))
                if not any(re.fullmatch(p, f.name) for p, _ in r['may_change']):
                    self.v('release', f'{f.name} can change at the first {dom} edge after reset (D = {v})')

    def check_outputs(self):
        d = self.d
        self.port_table = collections.Counter()
        for p, (dr, bits) in d.port_bits.items():
            if dr == 'input':
                dom = d.port_dom(p)
                if p in cfg.STATIC:
                    dom = f'static ({cfg.STATIC[p]})'
                elif dom == 'unknown':
                    self.v('ports', f'input {p}: no domain in the config')
                self.port_table[('input', dom)] += len(bits)
                continue
            want = [x for pat, x in cfg.OUTPUTS if re.fullmatch(pat, p)]
            if not want:
                self.v('ports', f'output {p}: no domain in the config')
                continue
            self.port_table[('output', want[0])] += len(bits)
            for b in bits:
                m = d.dommask(b) - {want[0]}
                if m:
                    self.v('ports', f'output {p} ({want[0]}) depends on {sorted(m)}')


# ------------------------------------------------------------------- mutants
def mutants(d):
    """broken copies of the design: [(function that breaks d, what, rule that
    must report it)]"""
    ff = lambda p: d.ff(p) or sys.exit(f'self-test: {p} not found')
    S = cfg.SELF_TEST
    uid = itertools.count()

    def gate(t, *ins):
        o = ('mutant', next(uid))
        d.add_gate(Gate(t, ins, o, 'mutant'))
        return o

    def bypass_stage():       # first stage's output used directly
        a, b = ff(S['gpio0']), ff(S['gpio1'])
        for f in d.ffs:
            if f.d == b.q:
                f.d = a.q
        for i, g in enumerate(d.gates):
            d.gates[i] = g._replace(ins=tuple(a.q if x == b.q else x for x in g.ins))

    def no_sync():            # port used without any flip-flop
        a = ff(S['uart0'])
        p = a.d
        z = ff(S['uart1'])
        for i, g in enumerate(d.gates):
            d.gates[i] = g._replace(ins=tuple(p if x == z.q else x for x in g.ins))
        for f in d.ffs:
            if f.d == z.q:
                f.d = p

    def logic_before():       # gate in front of a synchronizer, two sources
        f = ff(S['req0'])
        f.d = gate('$_AND_', f.d, ff(S['ack_src']).q)

    def early_tap():          # logic reads the first stage
        f = ff(S['req0'])
        v = ff(S['victim_sys'])
        v.d = gate('$_XOR_', v.d, f.q)

    def two_syncs():          # second synchronizer on the same source
        f, v = ff(S['req0']), ff(S['victim_sys'])
        q1, q2 = ('mutant', 'q1'), ('mutant', 'q2')
        a = FF('mutant_a', f.clk, f.edge, f.d, f.rst, f.rst_low, 0, q1)
        b = FF('mutant_b', f.clk, f.edge, q1, f.rst, f.rst_low, 0, q2)
        d.add_ff(a)
        d.add_ff(b)
        v.d = gate('$_XOR_', v.d, q2)

    def no_qualifier():       # destination data register loads every cycle
        f = ff(S['data_dst'])
        f.d = ff(S['data_src']).q

    def glitchy_hold():       # same function, but the async bit reconverges
        f = ff(S['data_dst'])
        a = ff(S['data_src']).q
        f.d = gate('$_OR_', gate('$_AND_', f.d, a), gate('$_AND_', f.d, gate('$_NOT_', a)))

    def unstable_source():    # bus changes without a new request
        f = ff(S['data_src'])
        f.d = gate('$_NOT_', f.d)

    def wrong_clock():        # register moved to the other clock
        ff(S['victim_sys']).clk = ff(S['ack_src_jtg']).clk

    def raw_reset():          # flip-flop on the unsynchronized reset pin
        ff(S['victim_sys']).rst = ff(S['rst0']).rst

    def gated_clock():        # clock ANDed with a register
        v = ff(S['victim_sys'])
        v.clk = gate('$_AND_', v.clk, ff(S['rst0']).q)

    def open_loop():          # the sender acknowledges itself
        f, own = ff(S['ack0']), ff(S['req_src'])
        f.d = own.q

    def half_cycle():         # second stage on the inverted clock
        f = ff(S['gpio1'])
        f.clk = gate('$_NOT_', f.clk)

    def divided_gate():       # clk_i gated with the divided clock's register
        v = ff(S['victim_sys'])
        v.clk = gate('$_AND_', v.clk, ff(S['pclk']).q)

    def meet_at_port():       # two synchronizers, one output pin
        a, b = ff(S['gpio1']).q, ff(S['uart1']).q
        dr, bits = d.port_bits[S['port']]
        d.port_bits[S['port']] = (dr, [gate('$_AND_', a, b)])

    def new_crossing():       # unrelated path between the domains
        v = ff(S['victim_sys'])
        v.d = gate('$_XOR_', v.d, ff(S['ack_src_jtg']).q)

    return [(bypass_stage, 'GPIO synchronizer reduced to one stage', 'sync'),
            (no_sync, 'UART RX used without its synchronizer', 'sync'),
            (logic_before, 'gate with a register of the sending domain in front of a synchronizer', 'data'),
            (early_tap, 'first synchronizer stage read by logic', 'sync'),
            (two_syncs, 'one source into two synchronizers', 'fanout'),
            (no_qualifier, 'bus captured without its request', 'data'),
            (glitchy_hold, 'hold path that can glitch, same function', 'data'),
            (unstable_source, 'bus register changes without a request', 'data'),
            (wrong_clock, 'system register clocked by TCK', 'sync'),
            (raw_reset, 'register on the raw reset pin', 'reset'),
            (gated_clock, 'clock gated by a register', 'clock'),
            (new_crossing, 'unsynchronized path TCK -> system', 'sync'),
            (open_loop, 'sender that acknowledges itself', 'data'),
            (half_cycle, 'second synchronizer stage on the inverted clock', 'sync'),
            (divided_gate, 'clock gated by the divided clock', 'clock'),
            (meet_at_port, 'two synchronizers that meet at an output', 'convergence')]


def run_mutant(i):
    """in a forked copy of the process, so nothing has to be undone"""
    fn, what, rule = mutants(DESIGN)[i]
    fn()
    DESIGN.index()
    v = Check(DESIGN).run(only=rule).viol
    hit = [w for r, w in v if r == rule]
    return what, rule, hit[0] if hit else None, len(v)


def self_test(d):
    global DESIGN
    DESIGN = d
    n = len(mutants(d))
    with multiprocessing.get_context('fork').Pool(3, maxtasksperchild=1) as p:
        return p.map(run_mutant, range(n), chunksize=1)


# -------------------------------------------------------------------- report
def report(d, c, args, tests, out):
    w = lambda s='': print(s, file=out)
    w(f'# CDC / RDC structural check of {cfg.TOP}: {args.label}')
    w('# (scripts/run_cdc.sh, blocks/soc_top/cdc/scripts/cdc_check.py)')
    w()
    w('== clock domains')
    n = collections.Counter(f.dom for f in d.ffs)
    m = collections.Counter(d.macro_dom)
    for clk, dom in cfg.CLOCKS.items():
        neg = sum(1 for f in d.ffs if f.dom == dom and f.falling)
        w(f'{dom:8s} {clk:12s} {n[dom]:7d} flip-flops{f" ({neg} on the falling edge)" if neg else ""}, {m[dom]} SRAM macros')
        for (dm, n_), k in sorted(d.divided.items(), key=str):
            if dm == dom:
                why = next((x[2] for x in cfg.DIVIDED if re.fullmatch(x[0], n_)), '')
                w(f'{"":8s} of these {k} on {n_}: {why}')
    for (dr, dom), k in sorted(c.port_table.items()):
        w(f'ports    {dr:7s} {dom}: {k} bits')
    w()
    w(f'== crossings: {len(c.cross)} flip-flops see another domain or an asynchronous port')
    w(f'synchronizers: {len(c.sync)}')
    for s, ch in sorted(c.sync, key=lambda t: t[1][0].name):
        w(f'  {d.leaf_dom(s):5s} -> {ch[0].dom:4s} {len(ch)} stages  {d.source_name(s)}  ->  {ch[0].name}')
        if ch[0].name in c.gated:
            w(f'         one path through logic with {", ".join(c.gated[ch[0].name])} (same domain as the synchronizer)')
    w('buses with a synchronized qualifier:')
    for b in cfg.BUSES:
        if b['name'] not in c.buses:
            continue
        srcs, dsts = c.buses[b['name']]
        if not srcs:
            continue
        s0, d0 = next(iter(srcs)), dsts[0]
        w(f'  {d.leaf_dom(s0)} -> {d0.dom}  {b["name"]}: {len(srcs)} source bits, {len(dsts)} capturing flip-flops')
        for k in ('hold', 'enter', 'stable', 'never', 'open'):
            ok, bad = c.proofs[(b['name'], k, True)], c.proofs[(b['name'], k, False)]
            if ok or bad:
                w(f'      {k:7s} {ok} proved{f", {bad} FAILED" if bad else ""}')
        if b.get('async_reset') and any(d.ffq[s].rst is not None for s in srcs):
            w(f'      not proved: {b["async_reset"]}')
    w()
    w('== convergence of synchronized signals')
    byr = collections.defaultdict(list)
    for names, pins, why in c.conv:
        byr[why].append((names, pins))
    for why, l in byr.items():
        w(f'  {len({n for ns, _ in l for n in ns})} synchronizers, {len(l)} combinations, at {sum(len(p) for _, p in l)} pins: '
          f'{why or "NOT REVIEWED"}')
    if not c.conv:
        w('  none')
    w()
    w('== resets')
    for l in c.notes['reset']:
        w('  ' + l)
    for (dom, src), fs in sorted(c.resets.items(), key=str):
        if src == 'none':
            w(f'  {dom}: {len(fs)} flip-flops without reset')
    if c.release:
        w(f'  registers that can change at the first edge after an unsynchronized reset release: {len(c.release)}')
        for r in cfg.RESETS:
            for pat, why in r.get('may_change', []):
                hit = [f for f, _ in c.release if re.fullmatch(pat, f.name)]
                if hit:
                    w(f'    {len(hit):3d}  {hit[0].name}{" ..." if len(hit) > 1 else ""}: {why}')
    w()
    if tests is not None:
        w('== self-test: broken copies of the design, each must be reported')
        for what, rule, hit, n in tests:
            w(f'  {"caught" if hit else "MISSED":7s} {what}  [rule {rule}{", " + str(n) + " violations" if n != 1 else ""}]')
        w()
    w(f'== violations: {len(c.viol)}')
    for rule, what in c.viol[:200]:
        w(f'  {rule}: {what}')
    ok = not c.viol and all(t[2] for t in tests or [])
    w(f'result: {"PASS" if ok else "FAIL"}')
    return ok


def main():
    t0 = time.time()
    ap = argparse.ArgumentParser()
    ap.add_argument('design')
    ap.add_argument('report')
    ap.add_argument('--cells')
    ap.add_argument('--label', default='design')
    ap.add_argument('--self-test', action='store_true')
    ap.add_argument('--pairs', help='write the crossing pairs (source, destination) for the STA cross-check')
    a = ap.parse_args()
    d = Design(a.design, a.cells)
    c = Check(d).run()
    if a.pairs:
        with open(a.pairs, 'w') as f:
            for s, ch in c.sync:
                f.write(f'sync\t{len(ch)}\t{d.leaf_dom(s)}\t{ch[0].dom}\t{d.source_name(s)}\t{ch[0].name}\n')
            stages = {b['name']: len(c.sync_ends[d.ff(b['regs'][b['synced']][0]).name][1]) for b in cfg.BUSES}
            for name, (srcs, dsts) in c.buses.items():
                for f2 in dsts:
                    for b in d.cone(f2.d)[0]:
                        if b in srcs:
                            f.write(f'{name}\t{stages[name]}\t{d.leaf_dom(b)}\t{f2.dom}\t'
                                    f'{d.source_name(b)}\t{f2.name}\n')
    tests = None
    if a.self_test:
        tests = self_test(d)
    with open(a.report, 'w') as f:
        ok = report(d, c, a, tests, f)
    print(open(a.report).read())
    print(f'cdc_check: {a.label}: {"PASS" if ok else "FAIL"}, {time.time() - t0:.0f} s')
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
