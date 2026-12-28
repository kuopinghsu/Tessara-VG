#!/usr/bin/env python3
"""Wires of the chip that go into blocks with all their gates, in one piece (for sta.tcl).

OpenSTA looks at the topmost of the nets that a wire has in the hierarchy, and only there: the pieces inside the blocks,
or all of it, count as nothing.  Here the pieces from the files of the blocks and of the chip become one net between the
pins of real cells.  A port of a block is a common node of two pieces.  Coupling to other wires counts in full, to
ground, as the reader of the tool does it.

usage: join_spef.py <blocks dir> <out.spef> <block> ..      the blocks with gates; the others stay cells with pins
"""
import re
import sys


class Spef:
    """The sections of a SPEF file, found without reading every line."""

    def __init__(self, path):
        with open(path, 'rb') as f:
            self.buf = f.read()
        head = self.buf.find(b'\n*D_NET ')
        self.head = self.buf[:head].decode()
        i = self.head.index('*NAME_MAP')
        j = self.head.index('*PORTS')
        self.names = dict(re.findall(r'^\*(\d+) (\S+)', self.head[i:j], re.M))

    def name(self, s):
        return self.names[s[1:]] if s[0] == '*' else s

    def section(self, at):
        """(name of the net, lines) of the section that starts at this place"""
        end = self.buf.find(b'\n*D_NET ', at + 1)
        net = self.name(self.buf[at + 8:self.buf.index(b' ', at + 8)].decode())
        return net, self.buf[at + 1:end if end >= 0 else len(self.buf)].decode().split('\n')

    def sections(self):
        at = self.buf.find(b'\n*D_NET ')
        while at >= 0:
            yield self.section(at)
            at = self.buf.find(b'\n*D_NET ', at + 1)

    def with_port(self):
        """(port, name of the net, lines): a net can have another name than its port"""
        at = self.buf.find(b'\n*P ')
        while at >= 0:
            port = self.buf[at + 4:self.buf.index(b' ', at + 4)].decode()
            yield (self.name(port), *self.section(self.buf.rindex(b'\n*D_NET ', 0, at)))
            at = self.buf.find(b'\n*P ', at + 1)


def piece(spef, net, lines):
    """pins {node: (name, direction, cell)}, capacitance {node: pF}, resistors [(node, node, ohm)], total pF"""
    def node(s):
        a, _, b = s.partition(':')
        return spef.name(a) + (':' + b if b else '')

    total = float(lines[0].split()[2])
    pins, cap, res, both = {}, {}, [], []
    part = ''
    for l in lines[1:]:
        w = l.split()
        if not w:
            continue
        if w[0] in ('*CONN', '*CAP', '*RES', '*END'):
            part = w[0]
        elif part == '*CONN':
            cell = w[w.index('*D') + 1] if '*D' in w else None
            pins[node(w[1])] = (w[0], w[2], cell)
        elif part == '*CAP' and len(w) == 3:
            cap[node(w[1])] = cap.get(node(w[1]), 0.0) + float(w[2])
        elif part == '*CAP':
            both.append((node(w[1]), node(w[2]), float(w[3])))
        elif part == '*RES':
            res.append((node(w[1]), node(w[2]), float(w[3])))
    own = set(pins) | set(cap) | {n for r in res for n in r[:2]}
    for a, b, c in both:                    # the coupling hangs on the end that belongs to this net
        mine = [n for n in (a, b) if n in own or n.startswith(net + ':')]
        if not mine:
            sys.exit(f'{net}: coupling between {a} and {b}, neither is part of it')
        for n in mine:
            cap[n] = cap.get(n, 0.0) + c
    if abs(sum(cap.values()) - total) > 1e-4 * total + 1e-7 and len(both) == 0:
        sys.exit(f'{net}: {sum(cap.values())} pF, the file says {total}')
    return pins, cap, res, sum(cap.values())


def main():
    root, out, flat = sys.argv[1], sys.argv[2], sys.argv[3:]
    top = Spef(f'{root}/top/out/vg_top.spef')
    inside = {}                             # (block, port) -> piece
    for b in flat:
        s = Spef(f'{root}/{b}/out/{b}.spef')
        for port, net, lines in s.with_port():
            p = piece(s, net, lines)
            if sum(1 for v in p[0].values() if v[0] == '*P') != 1:
                sys.exit(f'{b}: net {net} has more than one port')
            inside[b, port] = p
    joined = used = none = 0
    with open(out, 'w') as f:
        f.write(top.head[:top.head.index('*NAME_MAP')])
        f.write('*PORTS\n' + '\n'.join(top.head[top.head.index('*PORTS'):].split('\n')[1:]).strip() + '\n')
        for net, lines in top.sections():
            pins, cap, res, total = piece(top, net, lines)
            ids, conn, caps, ress = {}, [], [], []

            def new(space, n):
                return f'{net}:{ids.setdefault((space, n), len(ids) + 1)}'

            def put(space, prefix, pins, cap, res, border):
                """border: {node of this piece: node of the joined net}"""
                def node(n):
                    if n in border:
                        return border[n]
                    if n in pins:
                        return prefix + n
                    return new(space, n)
                for n, (kind, way, cell) in pins.items():
                    if n not in border:
                        conn.append(f'{kind} {prefix + n} {way}' + (f' *D {cell}' if cell else ''))
                caps.extend((node(n), c) for n, c in cap.items())
                ress.extend((node(a), node(b), r) for a, b, r in res)

            border = {}
            for n, (kind, way, cell) in list(pins.items()):
                if cell not in flat:
                    continue
                inst, port = n.split(':')
                border[n] = new('', n)
                if (cell, port) not in inside:
                    none += 1               # a port without a wire: nothing hangs on it
                    continue
                p = inside[cell, port]
                own = [k for k, v in p[0].items() if v[0] == '*P']
                put(cell + '/' + port, inst + '/', p[0], p[1], p[2], {own[0]: border[n]})
                total += p[3]
                used += 1
            joined += bool(border)
            put('top', '', pins, cap, res, border)
            f.write(f'\n*D_NET {net} {total:.6g}\n*CONN\n' + '\n'.join(conn) + '\n*CAP\n')
            f.write('\n'.join(f'{i} {n} {c:.6g}' for i, (n, c) in enumerate(caps, 1)) + '\n*RES\n')
            f.write('\n'.join(f'{i} {a} {b} {r:.6g}' for i, (a, b, r) in enumerate(ress, 1)) + '\n*END\n')
    print(f'{joined} wires of the chip joined with {used} pieces in the blocks, {none} ports have no wire inside')


main()
