import argparse
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C
import testlist as T

def ensure_vectors():
    need = ['quant_vectors.hex', 'quant_vectors.svh', 'net_config.svh', 'ifm_init.hex']
    if all(os.path.exists(os.path.join(C.DATA_DIR, f)) for f in need):
        return
    print('generating model data and test vectors ...')
    for s in ('qnn_model.py', 'gen_test_vectors.py'):
        subprocess.run([sys.executable, os.path.join(C.MODEL_DIR, s)], check=True)

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--sim', default='pyvsim', choices=['pyvsim', 'icarus', 'verilator'])
    ap.add_argument('--only', default=None)
    ap.add_argument('--init', default='zero', choices=['zero', 'random'],
                    help='pyvsim initial value of registers/RAM; random exposes missing resets')
    a = ap.parse_args(argv)
    suffix = ''
    if a.init == 'random':
        os.environ['PYVSIM_INIT'] = 'random'
        suffix = '_random_init'
    C.ensure_dirs()
    ensure_vectors()
    C.banner('UNIT TESTS (simulator: %s, init: %s)' % (a.sim, a.init))
    results = []
    for name, top, tb, desc in T.UNIT_TESTS:
        if a.only and a.only != name:
            continue
        r = C.run_sim(name, top, T.unit_sources(tb), incdirs=T.INC, sim=a.sim)
        r.pop('output')
        r['covers'] = desc
        results.append(r)
        print('%-28s %-5s %6.2fs  %s' % (name, r['status'], r['wall_s'], r['detail']), flush=True)
    n_fail = sum(r['status'] != C.PASS for r in results)
    C.write_json(os.path.join(C.REPORTS, 'unit_tests%s.json' % suffix),
                 {'simulator': a.sim, 'init': a.init, 'results': results, 'passed': len(results) - n_fail, 'failed': n_fail})
    print('\nUNIT TESTS: %d passed, %d failed -> %s' % (len(results) - n_fail, n_fail, C.PASS if n_fail == 0 else C.FAIL))
    return 0 if n_fail == 0 and results else 1

if __name__ == '__main__':
    sys.exit(main())
