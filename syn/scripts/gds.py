#!/usr/bin/env python3
"""Layout (GDS) of a routed block: wires from the DEF file, cells and SRAMs from their own layouts.
Runs inside the vg-pnr image.   usage: gds.py <name.def> <out.gds> <name of the top cell> [cell.gds ...]
Every cell.gds needs its cell.lef beside it.
       with LIGHT=<width of the edge in um>,<layer>: for the check of the chip (drc.py --own).  Of the blocks only the edges
       are complete; inside there are only the layers from this GDS number on.

A cell.gds that contains the library cells itself (a finished block) keeps its own copies of them.

Pins of the SRAMs are not on the grid of the router.  Where a wire ends on one, the corner of both
can be a slot of a few nm, narrower than the rules allow.  Such slots inside one net are filled.

Now and then the router ends two wires in the same corner without the square that both should share, so
the bend is too narrow.  Such places are found by a width check and filled, see widen()."""
import multiprocessing as mp, os, re, sys, tempfile

sys.path.insert(0, '/pdk/util')
from concurrent.futures import ProcessPoolExecutor
import klayout.db as db
import def2stream

PDK = os.environ['PDK']
src, dst, top, *cells = sys.argv[1:]
lefs = [f'{PDK}/lef/NangateOpenCellLibrary.tech.lef', f'{PDK}/lef/NangateOpenCellLibrary.macro.mod.lef'] + [c[:-4] + '.lef' for c in cells]
tech = open(f'{PDK}/FreePDK45.lyt').read()
tech, n = re.subn(r'<lef-files>.*?</lef-files>', ''.join(f'<lef-files>{l}</lef-files>' for l in lefs), tech)
assert n == 1
blocks = [c for c in cells if not os.path.basename(c).startswith('vg_ram_')]
macros = [c for c in cells if c not in blocks]
with tempfile.NamedTemporaryFile('w', suffix='.lyt') as t:
    t.write(tech)
    t.flush()
    names = {os.path.basename(c)[:-4] for c in blocks}
    err = def2stream.merge_gds(db, t.name, '', src, top, ' '.join([f'{PDK}/gds/NangateOpenCellLibrary.gds'] + macros), '', dst,
                               allow_empty_cells=names)
if err:
    sys.exit(err)
# layer: number in the GDS file, smallest width and space in um
RULES = {'metal2': (13, 0.07, 0.07), 'metal3': (15, 0.07, 0.07), 'metal4': (17, 0.14, 0.14), 'metal5': (19, 0.14, 0.14),
         'metal6': (21, 0.14, 0.14), 'metal7': (23, 0.4, 0.4)}


def widen(ly, chip, m):
    """Fills places of layer m that are too narrow: with the square that two wires share in a corner, or else
    with a square of the smallest width.  Only if that breaks no rule for the width or the space there."""
    num, width, space = RULES[m]
    li = ly.find_layer(num, 0)
    if li is None:
        return
    width, space = round(width / ly.dbu), round(space / ly.dbu)
    own = db.Region(chip.shapes(li)).merged()     # with the vias: not the inside of cells and SRAMs
    for i in chip.each_inst():
        if i.cell.name.startswith('VIA'):
            own += db.Region(i.cell.begin_shapes_rec(li)).transformed(i.trans)
    seen, n, left = [], 0, []
    for mark in own.merged().width_check(width).each():
        b = mark.bbox()
        if any(b.touches(s) for s in seen):
            continue
        near = b.enlarged(10 * width, 10 * width)

        def faults(extra=None):
            r = db.Region(ly.top_cell().begin_shapes_rec_touching(li, near))
            if extra is not None:
                r.insert(extra)
            r.merge()
            return r.width_check(width).count(), r.space_check(space).count() + r.notch_check(space).count()

        old = faults()
        if not old[0]:                            # wide enough together with a pin
            continue
        raw = db.Region(chip.begin_shapes_rec_touching(li, b.enlarged(1, 1)))
        raw.merged_semantics = False
        boxes = [q.bbox() for p in raw.each() for q in db.Region(p).decompose_trapezoids_to_region().each()]
        tries = [db.Box(v.left, h.bottom, v.right, h.top) for v in boxes for h in boxes if v != h and v.touches(h)]
        tries = [t for t in tries if t.width() <= 4 * width and t.height() <= 4 * width]
        for x in (b.left, b.right - width, b.center().x - width // 2):
            for y in (b.bottom, b.top - width, b.center().y - width // 2):
                tries.append(db.Box(x, y, x + width, y + width))
        for t in tries:
            new = faults(t)
            if new[0] < old[0] and new[1] <= old[1]:
                chip.shapes(li).insert(t)
                seen.append(b.enlarged(width, width))
                n += 1
                break
        else:
            left.append(f'({b.center().x * ly.dbu:.2f},{b.center().y * ly.dbu:.2f})')
    print(f'{m}: {n} narrow places filled' + (f', {len(left)} left: {" ".join(left[:5])}' if left else ''), flush=True)

if macros:
    ly = db.Layout()
    ly.read(dst)
    chip = ly.cell(top)
    near = db.Region([i.bbox().enlarged(round(1 / ly.dbu)) for i in chip.each_inst() if i.cell.name.startswith('vg_ram_')]).merged()
    for m, layer, space in (('metal3', 15, 0.07), ('metal4', 17, 0.14)):
        li = ly.find_layer(layer, 0)
        if li is None:
            continue
        wires = db.Region(chip.begin_shapes_rec_touching(li, near.bbox())) if near.count() == 1 else db.Region()
        if near.count() != 1:
            for p in near.each():
                wires += db.Region(chip.begin_shapes_rec_touching(li, p.bbox()))
        wires.merge()
        own = db.Region(chip.shapes(li))        # not the slots inside an SRAM
        slots = wires.notch_check(round(space / ly.dbu)).polygons().interacting(own) - wires
        slots = slots.merged()
        chip.shapes(li).insert(slots)
        print(f'{m}: {slots.count()} slots at SRAM pins filled')
    ly.write(dst)
if not blocks:
    ly = db.Layout()
    ly.read(dst)
    for m in RULES:
        widen(ly, ly.cell(top), m)
    ly.write(dst)
    sys.exit()



def read_layers(f, layers):
    ly, opt, m = db.Layout(), db.LoadLayoutOptions(), db.LayerMap()
    for n in layers:
        m.map(db.LayerInfo(n, 0), n)
    opt.set_layer_map(m, False)
    ly.read(f, opt)
    return ly


def light(c):
    """Writes the edges of a block and its upper layers to a file of its own."""
    edge, first = LIGHT
    name = os.path.basename(c)[:-4]
    f = f'{dst}.{name}.gds'
    b = read_layers(c, range(first, 256))          # with the outline
    b.delete_cells([k.cell_index() for k in b.each_cell() if k.bbox().empty()])      # library cells
    b.write(f)
    b._destroy()
    b = read_layers(c, range(1, first))
    box, w = b.cell(name).bbox(), round(edge / b.dbu)
    if box.width() <= 2 * w or box.height() <= 2 * w:
        parts = [box]
    else:
        inner = box.enlarged(-w, -w)
        parts = [db.Box(box.left, box.bottom, box.right, inner.bottom), db.Box(box.left, inner.top, box.right, box.top),
                 db.Box(box.left, inner.bottom, inner.left, inner.top), db.Box(inner.right, inner.bottom, box.right, inner.top)]
    out = db.Layout()
    for n in b.layer_indexes():                   # clipping copies by index, not by the number in the GDS file
        out.insert_layer_at(n, b.get_info(n))
    out.read(f)
    for i in b.multi_clip_into(b.cell(name).cell_index(), out, parts):
        out.cell(name).insert(db.CellInstArray(i, db.Trans()))
    out.write(f)
    return name, f


if 'LIGHT' in os.environ:
    LIGHT = float(os.environ['LIGHT'].split(',')[0]), int(os.environ['LIGHT'].split(',')[1])
    # unlike Pool, this stops with an error when a process runs out of memory
    with ProcessPoolExecutor(int(os.environ.get('THREADS', 4)), mp.get_context('fork')) as p:
        parts = list(p.map(light, sorted(blocks, key=os.path.getsize, reverse=True)))
    ly = db.Layout()
    ly.read(dst)
    for name, f in parts:
        b = db.Layout()
        b.read(f)
        ly.cell(name).copy_tree(b.cell(name))
        b._destroy()
        os.remove(f)
        print(name, 'added', flush=True)
    for m in RULES:
        widen(ly, ly.cell(top), m)
    ly.write(dst)
    print(f'light: of the blocks only {LIGHT[0]:g} um at the edges and the layers from {LIGHT[1]} on', flush=True)
    sys.exit()

# def2stream merges cells of the same name; 11 copies of a library cell on top of each other are
# avoided by copying every block with everything below it
ly = db.Layout()
ly.read(dst)
for c in blocks:
    b = db.Layout()
    b.read(c)
    name = os.path.basename(c)[:-4]
    assert abs(b.dbu - ly.dbu) < 1e-9, f'{c}: database unit {b.dbu}, not {ly.dbu}'
    ly.cell(name).copy_tree(b.cell(name))
    b._destroy()
    print(name, 'added', flush=True)
for m in RULES:
    widen(ly, ly.cell(top), m)
ly.write(dst)
