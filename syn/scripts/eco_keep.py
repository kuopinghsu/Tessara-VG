# Last part of a repair (eco.sh), behind the router: every wire that it changed without need gets its old route back.
# When the router reads a finished layout, it checks everything once more, repairs faults that it missed the first time, and
# moves other wires anywhere in the block for that.  One of them ended up too close to a power stripe, unnoticed.
# Runs in OpenROAD (openroad -python).
#   OLD/route.odb   the layout from before
#   OLD/eco/nets.txt  the nets that had to be routed again
# A net keeps its new wire if the old one is too close to something: that was one of the faults, or a new wire or a cell of
# the repair is there now.
#   OUT/route.odb   changed in place
import math
import os
import sys
from collections import defaultdict

import odb

D = odb.dbWireDecoder
START = (D.PATH, D.JUNCTION, D.SHORT, D.VWIRE)


def load(path):
    db = odb.dbDatabase.create()
    odb.read_db(db, path)
    return db, db.getChip().getBlock()


def code(net):
    """The wire as a list: kind, layer, value, number of the point."""
    r, d = [], D()
    if not net.getWire():
        return r
    d.begin(net.getWire())
    while (op := d.next()) != D.END_DECODE:
        if op in START:
            r.append((op, d.getLayer().getName(), d.getWireType(), None if op == D.PATH else d.getJunctionValue()))
        elif op in (D.POINT, D.POINT_EXT):            # x, y and perhaps the length behind the end
            r.append((D.POINT, d.getLayer().getName(), tuple(d.getPoint() if op == D.POINT else d.getPoint_ext()), d.getJunctionId()))
        elif op == D.TECH_VIA:
            r.append((op, d.getLayer().getName(), d.getTechVia().getName(), d.getJunctionId()))
        elif op == D.RECT:                            # a patch, relative to the last point
            r.append((op, d.getLayer().getName(), tuple(d.getRect()), None))
        elif op == D.RULE:
            r.append((op, None, None, None))
        else:
            sys.exit(f'{net.getName()}: part {op} of a wire is not covered here')
    return r


def shapes(net, wire):
    """(layer, x0, y0, x1, y1) of the metal and the vias of a wire"""
    r, last, wide = [], None, net.getNonDefaultRule()
    for op, l, v, _ in wire:
        if op in START:
            last = None
        elif op == D.POINT:
            layer = TECH.findLayer(l)
            rule = wide.getLayerRule(layer) if wide else None
            h = (rule.getWidth() if rule else layer.getWidth()) // 2
            x, y, *ext = v
            e = max(h, *ext) if ext else h
            if last:
                a, b = last
                gx, gy = (e, h) if b == y and a != x else (h, e) if a == x and b != y else (h, h)
                r.append((l, min(a, x) - gx, min(b, y) - gy, max(a, x) + gx, max(b, y) + gy))
            last = x, y
        elif op == D.TECH_VIA:
            for b in TECH.findVia(v).getBoxes():
                r.append((b.getTechLayer().getName(), last[0] + b.xMin(), last[1] + b.yMin(), last[0] + b.xMax(), last[1] + b.yMax()))
        elif op == D.RECT:
            r.append((l, last[0] + v[0], last[1] + v[1], last[0] + v[2], last[1] + v[3]))
    return r


def power(net):
    """the same for the power grid"""
    r = []
    for w in net.getSWires():
        for s in w.getWires():
            if not s.isVia():
                r.append((s.getTechLayer().getName(), s.xMin(), s.yMin(), s.xMax(), s.yMax()))
                continue
            x, y = (s.xMin() + s.xMax()) // 2, (s.yMin() + s.yMax()) // 2
            for b in (s.getTechVia() or s.getBlockVia()).getBoxes():
                r.append((b.getTechLayer().getName(), x + b.xMin(), y + b.yMin(), x + b.xMax(), y + b.yMax()))
    return r


def write(net, wire):
    if net.getWire():
        odb.dbWire.destroy(net.getWire())
    e, ids = odb.dbWireEncoder(), {}
    e.begin(odb.dbWire.create(net))
    for op, l, v, j in wire:
        if op == D.PATH:
            e.newPath(TECH.findLayer(l), v)
        elif op == D.JUNCTION:
            e.newPath(ids[j], v)
        elif op == D.POINT:
            ids[j] = e.addPoint(*v)
        elif op == D.TECH_VIA:
            ids[j] = e.addTechVia(TECH.findVia(v))
        elif op == D.RECT:
            e.addRect(*v)
        else:
            sys.exit(f'{net.getName()}: part {op} of a wire is not covered here')
    e.end()


olddb, old = load(os.environ['OLD'] + '/route.odb')
newdb, new = load(os.environ['OUT'] + '/route.odb')
TECH = newdb.getTech()
um = new.getDbUnitsPerMicron()
space = {l.getName(): l.getSpacing() for l in TECH.getLayers()}
need = set(open(os.environ['OLD'] + '/eco/nets.txt').read().split())
now, before = {}, {}
for net in new.getNets():
    n = net.getName()
    now[n] = shapes(net, code(net)) + power(net)
    o = old.findNet(n)
    if not o or n in need:
        continue
    c = code(o)
    s = shapes(net, c)
    if set(s) != set(now[n]) and not net.getSWires():
        before[n] = c, s
print(f'=== the router changed {len(before)} more nets than the {len(need)} it had to')
if not before:
    sys.exit(0)
owner, moved = {}, 0               # pins and blockages of the cells that are new, stronger or at another place
for i in new.getInsts():
    o = old.findInst(i.getName())
    if o and o.getMaster().getName() == i.getMaster().getName() and o.getLocation() == i.getLocation() and o.getOrient() == i.getOrient():
        continue
    if i.getMaster().getName().startswith('FILLCELL'):
        continue
    moved += 1
    (px, py), turn = i.getLocation(), i.getOrient()
    w, h = i.getMaster().getWidth(), i.getMaster().getHeight()

    def at(boxes):                 # cells of a row are never turned by 90 degrees
        r = []
        for b in boxes:
            x0, y0, x1, y1 = b.xMin(), b.yMin(), b.xMax(), b.yMax()
            if turn in ('MY', 'R180'):
                x0, x1 = w - x1, w - x0
            if turn in ('MX', 'R180'):
                y0, y1 = h - y1, h - y0
            if b.getTechLayer():
                r.append((b.getTechLayer().getName(), px + x0, py + y0, px + x1, py + y1))
        return r
    now[f'the inside of {i.getName()}'] = at(i.getMaster().getObstructions())
    for t in i.getITerms():
        pin = f'{i.getName()}/{t.getMTerm().getName()}'
        now[pin] = at(b for p in t.getMTerm().getMPins() for b in p.getGeometry())
        owner[pin] = t.getNet().getName() if t.getNet() else None
print(f'=== {moved} cells changed')

CELL = 20 * um
AROUND = 2 * um                    # more than any spacing


def cells(s):
    for l, x0, y0, x1, y1 in s:
        for i in range((x0 - AROUND) // CELL, (x1 + AROUND) // CELL + 1):
            for j in range((y0 - AROUND) // CELL, (y1 + AROUND) // CELL + 1):
                yield l, i, j


# only the surroundings of the changed nets matter; a power stripe has very many cells
near = {c for n, (_, s) in before.items() for c in cells(s + now[n])}
grid = defaultdict(lambda: defaultdict(list))         # cell -> (net, old or new) -> shapes
for n, s in now.items():
    for q in s:
        for c in cells([q]):
            if c in near:
                grid[c][n, 'new'].append(q)
for n, (_, s) in before.items():
    for q in s:
        for c in cells([q]):
            grid[c][n, 'old'].append(q)
use = {n: 'old' if n in before else 'new' for n in now}


def clash(n):
    """What is too close to the wire that net n has at the moment: (net, layer, distance, x, y) or None"""
    for q in before[n][1] if use[n] == 'old' else now[n]:
        l, x0, y0, x1, y1 = q
        for c in cells([q]):
            for (o, which), s in grid[c].items():
                if o == n or use[o] != which or owner.get(o) == n:
                    continue
                for m, u0, v0, u1, v1 in s:
                    g = math.hypot(max(0, u0 - x1, x0 - u1), max(0, v0 - y1, y0 - v1))
                    if m == l and g < space[l]:
                        return o, l, g / um, max(x0, u0) / um, max(y0, v0) / um
    return None


changed = True
while changed:                     # a net that keeps its new wire can be in the way of others
    changed = False
    for n in sorted(before):
        if use[n] == 'old' and (c := clash(n)):
            print('  %s keeps its new wire: the old one is too close to %s, %s, %.3f um at %.2f %.2f' % (n, *c))
            use[n], changed = 'new', True
for n in before:
    if c := clash(n):
        sys.exit('%s: too close to %s, %s, %.3f um at %.2f %.2f' % (n, *c))
back = [n for n in before if use[n] == 'old']
for n in back:
    write(new.findNet(n), before[n][0])
    if set(shapes(new.findNet(n), code(new.findNet(n)))) != set(before[n][1]):
        sys.exit(f'{n}: the wire is not the old one')
print(f'=== {len(back)} of them have their old wires again')
if 'TRY' not in os.environ:
    odb.write_db(newdb, os.environ['OUT'] + '/route.odb.part')
    os.replace(os.environ['OUT'] + '/route.odb.part', os.environ['OUT'] + '/route.odb')
