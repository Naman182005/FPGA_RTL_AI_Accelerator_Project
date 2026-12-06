import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C

FIG = os.path.join(C.ROOT, 'docs', 'figures')
BLUE, ORANGE = '#257de0', '#f47230'
TEXT, TEXT2, GRID = '#191919', '#666666', '#e6e6e6'

def style(ax, title, ylabel):
    ax.set_title(title, loc='left', fontsize=11, color=TEXT, pad=10)
    ax.set_ylabel(ylabel, color=TEXT2, fontsize=9)
    for s in ('top', 'right'):
        ax.spines[s].set_visible(False)
    for s in ('left', 'bottom'):
        ax.spines[s].set_color('#bbbbbb')
    ax.tick_params(colors=TEXT2, labelsize=9)
    ax.yaxis.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)

def bar_labels(ax, bars, fmt):
    for b in bars:
        ax.annotate(fmt % b.get_height(), (b.get_x() + b.get_width() / 2, b.get_height()),
                    ha='center', va='bottom', fontsize=8, color=TEXT2, xytext=(0, 2), textcoords='offset points')

def figures(perf, power, plt):
    os.makedirs(FIG, exist_ok=True)
    made = []
    arr = [r for r in perf['runs'] if r['kind'] == 'array']
    names = [r['array'] for r in arr]
    x = list(range(len(arr)))

    fig, ax = plt.subplots(figsize=(7, 3.8), dpi=150)
    w = 0.38
    b1 = ax.bar([i - w / 2 - 0.01 for i in x], [r['serial']['cycles_per_image'] for r in arr], w,
                color=ORANGE, label='Baseline (serial tiles)')
    b2 = ax.bar([i + w / 2 + 0.01 for i in x], [r['pipelined']['cycles_per_image'] for r in arr], w,
                color=BLUE, label='Optimised (pipelined tiles)')
    bar_labels(ax, b1, '%.0f')
    bar_labels(ax, b2, '%.0f')
    ax.set_xticks(x)
    ax.set_xticklabels(names)
    ax.set_xlabel('systolic array (ROWS x COLS)', color=TEXT2, fontsize=9)
    style(ax, 'Clock cycles per image (64-32-10 MLP, 32-image batch, RTL simulation)', 'cycles / image')
    ax.legend(frameon=False, fontsize=8)
    fig.tight_layout()
    p = os.path.join(FIG, 'perf_cycles_per_image.png')
    fig.savefig(p)
    plt.close(fig)
    made.append(p)

    fig, ax = plt.subplots(figsize=(7, 3.6), dpi=150)
    bb = ax.bar(x, [r['pipelined']['mac_per_cycle'] for r in arr], 0.55, color=BLUE)
    for b, r in zip(bb, arr):
        ax.annotate('%.1f MAC/cyc\n%.1f%% of %d PEs' % (b.get_height(), 100 * r['pipelined']['pe_utilisation'],
                                                         r['pes']),
                    (b.get_x() + b.get_width() / 2, b.get_height()), ha='center', va='bottom', fontsize=7.5,
                    color=TEXT2, xytext=(0, 2), textcoords='offset points')
    ax.set_xticks(x)
    ax.set_xticklabels(names)
    ax.set_ylim(0, max(r['pipelined']['mac_per_cycle'] for r in arr) * 1.25)
    ax.set_xlabel('systolic array (ROWS x COLS)', color=TEXT2, fontsize=9)
    style(ax, 'Useful MACs per clock cycle (pipelined mode, measured)', 'MAC / cycle')
    fig.tight_layout()
    p = os.path.join(FIG, 'perf_mac_per_cycle.png')
    fig.savefig(p)
    plt.close(fig)
    made.append(p)

    if power.get('comparison'):
        cmp = power['comparison']
        groups = ['mult_operands', 'pe_pipeline_regs', 'accumulator']
        labels = ['multiplier\noperands', 'PE pipeline\nregisters', 'accumulators']
        fig, axs = plt.subplots(1, 2, figsize=(8, 3.6), dpi=150, sharey=True)
        for ax, ph in zip(axs, ('dense', 'sparse')):
            xs = list(range(len(groups)))
            b1 = ax.bar([i - 0.2 for i in xs], [cmp[ph][g]['off'] / 1e3 for g in groups], 0.38, color=ORANGE,
                        label='OPERAND_ISOLATION=0')
            b2 = ax.bar([i + 0.2 for i in xs], [cmp[ph][g]['on'] / 1e3 for g in groups], 0.38, color=BLUE,
                        label='OPERAND_ISOLATION=1')
            bar_labels(ax, b1, '%.0f')
            bar_labels(ax, b2, '%.0f')
            ax.set_xticks(xs)
            ax.set_xticklabels(labels, fontsize=8)
            style(ax, '%s phase (%s)' % (ph, 'tile every 16 cyc' if ph == 'dense' else '50% bubbles'),
                  'bit toggles (thousands)' if ph == 'dense' else '')
        h, lb = axs[0].get_legend_handles_labels()
        fig.legend(h, lb, frameon=False, fontsize=8, loc='upper right', ncol=2, bbox_to_anchor=(0.99, 0.93))
        fig.suptitle('Switching activity in the 4x4 array (RTL toggle count, power proxy - not watts)',
                     x=0.02, ha='left', fontsize=10, color=TEXT)
        fig.tight_layout(rect=(0, 0, 1, 0.86))
        p = os.path.join(FIG, 'power_toggle_activity.png')
        fig.savefig(p)
        plt.close(fig)
        made.append(p)

    bat = sorted([r for r in perf['runs'] if r['kind'] == 'batch'], key=lambda r: r['images'])
    if bat:
        fig, ax = plt.subplots(figsize=(6, 3.4), dpi=150)
        bb = ax.bar([str(r['images']) for r in bat], [r['pipelined']['pe_utilisation'] * 100 for r in bat], 0.5,
                    color=BLUE)
        bar_labels(ax, bb, '%.1f%%')
        ax.set_ylim(0, 110)
        ax.set_xlabel('images per run (batch size)', color=TEXT2, fontsize=9)
        style(ax, 'PE utilisation vs batch size (4x4 array, measured)', 'PE utilisation (%)')
        fig.tight_layout()
        p = os.path.join(FIG, 'perf_utilisation_vs_batch.png')
        fig.savefig(p)
        plt.close(fig)
        made.append(p)
    return made

def waveform(plt):
    vcd = os.path.join(C.BUILD, 'power', 'opiso_on', 'activity.vcd')
    if not os.path.exists(vcd):
        return None
    want = {'tb_activity.clk': 'clk', 'tb_activity.rst': 'rst', 'tb_activity.in_valid': 'in_valid',
            'tb_activity.in_first': 'in_first', 'tb_activity.in_last': 'in_last', 'tb_activity.a_in': 'a_in[31:0]',
            'tb_activity.row_valid': 'row_valid[3:0]', 'tb_activity.pe_valid': 'pe_valid[15:0]',
            'tb_activity.busy': 'busy'}
    ids, scope, ch = {}, [], {}
    t, T0, T1 = 0, 20, 520
    with open(vcd) as f:
        hdr = True
        for line in f:
            line = line.strip()
            if not line:
                continue
            if hdr:
                tok = line.split()
                if tok[0] == '$scope':
                    scope.append(tok[2])
                elif tok[0] == '$upscope':
                    scope.pop()
                elif tok[0] == '$var':
                    full = '.'.join(scope + [tok[4]])
                    if full in want:
                        ids[tok[3]] = (want[full], int(tok[2]))
                elif tok[0] == '$enddefinitions':
                    hdr = False
                continue
            if line[0] == '#':
                t = int(line[1:])
                if t > T1:
                    break
                continue
            if line[0] in 'bB':
                v, code = line[1:].split()
            else:
                v, code = line[0], line[1:]
            if code in ids:
                ch.setdefault(ids[code][0], []).append((t, v))
    order = list(want.values())
    fig, ax = plt.subplots(figsize=(10, 4.2), dpi=150)
    for i, name in enumerate(order):
        y0 = (len(order) - 1 - i) * 1.5
        ev = ch.get(name, [])
        width = [w for c, (n, w) in ids.items() if n == name]
        width = width[0] if width else 1
        pts = []
        val = None
        for tt, v in ev:
            if tt <= T0:
                val = v
        seg = [(T0, val)] + [(tt, v) for tt, v in ev if T0 < tt <= T1] + [(T1, None)]
        for (ta, va), (tb, _) in zip(seg[:-1], seg[1:]):
            if va is None:
                continue
            if width == 1:
                y = y0 + (0.8 if va == '1' else 0)
                ax.plot([ta, tb], [y, y], color=BLUE, lw=1.2)
                pts.append((ta, y))
            else:
                ax.fill_between([ta + 1, tb - 1], y0, y0 + 0.8, color='#cce3fd', lw=0)
                ax.plot([ta + 1, tb - 1], [y0, y0], color=BLUE, lw=1)
                ax.plot([ta + 1, tb - 1], [y0 + 0.8, y0 + 0.8], color=BLUE, lw=1)
                if tb - ta >= 30 and set(va) <= set('01'):
                    ax.text((ta + tb) / 2, y0 + 0.4, '%X' % int(va, 2), ha='center', va='center', fontsize=6,
                            color=TEXT)
        for (ta, ya), (tb, yb) in zip(pts[:-1], pts[1:]):
            ax.plot([tb, tb], [ya, yb], color=BLUE, lw=1.2)
        ax.text(T0 - 6, y0 + 0.4, name, ha='right', va='center', fontsize=8, color=TEXT)
    ax.set_xlim(T0 - 70, T1)
    ax.set_yticks([])
    for s in ('top', 'right', 'left'):
        ax.spines[s].set_visible(False)
    ax.set_xlabel('simulation time (ns, 10 ns clock)', fontsize=8, color=TEXT2)
    ax.tick_params(colors=TEXT2, labelsize=8)
    ax.set_title('Systolic array streaming (tb_activity, pyvsim VCD): tiles of K=16 beats, results after skew '
                 'and drain', loc='left', fontsize=10, color=TEXT)
    fig.tight_layout()
    p = os.path.join(FIG, 'waveform_systolic_array.png')
    fig.savefig(p)
    plt.close(fig)
    return p

def status_of(d):
    return d.get('status', '-') if d else 'NOT RUN'

def summary(R):
    L = ['# Results summary', '',
         'Generated by `scripts/generate_reports.py` from the JSON files in `reports/`. '
         'Simulator: project simulator `tools/pyvsim` (Icarus/Verilator not installed in the build environment).',
         '']
    env = R.get('environment')
    if env:
        L += ['## Environment', '', 'Host: %s, Python %s, %s' % (env['host']['platform'], env['host']['python'],
                                                               env['host']['time']), '',
              C.md_table([(c['tool'], c['version'], c['status']) for c in env['checks']],
                         ('tool', 'version', 'status')), '']
    stages = [('Environment / structure', 'environment'), ('RTL lint + compile', 'compile'),
              ('Unit tests', 'unit_tests'), ('Unit tests, random initial state', 'unit_tests_random_init'),
              ('Integration tests', 'integration_tests'),
              ('Integration tests, random initial state', 'integration_tests_random_init'),
              ('Mutation tests', 'mutation_tests'), ('End-to-end inference', 'inference'),
              ('Performance sweep', 'performance'), ('Power proxy', 'power_proxy'), ('Synthesis step', 'synthesis')]
    L += ['## Stage status', '', C.md_table([(n, status_of(R.get(k))) for n, k in stages], ('stage', 'status')), '']
    u = R.get('unit_tests')
    if u:
        L += ['## Unit tests', '', C.md_table([(r['name'], r['status'], r['detail'].replace('TEST_RESULT: ', ''),
                                                r['covers']) for r in u['results']],
                                              ('testbench', 'status', 'result', 'covers')), '']
    it = R.get('integration_tests')
    if it:
        rows = []
        for r in it['results']:
            nv = sum(c[1] for c in r['checks'])
            nm = sum(c[2] for c in r['checks'])
            pipe = [a for a in r['accuracy'] if a[0] == 'pipelined']
            rows.append((r['name'], r['status'], '%dx%d' % (r['rows'], r['cols']), r['n_batch'], nv, nm,
                         '%d/%d' % (pipe[0][1], pipe[0][2]) if pipe else '-', r['model_correct_in_batch']))
        L += ['## Integration tests', '', C.md_table(rows, ('run', 'status', 'array', 'images', 'values compared',
                                                            'mismatches', 'RTL correct', 'Python INT8 correct')), '']
    mu = R.get('mutation_tests')
    if mu:
        L += ['## Mutation tests (%d / %d injected bugs detected)' % (mu['killed'], mu['total']), '',
              C.md_table([(m['id'], m['file'], m['bug'], m['testbench'], 'killed' if m.get('killed') else 'SURVIVED')
                          for m in mu['mutants']], ('id', 'file', 'injected bug', 'testbench', 'outcome')), '']
    inf = R.get('inference')
    if inf:
        L += ['## End-to-end inference (%s)' % inf['dataset'], '',
              '- array: %s, images: %d (distinct %d)' % (inf['array'], inf['images'], inf['distinct_images']),
              '- RTL accuracy: **%d / %d = %.2f %%**' % (inf['rtl_correct'], inf['images'], 100 * inf['rtl_accuracy']),
              '- Python INT8 fixed-point model: %d / %d (full-test accuracy %.2f %%)'
              % (inf['python_int8_correct'], inf['images'], 100 * inf['python_int8_accuracy_full_test']),
              '- Python float32 model: %.2f %%' % (100 * inf['python_float_accuracy_full_test']),
              '- bit-exact comparison: %d output values, **%d mismatches**' % (inf['values_compared'],
                                                                              inf['mismatches']),
              '- measured cycles (both layers, pipelined): %d total, %.1f per image'
              % (inf['cycles_total_pipelined'], inf['cycles_per_image']), '']
    pf = R.get('performance')
    if pf:
        rows = []
        for r in pf['runs']:
            p, s = r['pipelined'], r['serial']
            rows.append((r['array'], r['images'], s['cycles'], p['cycles'], '%.2fx' % r['speedup_pipelined_vs_serial'],
                         '%.1f' % p['cycles_per_image'], '%.2f' % p['mac_per_cycle'],
                         '%.1f %%' % (100 * p['pe_utilisation']), '%.0f' % p['projected_images_per_s'],
                         '%.2f' % p['projected_gops']))
        L += ['## Performance (measured cycles; per-second columns projected at an ASSUMED %.0f MHz)'
              % pf['assumed_clock_mhz_for_projection'], '',
              C.md_table(rows, ('array', 'images', 'baseline cycles', 'optimised cycles', 'speed-up', 'cycles/img',
                                'MAC/cycle', 'PE util.', 'img/s @assumed f', 'GOPS @assumed f')), '']
    pw = R.get('power_proxy')
    if pw and pw.get('comparison'):
        rows = [(ph, g, v['off'], v['on'], '%+.1f %%' % v['change_pct'] if v['change_pct'] is not None else '-')
                for ph in pw['comparison'] for g, v in pw['comparison'][ph].items()]
        L += ['## Switching activity (power proxy, not watts)', '',
              'Results identical with/without operand isolation: %s (checksum %s)'
              % (pw['results_identical'], pw['opiso_on']['checksum']), '',
              C.md_table(rows, ('phase', 'group', 'toggles OPISO=0', 'toggles OPISO=1', 'change')), '']
    sy = R.get('synthesis')
    if sy:
        L += ['## Synthesis', '', '- Yosys: %s' % sy['yosys']['status'], '- Vivado: %s' % sy['vivado']['status'],
              '- Quartus: %s' % sy['quartus']['status'], '',
              'Pre-synthesis RTL inventory (pyvsim elaboration; NOT synthesis output):', '',
              C.md_table([(x['array'], x['register_bits'], x['ram_bits'], x['int8_multipliers'], x['multipliers_total'],
                           x['xilinx7_estimate']['DSP48E1'], x['xilinx7_estimate']['BRAM36_equivalent'])
                          for x in sy['rtl_inventory'] if x['status'] == C.PASS],
                         ('array', 'register bits', 'RAM bits', 'INT8 mults', 'all mults', 'DSP48E1 (analytic est.)',
                          'BRAM36 eq. (analytic est.)')), '']
    return '\n'.join(L) + '\n'

def main():
    R = {k: C.read_json(os.path.join(C.REPORTS, k + '.json')) for k in
         ('environment', 'compile', 'unit_tests', 'unit_tests_random_init', 'integration_tests',
          'integration_tests_random_init', 'mutation_tests', 'inference', 'performance',
          'power_proxy', 'synthesis')}
    C.banner('REPORT GENERATION')
    ok = True
    try:
        import matplotlib
        matplotlib.use('Agg')
        import matplotlib.pyplot as plt
    except ImportError:
        print('matplotlib not installed - figures cannot be generated')
        plt = None
        ok = False
    if plt and R['performance'] and R['power_proxy']:
        for p in figures(R['performance'], R['power_proxy'], plt):
            print('figure  %s' % C.rel(p))
        w = waveform(plt)
        if w:
            print('figure  %s' % C.rel(w))
    elif plt:
        print('performance/power results missing - run run_performance.py and run_power_proxy.py first')
        ok = False
    out = os.path.join(C.REPORTS, 'RESULTS_SUMMARY.md')
    with open(out, 'w') as f:
        f.write(summary(R))
    print('report  %s' % C.rel(out))
    print('\nREPORTS: %s' % (C.PASS if ok else C.FAIL))
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
