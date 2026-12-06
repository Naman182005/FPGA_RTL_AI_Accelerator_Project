import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C
import testlist as T

PHASE_RE = re.compile(r'^PHASE (\w+) start (\d+)|^PHASE end (\d+)', re.M)
CSUM_RE = re.compile(r'^CHECKSUM ([0-9a-fA-F]+) rows=(\d+)', re.M)

def group_of(path):
    if '.u_mac.' in path:
        return 'mult_product' if path.endswith('.prod') else 'mult_operands'
    if '.u_acc.' in path:
        return 'accumulator'
    if '.u_pe.' in path:
        return 'pe_pipeline_regs'
    if 'skew' in path:
        return 'input_skew_regs'
    return 'other'

def parse_vcd(path, scope_prefix, bounds):
    ids, scope = {}, []
    phases = list(bounds)
    tog = {p[0]: {} for p in phases}
    last = {}
    t = 0
    cur = None

    def phase_at(tt):
        for name, a, b in phases:
            if a <= tt < b:
                return name
        return None

    with open(path) as f:
        in_header = True
        for line in f:
            line = line.strip()
            if not line:
                continue
            if in_header:
                tok = line.split()
                if tok[0] == '$scope':
                    scope.append(tok[2])
                elif tok[0] == '$upscope':
                    scope.pop()
                elif tok[0] == '$var':
                    width, code, name = int(tok[2]), tok[3], tok[4]
                    full = '.'.join(scope + [name])
                    if full.startswith(scope_prefix):
                        ids.setdefault(code, []).append((full, width, group_of(full)))
                elif tok[0] == '$enddefinitions':
                    in_header = False
                continue
            c = line[0]
            if c == '#':
                t = int(line[1:])
                cur = phase_at(t)
                continue
            if c in 'bBrR':
                val, code = line[1:].split()
            elif c in '01xXzZ':
                val, code = c, line[1:]
            else:
                continue
            if code not in ids:
                continue
            prev = last.get(code)
            last[code] = val
            if prev is None or cur is None:
                continue
            w = ids[code][0][1]
            a, b = prev.rjust(w, '0'), val.rjust(w, '0')
            n = sum(1 for x, y in zip(a, b) if x != y)
            if n:
                for full, _, g in ids[code]:
                    tog[cur][g] = tog[cur].get(g, 0) + n
    return tog, len(ids)

def main():
    C.ensure_dirs()
    C.banner('SWITCHING-ACTIVITY EXPERIMENT (power proxy, not a power measurement)')
    res, ok = {}, True
    tbf = os.path.join(C.TB_DIR, 'perf', 'tb_activity.sv')
    for variant, defs in (('opiso_on', ()), ('opiso_off', ('OPISO_OFF',))):
        run_dir = os.path.join(C.BUILD, 'power', variant)
        os.makedirs(run_dir, exist_ok=True)
        r = C.run_sim('tb_activity_' + variant, 'tb_activity', C.rtl_sources() + [tbf], incdirs=T.INC,
                      defines=defs, cwd=run_dir)
        txt = r['output']
        starts = {m.group(1): int(m.group(2)) for m in PHASE_RE.finditer(txt) if m.group(1)}
        end = [int(m.group(3)) for m in PHASE_RE.finditer(txt) if m.group(3)]
        cs = CSUM_RE.search(txt)
        if r['status'] != C.PASS or 'dense' not in starts or 'sparse' not in starts or not end or not cs:
            ok = False
            print('%s: FAIL (%s)' % (variant, r['detail']))
            continue
        bounds = [('dense', starts['dense'], starts['sparse']), ('sparse', starts['sparse'], end[0])]
        tog, nsig = parse_vcd(os.path.join(run_dir, 'activity.vcd'), 'tb_activity.dut', bounds)
        res[variant] = {'status': r['status'], 'checksum': cs.group(1), 'result_rows': int(cs.group(2)),
                        'signals_tracked': nsig, 'phase_time_ns': {p: b - a for p, a, b in bounds},
                        'toggles': tog, 'toggles_total': {p: sum(v.values()) for p, v in tog.items()},
                        'log': r['log']}
        print('%-9s PASS  checksum %s  signals %d  toggles dense %d  sparse %d'
              % (variant, cs.group(1), nsig, res[variant]['toggles_total']['dense'],
                 res[variant]['toggles_total']['sparse']), flush=True)
    if ok:
        same = res['opiso_on']['checksum'] == res['opiso_off']['checksum']
        if not same:
            ok = False
            print('FAIL: operand isolation changed the arithmetic result')
        cmp = {}
        for ph in ('dense', 'sparse'):
            on, off = res['opiso_on']['toggles'][ph], res['opiso_off']['toggles'][ph]
            groups = sorted(set(on) | set(off))
            cmp[ph] = {g: {'on': on.get(g, 0), 'off': off.get(g, 0),
                           'change_pct': (100.0 * (on.get(g, 0) - off.get(g, 0)) / off[g]) if off.get(g) else None}
                       for g in groups}
            ton, toff = sum(on.values()), sum(off.values())
            cmp[ph]['TOTAL'] = {'on': ton, 'off': toff, 'change_pct': 100.0 * (ton - toff) / toff if toff else None}
        res['comparison'] = cmp
        res['results_identical'] = same
        print('\n' + C.table([(ph, g, v['off'], v['on'], '%+.1f%%' % v['change_pct'] if v['change_pct'] is not None
                               else '-') for ph in cmp for g, v in cmp[ph].items()],
                             ('phase', 'signal group', 'toggles OPISO=0', 'toggles OPISO=1', 'change')))
    res['status'] = C.PASS if ok else C.FAIL
    res['note'] = ('Bit-toggle counts from RTL simulation are a relative dynamic-power proxy only. They ignore '
                   'capacitance, glitches, clock tree and static power. No power in watts is claimed.')
    C.write_json(os.path.join(C.REPORTS, 'power_proxy.json'), res)
    print('\nPOWER PROXY: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
