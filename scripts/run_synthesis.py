import math
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C

CONFIGS = [(2, 2), (4, 4), (4, 8), (8, 4), (8, 8)]

def parse_yosys_stat(text):
    cells = {}
    total = None
    for m in re.finditer(r'Number of cells:\s+(\d+)', text):
        total = int(m.group(1))
    block = text.split('Number of cells:')[-1] if 'Number of cells:' in text else ''
    for m in re.finditer(r'^\s+(\$?[\w$]+)\s+(\d+)\s*$', block, re.M):
        cells[m.group(1)] = int(m.group(2))
    return {'total_cells': total, 'cells': cells}

def run_yosys():
    out = {}
    if not C.which('yosys'):
        return {'status': C.NA, 'detail': 'yosys not installed'}
    ydir = os.path.join(C.BUILD, 'yosys')
    os.makedirs(ydir, exist_ok=True)
    conv = None
    if C.which('sv2v'):
        conv = os.path.join(ydir, 'accelerator_sv2v.v')
        p = subprocess.run(['sv2v', '-DSYNTHESIS', '-w', conv] + C.rtl_sources(), cwd=C.ROOT,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
        if p.returncode != 0:
            conv = None
    ok = True
    for flow in ('generic', 'xilinx', 'ice40'):
        script = os.path.join(C.ROOT, 'syn', 'yosys', 'synth_%s.ys' % flow)
        if conv:
            txt = open(script).read()
            txt = re.sub(r'read_verilog -sv -DSYNTHESIS \\\n(\s+\S+ \\\n)*\s+\S+\n',
                         'read_verilog -DSYNTHESIS %s\n' % C.rel(conv), txt)
            script = os.path.join(ydir, 'synth_%s_sv2v.ys' % flow)
            open(script, 'w').write(txt)
        log = os.path.join(C.LOGS, 'yosys_%s.log' % flow)
        p = subprocess.run(['yosys', '-q', '-l', log, '-s', script], cwd=C.ROOT, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, universal_newlines=True)
        stat_f = os.path.join(ydir, 'stat_%s.txt' % flow)
        st = C.PASS if p.returncode == 0 and os.path.exists(stat_f) else C.FAIL
        res = {'status': st, 'log': C.rel(log)}
        if st == C.PASS:
            res.update(parse_yosys_stat(open(stat_f).read()))
            warn = [ln for ln in open(log).read().splitlines() if ln.startswith('Warning')]
            res['warnings'] = len(warn)
            res['warning_samples'] = warn[:20]
        else:
            res['error'] = p.stdout[-2000:]
            if flow != 'ice40':
                ok = False
        out[flow] = res
    out['status'] = C.PASS if ok else C.FAIL
    out['sv2v_used'] = bool(conv)
    return out

def run_vendor(tool, cmd, cwd, marker):
    if not C.which(tool):
        return {'status': C.NA, 'detail': '%s not installed' % tool}
    os.makedirs(cwd, exist_ok=True)
    p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
    log = os.path.join(C.LOGS, '%s.log' % tool)
    open(log, 'w').write(p.stdout)
    st = C.PASS if p.returncode == 0 and marker in p.stdout else C.FAIL
    return {'status': st, 'log': C.rel(log), 'reports': C.rel(cwd)}

def elaborate(rows, cols):
    wdir = os.path.join(C.BUILD, 'inventory')
    os.makedirs(wdir, exist_ok=True)
    top = 'inv_r%dc%d' % (rows, cols)
    wrap = os.path.join(wdir, top + '.sv')
    ports = ['clk', 'rst_n', 'ce', 's_axil_awvalid', 's_axil_awready', 's_axil_awaddr', 's_axil_wvalid',
             's_axil_wready', 's_axil_wdata', 's_axil_bvalid', 's_axil_bready', 's_axil_bresp', 's_axil_arvalid',
             's_axil_arready', 's_axil_araddr', 's_axil_rvalid', 's_axil_rready', 's_axil_rdata', 's_axil_rresp',
             'irq', 'busy']
    decl = {'s_axil_awaddr': '[19:0]', 's_axil_araddr': '[19:0]', 's_axil_wdata': '[31:0]',
            's_axil_rdata': '[31:0]', 's_axil_bresp': '[1:0]', 's_axil_rresp': '[1:0]'}
    with open(wrap, 'w') as f:
        f.write('`default_nettype none\nmodule %s;\n' % top)
        for p in ports:
            f.write('    logic %s %s;\n' % (decl.get(p, ''), p))
        f.write('    accelerator_top #(.ROWS(%d), .COLS(%d)) u_top (\n' % (rows, cols))
        f.write(',\n'.join('        .%s(%s)' % (p, p) for p in ports))
        f.write('\n    );\nendmodule\n`default_nettype wire\n')
    stats = os.path.join(wdir, top + '.json')
    cmd = [sys.executable, '-m', 'pyvsim', '--lint', '--stats', stats, '-s', top] + C.rtl_sources() + [wrap]
    p = subprocess.run(cmd, cwd=C.ROOT, env=C.py_env(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       universal_newlines=True)
    if p.returncode != 0:
        return None, p.stdout
    return C.read_json(stats), p.stdout

def xilinx_estimate(st):
    ram36 = ram18 = lutram_bits = 0
    ram_list = []
    for m in st['memories']:
        bits = m['width'] * m['depth']
        if m['name'].endswith('u_ram.mem'):
            r18 = [(16384, 1), (8192, 2), (4096, 4), (2048, 9), (1024, 18), (512, 36)]
            r36 = [(32768, 1), (16384, 2), (8192, 4), (4096, 9), (2048, 18), (1024, 36), (512, 72)]
            if bits <= 2048:
                kind = 'LUTRAM/FF (%d bits)' % bits
                lutram_bits += bits
            elif any(m['depth'] <= d and m['width'] <= w for d, w in r18):
                kind = '1 x RAMB18'
                ram18 += 1
            else:
                n36 = min(math.ceil(m['depth'] / d) * math.ceil(m['width'] / w) for d, w in r36)
                kind = '%d x RAMB36' % n36
                ram36 += n36
            ram_list.append({'memory': m['name'].split('.')[-3], 'width': m['width'], 'depth': m['depth'],
                             'bits': bits, 'mapping': kind})
    dsp = 0
    mults = []
    for mu in st['multipliers']:
        a, b = mu['a_width'], mu['b_width']
        a, b = max(a, b), min(a, b)
        if b <= 4:
            n, how = 0, 'LUTs (narrow operand)'
        elif a <= 25 and b <= 18:
            n, how = 1, 'DSP48E1'
        else:
            n = math.ceil(a / 25) * math.ceil(b / 18)
            how = '%d x DSP48E1 (cascade)' % n
        dsp += n
        mults.append((mu['scope'].split('.')[-1], a, b, how, n))
    agg = {}
    for scope, a, b, how, n in mults:
        k = (scope if not scope.startswith('u_') else scope, a, b, how)
        key = '%dx%d -> %s' % (a, b, how)
        agg.setdefault(key, [0, 0])
        agg[key][0] += 1
        agg[key][1] += n
    return {'RAMB36': ram36, 'RAMB18': ram18, 'BRAM36_equivalent': ram36 + ram18 / 2.0,
            'small_memories_bits_to_LUTRAM_or_FF': lutram_bits, 'DSP48E1': dsp,
            'memories': ram_list,
            'multipliers': [{'kind': k, 'count': v[0], 'dsp': v[1]} for k, v in sorted(agg.items())],
            'note': 'Analytic estimate from the RTL inventory using 7-series primitive sizes. Not tool output; '
                    'Vivado may map the 8x8 multipliers to LUTs instead of DSPs, merge RAMs, etc.'}

def inventory():
    rows_out, ok = [], True
    for r, c in CONFIGS:
        st, txt = elaborate(r, c)
        if st is None:
            ok = False
            rows_out.append({'array': '%dx%d' % (r, c), 'status': C.FAIL, 'error': txt[-1000:]})
            continue
        ram_bits = sum(m['width'] * m['depth'] for m in st['memories'] if m['name'].endswith('u_ram.mem'))
        other_mem = sum(m['width'] * m['depth'] for m in st['memories'] if not m['name'].endswith('u_ram.mem'))
        n8 = sum(1 for m in st['multipliers'] if (m['a_width'], m['b_width']) == (8, 8))
        rows_out.append({
            'array': '%dx%d' % (r, c), 'rows': r, 'cols': c, 'status': C.PASS,
            'register_bits': st['flipflop_bits'] + other_mem,
            'register_bits_scalar': st['flipflop_bits'], 'register_bits_in_arrays': other_mem,
            'ram_bits': ram_bits, 'int8_multipliers': n8,
            'multipliers_total': len(st['multipliers']),
            'module_instances': st['module_instances'],
            'xilinx7_estimate': xilinx_estimate(st),
        })
    return rows_out, ok

def main():
    C.ensure_dirs()
    C.banner('SYNTHESIS')
    res = {}
    res['yosys'] = run_yosys()
    print('yosys       : %s' % res['yosys']['status'])
    res['vivado'] = run_vendor('vivado', ['vivado', '-mode', 'batch', '-nojournal', '-nolog', '-source',
                                          os.path.join(C.ROOT, 'syn', 'vivado', 'build.tcl')], C.ROOT,
                               'VIVADO_FLOW_DONE')
    print('vivado      : %s' % res['vivado']['status'])
    res['quartus'] = run_vendor('quartus_sh', ['quartus_sh', '-t', os.path.join('..', '..', 'syn', 'quartus',
                                                                              'build.tcl')],
                                os.path.join(C.BUILD, 'quartus'), 'QUARTUS_FLOW_DONE')
    print('quartus     : %s' % res['quartus']['status'])

    C.banner('PRE-SYNTHESIS RTL INVENTORY (pyvsim elaboration - not synthesis output)')
    inv, inv_ok = inventory()
    res['rtl_inventory'] = inv
    print(C.table([(x['array'], x['status'], x.get('register_bits', '-'), x.get('ram_bits', '-'),
                    x.get('int8_multipliers', '-'), x.get('multipliers_total', '-'),
                    x.get('xilinx7_estimate', {}).get('DSP48E1', '-'),
                    x.get('xilinx7_estimate', {}).get('BRAM36_equivalent', '-')) for x in inv],
                  ('array', 'status', 'register bits', 'RAM bits', 'INT8 mults', 'all mults',
                   'DSP48 est.', 'BRAM36 est.')))
    tool_fail = any(res[t]['status'] == C.FAIL for t in ('yosys', 'vivado', 'quartus'))
    ok = inv_ok and not tool_fail
    res['status'] = C.PASS if ok else C.FAIL
    res['fpga_synthesis_available'] = any(res[t]['status'] == C.PASS for t in ('yosys', 'vivado', 'quartus'))
    C.write_json(os.path.join(C.REPORTS, 'synthesis.json'), res)
    if not res['fpga_synthesis_available']:
        print('\nNo synthesis tool available: gate-level synthesis NOT AVAILABLE (scripts are provided in syn/).')
    print('\nSYNTHESIS STEP: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
