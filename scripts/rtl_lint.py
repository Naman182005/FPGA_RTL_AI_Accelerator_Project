import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C

sys.path.insert(0, C.TOOLS)
from pyvsim.lexer import preprocess, lex, strip_comments
from pyvsim.parser import Parser

ALLOWED_SYSFN = {'$clog2', '$signed', '$unsigned', '$readmemh', '$readmemb', '$bits'}

def synthesis_mask(lines):
    mask, depth_stack = [], []
    for ln in lines:
        s = ln.strip()
        if s.startswith('`ifndef'):
            depth_stack.append('SYNTHESIS' in s)
        elif s.startswith('`ifdef'):
            depth_stack.append(False)
        elif s.startswith('`else') and depth_stack:
            depth_stack[-1] = False
        elif s.startswith('`endif') and depth_stack:
            depth_stack.pop()
            mask.append(True)
            continue
        mask.append(any(depth_stack))
    return mask

def text_rules(path):
    errs = []
    raw = open(path).read()
    code = strip_comments(raw)
    lines = code.split('\n')
    nonblank = [ln.strip() for ln in lines if ln.strip()]
    name = os.path.basename(path)
    if not nonblank or nonblank[0] != '`default_nettype none':
        errs.append(('L1', name, 1, 'file does not start with `default_nettype none'))
    if not nonblank or nonblank[-1] != '`default_nettype wire':
        errs.append(('L1', name, len(lines), 'file does not end with `default_nettype wire'))
    mask = synthesis_mask(lines)
    for i, ln in enumerate(lines):
        n = i + 1
        if re.search(r'(?<![\w)])#\s*\d', ln):
            errs.append(('L2', name, n, 'delay control in RTL: ' + ln.strip()))
        if re.search(r'\balways_latch\b', ln) or re.search(r'\balways\s*@\s*\(?\s*\*', ln):
            errs.append(('L4', name, n, 'latch/implicit combinational process: ' + ln.strip()))
        m = re.search(r'\balways_ff\s*@\s*\(([^)]*)\)', ln)
        if m and m.group(1).strip() != 'posedge clk':
            errs.append(('L5', name, n, 'always_ff sensitivity "%s" (expected posedge clk)' % m.group(1).strip()))
        if re.search(r'\binitial\b', ln) and not mask[i]:
            block = ' '.join(lines[i:i + 4])
            if '$readmem' not in block:
                errs.append(('L3', name, n, 'initial block outside `ifndef SYNTHESIS'))
        for fn in re.findall(r'\$[a-z_0-9]+', ln):
            if fn not in ALLOWED_SYSFN and not mask[i]:
                errs.append(('L6', name, n, 'simulation-only system task %s outside `ifndef SYNTHESIS' % fn))
    return errs

def lv_names(lv):
    if lv.kind == 'id':
        return {lv.name}
    if lv.kind == 'concat':
        s = set()
        for p in lv.parts:
            s |= lv_names(p)
        return s
    if hasattr(lv, 'base'):
        return lv_names(lv.base)
    return set()

def analyse(stmt):
    if stmt is None:
        return set(), set()
    k = stmt.kind
    if k == 'ba':
        n = lv_names(stmt.lhs)
        return n, set(n)
    if k == 'nba':
        n = lv_names(stmt.lhs)
        return n, set(n)
    if k == 'block':
        some, all_ = set(), set()
        for s in stmt.stmts:
            a, b = analyse(s)
            some |= a
            all_ |= b
        return some, all_
    if k == 'if':
        a1, b1 = analyse(stmt.then)
        a2, b2 = analyse(stmt.els)
        return a1 | a2, (b1 & b2) if stmt.els is not None else set()
    if k == 'case':
        some, alls = set(), []
        for _, body in stmt.items:
            a, b = analyse(body)
            some |= a
            alls.append(b)
        if stmt.default is not None:
            a, b = analyse(stmt.default)
            some |= a
            alls.append(b)
            all_ = set.intersection(*alls) if alls else set()
        else:
            all_ = set()
        return some, all_
    if k in ('for', 'repeat', 'while', 'forever'):
        return analyse(stmt.body)
    return set(), set()

def walk_items(items, out, path=''):
    for it in items:
        k = it.kind
        if k == 'always' and it.sens == '*':
            out.append((path, it))
        elif k == 'genblock':
            walk_items(it.items, out, path)
        elif k == 'genfor':
            walk_items(it.body.items, out, path)
        elif k == 'genif':
            walk_items(it.then.items if it.then.kind == 'genblock' else [it.then], out, path)
            if it.els is not None:
                walk_items(it.els.items if it.els.kind == 'genblock' else [it.els], out, path)

def latch_rules(path):
    errs, nblocks = [], 0
    lines = preprocess(path, {'SYNTHESIS': ''}, [C.RTL_DIR])
    mods = Parser(lex(lines)).parse()
    for mname, m in mods.items():
        blocks = []
        walk_items(m.items, blocks)
        for _, blk in blocks:
            nblocks += 1
            some, all_ = analyse(blk.body)
            latch = sorted(v for v in some - all_)
            if latch:
                line = blk.loc[1] if isinstance(blk.loc, tuple) and len(blk.loc) > 1 else blk.loc
                errs.append(('L7', os.path.basename(path), line,
                             'possible latch in always_comb of %s: %s' % (mname, ', '.join(latch))))
    return errs, nblocks

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--json', default=None)
    a = ap.parse_args(argv)
    all_errs, nblk = [], 0
    files = C.rtl_sources()
    for f in files:
        all_errs += text_rules(f)
        e, n = latch_rules(f)
        all_errs += e
        nblk += n
    for rule, f, ln, msg in all_errs:
        print('ERROR %s %s:%s %s' % (rule, f, ln, msg))
    print('rtl_lint: %d files, %d always_comb blocks analysed for latches, %d errors'
          % (len(files), nblk, len(all_errs)))
    res = {'files': len(files), 'always_comb_blocks': nblk, 'errors': [
        {'rule': r, 'file': f, 'line': str(ln), 'message': m} for r, f, ln, m in all_errs],
        'status': C.PASS if not all_errs else C.FAIL}
    if a.json:
        C.write_json(a.json, res)
    return 0 if not all_errs else 1

if __name__ == '__main__':
    sys.exit(main())
