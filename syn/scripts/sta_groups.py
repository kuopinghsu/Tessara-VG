#!/usr/bin/env python3
"""Timing of the chip with all its gates, in parts: `make sta MODE=groups`.

All blocks at once need more memory than most computers have to spare.  So OpenSTA runs several times (sta.tcl), each time with the gates of some blocks
and the timing models of the others.  The groups are chosen so that any two blocks with a wire between them are in one
group: every path from a register in one to a register in another counts with real gates and wires at both ends.

usage: sta_groups.py <build dir> <block> ..
       environment: JOBS (2), GROUP_CELLS (900000), LIST=1 (only list the groups)
output: <build>/sta/groups.txt and one file per group
"""
import os
import re
import subprocess
import sys
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor

root, blocks = sys.argv[1], sys.argv[2:]
limit = int(os.environ.get('GROUP_CELLS', 900000))
jobs = int(os.environ.get('JOBS', 2))


def cells(b):
    with open(f'{root}/blocks/{b}/out/{b}.v') as f:
        return sum(1 for l in f if re.match(r' [A-Z]\w+ \S+ +\(', l) and not re.match(r' (FILL|TAP)CELL', l))


def pairs():
    """blocks with a way from one to the other, through any gates of the chip between them"""
    drives, loads = {}, defaultdict(list)
    with open(f'{root}/blocks/top/out/vg_top.v') as f:
        text = f.read()
    for kind, inst, body in re.findall(r'^ (\w+) (\S+) +\((.*?)\);', text, re.M | re.S):
        for pin, net in re.findall(r'\.(\S+?)\s*\(([^()]*)\)', body):
            net = net.strip()
            if not net or net == 'clk' or net.startswith('chipclk'):
                continue
            out = (pin in outputs[kind]) if kind in outputs else pin in ('Z', 'ZN', 'Q', 'QN', 'CO', 'S')
            if out:
                drives[net] = (kind, inst)
            else:
                loads[net].append((kind, inst))
    after = defaultdict(set)                # gate of the chip -> nets behind it
    for net, (kind, inst) in drives.items():
        after[inst].add(net)
    found = set()
    for net, (kind, inst) in drives.items():
        if kind not in outputs:
            continue
        todo, seen = [net], set()
        while todo:
            n = todo.pop()
            if n in seen:
                continue
            seen.add(n)
            for k, i in loads[n]:
                if k in outputs:
                    if k != kind:
                        found.add(tuple(sorted((k, kind))))
                else:
                    todo.extend(after[i])
    return found


outputs = {}
for b in blocks:
    with open(f'{root}/blocks/{b}/out/{b}.v') as f:
        head = []
        for l in f:
            if re.match(r' [A-Z]\w+ \S+ +\(', l):
                break
            head.append(l)
    outputs[b] = set(re.findall(r'^ output (\S+?);', ''.join(head), re.M))
    if not outputs[b]:
        sys.exit(f'{b}: no outputs found')

size = {b: cells(b) for b in blocks}
need = pairs()
left = set(need)
groups = []
while left:
    # start with the biggest pair that is missing, then add what covers the most for its size
    g = set(max(sorted(left), key=lambda p: size[p[0]] + size[p[1]]))
    while True:
        best = None
        for b in blocks:
            if b in g or sum(size[x] for x in g) + size[b] > limit:
                continue
            gain = sum(1 for x in g if tuple(sorted((b, x))) in left)
            if gain and (best is None or gain / size[b] > best[0]):
                best = (gain / size[b], b)
        if not best:
            break
        g.add(best[1])
    groups.append([b for b in blocks if b in g])
    left -= {p for p in left if p[0] in g and p[1] in g}
alone = [b for b in blocks if not any(b in g for g in groups)]
groups += [[b] for b in alone]
print(f'{len(need)} pairs of blocks are connected, {len(groups)} groups, {sum(size.values()):,} gates')
if os.environ.get('LIST'):
    for g in groups:
        print(f'{sum(size[b] for b in g):9,}  {" ".join(g)}')
    sys.exit()


def run(k):
    log = f'{root}/sta/group{k + 1}.txt'
    with open(log + '.part', 'w') as f:
        r = subprocess.run(['sta', '-no_splash', '-exit', '/scripts/sta.tcl'], stdout=f, stderr=subprocess.STDOUT,
                           env=dict(os.environ, MODE='flat', BLOCKS=' '.join(blocks), FLAT=' '.join(groups[k])))
    with open(log + '.part') as f:
        text = f.read()
    v = [re.search(p, text, re.M) for p in (r'^worst slack max (\S+)', r'^worst slack min (\S+)', r'^tns max (\S+)',
                                            r'^=== flip-flops, gates of clocks and ports: (\S+)', r'^=== done')]
    if r.returncode or not all(v):
        print(f'group {k + 1} failed, see {log}.part', flush=True)
        return None
    os.replace(log + '.part', log)
    v = [float(x[1]) for x in v[:4]]
    print(f'{k + 1:3}  setup {v[0]:7.3f}  sum {v[2]:8.3f}  hold {v[1]:7.3f}  without latches {v[3]:7.3f}  ',
          ' '.join(groups[k]), flush=True)
    return v


with ThreadPoolExecutor(jobs) as pool:
    results = list(pool.map(run, range(len(groups))))
if None in results:
    sys.exit(1)
line = (f'all {len(blocks)} blocks with their gates, {len(groups)} groups: setup {min(v[0] for v in results):.3f} ns, '
        f'without latches {min(v[3] for v in results):.3f} ns, hold {min(v[1] for v in results):.3f} ns')
with open(f'{root}/sta/groups.txt', 'w') as f:
    f.write(line + '\n')
print('=== ' + line)
