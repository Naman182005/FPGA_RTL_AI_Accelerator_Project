import argparse
import importlib
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C

REQUIRED_FILES = [
    'rtl/' + f for f in C.RTL_FILES
] + [
    'model/qnn_model.py', 'model/gen_test_vectors.py',
    'tb/common/tb_util.svh', 'tb/common/axil_bfm.svh',
    'tb/unit/tb_mac_unit.sv', 'tb/unit/tb_accumulator.sv', 'tb/unit/tb_processing_element.sv',
    'tb/unit/tb_systolic_array.sv', 'tb/unit/tb_activation_relu.sv', 'tb/unit/tb_quantization_unit.sv',
    'tb/unit/tb_memory_buffers.sv', 'tb/unit/tb_address_generator.sv', 'tb/unit/tb_accelerator_controller.sv',
    'tb/unit/tb_infrastructure.sv', 'tb/integration/tb_accelerator_top.sv', 'tb/perf/tb_activity.sv',
    'tools/pyvsim/__main__.py', 'tools/pyvsim/selftest/semantics_tb.sv',
    'constraints/accelerator_top.xdc', 'constraints/accelerator_top.sdc',
    'syn/yosys/synth_generic.ys', 'syn/vivado/build.tcl', 'syn/quartus/build.tcl',
    'README.md',
]

REQUIRED_RTL = ['accelerator_top', 'accelerator_controller', 'processing_element', 'systolic_array', 'mac_unit',
                'input_buffer', 'weight_buffer', 'bias_buffer', 'output_buffer', 'address_generator',
                'activation_relu', 'quantization_unit', 'accumulator', 'control_registers',
                'performance_counter', 'reset_controller']

OPTIONAL_TOOLS = [
    ('iverilog', ['iverilog', '-V'], 'Icarus Verilog (alternative simulator)'),
    ('verilator', ['verilator', '--version'], 'Verilator (alternative simulator / lint)'),
    ('gtkwave', ['gtkwave', '--version'], 'GTKWave (waveform viewer for build/power/*/activity.vcd)'),
    ('yosys', ['yosys', '-V'], 'Yosys (open-source synthesis)'),
    ('vivado', ['vivado', '-version'], 'AMD/Xilinx Vivado (FPGA implementation)'),
    ('quartus_sh', ['quartus_sh', '--version'], 'Intel Quartus (FPGA implementation)'),
    ('mmdc', ['mmdc', '--version'], 'Mermaid CLI (diagram rendering)'),
]

def check_py(mod):
    try:
        m = importlib.import_module(mod)
        return getattr(m, '__version__', 'installed')
    except Exception:
        return None

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--install', action='store_true', help='pip install -r requirements.txt first')
    a = ap.parse_args(argv)
    C.ensure_dirs()
    C.banner('ENVIRONMENT CHECK')
    if a.install:
        req = os.path.join(C.ROOT, 'requirements.txt')
        print('pip install -r requirements.txt ...')
        subprocess.run([sys.executable, '-m', 'pip', 'install', '-r', req])

    rows, required_ok = [], True
    pyok = sys.version_info >= (3, 8)
    rows.append(('python', sys.version.split()[0], C.PASS if pyok else C.FAIL, 'required (>= 3.8)'))
    required_ok &= pyok
    for mod, req in (('numpy', True), ('sklearn', True), ('matplotlib', False), ('cocotb', False)):
        v = check_py(mod)
        if v:
            st = C.PASS
        else:
            st = C.FAIL if req else C.NA
            required_ok &= not req
        rows.append((mod, v or '-', st, 'required' if req else 'optional'))

    st = C.run_sim('pyvsim_selftest', 'semantics_tb',
                   [os.path.join(C.TOOLS, 'pyvsim', 'selftest', 'semantics_tb.sv')], log_dir=C.LOGS)
    rows.append(('pyvsim', 'tools/pyvsim 1.0', st['status'], 'required (project simulator, self-test)'))
    required_ok &= st['status'] == C.PASS

    tools = {}
    for name, cmd, desc in OPTIONAL_TOOLS:
        path = C.which(cmd[0])
        ver = C.tool_version(cmd) if path else '-'
        tools[name] = {'path': path, 'version': ver if path else None}
        rows.append((name, ver[:40] if path else '-', 'available' if path else C.NA, 'optional: ' + desc))

    print(C.table(rows, ('tool', 'version', 'status', 'role')))

    C.banner('PROJECT STRUCTURE CHECK')
    missing = [f for f in REQUIRED_FILES if not os.path.exists(os.path.join(C.ROOT, f))]
    mods_missing = []
    for m in REQUIRED_RTL:
        path = os.path.join(C.RTL_DIR, m + '.sv')
        if not os.path.exists(path) or ('module %s' % m) not in open(path).read():
            mods_missing.append(m)
    if missing:
        print('missing files: %s' % ', '.join(missing))
    if mods_missing:
        print('missing RTL modules: %s' % ', '.join(mods_missing))
    struct_ok = not missing and not mods_missing
    print('required files: %d checked, %d missing' % (len(REQUIRED_FILES), len(missing)))
    print('required RTL modules: %d checked, %d missing' % (len(REQUIRED_RTL), len(mods_missing)))

    sel = 'pyvsim'
    flow = {'simulator': sel, 'synthesis': 'yosys' if tools['yosys']['path'] else None,
            'fpga_tools': [t for t in ('vivado', 'quartus_sh') if tools[t]['path']]}
    print('\nselected flow: simulation=%s, synthesis=%s, FPGA vendor tools=%s'
          % (flow['simulator'], flow['synthesis'] or 'NOT AVAILABLE', ', '.join(flow['fpga_tools']) or 'NOT AVAILABLE'))

    ok = required_ok and struct_ok
    C.write_json(os.path.join(C.REPORTS, 'environment.json'), {
        'host': C.host_info(), 'checks': [dict(zip(('tool', 'version', 'status', 'role'), r)) for r in rows],
        'tools': tools, 'missing_files': missing, 'missing_rtl_modules': mods_missing, 'flow': flow,
        'status': C.PASS if ok else C.FAIL})
    print('\nENVIRONMENT: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
