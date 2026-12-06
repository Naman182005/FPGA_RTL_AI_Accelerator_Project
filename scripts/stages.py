import os
import subprocess
import sys
import time

import common as C

S = os.path.join(C.ROOT, 'scripts')

ENV = ('environment', 'Check dependencies + project structure', [os.path.join(S, 'setup_environment.py')])
MODEL = ('model', 'Train / quantise model, export vectors',
         [os.path.join(C.MODEL_DIR, 'qnn_model.py')], [os.path.join(C.MODEL_DIR, 'gen_test_vectors.py')])
COMPILE = ('compile', 'Lint + compile RTL and testbenches', [os.path.join(S, 'compile_rtl.py')])
UNIT = ('unit_tests', 'Unit testbenches (10)', [os.path.join(S, 'run_unit_tests.py')])
INTEG = ('integration_tests', 'Integration tests (accelerator_top)', [os.path.join(S, 'run_integration_tests.py')])
UNIT_R = ('unit_tests_random_init', 'Unit testbenches, random initial state',
          [os.path.join(S, 'run_unit_tests.py'), '--init', 'random'])
INTEG_R = ('integration_random_init', 'Integration tests, random initial state',
           [os.path.join(S, 'run_integration_tests.py'), '--init', 'random'])
MUT = ('mutation_tests', 'Mutation tests (bug-detection check)', [os.path.join(S, 'run_mutation_tests.py')])
INFER = ('inference', 'End-to-end inference, 360 images vs Python', [os.path.join(S, 'run_inference.py')])
PERF = ('performance', 'Performance sweep (baseline vs optimised)', [os.path.join(S, 'run_performance.py')])
POWER = ('power_proxy', 'Switching-activity experiment', [os.path.join(S, 'run_power_proxy.py')])
SYN = ('synthesis', 'Synthesis tools if present + RTL inventory', [os.path.join(S, 'run_synthesis.py')])
REP = ('reports', 'Generate figures + results summary', [os.path.join(S, 'generate_reports.py')])

REGRESSION = [ENV, MODEL, COMPILE, UNIT, UNIT_R, INTEG, INTEG_R, MUT]
ALL = REGRESSION + [INFER, PERF, POWER, SYN, REP]

def run_stages(stages, stop_on_fail=False):
    results = []
    failed = False
    for st in stages:
        key, title, cmds = st[0], st[1], st[2:]
        if failed and stop_on_fail:
            results.append((key, title, 'NOT RUN (earlier failure)', 0.0))
            continue
        t0 = time.time()
        code = 0
        for cmd in cmds:
            p = subprocess.run([sys.executable] + cmd, cwd=C.ROOT, env=C.py_env())
            code = code or p.returncode
            if code:
                break
        status = C.PASS if code == 0 else C.FAIL
        failed |= code != 0
        results.append((key, title, status, round(time.time() - t0, 1)))
    return results

def extra_notes():
    notes = []
    syn = C.read_json(os.path.join(C.REPORTS, 'synthesis.json'))
    if syn:
        for t in ('yosys', 'vivado', 'quartus'):
            notes.append(('synthesis: %s' % t, syn[t]['status']))
    env = C.read_json(os.path.join(C.REPORTS, 'environment.json'))
    if env:
        for t in ('iverilog', 'verilator'):
            notes.append(('simulator: %s' % t, 'available' if env['tools'][t]['path'] else C.NA))
    notes.append(('physical FPGA board / measured power', C.NA))
    return notes

def print_summary(title, results, out_json):
    C.banner(title)
    print(C.table([(k, t, s, '%.1fs' % w) for k, t, s, w in results], ('stage', 'description', 'status', 'time')))
    notes = extra_notes()
    if notes:
        print()
        print(C.table(notes, ('optional tool / item', 'status')))
    ok = all(s == C.PASS for _, _, s, _ in results)
    C.write_json(out_json, {'host': C.host_info(), 'stages': [dict(zip(('stage', 'description', 'status', 'wall_s'), r))
                                                             for r in results],
                            'optional': [dict(zip(('item', 'status'), n)) for n in notes],
                            'status': C.PASS if ok else C.FAIL})
    print('\nOVERALL: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1
