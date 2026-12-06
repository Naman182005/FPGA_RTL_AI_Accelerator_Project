import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C
import testlist as T

ASSUMED_MHZ = 100.0
L1_MACS, L2_MACS = 64 * 32, 32 * 10

BATCH_RUNS = [(4, 4, 1024, 4), (4, 4, 1024, 16), (4, 4, 1024, 64)]

def metrics(r):
    p, n, pes = r['perf'], r['n_batch'], r['rows'] * r['cols']
    useful = (L1_MACS + L2_MACS) * n
    out = {'array': '%dx%d' % (r['rows'], r['cols']), 'rows': r['rows'], 'cols': r['cols'], 'pes': pes,
           'images': n, 'useful_macs': useful, 'status': r['status'], 'log': r['log']}
    for mode in ('pipelined', 'serial'):
        l1, l2 = p.get('layer1_' + mode), p.get('layer2_' + mode)
        if not l1 or not l2:
            continue
        cyc = l1['cycles'] + l2['cycles']
        out[mode] = {
            'layer1_cycles': l1['cycles'], 'layer2_cycles': l2['cycles'], 'cycles': cyc,
            'pe_active': l1['pe_active'] + l2['pe_active'], 'stall_cycles': l1['stall'] + l2['stall'],
            'cycles_per_image': cyc / n, 'mac_per_cycle': useful / cyc, 'pe_utilisation': useful / (cyc * pes),
            'pe_active_ratio': (l1['pe_active'] + l2['pe_active']) / (cyc * pes),
            'projected_images_per_s': ASSUMED_MHZ * 1e6 * n / cyc,
            'projected_gops': 2 * useful * ASSUMED_MHZ * 1e6 / cyc / 1e9,
            'projected_batch_latency_us': cyc / ASSUMED_MHZ,
        }
    if 'pipelined' in out and 'serial' in out:
        out['speedup_pipelined_vs_serial'] = out['serial']['cycles'] / out['pipelined']['cycles']
    ce = p.get('layer2_random_ce')
    if ce:
        out['clock_enable_test'] = {'active_cycles': ce['cycles'], 'gated_cycles': ce['ce_off'],
                                    'active_cycles_equal_ungated': ce['cycles'] == p['layer2_pipelined']['cycles']}
    return out

def main():
    C.ensure_dirs()
    C.banner('PERFORMANCE SWEEP (measured cycles from RTL simulation)')
    runs, ok = [], True
    sweep = [(r, c, d, n) for r, c, d, n in T.SWEEP] + BATCH_RUNS
    for rows, cols, depth, n in sweep:
        name = 'perf_r%dc%d_n%d' % (rows, cols, n)
        r = C.run_integration(name, os.path.join(C.BUILD, 'perf'), rows=rows, cols=cols, n_batch=n,
                              wgt_depth=depth)
        ok &= r['status'] == C.PASS
        m = metrics(r)
        m['kind'] = 'batch' if (rows, cols, depth, n) in BATCH_RUNS else 'array'
        runs.append(m)
        pp = m.get('pipelined', {})
        print('%-6s N=%-3d %-4s cycles %6s  cyc/img %7.1f  MAC/cyc %5.2f  util %5.1f%%  speed-up %.2fx'
              % (m['array'], n, r['status'], pp.get('cycles'), pp.get('cycles_per_image', 0),
                 pp.get('mac_per_cycle', 0), 100 * pp.get('pe_utilisation', 0),
                 m.get('speedup_pipelined_vs_serial', 0)), flush=True)
    C.write_json(os.path.join(C.REPORTS, 'performance.json'),
                 {'assumed_clock_mhz_for_projection': ASSUMED_MHZ,
                  'note': 'cycles are measured in RTL simulation; per-second figures are projections at an '
                          'assumed clock, not timing-closed results',
                  'runs': runs, 'status': C.PASS if ok else C.FAIL})
    print('\nPERFORMANCE: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
