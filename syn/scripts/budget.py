#!/usr/bin/env python3
"""Shares the clock period between the blocks a path crosses.  Runs inside the vg-pnr image.

usage: budget.py <folder of partition.py and floorplan.py> [--period 2.0] [--jobs 3] [--early | --placed]

Every block is analysed on its own (model.tcl: gates, no wires yet), and OpenSTA joins the models of
their ports with the estimated delay of the wires between them.  The slack of a path is shared between
the blocks it crosses.  A block gets the more, the longer its part of the path is, and every block counts
with --cross ns on top of its gates, for the wires in it and the buffers at its ports.  So a block that
only passes a signal on has time for it as well.  Paths that miss the period show here, before anything
is placed.

--early: before there is a floorplan, with 1 mm for every wire.  Writes only B/early.tcl, the arrival
and required times at the ports; partition.py cuts big blocks with them.

--placed: the models come from the blocks behind placement and repair (B/out/opt.odb) with their wires,
so a block that has turned out slower gets more time.  Corrections by hand don't count then.  pnr.tcl
reads the new budgets when it goes on.  A routed block (B/out/B.lib) counts with its extracted wires and
its clock tree.  It cannot use more time, so the slack goes to the other blocks of the path.  A block
that is not placed yet counts with its gates, as without --placed.

results: B/budget.tcl     input and output delays, read by block.sdc
         B/model.log      slowest paths between the units of the block
         top/budget.txt   slowest paths between blocks
"""
import argparse, collections, concurrent.futures as cf, functools, os, re, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
ap.add_argument('dir')
ap.add_argument('--period', type=float, default=float(os.environ.get('PERIOD', 2.0)))
ap.add_argument('--uncertainty', type=float, default=0.05)
ap.add_argument('--jobs', type=int, default=3)
ap.add_argument('--early', action='store_true')
ap.add_argument('--placed', action='store_true')
ap.add_argument('--cross', type=float, help='ns that a block counts on top of its gates (0.4; 0.15 if it is placed)')
ap.add_argument('--wire', type=float, nargs=2, default=(0.06, 0.10), help='delay of a wire: ns, ns per mm')
ap.add_argument('--chip', default=HERE + '/chip.txt', help='file with corrections: later <ports, regular expression> <ns>')
a = ap.parse_args()
t0 = time.time()
blocks = open(a.dir + '/list.txt').read().split()
have = lambda b, f: os.path.exists(f'{a.dir}/{b}/out/{f}')
state = {b: 'gates' if not a.placed else 'routed' if have(b, b + '.lib') and have(b, 'final.odb') else
         'placed' if have(b, 'opt.odb') else 'gates' for b in blocks}
cross = {b: 0.05 if state[b] == 'routed' else a.cross if a.cross is not None else 0.15 if state[b] == 'placed' else 0.4
         for b in blocks}
if a.placed:
    for k in ('routed', 'placed', 'gates'):
        print(f'{k}: ' + ' '.join(b for b in blocks if state[b] == k))


def without_latency(s, ns):
    """The clock of the other models is ideal: outputs come earlier by the delay of the tree, inputs have to."""
    add, out = 0, []
    for l in s.split('\n'):
        if 'timing() {' in l:
            add = 0
        elif 'timing_type : ' in l:
            add = -ns if '_edge;' in l else ns if 'setup_' in l else 0      # SRAMs take their inputs at the falling edge
        elif '_transition(' in l:
            keep = True
        elif re.search(r'(cell_|_constraint)', l) and '(' in l:
            keep = False
        elif add and not keep and re.match(r'\s*(values\()?\s*"', l):
            l = re.sub(r'"([^"]*)"', lambda m: '"' + ','.join(f'{float(x) + add:.5f}' for x in m[1].split(',')) + '"', l)
        out.append(l)
    return '\n'.join(out)


TABLE = re.compile(r'index_1\("([^"]*)"\);\s*values\("([^"]*)"\);')
LOAD = 25                      # fF at an output, as in block.sdc


def drive(cap):
    """ns of the gate in front of an input and of the wire behind it, which the model leaves out.  Fitted to
    10,800 inputs of routed blocks: 95 % of them need less."""
    return 0.003 + 0.0008 * min(cap, 30) + 0.0004 * max(cap - 30, 0)


def at_load(x, y, LOAD=LOAD):
    """Value of a table of the model at LOAD."""
    x, y = [float(v) for v in x.split(',')], [float(v) for v in y.split(',')]
    for i in range(1, len(x)):
        if LOAD <= x[i] or i == len(x) - 1:
            return y[i - 1] + (y[i] - y[i - 1]) * (LOAD - x[i - 1]) / (x[i] - x[i - 1])
    return y[0]


def as_in_block(s, wires, need):
    """The layout of a block is checked with a load at its outputs and a gate in front of its inputs.
    wires: output -> fF, ns of the wire from its last gate; the model does not have it.
    need: input -> ns that its signal is needed before the clock, with the gate in front."""
    out, cap, ns = [], 0, 0
    load = {p: float(c) for p, c in re.findall(r'\n +pin\("([^"]+)"\) \{\s*direction : input;\s*capacitance : ([\d.]+)', s)}
    name, wait = '', 0
    late = {}                                          # input -> ns on top of the model
    for m in re.finditer(r'\n +pin\("([^"]+)"\) \{(.*?)(?=\n +pin\("|\Z)', s, re.S):
        v = [float(x) + (a.period / 2 if 'setup_falling' in g else 0) for g in re.split(r'timing\(\) \{', m[2]) if 'timing_type : setup_' in g
             for x in re.findall(r'values\("(-?[\d.]+)"', g)]
        late[m[1]] = drive(load.get(m[1], 0))
        if v and m[1] in need and -0.05 < need[m[1]] - max(v) < 0.2:
            late[m[1]] = need[m[1]] - max(v)
    for g in re.split(r'(?=\n +timing\(\) \{|\n +pin\(")', s):
        pin = re.match(r'\n +pin\("([^"]+)"', g)
        if pin:
            cap, ns = wires.get(pin[1], (0, 0))
            name = pin[1]
        delay = 'timing_type : hold' not in g
        def table(m):
            v = at_load(m[1], m[2], LOAD + cap) + (ns if delay and 'cell_' in g[g.rfind('\n\t', 0, m.start() - 20):m.start()] else 0)
            return f'index_1("{m[1]}");\n          values("' + ','.join([f'{v:.5f}'] * len(m[2].split(','))) + '");'
        g = TABLE.sub(table, g)
        if 'timing_type : setup_' in g or 'timing_type : combinational' in g:
            by = re.search(r'related_pin : "([^"]+)"', g)[1] if 'combinational' in g else name
            wait = late.get(by, 0.003)
            g = re.sub(r'((?:cell_|_constraint)[^;]*?values\(")([^"]*)', lambda m: m[1] + ','.join(f'{float(x) + wait:.5f}' for x in m[2].split(',')), g)
            g = re.sub(r'(cell_\w+\([^)]*\) *\{\s*index_1\("[^"]*"\);\s*values\(")([^"]*)', lambda m: m[1] + ','.join(f'{float(x) + wait:.5f}' for x in m[2].split(',')), g)
        if 'timing_type : setup_' in g:                # a port has one share for both edges of its signal
            v = re.findall(r'values\("(-?[\d.]+)"', g)
            g = re.sub(r'values\("-?[\d.]+"', f'values("{max(v, key=float)}"', g)
        out.append(g)
    return ''.join(out)


def model(b):
    d = f'{a.dir}/{b}'
    net = open(d + '/net.v').read()
    mac = [f'/sram/{f[:-4]}' for f in sorted(os.listdir('/sram')) if f.endswith('.lib') and f'  {f[:-4]} ' in net]
    k = state[b]
    new = {'routed': d + '/out/final.odb', 'placed': d + '/out/opt.odb', 'gates': d + '/net.v'}[k]
    out = d if k == 'gates' else d + '/' + k
    os.makedirs(out, exist_ok=True)
    old = lambda f: not os.path.exists(f'{out}/{f}') or os.path.getmtime(f'{out}/{f}') < os.path.getmtime(new)
    if old('pre.lib') or k != 'gates' and (old('pre.out') or old('pre.in')):
        env = dict(os.environ, TOP=b, NETLIST=d + '/net.v', OUT=out, MACROS=' '.join(mac), STATIC_CELLS=d + '/static.txt', PERIOD=str(a.period))
        if k != 'gates':
            env['DB'] = new
            if not old('pre.lib'):
                env['PORTS_ONLY'] = '1'
        if k == 'routed':
            env['SPEF'] = f'{d}/out/{b}.spef'
        with open(out + '/model.log', 'w') as f:
            if subprocess.run(['openroad', '-exit', '-no_splash', HERE + '/model.tcl'], env=env, stdout=f, stderr=subprocess.STDOUT).returncode:
                return b, None
    # ports with many loads get a buffer
    s = open(out + '/pre.lib').read()
    s = re.sub(r'(\bcapacitance : )([\d.]+)', lambda m: m[1] + f'{min(float(m[2]), 3):.4f}', s)
    # the clock is ideal; the delay of clock gates without buffers would be taken off every output
    s = re.sub(r'\n +timing\(\) \{\s*(?:[\w]+ : [^;]*;\s*)*timing_type : (?:min|max)_clock_tree_path;(?:[^{}]|\{[^{}]*\})*\}', '', s)
    if 'clock_tree_path' in s:
        sys.exit(b + ': clock tree delay left in the model')
    ns = None
    if k == 'routed':                                  # the clock delay that its ports count with (pnr.tcl, io_latency)
        ns = re.search(r'set_clock_latency ([\d.]+) \[get_clocks \{io\}\]', open(d + '/out/groute.sdc').read())
        s = without_latency(s, float(ns[1]))
    if k != 'gates':
        w = [l.split() for l in open(out + '/pre.out')]
        n = [l.split() for l in open(out + '/pre.in')]
        s = as_in_block(s, {p: (float(c), float(v)) for p, c, v in w}, {p: float(v) + (float(ns[1]) if ns else 0) for p, v in n})
    open(d + '/pre.lib.cap', 'w').write(s)
    sl = [float(l.split()[0]) for l in open(out + '/pre.paths')]
    return b, (min(sl, default=9), sum(x < 0.3 for x in sl))


with cf.ThreadPoolExecutor(a.jobs) as ex:
    for f in cf.as_completed([ex.submit(model, b) for b in blocks]):
        b, r = f.result()
        if r is None:
            sys.exit(f'{b}: no model, see model.log of the block')
        print(f'{b:4s} slack inside {r[0]:6.3f}, {r[1]:5d} paths under 0.3   {time.time()-t0:.0f} s', flush=True)

top = a.dir + '/top'
quiet = set()
for b in blocks:
    quiet |= {l.strip() for l in open(f'{a.dir}/{b}/quiet.txt') if l.strip()}
ports = {b: [l.split()[:2] for l in open(f'{a.dir}/{b}/ports.txt') if l.strip()] for b in blocks}
T = a.period - a.uncertainty
with open(top + '/budget_sta.tcl', 'w') as f:
    f.write(f'read_liberty {os.environ["PDK"]}/lib/NangateOpenCellLibrary_typical.lib\n')
    f.writelines(f'read_liberty {a.dir}/{b}/pre.lib.cap\n' for b in blocks)
    f.write(f'read_verilog {top}/net.v\nlink_design vg_top\n'
            f'create_clock -name clk -period {a.period} [get_ports clk]\nset_clock_uncertainty {a.uncertainty} [get_clocks clk]\n'
            f'set_input_delay {a.period / 4} -clock clk [all_inputs -no_clocks]\nset_output_delay {a.period / 4} -clock clk [all_outputs]\n'
            'set_false_path -from [get_ports rst_n]\n')
    if a.early:
        src = {p: b for b in blocks for p, d in ports[b] if d == 'output'}
        wires = [f'{p} {src[p]} {b}:1000' for b in blocks for p, d in ports[b] if d == 'input' and p in src]
    else:
        wires = open(top + '/wires.txt')
    for l in wires:
        p, d, *to = l.split()
        for t in to:
            u, um = t.split(':')
            f.write(f'set_assigned_delay -net {a.wire[0] + a.wire[1] * float(um) / 1000:.3f} -from [get_pins vg_top_{d}/{p}] -to [get_pins vg_top_{u}/{p}]\n')
    f.write(f'set f [open {top}/budget.raw w]\n'
            'proc num {p k} { if {[catch {get_property $p $k} v] || ![string is double -strict $v]} { return x }; return $v }\n')
    for b in blocks:
        for p, d in ports[b]:
            if p != 'clk' and p not in quiet:
                f.write(f'set p [get_pins vg_top_{b}/{p}]; puts $f "{b} {p} {d} [num $p arrival_max_rise] [num $p arrival_max_fall] [num $p slack_max]"\n')
    f.write('close $f\n'
            f'set f [open {top}/budget.paths w]\n'
            'foreach p [find_timing_paths -path_delay max -group_path_count 30000 -endpoint_path_count 1 -slack_max 0.6] {\n'
            '  set l {}\n'
            '  foreach q [get_property $p points] { lappend l "[get_property [get_property $q pin] full_name]=[format %.2f [get_property $q arrival]]" }\n'
            '  puts $f "[format %.3f [get_property $p slack]] $l"\n}\nclose $f\nreport_worst_slack -max\nexit\n')
with open(top + '/budget.log', 'w') as f:
    if subprocess.run(['sta', '-no_splash', '-exit', top + '/budget_sta.tcl'], stdout=f, stderr=subprocess.STDOUT).returncode:
        sys.exit('OpenSTA failed, see ' + top + '/budget.log')

raw = collections.defaultdict(list)
at = {}                                            # block, port: direction, arrival, slack
for l in open(top + '/budget.raw'):
    b, p, d, r, fl, s = l.split()
    v = [float(x) for x in (r, fl) if x != 'x' and abs(float(x)) < 1e3]
    if s != 'x' and v and abs(float(s)) < 1e3:     # else no path: block.sdc has a default
        at[b, p] = d, max(v), float(s)
if a.early:
    for (b, p), (d, v, s) in at.items():
        raw[b].append(f'set_input_delay -max {v:.3f} -clock clk [get_ports {{{p}}}]\n' if d == 'input' else
                      f'set_output_delay -max {T - v - s:.3f} -clock clk [get_ports {{{p}}}]\n')

# Blocks on the slowest path through a port, in front of it and behind it.  A path goes on through a block
# if the block has gates only between the two ports and the times on both sides fit.
source = {p: b for (b, p), v in at.items() if v[0] == 'output'}
sinks = collections.defaultdict(list)
for (b, p), v in at.items():
    if v[0] == 'input':
        sinks[p].append(b)
through, goes_to = collections.defaultdict(list), collections.defaultdict(list)
gates = {}                                         # block, output, input: delay of the gates between them
for b in blocks if not a.early else []:
    for m in re.finditer(r'\n    pin\("([^"]+)"\) \{(.*?)\n    \}', open(f'{a.dir}/{b}/pre.lib.cap').read(), re.S):
        for g in re.split(r'timing\(\) \{', m[2])[1:]:
            q = re.search(r'related_pin : "([^"]+)"', g)[1]
            if 'timing_type : combinational' in g and (b, q) in at and (b, m[1]) in at:
                gates[b, m[1], q] = max([at_load(*t) for t in re.findall(r'cell_\w+\([^)]*\) *\{\s*' + TABLE.pattern, g)], default=0)
                through[b, m[1]].append(q)
                goes_to[b, q].append(m[1])


# Both return the part of the path that can still get faster, in ns: the gates and wires of the blocks
# that are not routed, and the constant of every block.
@functools.lru_cache(None)
def front(b, p):
    d, t, s = at[b, p]
    if d == 'input':
        return front(source[p], p) if p in source else t
    v = [(t - at[b, q][1], front(b, q)) for q in through[b, p] if at[b, q][2] < s + 0.01] or [(t, 0)]
    return cross[b] + max((0 if state[b] == 'routed' else max(own, 0)) + f for own, f in v)


@functools.lru_cache(None)
def behind(b, p):
    d, t, s = at[b, p]
    if d == 'output':
        return max((behind(c, p) for c in sinks[p] if at[c, p][2] < s + 0.01), default=T - s - t)
    v = [(at[b, q][1] - t, behind(b, q)) for q in goes_to[b, p] if at[b, q][2] < s + 0.01] or [(T - s - t, 0)]
    return cross[b] + max((0 if state[b] == 'routed' else max(own, 0)) + f for own, f in v)


# corrections by hand, where the layout of one block needs more time than the gates have shown
later = [(re.compile(l.split()[1]), float(l.split()[2])) for l in open(a.chip) if l.startswith('later ') and not a.placed]
n, cut = 0, {}
for b, p in at if not a.early else []:             # end of the part in front of the port
    d, t, s = at[b, p]
    f = max(front(b, p), 0)
    x = t + s * f / max(f + max(behind(b, p), 0), 0.01)
    cut[b, p] = min(max(x + sum(ns for r, ns in later if r.fullmatch(p)), 0.1), T - 0.05)
# Each port got its time from the slowest path through it, and two ports of a block can lie on different ones.
# So go along the signals: an output is not before an input plus the gates between them, and an input not
# before the block in front is ready.  This never passes the time by which a signal is needed.
for _ in range(100):
    moved = 0
    for (b, p), x in cut.items():
        if at[b, p][0] == 'output':
            y = min(max((cut[b, q] + gates[b, p, q] + 0.02 for q in through[b, p]), default=0), at[b, p][1] + at[b, p][2])
        else:
            y = cut[source[p], p] + at[b, p][1] - at[source[p], p][1] if p in source else 0
        if y > x + 1e-4:
            cut[b, p] = y
            moved += 1
    if not moved:
        break
else:
    print(f'{moved} ports still move: gates in a circle?')
for (b, p), x in cut.items():
    d, t, s = at[b, p]
    if p.endswith('rst_n'):                        # the tree of buffers in the block needs most of the time
        x = 0.35 * a.period if d == 'input' else 0.12 * a.period
    raw[b].append(f'set_input_delay -max {x:.3f} -clock io [get_ports {{{p}}}]\n' if d == 'input' else
                  f'set_output_delay -max {T - x:.3f} -clock io [get_ports {{{p}}}]\n')
    n += 1
for b in blocks:
    open(f'{a.dir}/{b}/' + ('early.tcl' if a.early else 'budget.tcl'), 'w').writelines(raw[b])
if a.early:
    sys.exit()

group = collections.defaultdict(list)
for l in open(top + '/budget.paths'):
    s, *p = l.split()
    q = [x.replace('vg_top_', '') for x in p]
    group[' > '.join(dict.fromkeys(x.split('/')[0].split('=')[0] for x in q))].append((float(s), ' '.join(q)))
with open(top + '/budget.txt', 'w') as f:
    for k, v in sorted(group.items(), key=lambda x: min(x[1])):
        f.write(f'{min(v)[0]:7.3f} {len(v):5d} paths  {k}\n          {min(v)[1]}\n')
print(f'{n} ports with a budget, {time.time()-t0:.0f} s; paths between blocks (slack in ns, number under 0.6):')
print(''.join(l for l in open(top + '/budget.txt') if not l.startswith('     ' * 2))[:3000])
