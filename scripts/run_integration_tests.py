import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C

RUNS = [
    ('integ_4x4_backdoor', dict(rows=4, cols=4, n_batch=64, batch_index=0)),
    ('integ_4x4_frontdoor', dict(rows=4, cols=4, n_batch=32, batch_index=1, defines=('FRONTDOOR',))),
]

def judge(r):
    problems = []
    if any(m for _, _, m in r['checks']):
        problems.append('CHECK lines report mismatches')
    if not r['checks']:
        problems.append('no CHECK lines found')
    exp = r['model_correct_in_batch']
    for tag, corr, tot in r['accuracy']:
        if tot != r['n_batch']:
            problems.append('%s: %d images reported, %d expected' % (tag, tot, r['n_batch']))
        if exp is not None and corr != exp:
            problems.append('%s: RTL correct=%d but Python INT8 model correct=%d' % (tag, corr, exp))
    if not r['accuracy']:
        problems.append('no ACCURACY lines found')
    return problems

def main(argv=None):
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument('--init', default='zero', choices=['zero', 'random'],
                    help='pyvsim initial value of registers/RAM; random exposes missing resets')
    a = ap.parse_args(argv)
    suffix = ''
    if a.init == 'random':
        os.environ['PYVSIM_INIT'] = 'random'
        suffix = '_random_init'
    C.ensure_dirs()
    C.banner('INTEGRATION TESTS (accelerator_top, init: %s)' % a.init)
    out, ok = [], True
    for name, kw in RUNS:
        r = C.run_integration(name, os.path.join(C.BUILD, 'integration'), **kw)
        probs = judge(r) if r['status'] == C.PASS else []
        if probs:
            r['status'] = C.FAIL
            r['detail'] += ' | ' + '; '.join(probs)
        ok &= r['status'] == C.PASS
        r.pop('output')
        out.append(r)
        print('%-22s %-5s %6.1fs  %s' % (name, r['status'], r['wall_s'], r['detail']), flush=True)
        for tag, corr, tot in r['accuracy']:
            print('    accuracy %-26s %d/%d (Python INT8 model: %s)' % (tag, corr, tot, r['model_correct_in_batch']))
        n_vals = sum(n for _, n, _ in r['checks'])
        n_mm = sum(m for _, _, m in r['checks'])
        print('    %d output values compared against the fixed-point model, %d mismatches' % (n_vals, n_mm))
    C.write_json(os.path.join(C.REPORTS, 'integration_tests%s.json' % suffix),
                 {'init': a.init, 'results': out, 'status': C.PASS if ok else C.FAIL})
    print('\nINTEGRATION: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
