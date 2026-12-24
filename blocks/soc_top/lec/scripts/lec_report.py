#!/usr/bin/env python3
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
"""Summarize the partitions of the EQY runs.

A partition is PASS if any strategy proved it, FAIL if a strategy found a
difference, UNKNOWN if the strategies ran without a verdict.

usage: lec_report.py <lec work dir> <report dir> <run>...
writes <report dir>/lec_partitions.txt and lec_counts.txt
"""
import collections
import os
import sys

work, out, runs = sys.argv[1], sys.argv[2], sys.argv[3:]
res, by = {}, collections.Counter()
for run in runs:
    sdir = os.path.join(work, 'eqy_' + run, 'strategies')
    parts = sorted(os.listdir(sdir)) if os.path.isdir(sdir) else []
    for p in parts:
        st = {}
        for s in sorted(os.listdir(os.path.join(sdir, p))):
            f = os.path.join(sdir, p, s, 'status')
            if os.path.exists(f):
                t = open(f).read().split()
                # "PASS (cached)": a later strategy that was not run because an
                # earlier one had proved the partition; not a proof of its own
                if t[1:2] == ['(cached)']:
                    continue
                st[s] = t[0] if t else 'ERROR'
        if any(v == 'PASS' for v in st.values()):
            r = 'PASS'
            by['PASS by ' + next(k for k, v in st.items() if v == 'PASS')] += 1
        elif any(v == 'FAIL' for v in st.values()):
            r = 'FAIL'
        elif st:
            r = 'UNKNOWN'
        else:
            r = 'NOT RUN'
        res[(run, p)] = (r, st)

cnt = collections.Counter(r for r, _ in res.values())
with open(os.path.join(out, 'lec_partitions.txt'), 'w') as f:
    f.write('# every EQY partition: result, run (rx = pcie_tl_rx alone, soc = the '
            'rest of the SoC), partition, then each strategy tried\n')
    for (run, p), (r, st) in res.items():
        f.write(f'{r:8s} {run:3s} {p}  ' + ' '.join(f'{k}={v}' for k, v in st.items()) + '\n')
with open(os.path.join(out, 'lec_counts.txt'), 'w') as f:
    f.write(f'partitions: {len(res)}\n')
    for run in runs:
        f.write(f'  run {run}: {sum(1 for (r, _) in res if r == run)}\n')
    for k in ('PASS', 'FAIL', 'UNKNOWN', 'NOT RUN'):
        f.write(f'{k:8s} {cnt.get(k, 0)}\n')
    for k, v in sorted(by.items()):
        f.write(f'  {k}: {v}\n')
