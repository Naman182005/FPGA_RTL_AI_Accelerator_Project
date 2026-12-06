import argparse
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C
import testlist as T

def pyvsim_lint(top, sources, incdirs, extra=()):
    cmd = [sys.executable, '-m', 'pyvsim', '--lint', '-s', top]
    for d in incdirs:
        cmd += ['-I', d]
    cmd += list(extra) + list(sources)
    p = subprocess.run(cmd, cwd=C.ROOT, env=C.py_env(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       universal_newlines=True)
    return p.returncode, p.stdout.strip()

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--sim', default='pyvsim', choices=['pyvsim', 'icarus', 'verilator'])
    a = ap.parse_args(argv)
    C.ensure_dirs()
    rows, ok = [], True

    C.banner('RTL LINT (synthesis hygiene, latch check)')
    p = subprocess.run([sys.executable, os.path.join(C.ROOT, 'scripts', 'rtl_lint.py'), '--json',
                        os.path.join(C.REPORTS, 'rtl_lint.json')], cwd=C.ROOT, env=C.py_env())
    st = C.PASS if p.returncode == 0 else C.FAIL
    rows.append(('rtl_lint', st, 'rules L1-L7 on rtl/*.sv'))
    ok &= st == C.PASS

    C.banner('ELABORATION (pyvsim)')
    stats = os.path.join(C.REPORTS, 'rtl_elab_stats.json')
    code, out = pyvsim_lint('accelerator_top', C.rtl_sources(), T.INC, ['--stats', stats])
    print(out)
    st = C.PASS if code == 0 else C.FAIL
    rows.append(('accelerator_top', st, out.splitlines()[-1] if out else ''))
    ok &= st == C.PASS

    tbs = [(n, top, os.path.join(C.ROOT, tb)) for n, top, tb, _ in T.UNIT_TESTS]
    tbs.append(('tb_accelerator_top', 'tb_accelerator_top',
                os.path.join(C.TB_DIR, 'integration', 'tb_accelerator_top.sv')))
    tbs.append(('tb_activity', 'tb_activity', os.path.join(C.TB_DIR, 'perf', 'tb_activity.sv')))
    for name, top, tbf in tbs:
        code, out = pyvsim_lint(top, C.rtl_sources() + [tbf], T.INC)
        st = C.PASS if code == 0 else C.FAIL
        ok &= st == C.PASS
        rows.append((name, st, out.splitlines()[-1] if out else ''))
        print('%-28s %s' % (name, st), flush=True)

    C.banner('OPTIONAL THIRD-PARTY COMPILERS')
    ext = {}
    for tool, cmd in (('iverilog', ['iverilog', '-g2012', '-Wall', '-s', 'accelerator_top', '-o',
                                    os.path.join(C.BUILD, 'icarus_top.vvp')]),
                      ('verilator', ['verilator', '--lint-only', '-Wall', '-Wno-fatal', '--top-module',
                                     'accelerator_top'])):
        if not C.which(tool):
            ext[tool] = C.NA
            rows.append((tool, C.NA, 'tool not installed'))
            print('%-10s %s' % (tool, C.NA))
            continue
        os.makedirs(C.BUILD, exist_ok=True)
        p = subprocess.run(cmd + C.rtl_sources(), cwd=C.ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           universal_newlines=True)
        with open(os.path.join(C.LOGS, 'compile_%s.log' % tool), 'w') as f:
            f.write(p.stdout)
        st = C.PASS if p.returncode == 0 else C.FAIL
        ext[tool] = st
        ok &= st == C.PASS
        rows.append((tool, st, 'log: reports/logs/compile_%s.log' % tool))
        print('%-10s %s' % (tool, st))

    C.write_json(os.path.join(C.REPORTS, 'compile.json'),
                 {'results': [dict(zip(('item', 'status', 'detail'), r)) for r in rows],
                  'status': C.PASS if ok else C.FAIL})
    C.banner('COMPILE SUMMARY')
    print(C.table(rows, ('item', 'status', 'detail')))
    print('\nCOMPILE: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
