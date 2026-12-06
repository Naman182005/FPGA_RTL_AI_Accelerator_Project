import argparse
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C
import testlist as T

MUTANTS = [
    ('M01', 'mac_unit.sv', 'assign prod = a_iso * b_iso;', 'assign prod = $unsigned(a_iso) * $unsigned(b_iso);',
     'tb_mac_unit', 'unsigned instead of signed multiplication'),
    ('M02', 'accumulator.sv', 'assign next    = ovf ? (sum_ext[ACC_W] ? ACC_MIN : ACC_MAX) : sum_ext[ACC_W-1:0];',
     'assign next    = sum_ext[ACC_W-1:0];', 'tb_accumulator', 'accumulator wraps instead of saturating'),
    ('M03', 'activation_relu.sv', 'assign relu_c = (in < zp) ? zp : in;', "assign relu_c = (in < 0) ? '0 : in;",
     'tb_activation_relu', 'ReLU ignores the zero point'),
    ('M04', 'quantization_unit.sv', 'assign rounded   = prod_q + $signed(round_add);', 'assign rounded   = prod_q;',
     'tb_quantization_unit', 'requantisation truncates instead of rounding'),
    ('M05', 'quantization_unit.sv', 'shift_q <= shift;', 'shift_q <= shift_q;',
     'tb_quantization_unit', 'shift parameter not pipelined with the data (bug fixed in this project)'),
    ('M06', 'systolic_array.sv', 'assign b_bus[j*DATA_W +: DATA_W] = sk_b[j-1];',
     'assign b_bus[j*DATA_W +: DATA_W] = sk_b[0];', 'tb_systolic_array', 'wrong activation skew for columns >= 2'),
    ('M07', 'processing_element.sv', 'last_out  <= valid_in & last_in;', 'last_out  <= valid_in & first_in;',
     'tb_processing_element', 'PE forwards the wrong end-of-tile flag'),
    ('M08', 'address_generator.sv', 'i_addr <= i_addr + stride_q[IA_W-1:0];', "i_addr <= i_addr + 1'b1;",
     'tb_address_generator', 'activation stride ignored'),
    ('M09', 'accelerator_controller.sv', ' && (!serial_q || pipe_empty);', ';',
     'tb_accelerator_controller', 'SERIAL (baseline) mode does not wait for the pipeline'),
    ('M10', 'accelerator_controller.sv',
     'if (slot_c < ROWS + (am_en_q ? 1 : 0))          slot_c = ROWS + (am_en_q ? 1 : 0);', '',
     'tb_accelerator_controller', 'argmax slot extension missing (write-port collision hazard)'),
    ('M11', 'argmax_unit.sv', '($signed(in_data[c*DATA_W +: DATA_W]) > best[c])',
     '($signed(in_data[c*DATA_W +: DATA_W]) >= best[c])', 'tb_infrastructure', 'argmax tie picks the highest index'),
    ('M12', 'performance_counter.sv', 'count <= \'1;', 'count <= sum[WIDTH-1:0];',
     'tb_infrastructure', 'performance counter wraps instead of saturating'),
    ('M13', 'reset_controller.sv', 'soft_cnt <= HOLD_CYCLES[CW-1:0];', "soft_cnt <= 1'b1;",
     'tb_infrastructure', 'soft reset pulse too short'),
    ('M14', 'postprocess_unit.sv', 'assign bias_raddr = cfg_bias_base + o_c[BA_W-1:0];',
     'assign bias_raddr = cfg_bias_base;', 'integration', 'every neuron uses the first bias'),
    ('M15', 'postprocess_unit.sv',
     'assign sum_sat = lane_bsat[c] ? (sum_ext[ACC_W] ? ACC_MIN : ACC_MAX) : sum_ext[ACC_W-1:0];',
     'assign sum_sat = sum_ext[ACC_W-1:0];', 'integration', 'bias addition wraps instead of saturating'),
    ('M16', 'axi_lite_slave.sv', "s_bresp <= bus_err ? 2'b10 : 2'b00;", "s_bresp <= 2'b00;",
     'integration', 'AXI write response never signals SLVERR'),
    ('M17', 'sdp_ram.sv', 'if (re) rdata <= mem[raddr];', 'rdata <= mem[raddr];',
     'integration', 'RAM read register ignores the read enable (breaks clock-enable stalls)'),
]

def run_mutant(mid, fname, old, new, tb):
    mdir = os.path.join(C.BUILD, 'mutants', mid)
    if os.path.exists(mdir):
        shutil.rmtree(mdir)
    rtl = os.path.join(mdir, 'rtl')
    shutil.copytree(C.RTL_DIR, rtl)
    path = os.path.join(rtl, fname)
    src = open(path).read()
    n = src.count(old)
    if n != 1:
        return {'status': C.FAIL, 'detail': 'mutation pattern found %d times (expected 1)' % n}
    open(path, 'w').write(src.replace(old, new))
    srcs = [os.path.join(rtl, f) for f in C.RTL_FILES]
    if tb == 'integration':
        tbf = os.path.join(C.TB_DIR, 'integration', 'tb_accelerator_top.sv')
        r = C.run_sim('mutant_%s' % mid, 'tb_accelerator_top', srcs + [tbf], incdirs=T.INC,
                      log_dir=os.path.join(C.BUILD, 'mutants', 'logs'))
    else:
        tbf = [t for t in T.UNIT_TESTS if t[0] == tb][0][2]
        r = C.run_sim('mutant_%s' % mid, tb, srcs + [os.path.join(C.ROOT, tbf)], incdirs=T.INC,
                      log_dir=os.path.join(C.BUILD, 'mutants', 'logs'))
    killed = r['status'] == C.FAIL
    return {'status': C.PASS if killed else C.FAIL, 'killed': killed, 'tb_result': r['detail'],
            'wall_s': r['wall_s']}

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--only', default=None)
    a = ap.parse_args(argv)
    C.ensure_dirs()
    C.banner('MUTATION TESTS (each injected bug must be detected)')
    res = []
    for mid, fname, old, new, tb, desc in MUTANTS:
        if a.only and a.only != mid:
            continue
        r = run_mutant(mid, fname, old, new, tb)
        r.update({'id': mid, 'file': 'rtl/' + fname, 'testbench': tb, 'bug': desc})
        res.append(r)
        print('%s %-26s %-28s %-8s %s' % (mid, fname, tb, 'KILLED' if r.get('killed') else 'SURVIVED',
                                         r.get('tb_result', r.get('detail'))), flush=True)
    killed = sum(1 for r in res if r.get('killed'))
    ok = killed == len(res)
    C.write_json(os.path.join(C.REPORTS, 'mutation_tests.json'),
                 {'mutants': res, 'killed': killed, 'total': len(res), 'status': C.PASS if ok else C.FAIL})
    print('\nMUTATION SCORE: %d / %d killed -> %s' % (killed, len(res), C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
