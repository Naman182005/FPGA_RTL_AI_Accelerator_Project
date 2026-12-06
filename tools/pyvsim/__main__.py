import argparse
import json
import os
import sys
import time

if __package__ in (None, ''):
    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    __package__ = 'pyvsim'

from .lexer import preprocess, lex, VError
from .parser import Parser
from .elab import Elaborator
from .runtime import Sim

def load(files, defines, incdirs):
    mods = {}
    for f in files:
        lines = preprocess(f, defines, incdirs)
        toks = lex(lines)
        m = Parser(toks).parse()
        for k in m:
            if k in mods:
                raise VError('module %s defined twice' % k)
        mods.update(m)
    return mods

def find_top(mods):
    used = set()
    for m in mods.values():
        stack = list(m.items)
        while stack:
            it = stack.pop()
            if it.kind == 'inst':
                used.add(it.mod)
            for attr in ('items',):
                if hasattr(it, attr):
                    stack.extend(getattr(it, attr))
            if it.kind == 'genfor':
                stack.extend(it.body.items)
            if it.kind == 'genif':
                stack.append(it.then)
                if it.els:
                    stack.append(it.els)
    tops = [m for m in mods if m not in used]
    return tops

def rtl_stats(el):
    ff = sum(w for _, w in el.stats['ff_sigs'].values())
    mem = sum(w * d for _, w, d in el.stats['mem_sigs'].values())
    return {
        'flipflop_bits': ff,
        'flipflop_signals': len(el.stats['ff_sigs']),
        'memory_bits_written_in_clocked_blocks': mem,
        'memories': [{'name': n, 'width': w, 'depth': d} for n, w, d in el.stats['mem_sigs'].values()],
        'multipliers': [{'scope': s, 'a_width': a, 'b_width': b, 'result_width': r} for s, a, b, r in el.stats['mults']],
        'module_instances': el.stats['instances'],
        'signals': len(el.sigs),
        'processes': len(el.procs),
    }

def main(argv=None):
    ap = argparse.ArgumentParser(prog='pyvsim')
    ap.add_argument('files', nargs='+')
    ap.add_argument('-I', dest='inc', action='append', default=[])
    ap.add_argument('-D', dest='defs', action='append', default=[])
    ap.add_argument('-s', dest='top')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--init', choices=['zero', 'random'], default='zero')
    ap.add_argument('--max-time', type=int, default=None)
    ap.add_argument('--stats', default=None, help='write RTL elaboration statistics (JSON)')
    ap.add_argument('--lint', action='store_true', help='parse + elaborate only')
    ap.add_argument('--dump-src', default=None)
    a = ap.parse_args(argv)
    defines = {}
    for d in a.defs:
        k, _, v = d.partition('=')
        defines[k] = v
    t0 = time.time()
    try:
        mods = load(a.files, defines, a.inc)
        top = a.top
        if not top:
            tops = find_top(mods)
            if len(tops) != 1:
                print('pyvsim: cannot determine top module (candidates: %s); use -s' % ', '.join(tops))
                return 2
            top = tops[0]
        el = Elaborator(mods)
        el.elaborate_top(top)
        for ti in el.tasks:
            el.compile_task(ti)
        if a.stats:
            with open(a.stats, 'w') as f:
                json.dump(rtl_stats(el), f, indent=2)
        sim = Sim(el, seed=a.seed, init_mode=a.init)
        if a.dump_src:
            with open(a.dump_src, 'w') as f:
                f.write(sim.source)
        if a.lint:
            print('pyvsim: lint OK: %d modules, top=%s, %d signals, %d processes'
                  % (len(mods), top, len(el.sigs), len(el.procs)))
            return 0
        code = sim.run(a.max_time)
    except VError as e:
        print('pyvsim: ERROR: %s' % e)
        return 1
    dt = time.time() - t0
    print('pyvsim: simulation ended at time %d (%.2fs wall, errors=%d, warnings=%d)'
          % (sim.time, dt, sim.errors, sim.warnings))
    if code is None:
        print('pyvsim: note: simulation ran out of events without $finish')
        return 1
    if code != 0 or sim.errors:
        return 1
    return 0

if __name__ == '__main__':
    sys.exit(main())
