import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C

N_TEST = 360

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--rows', type=int, default=4)
    ap.add_argument('--cols', type=int, default=4)
    ap.add_argument('--n-batch', type=int, default=60)
    a = ap.parse_args(argv)
    if N_TEST % a.n_batch or a.n_batch % a.cols:
        print('n-batch must divide %d and be a multiple of COLS' % N_TEST)
        return 2
    C.ensure_dirs()
    C.banner('END-TO-END INFERENCE: %d test images on a %dx%d array' % (N_TEST, a.rows, a.cols))
    batches, ok = [], True
    rtl_corr = py_corr = n_img = n_vals = n_mism = cyc = 0
    seen = set()
    for b in range(N_TEST // a.n_batch):
        r = C.run_integration('infer_b%d' % b, os.path.join(C.BUILD, 'inference'), rows=a.rows, cols=a.cols,
                              n_batch=a.n_batch, batch_index=b)
        pipe = [x for x in r['accuracy'] if x[0] == 'pipelined']
        mm = sum(m for _, _, m in r['checks'])
        good = (r['status'] == C.PASS and pipe and mm == 0 and pipe[0][1] == r['model_correct_in_batch'])
        ok &= bool(good)
        seen.update(r['test_indices'] or [])
        c = pipe[0][1] if pipe else 0
        cycles = r['perf'].get('layer1_pipelined', {}).get('cycles', 0) + \
            r['perf'].get('layer2_pipelined', {}).get('cycles', 0)
        rtl_corr += c
        py_corr += r['model_correct_in_batch'] or 0
        n_img += a.n_batch
        n_vals += sum(n for _, n, _ in r['checks'])
        n_mism += mm
        cyc += cycles
        batches.append({'batch': b, 'status': C.PASS if good else C.FAIL, 'tb_result': r['detail'],
                        'rtl_correct': c, 'python_int8_correct': r['model_correct_in_batch'], 'images': a.n_batch,
                        'values_compared': sum(n for _, n, _ in r['checks']), 'mismatches': mm,
                        'cycles_both_layers': cycles, 'log': r['log'], 'wall_s': r['wall_s']})
        print('batch %d  %-4s  RTL %2d/%d correct  Python INT8 %2s  mismatches %d  cycles %d  (%.1fs)'
              % (b, batches[-1]['status'], c, a.n_batch, r['model_correct_in_batch'], mm, cycles, r['wall_s']),
              flush=True)
        model = r['model_report']
    if len(seen) != N_TEST:
        ok = False
        print('ERROR: batches covered %d distinct test images, expected %d' % (len(seen), N_TEST))
    res = {
        'array': '%dx%d' % (a.rows, a.cols), 'images': n_img, 'distinct_images': len(seen),
        'rtl_correct': rtl_corr, 'rtl_accuracy': rtl_corr / n_img,
        'python_int8_correct': py_corr, 'python_int8_accuracy_full_test': model['int8_test_accuracy_bit_exact_model'],
        'python_float_accuracy_full_test': model['float_test_accuracy'],
        'values_compared': n_vals, 'mismatches': n_mism,
        'cycles_total_pipelined': cyc, 'cycles_per_image': cyc / n_img,
        'dataset': 'scikit-learn digits test split (360 real 8x8 handwritten digits)',
        'batches': batches, 'status': C.PASS if ok else C.FAIL,
    }
    C.write_json(os.path.join(C.REPORTS, 'inference.json'), res)
    print('\nRTL accuracy        : %d / %d = %.2f %%' % (rtl_corr, n_img, 100.0 * rtl_corr / n_img))
    print('Python INT8 model   : %d / %d = %.2f %%' % (py_corr, n_img, 100.0 * py_corr / n_img))
    print('Python float model  : %.2f %%' % (100 * model['float_test_accuracy']))
    print('bit-exact check     : %d values, %d mismatches' % (n_vals, n_mism))
    print('\nINFERENCE: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
