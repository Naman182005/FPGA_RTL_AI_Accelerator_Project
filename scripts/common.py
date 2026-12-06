import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RTL_DIR = os.path.join(ROOT, 'rtl')
TB_DIR = os.path.join(ROOT, 'tb')
TB_COMMON = os.path.join(TB_DIR, 'common')
DATA_DIR = os.path.join(ROOT, 'data', 'generated')
MODEL_DIR = os.path.join(ROOT, 'model')
BUILD = os.path.join(ROOT, 'build')
LOGS = os.path.join(ROOT, 'reports', 'logs')
REPORTS = os.path.join(ROOT, 'reports')
TOOLS = os.path.join(ROOT, 'tools')

PASS, FAIL, NA, SKIP = 'PASS', 'FAIL', 'NOT AVAILABLE', 'SKIPPED'

RTL_FILES = [
    'mac_unit.sv', 'accumulator.sv', 'processing_element.sv', 'systolic_array.sv',
    'activation_relu.sv', 'quantization_unit.sv', 'argmax_unit.sv', 'postprocess_unit.sv',
    'sdp_ram.sv', 'input_buffer.sv', 'weight_buffer.sv', 'bias_buffer.sv', 'output_buffer.sv',
    'address_generator.sv', 'sync_fifo.sv', 'accelerator_controller.sv', 'performance_counter.sv',
    'reset_controller.sv', 'axi_lite_slave.sv', 'control_registers.sv', 'accelerator_top.sv',
]

def rtl_sources():
    files = [os.path.join(RTL_DIR, f) for f in RTL_FILES]
    on_disk = sorted(f for f in os.listdir(RTL_DIR) if f.endswith('.sv'))
    extra = [f for f in on_disk if f not in RTL_FILES]
    if extra:
        raise RuntimeError('RTL files not registered in scripts/common.py RTL_FILES: %s' % extra)
    return files

def ensure_dirs():
    for d in (BUILD, LOGS, REPORTS):
        os.makedirs(d, exist_ok=True)

def which(tool):
    return shutil.which(tool)

def tool_version(cmd):
    try:
        out = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30,
                             universal_newlines=True).stdout
        line = out.strip().splitlines()[0] if out.strip() else ''
        return line
    except Exception as e:
        return 'error: %s' % e

def py_env():
    env = dict(os.environ)
    env['PYTHONPATH'] = TOOLS + os.pathsep + env.get('PYTHONPATH', '')
    env['PYTHONHASHSEED'] = '0'
    return env

def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w') as f:
        json.dump(obj, f, indent=2)

def read_json(path, default=None):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default

def rel(p):
    return os.path.relpath(p, ROOT).replace('\\', '/')

RESULT_RE = re.compile(r'TEST_RESULT:\s+(PASS|FAIL)\b(.*)')

MISSING_FILE_RE = re.compile(r'(?:\$readmem\S*: file not found:|Unable to open|Cannot open|can\'t open)\s*(\S+)', re.I)

def run_sim(name, top, sources, incdirs=(), defines=(), cwd=ROOT, sim='pyvsim', timeout=1800,
            extra_args=(), log_dir=LOGS):
    os.makedirs(log_dir, exist_ok=True)
    log = os.path.join(log_dir, name + '.log')
    t0 = time.time()
    cmds = []
    if sim == 'pyvsim':
        cmd = [sys.executable, '-m', 'pyvsim', '-s', top]
        for d in incdirs:
            cmd += ['-I', d]
        for d in defines:
            cmd += ['-D', d]
        if os.environ.get('PYVSIM_INIT'):
            cmd += ['--init', os.environ['PYVSIM_INIT'], '--seed', os.environ.get('PYVSIM_SEED', '1')]
        cmd += list(extra_args) + list(sources)
        cmds.append(cmd)
    elif sim == 'icarus':
        out = os.path.join(BUILD, 'icarus', name + '.vvp')
        os.makedirs(os.path.dirname(out), exist_ok=True)
        cmd = ['iverilog', '-g2012', '-Wall', '-s', top, '-o', out]
        for d in incdirs:
            cmd += ['-I', d]
        for d in defines:
            cmd += ['-D', d]
        cmds.append(cmd + list(sources))
        cmds.append(['vvp', '-n', out])
    elif sim == 'verilator':
        mdir = os.path.join(BUILD, 'verilator', name)
        cmd = ['verilator', '--binary', '--timing', '-j', '0', '-Wno-fatal', '--top-module', top, '--Mdir', mdir,
               '-o', 'sim']
        for d in incdirs:
            cmd += ['-I' + d]
        for d in defines:
            cmd += ['-D' + d]
        cmds.append(cmd + list(sources))
        cmds.append([os.path.join(mdir, 'sim')])
    else:
        raise ValueError('unknown simulator %s' % sim)

    text = ''
    code = 0
    timed_out = False
    for cmd in cmds:
        try:
            p = subprocess.run(cmd, cwd=cwd, env=py_env(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               universal_newlines=True, timeout=timeout)
            text += '$ ' + ' '.join(cmd) + '\n' + p.stdout
            code = p.returncode
        except subprocess.TimeoutExpired as e:
            text += '$ ' + ' '.join(cmd) + '\n' + (e.stdout or '') + '\nTIMEOUT after %ds\n' % timeout
            code = -1
            timed_out = True
        except FileNotFoundError as e:
            text += 'tool not found: %s\n' % e
            code = -2
        if code != 0:
            break
    wall = time.time() - t0
    with open(log, 'w') as f:
        f.write(text)
    m = None
    for line in text.splitlines():
        mm = RESULT_RE.search(line)
        if mm:
            m = mm
    status = PASS if (code == 0 and m and m.group(1) == 'PASS') else FAIL
    detail = m.group(0).strip() if m else ('TIMEOUT' if timed_out else 'no TEST_RESULT line (exit %d)' % code)
    missing = MISSING_FILE_RE.findall(text)
    if missing:
        status = FAIL
        detail += ' | missing input file(s): %s' % ', '.join(sorted(set(x.strip() for x in missing))[:5])
    return {'name': name, 'top': top, 'status': status, 'detail': detail, 'exit_code': code,
            'wall_s': round(wall, 2), 'log': rel(log), 'output': text}

def banner(title):
    line = '=' * 78
    print('\n' + line + '\n' + title + '\n' + line, flush=True)

def table(rows, headers):
    widths = [len(h) for h in headers]
    for r in rows:
        for i, c in enumerate(r):
            widths[i] = max(widths[i], len(str(c)))
    fmt = '  '.join('%%-%ds' % w for w in widths)
    out = [fmt % tuple(headers), fmt % tuple('-' * w for w in widths)]
    for r in rows:
        out.append(fmt % tuple(str(c) for c in r))
    return '\n'.join(out)

def md_table(rows, headers):
    out = ['| ' + ' | '.join(headers) + ' |', '|' + '|'.join('---' for _ in headers) + '|']
    for r in rows:
        out.append('| ' + ' | '.join(str(c) for c in r) + ' |')
    return '\n'.join(out)

def host_info():
    return {'platform': platform.platform(), 'python': sys.version.split()[0],
            'time': time.strftime('%Y-%m-%d %H:%M:%S %Z')}

PERF_RE = re.compile(r'^PERF (\S+) cycles=(\d+) pe_active=(\d+) tiles=(\d+) rows=(\d+) sat=(\d+) clip=(\d+) '
                     r'stall=(\d+) ce_off=(\d+)', re.M)
ACC_RE = re.compile(r'^ACCURACY (.+?): (\d+) / (\d+) images', re.M)
MISM_RE = re.compile(r'^CHECK (.+?): (\d+) values compared, (\d+) mismatches', re.M)

def parse_perf(text):
    perf = {}
    for m in PERF_RE.finditer(text):
        perf[m.group(1)] = dict(zip(('cycles', 'pe_active', 'tiles', 'rows', 'sat', 'clip', 'stall', 'ce_off'),
                                    (int(x) for x in m.groups()[1:])))
    acc = [(m.group(1), int(m.group(2)), int(m.group(3))) for m in ACC_RE.finditer(text)]
    mism = [(m.group(1), int(m.group(2)), int(m.group(3))) for m in MISM_RE.finditer(text)]
    return perf, acc, mism

def prepare_net_run(run_dir, rows=4, cols=4, n_batch=64, batch_index=0, wgt_depth=1024):
    gen = os.path.join(run_dir, 'data', 'generated')
    os.makedirs(gen, exist_ok=True)
    cmd = [sys.executable, os.path.join(MODEL_DIR, 'qnn_model.py'), '--rows', str(rows), '--cols', str(cols),
           '--n-batch', str(n_batch), '--batch-index', str(batch_index), '--wgt-depth', str(wgt_depth),
           '--out', gen]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True,
                       env=py_env())
    if p.returncode != 0:
        raise RuntimeError('model generation failed:\n' + p.stdout)
    return gen, p.stdout

def run_integration(name, run_root, rows=4, cols=4, n_batch=64, batch_index=0, wgt_depth=1024, defines=(),
                    timeout=3600):
    run_dir = os.path.join(run_root, name)
    if os.path.exists(run_dir):
        shutil.rmtree(run_dir)
    gen, _ = prepare_net_run(run_dir, rows=rows, cols=cols, n_batch=n_batch, batch_index=batch_index,
                             wgt_depth=wgt_depth)
    srcs = rtl_sources() + [os.path.join(TB_DIR, 'integration', 'tb_accelerator_top.sv')]
    r = run_sim(name, 'tb_accelerator_top', srcs, incdirs=[TB_COMMON, gen], defines=defines, cwd=run_dir,
                timeout=timeout, log_dir=os.path.join(LOGS, 'integration'))
    perf, acc, mism = parse_perf(r['output'])
    rep = read_json(os.path.join(gen, 'model_report.json'), {})
    r.update({'rows': rows, 'cols': cols, 'n_batch': n_batch, 'batch_index': batch_index,
              'defines': list(defines), 'perf': perf, 'accuracy': acc, 'checks': mism,
              'model_correct_in_batch': rep.get('export_batch', {}).get('int8_correct_in_batch'),
              'test_indices': rep.get('export_batch', {}).get('test_indices'),
              'model_report': {k: rep.get(k) for k in ('float_test_accuracy', 'int8_test_accuracy_bit_exact_model',
                                                       'int8_vs_float_prediction_agreement', 'quant')}})
    return r
