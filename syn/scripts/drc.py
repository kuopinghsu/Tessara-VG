#!/usr/bin/env python3
"""Design rule check of a layout, tile by tile on several processors.  Runs inside the vg-pnr image.

The rules are the FreePDK45 deck of the platform, unchanged.  Its hierarchical mode does not finish
on OpenRAM macros, so the deck is run flat on tiles: every tile sees the complete shapes that touch
it or a border around it, and only the markers with their centre in the tile are kept.  No rule of
the deck reaches further than the border.  The antenna rules follow whole nets and are left out
here; OpenROAD checks them (antennas.rpt).

--known names cells that were checked on their own (SRAM macros).  In tiles completely inside such a
cell only its metal3 and above take part, together with everything that crosses it.

--own is for the chip, whose blocks are known cells and passed the same rules with all their layers.  In
tiles completely inside of a block only the layers take part that the wires and vias of the chip itself
can break a rule with: their own layers, the metal below the lowest one, and everything above.  A tile
without anything of the chip has nothing new.  Around the edges of the blocks everything is checked.
gds.py leaves the rest out for this (LIGHT), else the layout of the chip needs 8 GB.
"""
import argparse, collections, multiprocessing as mp, os, re, sys, time

from concurrent.futures import ProcessPoolExecutor, as_completed

sys.path.insert(0, '/pdk/util')
import klayout.db as db
import klayout.rdb as rdb
import klayout_drc

ap = argparse.ArgumentParser()
ap.add_argument('gds')
ap.add_argument('--out', required=True, help='prefix of the results: .lyrdb and .txt')
ap.add_argument('--deck', default='/pdk/nangate45/drc/FreePDK45_drc.py')
ap.add_argument('--tile', type=float, default=40, help='um')
ap.add_argument('--border', type=float, default=6, help='um')
ap.add_argument('--jobs', type=int, default=4)
ap.add_argument('--known', default='', help='expression for the names of cells checked on their own')
ap.add_argument('--own', default='', help='inside known cells check only what the top cell itself adds; the value of LIGHT')
ap.add_argument('--part', default='', help='x0,y0,x1,y1 in um: check only this part')
a = ap.parse_args()

t0 = time.time()
deck = klayout_drc.load_deck(a.deck)
deck.ANTENNA = False
ly = db.Layout()
ly.read(a.gds)
top = ly.top_cell()
dbu = ly.dbu
METAL3 = 15   # GDS layer; lower numbers are below


class Tile(klayout_drc.Deck):
    def __init__(self, box, lowest):          # lowest: number of the first layer that takes part
        self.layout, self.top, self.dbu, self.t0 = ly, top, dbu, t0
        self.threads, self.tiles, self.tile_borders, self.dss, self.l2n = 1, None, None, None, None
        self.box, self.lowest, self.found = box, lowest, []

    def info(self, msg):
        pass

    def _input(self, layer, datatype, flags, sel, cls=None):
        cls = cls or db.Region
        li = self.layout.find_layer(layer, datatype)
        if li is None or layer < self.lowest:
            return klayout_drc.Layer(self, cls())
        b = round(a.border / dbu)
        it = db.RecursiveShapeIterator(ly, top, li, self.box.enlarged(b, b), False)
        it.shape_flags = flags
        return klayout_drc.Layer(self, cls(it))   # not insert(): it leaves touching shapes unmerged

    def output(self, data, name, description=None):
        for s in (data.each_merged() if isinstance(data, db.Region) else data.each()):
            c = s.bbox().center()
            if self.box.left <= c.x < self.box.right and self.box.bottom <= c.y < self.box.top:
                self.found.append((name, description or name, type(s).__name__, s.to_s(), c.x * dbu, c.y * dbu))


def check(job):
    box, lowest = job
    t = Tile(db.Box(*box), lowest)
    deck.FEOL = not lowest
    deck.drc(t)
    return t.found


known = []
if a.own:
    known = [i.bbox() for i in top.each_inst() if re.fullmatch(a.known, i.cell.name)]
elif a.known:
    for inst in top.begin_instances_rec():
        c = inst.inst_cell()
        if re.fullmatch(a.known, c.name):
            known.append(c.bbox().transformed(inst.trans() * db.ICplxTrans(inst.inst_trans())))
own = {}      # with --own: layer number -> boxes of the shapes that are not in known cells
if a.own:
    others = [i for i in top.each_inst() if not re.fullmatch(a.known, i.cell.name)]
    for li in ly.layer_indexes():
        info = ly.get_info(li)
        if info.datatype != 0:                # labels and the like
            continue
        s = own.setdefault(info.layer, db.Shapes())
        for q in top.shapes(li).each():
            if q.is_box() or q.is_path() or q.is_polygon():
                s.insert(q.bbox())
        for i in others:
            b = i.cell.bbox(li)
            if not b.empty():
                for x in range(max(1, i.na)):
                    for y in range(max(1, i.nb)):
                        s.insert(b.transformed(i.cplx_trans).moved(i.a * x + i.b * y))
    own = {n: s for n, s in own.items() if s.size()}


def lowest_layer(b):
    """First layer to check in a tile inside of a known cell, or None if nothing is new there."""
    if not a.own:
        return METAL3
    edge, first = a.own.split(',')
    near = b.enlarged(round(a.border / dbu), round(a.border / dbu))
    for n in sorted(own):
        if next(iter(own[n].each_touching(near)), None) is not None:
            low = max(1, n - 2 if n % 2 else n - 1)       # metals have odd numbers, vias even ones
            if low < int(first) and any(near.overlaps(k.enlarged(-round(float(edge) / dbu))) for k in known):
                sys.exit(f'layer {n} of the chip at {b.to_dtype(dbu)}, far inside a block: the layout lacks the layers there')
            return low
    return None


bb = top.bbox()
if a.part:
    bb = db.Box(*[round(float(v) / dbu) for v in a.part.split(',')])
st = round(a.tile / dbu)
nx, ny = max(1, -(-bb.width() // st)), max(1, -(-bb.height() // st))
margin = round(1.0 / dbu)
jobs, inside, empty = [], 0, 0
for y in range(ny):
    for x in range(nx):
        b = db.Box(bb.left + x * st, bb.bottom + y * st, bb.left + (x + 1) * st, bb.bottom + (y + 1) * st)
        ins = any(b.inside(k.enlarged(-margin, -margin)) for k in known)
        low = lowest_layer(b) if ins else 0
        inside += ins
        if low is None:
            empty += 1
        else:
            jobs.append(((b.left, b.bottom, b.right, b.top), low))
print(f'{a.gds}: {top.name}, {bb.width()*dbu:.0f} x {bb.height()*dbu:.0f} um, {nx * ny} tiles, '
      f'{inside} inside {len(known)} known cells' + (f', {empty} of them without anything new' if a.own else ''), flush=True)
if a.own:
    n = collections.Counter(j[1] for j in jobs)
    print('  first layer (GDS number), tiles: ' + ', '.join(f'{k} {n[k]}' for k in sorted(n)), flush=True)

found = []
# unlike Pool, this stops with an error when a process runs out of memory
with ProcessPoolExecutor(a.jobs, mp.get_context('fork')) as p:
    for i, f in enumerate(as_completed([p.submit(check, j) for j in jobs])):
        found += f.result()
        if (i + 1) % max(1, len(jobs) // 10) == 0:
            print(f'  {i+1}/{len(jobs)} tiles, {len(found)} violations, {time.time()-t0:.0f} s', flush=True)
count = collections.Counter(f[0] for f in found)
text = {f[0]: f[1] for f in found}
r = rdb.ReportDatabase(os.path.basename(a.out))
r.top_cell_name = top.name
rc = r.create_cell(top.name)
cat = {}
for n, d, k, s, x, y in found:
    if n not in cat:
        cat[n] = r.create_category(n)
        cat[n].description = d
    v = getattr(db, k).from_s(s)
    r.create_item(rc.rdb_id(), cat[n].rdb_id()).add_value(v.to_dtype(dbu))
r.save(a.out + '.lyrdb')
with open(a.out + '.txt', 'w') as f:
    f.write(f'{top.name}: {len(found)} violations of the FreePDK45 rules (without antenna rules)\n')
    for n, c in count.most_common():
        ex = [f'({q[4]:.2f},{q[5]:.2f})' for q in found if q[0] == n][:3]
        f.write(f'  {c:7d}  {text[n]}   at {" ".join(ex)}\n')
print(open(a.out + '.txt').read() + f'{time.time()-t0:.0f} s')
