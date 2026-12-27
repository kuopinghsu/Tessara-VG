#!/usr/bin/env python3
"""Moves gates that a signal only passes on its way through a block.  Any Python 3, no other tools.

usage: shortcut.py <folder of partition.py> [--keep block ...] [--move gate:block ...] [--dry]

The split looks for few wires between the blocks.  So a gate can end up in a block that has nothing
else to do with its signals, and the signal goes there and back: two borders, two buffers and two long
wires for one inverter.  On a path that crosses many blocks in one clock this costs more than the gates.

A gate moves if all its wires are ports of its block and nothing else in there drives or reads its
output.  It goes to the block that drives its input, or else to the only one that reads its output.
--keep names blocks that stay as they are, because their layout is finished.  --move moves a gate by
hand, for example one whose output has a single reader in another block.  --dry only lists the gates.

Changes net.v, ports.txt and info.json of the blocks and top/net.v.  Run floorplan.py and budget.py
afterwards.  The gates of the chip and the nets between them stay the same.
"""
import argparse, collections, json, re, sys

ap = argparse.ArgumentParser()
ap.add_argument('dir')
ap.add_argument('--keep', nargs='*', default=[])
ap.add_argument('--move', nargs='*', default=[])
ap.add_argument('--dry', action='store_true')
a = ap.parse_args()
CELL = re.compile(r'^  (\w+) (\w+) \(\n(.*?)\n  \);\n', re.S | re.M)
PIN = re.compile(r'\.(\w+) *\( *(\w+) *\)')
OUT = {'Z', 'ZN', 'Q', 'QN', 'S', 'CO', 'GCK'}
STATE = re.compile(r'(DFF|SDFF|DL|CLKGATE|TLAT)')      # flip-flops, latches and clock gates stay
names = open(a.dir + '/list.txt').read().split()
if set(a.keep) - set(names):
    sys.exit('no such block: ' + ' '.join(set(a.keep) - set(names)))


class Block:
    def __init__(self, name):
        self.name = name
        t = open(f'{a.dir}/{name}/net.v').read()
        i = t.index('endmodule')
        self.body, self.tail = t[:i], t[i:]            # the block itself, then the modules in it
        self.ports = dict((p, d) for d, p in re.findall(r'^  (input|output) +(\w+) *;', self.body, re.M))
        self.changed = False
        self.uses = None

    def index(self):                                   # how often a net appears at the gates
        if self.uses is None:
            start = min((m.start() for m in [CELL.search(self.body)] if m), default=0)
            self.gate = {m[2]: (m[1], dict(PIN.findall(m[3]))) for m in CELL.finditer(self.body)}
            self.uses = collections.Counter(re.findall(r'\w+', re.sub(r'\.\w+ *\(', '(', self.body[start:])))
            self.uses.update(w for l in re.findall(r'^  assign (.*?);', self.body[:start], re.M) for w in re.findall(r'\w+', l))

    def add_port(self, p, d):
        self.ports[p] = d
        self.body = self.body.replace('(', f'({p} , ', 1)
        wire = '' if re.search(rf'^  wire {p} *;', self.body, re.M) else f'  wire {p} ;\n'
        i = self.body.index(';\n') + 2
        self.body = self.body[:i] + f'  {d} {p} ;\n{wire}' + self.body[i:]

    def drop_port(self, p, used):                      # used: the wire goes on inside the block
        del self.ports[p]
        i = self.body.index(';\n')
        head = re.sub(rf'\b{p}\s*,\s*|,\s*{p}\s*(?=\))', '', self.body[:i], count=1)
        if re.search(rf'\b{p}\b', head):
            sys.exit(f'{self.name}: port {p} is still in the list')
        rest = re.sub(rf'^  (?:input|output) {p} *;\n', '', self.body[i:], count=1, flags=re.M)
        self.body = head + (rest if used else re.sub(rf'^  wire {p} *;\n', '', rest, count=1, flags=re.M))


blk = {b: Block(b) for b in names}
driver, users = {}, collections.defaultdict(set)
for b in names:
    for p, d in blk[b].ports.items():
        if d == 'output':
            driver[p] = b
        else:
            users[p].add(b)
free = [b for b in names if b not in a.keep]
for b in free:
    blk[b].index()

# ---- which gates -----------------------------------------------------------------------------------------------
plan = []
hand = dict(m.split(':') for m in a.move)
for b in free:
    B = blk[b]
    for g, (cell, pins) in B.gate.items():
        o = [n for p, n in pins.items() if p in OUT]
        i = [n for p, n in pins.items() if p not in OUT]
        if g in hand:
            to = hand.pop(g)
            if to not in free or to == b:
                sys.exit(f'{g} cannot go from {b} to {to}')
            if len(o) != 1 or STATE.match(cell) or B.ports.get(o[0]) != 'output' or B.uses[o[0]] != 1:
                sys.exit(f'{g}: the output has readers in {b}, or it is not a simple gate')
            if any(n not in B.ports for n in i):
                sys.exit(f'{g}: an input is not known outside of {b}')
            plan.append((g, b, to))
            continue
        if STATE.match(cell) or len(o) != 1 or not i or B.ports.get(o[0]) != 'output' or B.uses[o[0]] != 1:
            continue
        if any(B.ports.get(n) != 'input' for n in i):
            continue
        src = {driver.get(n) for n in i}
        to = src.pop() if len(src) == 1 else None
        if to not in free:
            to = next(iter(users[o[0]])) if len(users[o[0]]) == 1 else None
        if to in free and to != b:
            plan.append((g, b, to))
if hand:
    sys.exit('no such gate in the blocks that may change: ' + ' '.join(hand))
print(f'{len(plan)} gates move' + (' (not done)' if a.dry else ''))
for (b, to), n in sorted(collections.Counter((b, to) for _, b, to in plan).items()):
    print(f'  {b} -> {to}: {n}   ' + ' '.join(g for g, x, y in plan if (x, y) == (b, to))[:100])
if a.dry or not plan:
    sys.exit()

# ---- move them -------------------------------------------------------------------------------------------------
top = open(a.dir + '/top/net.v').read()
conn = {}                                              # block: {port: net of the chip}
for m in CELL.finditer(top):
    if m[1] in blk:
        conn[m[1]] = {p: e.strip() for p, e in re.findall(r'\.(\w+) *\(([^()]*)\)', m[3])}
for n in {n for g, b, _ in plan for n in blk[b].gate[g][1].values()}:
    for b in names:
        if n in blk[b].ports and conn[b][n] != n:
            sys.exit(f'{n} has another name on the chip: {conn[b][n]}')


def port(b, p, d):                                     # d: input, output or None; inside the wire may go on
    B = blk[b]
    if B.ports.get(p) != d:
        if b in a.keep:
            sys.exit(f'{b} is finished, but its port {p} would change')
        if p in B.ports:
            B.drop_port(p, B.uses[p] > 0)
            conn[b].pop(p)
        if d:
            B.add_port(p, d)
            conn[b][p] = p
        B.changed = True


for g, b, to in plan:
    B, T = blk[b], blk[to]
    cell, pins = B.gate.pop(g)
    m = next(m for m in re.finditer(rf'^  {cell} {g} \(\n.*?\n  \);\n', B.body, re.S | re.M))
    B.body = B.body[:m.start()] + B.body[m.end():]
    T.body += m[0]
    T.gate[g] = cell, pins
    B.changed = T.changed = True
    for p, n in pins.items():
        B.uses[n] -= 1
        T.uses[n] += 1
    for p, n in pins.items():
        if p in OUT:
            driver[n] = to
            users[n].discard(to)
            port(b, n, None)
            port(to, n, 'output' if users[n] else None)
            if not users[n] and not re.search(rf'^  wire {n} *;', T.body, re.M):
                sys.exit(f'{n}: no wire in {to}')
        else:
            if driver[n] != to:
                users[n].add(to)
                port(to, n, 'input')
            if driver[n] != b and not B.uses[n]:
                users[n].discard(b)
                port(b, n, None)
            d = driver[n]
            if not users[n] and d not in a.keep:       # nobody outside reads it any more
                port(d, n, None)


def swap(m):
    if m[1] not in blk or not blk[m[1]].changed:
        return m[0]
    return f'  {m[1]} {m[2]} (\n' + ',\n'.join(f'    .{p}({e})' for p, e in conn[m[1]].items()) + '\n  );\n'


top = CELL.sub(swap, top)
open(a.dir + '/top/net.v', 'w').write(top)
for b in names:
    B = blk[b]
    d = f'{a.dir}/{b}'
    if B.changed:
        open(d + '/net.v', 'w').write(B.body + B.tail)
    order = [p for p in re.findall(r'^  (?:input|output) +(\w+) *;', B.body, re.M)]
    with open(d + '/ports.txt', 'w') as f:
        wires = collections.Counter()
        for p in order:
            o = sorted(users[p] if B.ports[p] == 'output' else {driver.get(p, 'pad')}) or ['pad']
            wires.update(o)
            f.write(f'{p} {B.ports[p]} ' + ' '.join(o) + '\n')
    i = json.load(open(d + '/info.json'))
    i['wires'], i['ports'] = wires, len(order)
    json.dump(i, open(d + '/info.json', 'w'), indent=1)
print('changed: ' + ' '.join(b for b in names if blk[b].changed))
