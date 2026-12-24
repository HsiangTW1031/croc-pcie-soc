#!/usr/bin/env python3
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
"""Copies of Croc's CDC modules for simulation, with cdc_wire on every signal
between the clock domains, and optionally one fault. The RTL itself is not
changed. usage: make_sim_rtl.py <common_cells dir> <out dir> [fault]"""
import os
import re
import sys

src, out = sys.argv[1:3]
fault = sys.argv[3] if len(sys.argv) > 3 else 'none'
os.makedirs(out, exist_ok=True)


def sub(s, a, b, n):
    assert len(re.findall(a, s)) == n, f'{a}: {len(re.findall(a, s))} matches, expected {n}'
    return re.sub(a, b, s)


p = open(f'{src}/cdc_2phase_clearable.sv').read()
for w, t in (('async_req', 'logic'), ('async_ack', 'logic'), ('async_data', 'T')):
    p = sub(p, rf'(\.{w}_i\s*\( {w}) ', r'\1_late ', 1)
    p = sub(p, rf'(\(\* dont_touch = "true" \*\) {t} {w};)',
            rf'\1\n  {t} {w}_late;\n  cdc_wire #(.Width($bits({t}))) i_wire_{w} (.a_i({w}), .y_o({w}_late));', 1)
c = open(f'{src}/cdc_reset_ctrlr.sv').read()
decl = ''
for d in ('a2b', 'b2a'):
    for w, t, pin in (('req', 'logic', 'async_req_i'), ('ack', 'logic', 'async_ack_i'),
                      ('next_phase', 'clear_seq_phase_e', 'async_next_phase_i')):
        n = f'async_{d}_{w}'
        c = sub(c, rf'(\.{pin}\s*\( {n}) ', r'\1_late ', 1)
        decl += f'  {t} {n}_late;\n  cdc_wire #(.Width($bits({t}))) i_wire_{d}_{w} (.a_i({n}), .y_o({n}_late));\n'
c = sub(c, r'(\n  cdc_reset_ctrlr_half #\([^;]*?i_cdc_reset_ctrlr_half_a)', '\n' + decl.replace('\\', r'\\') + r'\1', 1)
f = open(f'{src}/cdc_4phase.sv').read()

if fault == 'raw_request':        # receiver acts on the unsynchronized request
    p = sub(p, r'req_synced_q1 <= req_synced;', 'req_synced_q1 <= async_req_i;', 1)
    p = sub(p, r'if \(req_synced != req_synced_q1 && !valid_o\)', 'if (async_req_i != req_synced_q1 && !valid_o)', 1)
elif fault == 'no_ack':           # sender does not wait for the acknowledge
    p = sub(p, r'assign ready_o = \(req_src_q == ack_synced\);', "assign ready_o = 1'b1;", 1)
elif fault == 'no_isolate':       # receiver not isolated during a clear
    p = sub(p, r'assign dst_valid_o = s_dst_valid & !s_dst_isolate_req;', 'assign dst_valid_o = s_dst_valid;', 1)
    p = sub(p, r'src_valid_i & !s_src_isolate_req', 'src_valid_i', 1)
    p = sub(p, r'assign src_ready_o = s_src_ready & !s_src_isolate_req;', 'assign src_ready_o = s_src_ready;', 1)
elif fault == 'no_clear':         # the clear request of the other side ignored
    c = sub(c, r'assign clear_o = initiator_clear_out \|\| receiver_clear_out;', 'assign clear_o = initiator_clear_out;', 1)
elif fault != 'none':
    sys.exit(f'unknown fault {fault}')
for n, s in (('cdc_2phase_clearable', p), ('cdc_reset_ctrlr', c), ('cdc_4phase', f)):
    open(f'{out}/{n}.sv', 'w').write(s)
