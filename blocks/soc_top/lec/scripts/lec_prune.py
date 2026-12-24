#!/usr/bin/env python3
# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
"""Delete the bulky partition database of a finished EQY run.

Keeps strategies/ (each partition's status and logs) and the run's status;
removes the design copies and the per-partition netlists, which for this SoC
are over 10 GB.

usage: lec_prune.py <eqy workdir>
"""
import os
import shutil
import sys

w = sys.argv[1]
for name in ('partitions', 'fragments', 'modules'):
    shutil.rmtree(os.path.join(w, name), ignore_errors=True)
for name in ('combined.il', 'gold.il', 'gate.il', 'gate_recoded.il', 'partition.log'):
    path = os.path.join(w, name)
    if os.path.exists(path):
        os.remove(path)
