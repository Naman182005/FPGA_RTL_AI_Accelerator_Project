import heapq
import os
import random
import re
import sys
from collections import deque

from .lexer import VError

class Finish(Exception):
    def __init__(self, code):
        self.code = code

def _sx(x, w):
    x &= (1 << w) - 1
    return x - (1 << w) if x >> (w - 1) else x

def _shl(a, b, w):
    return 0 if b >= w else a << b

def _div(a, b):
    if b == 0:
        return 0
    q = abs(a) // abs(b)
    return q if (a >= 0) == (b >= 0) else -q

def _mod(a, b):
    if b == 0:
        return 0
    r = abs(a) % abs(b)
    return r if a >= 0 else -r

def _pow(a, b):
    if b < 0:
        return 0
    return a ** b

def _rep(v, w, n):
    out = 0
    for _ in range(n):
        out = (out << w) | v
    return out

def _bit(v, off):
    return (v >> off) & 1 if off >= 0 else 0

def _ps(v, off, w):
    if off < 0:
        return (v << -off) & ((1 << w) - 1)
    return (v >> off) & ((1 << w) - 1)

def _rdm(arr, i):
    if 0 <= i < len(arr):
        return arr[i]
    return 0

class Sim:
    def __init__(self, el, seed=1, init_mode='zero', out=None, max_deltas=200000):
        self.el = el
        self.time = 0
        self.out = out or sys.stdout
        self.errors = 0
        self.warnings = 0
        self.finished = None
        self.rng_state = seed & 0xFFFFFFFF or 1
        self.files = {}
        self.next_fd = 3
        self.vcd = None
        self.vcd_changes = {}
        self.max_deltas = max_deltas
        self.cur = None
        self.queue = deque()
        self.nba = []
        self.heap = []
        self.seq = 0
        self.init_mode = init_mode
        n = len(el.sigs)
        self.V = V = [0] * n
        rnd = random.Random(seed)
        for s in el.sigs:
            if s.arr is not None:
                depth = s.arr[1] - s.arr[0] + 1
                if init_mode == 'random':
                    V[s.id] = [rnd.getrandbits(s.width) for _ in range(depth)]
                else:
                    V[s.id] = [0] * depth
            elif init_mode == 'random' and s.is_var:
                V[s.id] = rnd.getrandbits(s.width)
        for s, v in el.inits:
            V[s.id] = v
        self.comb_fan = [[] for _ in range(n)]
        self.edge_fan = [[] for _ in range(n)]
        self.waiters = [[] for _ in range(n)]
        self.build()

    def build(self):
        V = self.V
        sim = self
        comb_fan, edge_fan, waiters, queue, nba = self.comb_fan, self.edge_fan, self.waiters, self.queue, self.nba
        vcdch = self.vcd_changes

        def changed(i, old, new):
            cur = sim.cur
            for p in comb_fan[i]:
                if not p.queued and p is not cur:
                    p.queued = True
                    queue.append(p)
            ef = edge_fan[i]
            if ef and (old ^ new) & 1:
                nb = new & 1
                for p, kind in ef:
                    if (kind == 'pos' and nb) or (kind == 'neg' and not nb) or kind == 'any':
                        if not p.queued:
                            p.queued = True
                            queue.append(p)
            w = waiters[i]
            if w:
                keep = []
                for ent in w:
                    tok, kind, fn = ent
                    if not tok[0]:
                        continue
                    if kind == 'any':
                        hit = True
                    elif kind == 'cond':
                        hit = bool(fn())
                    elif (old ^ new) & 1:
                        hit = (kind == 'pos') == bool(new & 1)
                    else:
                        hit = False
                    if hit:
                        tok[0] = False
                        p = tok[1]
                        if not p.queued:
                            p.queued = True
                            queue.append(p)
                    else:
                        keep.append(ent)
                waiters[i] = keep
            if sim.vcd is not None:
                vcdch[i] = new

        def _W(i, v):
            old = V[i]
            if old != v:
                V[i] = v
                changed(i, old, v)

        def _N(i, v):
            nba.append((0, i, v, 0, 0))

        def _WP(i, off, w, v):
            if off < 0:
                return
            m = ((1 << w) - 1) << off
            old = V[i]
            new = (old & ~m) | ((v << off) & m)
            new &= sim.masks[i]
            if new != old:
                V[i] = new
                changed(i, old, new)

        def _NP(i, off, w, v):
            nba.append((1, i, v, off, w))

        def _WM(i, idx, v):
            arr = V[i]
            if 0 <= idx < len(arr) and arr[idx] != v:
                arr[idx] = v
                for p in comb_fan[i]:
                    if not p.queued and p is not sim.cur:
                        p.queued = True
                        queue.append(p)

        def _NM(i, idx, v):
            nba.append((2, i, v, idx, 0))

        def _WMP(i, idx, off, w, v):
            arr = V[i]
            if 0 <= idx < len(arr) and off >= 0:
                m = ((1 << w) - 1) << off
                old = arr[idx]
                new = ((old & ~m) | ((v << off) & m)) & sim.masks[i]
                if new != old:
                    arr[idx] = new
                    for p in comb_fan[i]:
                        if not p.queued and p is not sim.cur:
                            p.queued = True
                            queue.append(p)

        def _NMP(i, idx, off, w, v):
            nba.append((3, i, v, idx, (off, w)))

        def _call(fn, args):
            for i, v in args:
                V[i] = v
            return fn()

        self._W, self._WP, self._WM, self._WMP = _W, _WP, _WM, _WMP
        self.masks = [(1 << s.width) - 1 for s in self.el.sigs]
        ns = {
            'V': V, '_W': _W, '_N': _N, '_WP': _WP, '_NP': _NP, '_WM': _WM, '_NM': _NM, '_WMP': _WMP, '_NMP': _NMP,
            '_sx': _sx, '_shl': _shl, '_div': _div, '_mod': _mod, '_pow': _pow, '_rep': _rep,
            '_bit': _bit, '_ps': _ps, '_rdm': _rdm, '_SIM': self, '_call': _call,
        }
        src = '\n\n'.join(self.el.code)
        self.source = src
        try:
            exec(compile(src, '<pyvsim-generated>', 'exec'), ns)
        except SyntaxError as e:
            lines = src.split('\n')
            ctx = '\n'.join(lines[max(0, e.lineno - 5):e.lineno + 2])
            raise VError('internal codegen error: %s\n%s' % (e, ctx))
        for p in self.el.procs:
            fn = ns[p.src]
            if p.gen:
                p.fn = fn
                p.gen = fn()
            else:
                p.fn = fn
                p.gen = None
            if p.kind == 'comb':
                for r in p.reads:
                    self.comb_fan[r].append(p)
            elif p.kind == 'edge':
                for sid, kind in p.edges:
                    self.edge_fan[sid].append((p, kind))

    def run(self, max_time=None):
        V = self.V
        queue, nba, heap = self.queue, self.nba, self.heap
        for p in self.el.procs:
            if p.kind in ('comb', 'gen'):
                p.queued = True
                queue.append(p)
        try:
            while True:
                deltas = 0
                while queue or nba:
                    while queue:
                        p = queue.popleft()
                        p.queued = False
                        self.cur = p
                        if p.gen is not None:
                            self.resume(p)
                        else:
                            p.fn()
                        self.cur = None
                    if nba:
                        items = list(nba)
                        del nba[:]
                        for kind, i, v, a, b in items:
                            if kind == 0:
                                self._W(i, v)
                            elif kind == 1:
                                self._WP(i, a, b, v)
                            elif kind == 2:
                                self._WM(i, a, v)
                            else:
                                self._WMP(i, a, b[0], b[1], v)
                    deltas += 1
                    if deltas > self.max_deltas:
                        raise VError('delta-cycle limit exceeded at time %d (combinational loop?)' % self.time)
                self.vcd_flush()
                if not heap:
                    break
                t = heap[0][0]
                if max_time is not None and t > max_time:
                    self.display('pyvsim: max simulation time %d reached' % max_time, (), True, '')
                    break
                self.time = t
                while heap and heap[0][0] == t:
                    _, _, p = heapq.heappop(heap)
                    if not p.queued:
                        p.queued = True
                        queue.append(p)
        except Finish as f:
            self.vcd_flush()
            self.finished = f.code
        self.close_all()
        return self.finished

    def resume(self, p):
        g = p.gen
        while True:
            try:
                req = next(g)
            except StopIteration:
                p.done = True
                return
            kind = req[0]
            if kind == 'd':
                self.seq += 1
                heapq.heappush(self.heap, (self.time + int(req[1]), self.seq, p))
                return
            if kind == 'e':
                tok = [True, p]
                for sid, ek in req[1]:
                    self.waiters[sid].append((tok, ek, None))
                return
            if kind == 'w':
                fn, ids = req[1], req[2]
                if fn():
                    continue
                tok = [True, p]
                for sid in ids:
                    self.waiters[sid].append((tok, 'cond', fn))
                return

    def urandom(self):
        x = self.rng_state
        x ^= (x << 13) & 0xFFFFFFFF
        x ^= x >> 17
        x ^= (x << 5) & 0xFFFFFFFF
        self.rng_state = x & 0xFFFFFFFF
        return self.rng_state

    def urandom_range(self, a, b):
        lo, hi = min(a, b), max(a, b)
        return lo + self.urandom() % (hi - lo + 1)

    def seed(self, s):
        self.rng_state = (s & 0xFFFFFFFF) or 1

    def format(self, fmt, vals, scope):
        out = []
        vi = 0
        i = 0
        n = len(fmt)
        while i < n:
            c = fmt[i]
            if c == '%' and i + 1 < n:
                m = re.match(r'%(-?)(\d*)([dDhHxXbBoOsScCtTmM%])', fmt[i:])
                if not m:
                    out.append(c)
                    i += 1
                    continue
                left, wid, conv = m.group(1), m.group(2), m.group(3).lower()
                i += m.end()
                if conv == '%':
                    out.append('%')
                    continue
                if conv == 'm':
                    out.append(scope)
                    continue
                if vi >= len(vals):
                    out.append('<missing>')
                    continue
                v, w, s = vals[vi]
                vi += 1
                if isinstance(v, int) and w:
                    v &= (1 << w) - 1
                if conv == 's':
                    if isinstance(v, str):
                        txt = v
                    else:
                        bs = []
                        while v:
                            bs.append(chr(v & 0xFF))
                            v >>= 8
                        txt = ''.join(reversed(bs))
                elif conv == 'c':
                    txt = chr(v & 0xFF)
                elif conv in ('d', 't'):
                    if s and w and v >> (w - 1):
                        v = v - (1 << w)
                    txt = str(v)
                    if wid == '' and conv == 'd' and w:
                        maxd = len(str((1 << w) - 1)) + (1 if s else 0)
                        txt = txt.rjust(maxd)
                elif conv in ('h', 'x'):
                    txt = format(v & ((1 << max(w, 1)) - 1), 'x')
                    if wid == '':
                        txt = txt.rjust((max(w, 1) + 3) // 4, '0')
                elif conv == 'b':
                    txt = format(v & ((1 << max(w, 1)) - 1), 'b')
                    if wid == '':
                        txt = txt.rjust(max(w, 1), '0')
                elif conv == 'o':
                    txt = format(v & ((1 << max(w, 1)) - 1), 'o')
                else:
                    txt = str(v)
                if wid not in ('', '0'):
                    txt = txt.ljust(int(wid)) if left else txt.rjust(int(wid), '0' if conv in ('h', 'x', 'b') else ' ')
                out.append(txt)
            else:
                out.append(c)
                i += 1
        return ''.join(out)

    def display(self, fmt, vals, nl, scope):
        self.out.write(self.format(fmt, vals, scope) + ('\n' if nl else ''))
        self.out.flush()

    def severity(self, kind, fmt, vals, scope):
        msg = self.format(fmt, vals, scope)
        tag = kind.upper()
        self.out.write('%s: %s (time %d, %s)\n' % (tag, msg, self.time, scope))
        if kind == 'error':
            self.errors += 1
        elif kind == 'warning':
            self.warnings += 1
        elif kind == 'fatal':
            raise Finish(1)

    def error(self, msg):
        self.severity('error', msg, (), '')

    def finish(self, code):
        raise Finish(code)

    def fopen(self, name, mode):
        d = os.path.dirname(name)
        if d and not os.path.isdir(d):
            os.makedirs(d, exist_ok=True)
        fd = self.next_fd
        self.next_fd += 1
        self.files[fd] = open(name, mode)
        return fd

    def fwrite(self, fd, fmt, vals, nl, scope):
        f = self.files.get(fd)
        if f is None:
            if fd == 1:
                f = self.out
            else:
                return
        f.write(self.format(fmt, vals, scope) + ('\n' if nl else ''))

    def fclose(self, fd):
        f = self.files.pop(fd, None)
        if f:
            f.close()

    def close_all(self):
        for f in self.files.values():
            f.close()
        self.files = {}
        if self.vcd is not None:
            self.vcd.close()
            self.vcd = None

    def readmem(self, fname, sid, lo, width, hexa):
        if not os.path.exists(fname):
            self.severity('warning', '$readmem: file not found: %s' % fname, (), '')
            return
        arr = self.V[sid]
        addr = 0
        with open(fname) as f:
            txt = f.read()
        txt = re.sub(r'//[^\n]*', '', txt)
        m = (1 << width) - 1
        for tok in txt.split():
            if tok.startswith('@'):
                addr = int(tok[1:], 16) - lo
                continue
            tok = tok.replace('_', '')
            v = int(tok, 16 if hexa else 2)
            if 0 <= addr < len(arr):
                self._WM(sid, addr, v & m)
            addr += 1

    def dumpfile(self, name):
        self.vcd_name = name

    def dumpvars(self):
        name = getattr(self, 'vcd_name', 'dump.vcd')
        d = os.path.dirname(name)
        if d:
            os.makedirs(d, exist_ok=True)
        f = open(name, 'w')
        self.vcd = f
        self.vcd_ids = {}
        f.write('$timescale 1ns $end\n')
        tree = {}
        for s in self.el.sigs:
            if s.arr is not None or s.internal:
                continue
            parts = s.name.split('.')
            node = tree
            for p in parts[:-1]:
                node = node.setdefault(p, {})
            node.setdefault('__sigs__', []).append(s)
        counter = [0]

        def code(n):
            chars = ''.join(chr(c) for c in range(33, 127))
            out = ''
            n += 1
            while n:
                n, r = divmod(n - 1, len(chars))
                out = chars[r] + out
            return out

        def emit(node, name):
            f.write('$scope module %s $end\n' % name.replace('[', '_').replace(']', ''))
            for s in node.get('__sigs__', []):
                c = code(counter[0])
                counter[0] += 1
                self.vcd_ids[s.id] = (c, s.width)
                leaf = s.name.split('.')[-1]
                rng = '' if s.width == 1 else ' [%d:%d]' % (s.msb, s.lsb)
                f.write('$var wire %d %s %s%s $end\n' % (s.width, c, leaf, rng))
            for k, v in node.items():
                if k != '__sigs__':
                    emit(v, k)
            f.write('$upscope $end\n')
        for k, v in tree.items():
            emit(v, k)
        f.write('$enddefinitions $end\n#%d\n$dumpvars\n' % self.time)
        for sid, (c, w) in self.vcd_ids.items():
            f.write(self._vcdval(self.V[sid], w, c))
        f.write('$end\n')
        self.vcd_last_time = self.time

    def _vcdval(self, v, w, c):
        if w == 1:
            return '%d%s\n' % (v & 1, c)
        return 'b%s %s\n' % (format(v, 'b'), c)

    def vcd_flush(self):
        if self.vcd is None or not self.vcd_changes:
            self.vcd_changes.clear()
            return
        f = self.vcd
        f.write('#%d\n' % self.time)
        for sid, v in self.vcd_changes.items():
            e = self.vcd_ids.get(sid)
            if e:
                f.write(self._vcdval(v, e[1], e[0]))
        self.vcd_changes.clear()

