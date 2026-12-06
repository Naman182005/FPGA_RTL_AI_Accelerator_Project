from .lexer import VError, Num
from .parser import N

def mask(w):
    return (1 << w) - 1

class Sig:
    __slots__ = ('id', 'name', 'width', 'signed', 'msb', 'lsb', 'arr', 'is_var', 'sig', 'internal')

    def __init__(self, id, name, width, signed, msb, lsb, arr=None, is_var=True):
        self.id, self.name, self.width, self.signed = id, name, width, signed
        self.msb, self.lsb, self.arr, self.is_var = msb, lsb, arr, is_var
        self.sig = self
        self.internal = False

class View:
    __slots__ = ('id', 'name', 'width', 'signed', 'msb', 'lsb', 'arr', 'is_var', 'sig', 'internal')

    def __init__(self, sig, signed, msb, lsb):
        self.sig = sig
        self.id, self.name, self.width, self.arr, self.is_var = sig.id, sig.name, sig.width, sig.arr, sig.is_var
        self.signed, self.msb, self.lsb = signed, msb, lsb
        self.internal = False

class Const:
    __slots__ = ('value', 'width', 'signed')

    def __init__(self, value, width, signed):
        self.value, self.width, self.signed = value, width, signed

class Scope:
    def __init__(self, name, parent=None, module=None):
        self.name = name
        self.parent = parent
        self.syms = {}
        self.module = module if module is not None else (parent.module if parent else None)

    def lookup(self, name, loc=None):
        s = self
        while s is not None:
            if name in s.syms:
                return s.syms[name]
            s = s.parent
        where = '%s:%s: ' % loc if loc else ''
        raise VError('%sunknown identifier %r in scope %s' % (where, name, self.name))

    def declare(self, name, obj, loc=None):
        if name in self.syms:
            where = '%s:%s: ' % loc if loc else ''
            raise VError('%sredeclaration of %r in %s' % (where, name, self.name))
        self.syms[name] = obj

class Proc:
    __slots__ = ('kind', 'name', 'fn', 'gen', 'queued', 'reads', 'edges', 'scope', 'done', 'src')

    def __init__(self, kind, name):
        self.kind, self.name = kind, name
        self.fn = self.gen = None
        self.queued = False
        self.reads = set()
        self.edges = []
        self.done = False
        self.src = ''

class TaskInfo:
    def __init__(self, kind, name, node, scope):
        self.kind, self.name, self.node, self.scope = kind, name, node, scope
        self.pyname = None
        self.args = []
        self.ret = None
        self.timing = False
        self.reads = set()
        self.compiled = False
        self.internal_ids = set()

TIMING_KINDS = ('delay', 'event', 'wait')

class Elaborator:
    def __init__(self, modules):
        self.modules = modules
        self.sigs = []
        self.procs = []
        self.inits = []
        self.memfiles = []
        self.code = []
        self.uid = 0
        self.tasks = []
        self.stats = {'mults': [], 'adders': 0, 'ff_sigs': {}, 'mem_sigs': {}, 'instances': {}}

    def new_sig(self, name, width, signed, msb, lsb, arr=None, is_var=True):
        s = Sig(len(self.sigs), name, width, signed, msb, lsb, arr, is_var)
        self.sigs.append(s)
        return s

    def fresh(self, base='t'):
        self.uid += 1
        return '_%s%d' % (base, self.uid)

    def ceval(self, e, scope):
        k = e.kind
        if k == 'num':
            n = e.num
            if n.fill is not None:
                return -1 if n.fill == '1' else 0
            if n.width is not None and n.signed and n.value >> (n.width - 1):
                return n.value - (1 << n.width)
            return n.value
        if k == 'str':
            return e.s
        if k == 'id':
            o = scope.lookup(e.name, e.loc)
            if isinstance(o, Const):
                return o.value
            raise VError('%s:%s: %r is not a constant' % (e.loc[0], e.loc[1], e.name))
        if k == 'unop':
            a = self.ceval(e.a, scope)
            return {'-': lambda: -a, '+': lambda: a, '!': lambda: int(not a), '~': lambda: ~a}.get(e.op, lambda: self._cerr(e))()
        if k == 'binop':
            a, b = self.ceval(e.a, scope), self.ceval(e.b, scope)
            op = e.op
            if op == '+': return a + b
            if op == '-': return a - b
            if op == '*': return a * b
            if op == '/': return int(a / b) if b else 0
            if op == '%': return (abs(a) % abs(b)) * (1 if a >= 0 else -1) if b else 0
            if op == '**': return a ** b
            if op in ('<<', '<<<'): return a << b
            if op in ('>>', '>>>'): return a >> b
            if op in ('==', '==='): return int(a == b)
            if op in ('!=', '!=='): return int(a != b)
            if op == '<': return int(a < b)
            if op == '<=': return int(a <= b)
            if op == '>': return int(a > b)
            if op == '>=': return int(a >= b)
            if op == '&&': return int(bool(a) and bool(b))
            if op == '||': return int(bool(a) or bool(b))
            if op == '&': return a & b
            if op == '|': return a | b
            if op == '^': return a ^ b
            self._cerr(e)
        if k == 'cond':
            return self.ceval(e.a, scope) if self.ceval(e.c, scope) else self.ceval(e.b, scope)
        if k in ('concat', 'repl'):
            parts = e.parts
            v, _ = self._cconcat(parts, scope)
            if k == 'repl':
                n = self.ceval(e.count, scope)
                _, w = self._cconcat(parts, scope)
                out = 0
                for _ in range(n):
                    out = (out << w) | v
                return out
            return v
        if k == 'sysfunc':
            if e.name == '$clog2':
                v = self.ceval(e.args[0], scope)
                return 0 if v <= 1 else (v - 1).bit_length()
            if e.name in ('$signed', '$unsigned'):
                return self.ceval(e.args[0], scope)
        self._cerr(e)

    def _cwidth(self, e, scope):
        k = e.kind
        if k == 'num' and e.num.width is not None and e.num.fill is None:
            return e.num.width
        if k == 'id':
            o = scope.lookup(e.name, e.loc)
            if isinstance(o, Const):
                return o.width
        if k == 'repl':
            return self.ceval(e.count, scope) * self._cconcat(e.parts, scope)[1]
        if k == 'concat':
            return self._cconcat(e.parts, scope)[1]
        raise VError('%s:%s: unsized operand in constant concatenation' % (e.loc[0], e.loc[1]))

    def _cconcat(self, parts, scope):
        v, tw = 0, 0
        for p in parts:
            w = self._cwidth(p, scope)
            v = (v << w) | (self.ceval(p, scope) & mask(w))
            tw += w
        return v, tw

    def _cerr(self, e):
        raise VError('%s:%s: expression is not a supported constant (%s)' % (e.loc[0], e.loc[1], e.kind))

    def const_info(self, e, scope):
        v = self.ceval(e, scope)
        if isinstance(v, str):
            return Const(v, 8 * max(1, len(v)), False)
        if e.kind == 'num' and e.num.width is not None and e.num.fill is None:
            return Const(v, e.num.width, e.num.signed)
        if e.kind in ('concat', 'repl'):
            return Const(v, self._cwidth(e, scope), False)
        w = 32 if -(1 << 31) <= v < (1 << 31) else v.bit_length() + 1
        return Const(v, w, True)

    def range_of(self, rng, scope, default_w=1):
        if rng is None:
            return default_w - 1, 0
        if rng[0] == 'size':
            raise VError('packed [N] ranges are not supported')
        return self.ceval(rng[0], scope), self.ceval(rng[1], scope)

    def elaborate_top(self, topname):
        if topname not in self.modules:
            raise VError('top module %r not found' % topname)
        self.top_scope = self.instantiate(self.modules[topname], topname, [], None)

    def instantiate(self, mod, path, overrides, parent_scope):
        scope = Scope(path, None, module=mod.name)
        self.stats['instances'][mod.name] = self.stats['instances'].get(mod.name, 0) + 1
        named = {n: v for n, v in overrides if n is not None}
        positional = [v for n, v in overrides if n is None]
        for idx, p in enumerate(mod.params):
            if p.name in named:
                ov = named.pop(p.name)
                c = ov
            elif idx < len(positional):
                c = positional[idx]
            else:
                c = None
            if c is not None:
                self.declare_param(scope, p, override=c)
            else:
                self.declare_param(scope, p)
        if named:
            raise VError('module %s has no parameter(s) %s' % (mod.name, ', '.join(named)))
        ports = {}
        for p in mod.ports:
            msb, lsb = self.range_of(p.rng, scope)
            s = self.new_sig(path + '.' + p.name, abs(msb - lsb) + 1, p.signed, max(msb, lsb), min(msb, lsb),
                             is_var=p.ntype in ('logic', 'reg', 'bit'))
            scope.declare(p.name, s)
            ports[p.name] = (p, s)
        scope.ports = ports
        deferred = []
        self.walk_items(mod.items, scope, deferred)
        self.compile_deferred(deferred)
        return scope

    def declare_param(self, scope, p, override=None):
        if override is not None:
            c = override
        else:
            c = self.const_info(p.value, scope)
        v = c.value
        if p.rng is not None and not isinstance(v, str):
            msb, lsb = self.range_of(p.rng, scope)
            w = abs(msb - lsb) + 1
            vv = v & mask(w)
            if p.signed and vv >> (w - 1):
                vv -= 1 << w
            c = Const(vv, w, p.signed)
        elif p.ptype in ('int', 'integer') and not isinstance(v, str):
            vv = v & mask(32)
            if vv >> 31:
                vv -= 1 << 32
            c = Const(vv, 32, True)
        scope.declare(p.name, c, p.loc)

    def walk_items(self, items, scope, deferred):
        for it in items:
            k = it.kind
            if k == 'param':
                if it.pkind == 'parameter' and False:
                    pass
                self.declare_param(scope, it)
            elif k == 'decl':
                self.declare_signal(it, scope, deferred)
            elif k in ('assign', 'always', 'initial'):
                deferred.append((it, scope))
            elif k == 'inst':
                deferred.append((it, scope))
            elif k in ('task', 'function'):
                ti = TaskInfo(k, it.name, it, scope)
                scope.declare(it.name, ti, it.loc)
                self.prepare_task(ti)
            elif k == 'genblock':
                if it.label:
                    sub = Scope(scope.name + '.' + it.label, scope)
                    scope.declare(it.label, sub)
                else:
                    sub = scope
                self.walk_items(it.items, sub, deferred)
            elif k == 'genfor':
                v = self.ceval(it.init, scope)
                label = it.body.label or 'genblk'
                count = 0
                while True:
                    tmp = Scope(scope.name + '._g', scope)
                    tmp.syms[it.var] = Const(v, 32, True)
                    if not self.ceval(it.cond, tmp):
                        break
                    sub = Scope('%s.%s[%d]' % (scope.name, label, v), scope)
                    sub.syms[it.var] = Const(v, 32, True)
                    self.walk_items(it.body.items, sub, deferred)
                    v = self.ceval(it.step, tmp)
                    count += 1
                    if count > 100000:
                        raise VError('generate loop does not terminate')
            elif k == 'genif':
                if self.ceval(it.cond, scope):
                    self.walk_items([it.then], scope, deferred)
                elif it.els is not None:
                    self.walk_items([it.els], scope, deferred)
            else:
                raise VError('unsupported module item %s' % k)

    def declare_signal(self, d, scope, deferred=None, prefix=None):
        if d.dtype == 'genvar':
            return None
        if d.width is not None:
            msb, lsb = d.width - 1, 0
        else:
            msb, lsb = self.range_of(d.rng, scope)
        arr = None
        if d.dims:
            if len(d.dims) > 1:
                raise VError('%s:%s: multi-dimensional unpacked arrays are not supported' % d.loc)
            r = d.dims[0]
            if r[0] == 'size':
                n = self.ceval(r[1], scope)
                arr = (0, n - 1)
            else:
                a, b = self.ceval(r[0], scope), self.ceval(r[1], scope)
                arr = (min(a, b), max(a, b))
        name = (prefix or scope.name) + '.' + d.name
        s = self.new_sig(name, abs(msb - lsb) + 1, d.signed, max(msb, lsb), min(msb, lsb), arr,
                         is_var=d.dtype != 'wire')
        scope.declare(d.name, s, d.loc)
        if d.init is not None:
            if d.dtype == 'wire' and deferred is not None:
                deferred.append((N('assign', d.loc, lhs=N('id', d.loc, name=d.name), rhs=d.init), scope))
            else:
                v = self.ceval(d.init, scope)
                self.inits.append((s, v & mask(s.width)))
        return s

    def compile_deferred(self, deferred):
        for it, scope in deferred:
            if it.kind == 'inst':
                self.elab_instance(it, scope)
            elif it.kind == 'assign':
                self.compile_assign(it, scope)
            elif it.kind == 'always':
                self.compile_always(it, scope)
            elif it.kind == 'initial':
                self.compile_initial(it, scope)

    def elab_instance(self, it, scope):
        if it.mod not in self.modules:
            raise VError('%s:%s: unknown module %r' % (it.loc[0], it.loc[1], it.mod))
        mod = self.modules[it.mod]
        overrides = [(n, self.const_info(v, scope)) for n, v in it.params]
        path = scope.name + '.' + it.name
        child = self.instantiate_with_ports(mod, path, overrides, it, scope)
        scope.declare(it.name, child, it.loc)

    def instantiate_with_ports(self, mod, path, overrides, it, pscope):
        cscope = Scope(path, None, module=mod.name)
        self.stats['instances'][mod.name] = self.stats['instances'].get(mod.name, 0) + 1
        named = {n: v for n, v in overrides if n is not None}
        positional = [v for n, v in overrides if n is None]
        for idx, p in enumerate(mod.params):
            if p.name in named:
                self.declare_param(cscope, p, override=named.pop(p.name))
            elif idx < len(positional):
                self.declare_param(cscope, p, override=positional[idx])
            else:
                self.declare_param(cscope, p)
        if named:
            raise VError('%s:%s: module %s has no parameter(s) %s' % (it.loc[0], it.loc[1], mod.name, ', '.join(named)))
        conns = {}
        portnames = [p.name for p in mod.ports]
        for i, (pn, pv) in enumerate(it.conns):
            if pn is None:
                if i >= len(portnames):
                    raise VError('%s:%s: too many port connections' % it.loc)
                pn = portnames[i]
            if pn not in portnames:
                raise VError('%s:%s: module %s has no port %r' % (it.loc[0], it.loc[1], mod.name, pn))
            conns[pn] = pv
        ports = {}
        pending = []
        for p in mod.ports:
            msb, lsb = self.range_of(p.rng, cscope)
            w = abs(msb - lsb) + 1
            pv = conns.get(p.name)
            alias = None
            if pv is not None and pv.kind == 'id':
                o = pscope.lookup(pv.name, pv.loc)
                if isinstance(o, (Sig, View)) and o.arr is None and o.width == w:
                    alias = View(o.sig, p.signed, max(msb, lsb), min(msb, lsb))
            if alias is not None:
                cscope.declare(p.name, alias)
                ports[p.name] = (p, alias)
            else:
                s = self.new_sig(path + '.' + p.name, w, p.signed, max(msb, lsb), min(msb, lsb),
                                 is_var=p.ntype in ('logic', 'reg', 'bit'))
                cscope.declare(p.name, s)
                ports[p.name] = (p, s)
                if pv is not None:
                    pending.append((p, s, pv))
        cscope.ports = ports
        deferred = []
        self.walk_items(mod.items, cscope, deferred)
        self.compile_deferred(deferred)
        for p, s, pv in pending:
            ref = N('sigref', pv.loc, sig=s)
            if p.dir == 'input':
                self.compile_assign(N('assign', pv.loc, lhs=ref, rhs=pv, xscope=(cscope, pscope)), pscope, port=True)
            else:
                self.compile_assign(N('assign', pv.loc, lhs=pv, rhs=ref), pscope, port=True)
        return cscope

    def prepare_task(self, ti):
        node = ti.node
        tscope = Scope(ti.scope.name + '.' + node.name, ti.scope)
        ti.tscope = tscope
        for a in node.args:
            s = self.declare_signal(a, tscope)
            s.internal = True
            ti.args.append((a.argdir, s))
            ti.internal_ids.add(s.id)
        if node.kind == 'function':
            msb, lsb = self.range_of(node.rrng, ti.scope)
            r = self.new_sig(tscope.name + '.' + node.name, abs(msb - lsb) + 1, node.rsigned, max(msb, lsb), min(msb, lsb))
            r.internal = True
            tscope.syms[node.name] = r
            ti.ret = r
            ti.internal_ids.add(r.id)
        for d in node.decls:
            s = self.declare_signal(d, tscope)
            ti.internal_ids.add(s.id)
        ti.pyname = self.fresh('T' if node.kind == 'task' else 'F')
        ti.timing = self.has_timing(node.body, tscope)
        self.tasks.append(ti)

    def has_timing(self, st, scope):
        if st is None:
            return False
        k = st.kind
        if k in TIMING_KINDS:
            return True
        if k == 'taskcall':
            try:
                o = scope.lookup(st.name)
            except VError:
                return False
            return isinstance(o, TaskInfo) and o.timing
        for attr in ('stmts',):
            if hasattr(st, attr):
                return any(self.has_timing(s, scope) for s in getattr(st, attr))
        res = False
        for attr in ('then', 'els', 'body', 'default'):
            if getattr(st, attr, None) is not None and isinstance(getattr(st, attr), N):
                res = res or self.has_timing(getattr(st, attr), scope)
        if k == 'case':
            res = res or any(self.has_timing(s, scope) for _, s in st.items)
        return res

    def compile_task(self, ti):
        if ti.compiled:
            return
        ti.compiled = True
        ctx = Ctx(self, ti.tscope, gen=ti.timing, name=ti.pyname, in_func=(ti.kind == 'function'), task=ti)
        lines = []
        ctx.stmt(ti.node.body, ti.tscope, lines, 1)
        if ti.kind == 'function':
            lines.append('    return V[%d]' % ti.ret.id)
        if not lines:
            lines = ['    pass']
        if ti.timing:
            lines.append('    if False: yield None')
        src = 'def %s():\n' % ti.pyname + '\n'.join(lines)
        self.code.append(src)
        ti.reads = {r for r in ctx.reads if r not in ti.internal_ids}

    def add_proc(self, kind, scope, body_lines, ctx, edges=None, is_gen=False):
        p = Proc(kind, scope.name)
        pname = self.fresh('p')
        if kind == 'comb':
            p.reads = set(ctx.reads)
        p.edges = edges or []
        src = 'def %s():\n' % pname + '\n'.join(body_lines or ['    pass'])
        if is_gen:
            src += '\n    if False: yield None'
        self.code.append(src)
        p.src = pname
        p.gen = is_gen
        self.procs.append(p)
        return p

    def compile_assign(self, it, scope, port=False):
        ctx = Ctx(self, scope, gen=False, name='assign')
        lines = []
        if getattr(it, 'xscope', None):
            cscope, pscope = it.xscope
            ctx.assign(it.lhs, it.rhs, pscope, lines, 1, nb=False, lscope=cscope)
        else:
            ctx.assign(it.lhs, it.rhs, scope, lines, 1, nb=False)
        self.add_proc('comb', scope, lines, ctx)

    def compile_always(self, it, scope):
        sens = it.sens
        body = it.body
        if sens == '*' or (isinstance(sens, list) and all(k == 'any' for k, _ in sens)):
            if self.has_timing(body, scope):
                raise VError('%s:%s: timing control inside combinational always' % it.loc)
            ctx = Ctx(self, scope, gen=False, name='comb')
            lines = []
            ctx.stmt(body, scope, lines, 1)
            self.add_proc('comb', scope, lines, ctx)
            return
        if sens is None:
            ctx = Ctx(self, scope, gen=True, name='always')
            lines = ['    while True:']
            ctx.stmt(body, scope, lines, 2)
            self.add_proc('gen', scope, lines, ctx, is_gen=True)
            return
        edges = []
        for kind, e in sens:
            if e.kind != 'id':
                raise VError('%s:%s: edge on non-identifier' % it.loc)
            o = scope.lookup(e.name, e.loc)
            edges.append((o.id, {'posedge': 'pos', 'negedge': 'neg', 'any': 'any'}[kind]))
        if self.has_timing(body, scope):
            ctx = Ctx(self, scope, gen=True, name='always')
            lines = ['    while True:', '        yield (\'e\', %r)' % (tuple(edges),)]
            ctx.stmt(body, scope, lines, 2)
            self.add_proc('gen', scope, lines, ctx, is_gen=True)
            return
        ctx = Ctx(self, scope, gen=False, name='ff')
        ctx.collect_ff = True
        lines = []
        ctx.stmt(body, scope, lines, 1)
        self.add_proc('edge', scope, lines, ctx, edges=edges)

    def compile_initial(self, it, scope):
        ctx = Ctx(self, scope, gen=True, name='initial')
        lines = []
        ctx.stmt(it.body, scope, lines, 1)
        self.add_proc('gen', scope, lines, ctx, is_gen=True)

def _litcode(v):
    return str(v)

class Ctx:
    def __init__(self, el, scope, gen, name, in_func=False, task=None):
        self.el = el
        self.scope = scope
        self.gen = gen
        self.name = name
        self.reads = set()
        self.in_func = in_func
        self.task = task
        self.collect_ff = False
        self.blk = 0

    def err(self, e, msg):
        loc = e.loc or ('?', 0)
        raise VError('%s:%s: %s' % (loc[0], loc[1], msg))

    def sym(self, e, scope):
        if e.kind == 'sigref':
            return e.sig
        return scope.lookup(e.name, e.loc)

    def info(self, e, scope):
        k = e.kind
        if k == 'num':
            n = e.num
            if n.fill is not None:
                return 1, False
            if n.width is None:
                return 32, True
            return n.width, n.signed
        if k in ('id', 'sigref'):
            o = self.sym(e, scope)
            if isinstance(o, Const):
                if isinstance(o.value, str):
                    return 8 * max(1, len(o.value)), False
                return o.width, o.signed
            if isinstance(o, (Sig, View)):
                if o.arr is not None:
                    self.err(e, 'array %r used without index' % e.name)
                return o.width, o.signed
            self.err(e, '%r is not a value' % getattr(e, 'name', '?'))
        if k == 'str':
            return 8 * max(1, len(e.s)), False
        if k == 'binop':
            op = e.op
            if op in ('==', '!=', '===', '!==', '<', '<=', '>', '>=', '&&', '||'):
                return 1, False
            wa, sa = self.info(e.a, scope)
            if op in ('<<', '>>', '<<<', '>>>', '**'):
                return wa, sa
            wb, sb = self.info(e.b, scope)
            return max(wa, wb), sa and sb
        if k == 'unop':
            if e.op in ('-', '+', '~'):
                return self.info(e.a, scope)
            return 1, False
        if k == 'cond':
            wa, sa = self.info(e.a, scope)
            wb, sb = self.info(e.b, scope)
            return max(wa, wb), sa and sb
        if k == 'concat':
            return sum(self.info(p, scope)[0] for p in e.parts), False
        if k == 'repl':
            n = self.el.ceval(e.count, scope)
            return n * sum(self.info(p, scope)[0] for p in e.parts), False
        if k == 'index':
            b = e.base
            if b.kind in ('id', 'sigref'):
                o = self.sym(b, scope)
                if isinstance(o, (Sig, View)) and o.arr is not None:
                    return o.width, o.signed
            return 1, False
        if k == 'part':
            m = self.el.ceval(e.msb, scope)
            l = self.el.ceval(e.lsb, scope)
            return abs(m - l) + 1, False
        if k == 'ipart':
            return self.el.ceval(e.width, scope), False
        if k == 'sysfunc':
            n = e.name
            if n in ('$signed', '$unsigned'):
                w, _ = self.info(e.args[0], scope)
                return w, n == '$signed'
            if n == '$clog2':
                return 32, True
            if n in ('$time', '$stime', '$realtime'):
                return 64, False
            if n in ('$urandom', '$urandom_range'):
                return 32, False
            if n == '$random':
                return 32, True
            if n == '$fopen':
                return 32, False
            self.err(e, 'unsupported system function %s' % n)
        if k == 'fcall':
            o = scope.lookup(e.name, e.loc)
            if not isinstance(o, TaskInfo) or o.kind != 'function':
                self.err(e, '%r is not a function' % e.name)
            return o.ret.width, o.ret.signed
        self.err(e, 'unsupported expression %s' % k)

    def norm(self, code, W, S):
        if S:
            return '_sx(%s,%d)' % (code, W)
        return '((%s)&%d)' % (code, mask(W))

    def is_const(self, e, scope):
        try:
            v = self.el.ceval(e, scope)
            return not isinstance(v, str)
        except VError:
            return False

    def foldable(self, e, scope):
        k = e.kind
        if k == 'num':
            return e.num.width is None and e.num.fill is None
        if k == 'id':
            try:
                o = scope.lookup(e.name, e.loc)
            except VError:
                return False
            return isinstance(o, Const) and not isinstance(o.value, str) and o.width >= 32 and o.signed
        if k in ('binop',):
            return e.op not in ('<<', '<<<') and self.foldable(e.a, scope) and self.foldable(e.b, scope)
        if k == 'unop':
            return e.op in ('-', '+', '!') and self.foldable(e.a, scope)
        if k == 'cond':
            return self.foldable(e.c, scope) and self.foldable(e.a, scope) and self.foldable(e.b, scope)
        if k == 'sysfunc':
            return e.name == '$clog2'
        return False

    def x(self, e, scope, W=None, S=None):
        w0, s0 = self.info(e, scope)
        if W is None:
            W, S = w0, s0
        W = max(W, w0)
        k = e.kind
        if k == 'num':
            n = e.num
            if n.fill is not None:
                return _litcode(mask(W) if n.fill == '1' else 0)
            v = self.el.ceval(e, scope)
            if S:
                v = v - (1 << W) if (v >> (W - 1)) & 1 and v > 0 else v
                return _litcode(v)
            return _litcode(v & mask(w0))
        if k in ('id', 'sigref'):
            o = self.sym(e, scope)
            if isinstance(o, Const):
                v = o.value
                if S:
                    return _litcode(v)
                return _litcode(v & mask(o.width))
            self.reads.add(o.id)
            if S:
                return '_sx(V[%d],%d)' % (o.id, o.width)
            return 'V[%d]' % o.id
        if k == 'str':
            v = 0
            for ch in e.s:
                v = (v << 8) | ord(ch)
            return _litcode(v)
        if k not in ('fcall', 'num', 'id') and self.foldable(e, scope):
            v = self.el.ceval(e, scope)
            if S:
                v &= mask(W)
                if v >> (W - 1):
                    v -= 1 << W
                return _litcode(v)
            return _litcode(v & mask(W))
        if k == 'binop':
            op = e.op
            if op in ('==', '!=', '===', '!==', '<', '<=', '>', '>='):
                wa, sa = self.info(e.a, scope)
                wb, sb = self.info(e.b, scope)
                Wc, Sc = max(wa, wb), sa and sb
                a = self.x(e.a, scope, Wc, Sc)
                b = self.x(e.b, scope, Wc, Sc)
                pop = {'===': '==', '!==': '!='}.get(op, op)
                return '(1 if %s %s %s else 0)' % (a, pop, b)
            if op in ('&&', '||'):
                a = self.x(e.a, scope)
                b = self.x(e.b, scope)
                return '(1 if (%s) %s (%s) else 0)' % (a, 'and' if op == '&&' else 'or', b)
            if op in ('<<', '<<<', '>>', '>>>'):
                a = self.x(e.a, scope, W, S)
                wb, _ = self.info(e.b, scope)
                b = self.x(e.b, scope, wb, False)
                if op in ('<<', '<<<'):
                    return self.norm('_shl(%s,%s,%d)' % (a, b, W), W, S)
                if op == '>>>' and S:
                    return '(%s >> min(%s,%d))' % (a, b, W)
                return self.norm('((%s)&%d) >> min(%s,%d)' % (a, mask(W), b, W + 1), W, S)
            if op == '**':
                a = self.x(e.a, scope, W, S)
                wb, sb = self.info(e.b, scope)
                b = self.x(e.b, scope, wb, sb)
                return self.norm('_pow(%s,%s)' % (a, b), W, S)
            a = self.x(e.a, scope, W, S)
            b = self.x(e.b, scope, W, S)
            if op == '*':
                if not (self.is_const(e.a, scope) or self.is_const(e.b, scope)):
                    wa, _ = self.info(e.a, scope)
                    wb, _ = self.info(e.b, scope)
                    self.el.stats['mults'].append((self.scope.name, wa, wb, W))
                return self.norm('%s * %s' % (a, b), W, S)
            if op in ('+', '-'):
                return self.norm('%s %s %s' % (a, op, b), W, S)
            if op == '/':
                return self.norm('_div(%s,%s)' % (a, b), W, S)
            if op == '%':
                return self.norm('_mod(%s,%s)' % (a, b), W, S)
            if op in ('&', '|', '^'):
                return self.norm('%s %s %s' % (a, op, b), W, S)
            if op in ('~^', '^~'):
                return self.norm('~(%s ^ %s)' % (a, b), W, S)
            self.err(e, 'unsupported operator %s' % op)
        if k == 'unop':
            op = e.op
            if op in ('-', '~'):
                a = self.x(e.a, scope, W, S)
                return self.norm('%s(%s)' % (op, a), W, S)
            if op == '+':
                return self.x(e.a, scope, W, S)
            if op == '!':
                return '(0 if %s else 1)' % self.x(e.a, scope)
            wa, _ = self.info(e.a, scope)
            a = self.x(e.a, scope, wa, False)
            if op == '&':
                return '(1 if %s == %d else 0)' % (a, mask(wa))
            if op == '~&':
                return '(0 if %s == %d else 1)' % (a, mask(wa))
            if op == '|':
                return '(1 if %s else 0)' % a
            if op == '~|':
                return '(0 if %s else 1)' % a
            if op == '^':
                return '(bin(%s).count("1") & 1)' % a
            if op in ('~^', '^~'):
                return '(1 ^ (bin(%s).count("1") & 1))' % a
            self.err(e, 'unsupported unary %s' % op)
        if k == 'cond':
            c = self.x(e.c, scope)
            a = self.x(e.a, scope, W, S)
            b = self.x(e.b, scope, W, S)
            return '(%s if %s else %s)' % (a, c, b)
        if k == 'concat':
            parts = []
            shift = 0
            for p in reversed(e.parts):
                wp, _ = self.info(p, scope)
                c = self.x(p, scope, wp, False)
                parts.append('((%s) << %d)' % (c, shift) if shift else '(%s)' % c)
                shift += wp
            return '(' + ' | '.join(parts) + ')'
        if k == 'repl':
            n = self.el.ceval(e.count, scope)
            inner = N('concat', e.loc, parts=e.parts)
            wp, _ = self.info(inner, scope)
            c = self.x(inner, scope, wp, False)
            return '_rep(%s,%d,%d)' % (c, wp, n)
        if k == 'index':
            b = e.base
            if b.kind in ('id', 'sigref'):
                o = self.sym(b, scope)
                if isinstance(o, (Sig, View)) and o.arr is not None:
                    self.reads.add(o.id)
                    idx = self.x(e.idx, scope, None, None)
                    lo = o.arr[0]
                    off = idx if lo == 0 else '(%s)-%d' % (idx, lo)
                    code = '_rdm(V[%d],%s)' % (o.id, off)
                    if S and o.signed:
                        return '_sx(%s,%d)' % (code, o.width)
                    return code
                if isinstance(o, Const):
                    v = o.value
                    idx = self.x(e.idx, scope)
                    return '((%d >> (%s)) & 1)' % (v & mask(o.width), idx)
                lsb = o.lsb
                self.reads.add(o.id)
                idx = self.x(e.idx, scope)
                if self.is_const(e.idx, scope):
                    off = self.el.ceval(e.idx, scope) - lsb
                    if off < 0 or off >= o.width:
                        return '0'
                    return '((V[%d] >> %d) & 1)' % (o.id, off)
                return '_bit(V[%d],(%s)-%d)' % (o.id, idx, lsb)
            bw, _ = self.info(b, scope)
            base = self.x(b, scope, bw, False)
            lsb = self._lsb_of(b, scope)
            idx = self.x(e.idx, scope)
            return '_bit(%s,(%s)-%d)' % (base, idx, lsb)
        if k == 'part':
            m = self.el.ceval(e.msb, scope)
            l = self.el.ceval(e.lsb, scope)
            bw, _ = self.info(e.base, scope)
            base = self.x(e.base, scope, bw, False)
            lsb = self._lsb_of(e.base, scope)
            lo = min(m, l) - lsb
            return '((%s >> %d) & %d)' % (base, lo, mask(abs(m - l) + 1))
        if k == 'ipart':
            w = self.el.ceval(e.width, scope)
            bw, _ = self.info(e.base, scope)
            base = self.x(e.base, scope, bw, False)
            lsb = self._lsb_of(e.base, scope)
            st = self.x(e.start, scope)
            if e.up:
                off = '(%s)-%d' % (st, lsb) if lsb else st
            else:
                off = '(%s)-%d' % (st, lsb + w - 1)
            return '_ps(%s,%s,%d)' % (base, off, w)
        if k == 'sysfunc':
            n = e.name
            if n in ('$signed', '$unsigned'):
                wa, _ = self.info(e.args[0], scope)
                a = self.x(e.args[0], scope, wa, False)
                if n == '$signed' and S:
                    return '_sx(%s,%d)' % (a, wa)
                return a
            if n == '$clog2':
                return _litcode(self.el.ceval(e, scope))
            if n in ('$time', '$stime', '$realtime'):
                return '_SIM.time'
            if n == '$urandom':
                return '_SIM.urandom()'
            if n == '$random':
                c = '_SIM.urandom()'
                return '_sx(%s,32)' % c if S else c
            if n == '$urandom_range':
                a = self.x(e.args[0], scope)
                b = self.x(e.args[1], scope) if len(e.args) > 1 else '0'
                return '_SIM.urandom_range(%s,%s)' % (a, b)
            if n == '$fopen':
                fname = self.strarg(e.args[0], scope)
                mode = self.strarg(e.args[1], scope) if len(e.args) > 1 else 'w'
                return '_SIM.fopen(%r,%r)' % (fname, mode)
            self.err(e, 'unsupported system function %s' % n)
        if k == 'fcall':
            o = scope.lookup(e.name, e.loc)
            self.el.compile_task(o)
            self.reads |= o.reads
            if len(e.args) != len(o.args):
                self.err(e, 'wrong number of function arguments')
            argc = []
            for (d, s), a in zip(o.args, e.args):
                wa, sa = self.info(a, scope)
                argc.append('((%s)&%d)' % (self.x(a, scope, max(wa, s.width), sa), mask(s.width)))
            setargs = ', '.join('(%d,%s)' % (s.id, c) for (d, s), c in zip(o.args, argc))
            call = '_call(%s,(%s,))' % (o.pyname, setargs) if argc else '%s()' % o.pyname
            rw, rs = o.ret.width, o.ret.signed
            if S and rs:
                return '_sx(%s,%d)' % (call, rw)
            return call
        self.err(e, 'unsupported expression %s' % k)

    def _lsb_of(self, b, scope):
        if b.kind in ('id', 'sigref'):
            o = self.sym(b, scope)
            if isinstance(o, (Sig, View)):
                return o.lsb
            return 0
        if b.kind == 'index' and b.base.kind in ('id', 'sigref'):
            o = self.sym(b.base, scope)
            if isinstance(o, (Sig, View)) and o.arr is not None:
                return o.lsb
        return 0

    def strarg(self, e, scope):
        if e.kind == 'str':
            return e.s
        v = self.el.ceval(e, scope)
        if isinstance(v, str):
            return v
        self.err(e, 'expected a string')

    def stmt(self, st, scope, L, ind):
        p = '    ' * ind
        k = st.kind
        if k == 'null':
            L.append(p + 'pass')
        elif k == 'block':
            if st.decls:
                self.blk += 1
                sub = Scope('%s.%s' % (scope.name, st.label or ('blk%d_%d' % (id(st) % 100000, self.blk))), scope)
                for d in st.decls:
                    s = self.el.declare_signal(d, sub)
                    if d.init is not None and s is not None:
                        pass
                scope = sub
                for d in st.decls:
                    if d.init is not None:
                        self.assign(N('id', d.loc, name=d.name), d.init, scope, L, ind, nb=False)
            n0 = len(L)
            for s in st.stmts:
                self.stmt(s, scope, L, ind)
            if len(L) == n0:
                L.append(p + 'pass')
        elif k == 'ba':
            if getattr(st, 'decl_int', None):
                pass
            self.assign(st.lhs, st.rhs, scope, L, ind, nb=False)
        elif k == 'nba':
            self.assign(st.lhs, st.rhs, scope, L, ind, nb=True)
        elif k == 'if' and self.const_cond(st.cond, scope) is not None:
            if self.const_cond(st.cond, scope):
                self.stmt(st.then, scope, L, ind)
            elif st.els is not None:
                self.stmt(st.els, scope, L, ind)
            else:
                L.append(p + 'pass')
        elif k == 'if':
            L.append(p + 'if %s:' % self.x(st.cond, scope))
            self.stmt(st.then, scope, L, ind + 1)
            if st.els is not None:
                L.append(p + 'else:')
                self.stmt(st.els, scope, L, ind + 1)
        elif k == 'case':
            ws, ss = self.info(st.sel, scope)
            Wc, Sc = ws, ss
            for labels, _ in st.items:
                for l in labels:
                    wl, sl = self.info(l, scope)
                    Wc = max(Wc, wl)
                    Sc = Sc and sl
            t = self.el.fresh('c')
            L.append(p + '%s = %s' % (t, self.x(st.sel, scope, Wc, Sc)))
            first = True
            for labels, body in st.items:
                conds = []
                for l in labels:
                    if st.ckind in ('casez', 'casex') and l.kind == 'num' and l.num.care is not None:
                        care = l.num.care & mask(Wc)
                        conds.append('(%s & %d) == %d' % (t, care, l.num.value & care))
                    else:
                        conds.append('%s == %s' % (t, self.x(l, scope, Wc, Sc)))
                L.append(p + ('if ' if first else 'elif ') + ' or '.join(conds) + ':')
                self.stmt(body, scope, L, ind + 1)
                first = False
            if st.default is not None:
                if first:
                    self.stmt(st.default, scope, L, ind)
                else:
                    L.append(p + 'else:')
                    self.stmt(st.default, scope, L, ind + 1)
        elif k == 'for':
            if getattr(st.init, 'decl_int', None):
                sub = Scope('%s.for%d' % (scope.name, id(st) % 100000), scope)
                if st.init.decl_int not in sub.syms:
                    self.el.declare_signal(N('decl', st.loc, dtype='int', signed=True, rng=None, width=32,
                                             name=st.init.decl_int, dims=[], init=None), sub)
                scope = sub
            self.stmt(st.init, scope, L, ind)
            L.append(p + 'while %s:' % self.x(st.cond, scope))
            self.stmt(st.body, scope, L, ind + 1)
            self.stmt(st.step, scope, L, ind + 1)
        elif k == 'while':
            L.append(p + 'while %s:' % self.x(st.cond, scope))
            self.stmt(st.body, scope, L, ind + 1)
        elif k == 'repeat':
            t = self.el.fresh('r')
            L.append(p + 'for %s in range(%s):' % (t, self.x(st.count, scope)))
            self.stmt(st.body, scope, L, ind + 1)
        elif k == 'forever':
            L.append(p + 'while True:')
            self.stmt(st.body, scope, L, ind + 1)
        elif k == 'delay':
            self.need_gen(st)
            L.append(p + "yield ('d', %s)" % self.x(st.delay, scope))
            self.stmt(st.body, scope, L, ind)
        elif k == 'event':
            self.need_gen(st)
            edges = []
            for kind, e in st.sens:
                o = self.sym(e, scope)
                edges.append((o.id, {'posedge': 'pos', 'negedge': 'neg', 'any': 'any'}[kind]))
            L.append(p + "yield ('e', %r)" % (tuple(edges),))
            self.stmt(st.body, scope, L, ind)
        elif k == 'wait':
            self.need_gen(st)
            sub = Ctx(self.el, scope, False, 'wait')
            c = sub.x(st.cond, scope)
            self.reads |= sub.reads
            L.append(p + "yield ('w', (lambda: %s), %r)" % (c, tuple(sorted(sub.reads))))
            self.stmt(st.body, scope, L, ind)
        elif k == 'syscall':
            self.syscall(st, scope, L, ind)
        elif k == 'taskcall':
            o = scope.lookup(st.name, st.loc)
            if not isinstance(o, TaskInfo):
                self.err(st, '%r is not a task' % st.name)
            self.el.compile_task(o)
            self.reads |= o.reads
            if len(st.args) != len(o.args):
                self.err(st, 'wrong number of arguments to %s' % st.name)
            for (d, s), a in zip(o.args, st.args):
                if d in ('input', 'inout'):
                    self.assign(N('sigref', st.loc, sig=s), a, scope, L, ind, nb=False)
            if o.timing:
                self.need_gen(st)
                L.append(p + 'yield from %s()' % o.pyname)
            else:
                L.append(p + '%s()' % o.pyname)
            for (d, s), a in zip(o.args, st.args):
                if d in ('output', 'inout'):
                    self.assign(a, N('sigref', st.loc, sig=s), scope, L, ind, nb=False)
        elif k == 'return':
            if st.value is not None and self.task is not None and self.task.ret is not None:
                r = self.task.ret
                self.assign(N('sigref', st.loc, sig=r), st.value, scope, L, ind, nb=False)
                L.append(p + 'return V[%d]' % r.id)
            else:
                L.append(p + 'return')
        elif k == 'assert':
            L.append(p + 'if not (%s):' % self.x(st.cond, scope))
            if st.els is not None:
                self.stmt(st.els, scope, L, ind + 1)
            else:
                L.append(p + '    _SIM.error(%r)' % ('assertion failed at %s:%s' % st.loc))
        else:
            self.err(st, 'unsupported statement %s' % k)

    def const_cond(self, e, scope):
        try:
            v = self.el.ceval(e, scope)
        except VError:
            return None
        except Exception:
            return None
        return bool(v)

    def need_gen(self, st):
        if not self.gen:
            self.err(st, 'timing control not allowed here')

    def syscall(self, st, scope, L, ind):
        p = '    ' * ind
        n = st.name
        a = st.args
        if n in ('$display', '$write', '$error', '$warning', '$info', '$fatal', '$fdisplay', '$fwrite'):
            fd = None
            if n in ('$fdisplay', '$fwrite'):
                fd = self.x(a[0], scope)
                a = a[1:]
            if n == '$fatal' and a and a[0].kind == 'num':
                a = a[1:]
            fmt, vals = self.fmtargs(a, scope)
            nl = n not in ('$write', '$fwrite')
            if fd is not None:
                L.append(p + '_SIM.fwrite(%s, %r, (%s), %r, %r)' % (fd, fmt, vals, nl, scope.name))
            elif n == '$display' or n == '$write':
                L.append(p + '_SIM.display(%r, (%s), %r, %r)' % (fmt, vals, nl, scope.name))
            else:
                L.append(p + '_SIM.severity(%r, %r, (%s), %r)' % (n[1:], fmt, vals, scope.name))
        elif n in ('$finish', '$stop'):
            L.append(p + '_SIM.finish(0)')
        elif n == '$readmemh' or n == '$readmemb':
            fname = self.strarg(a[0], scope)
            o = self.sym(a[1], scope)
            L.append(p + '_SIM.readmem(%r, %d, %d, %d, %r)' % (fname, o.id, o.arr[0], o.width, n == '$readmemh'))
            self.el.memfiles.append(fname)
        elif n == '$dumpfile':
            L.append(p + '_SIM.dumpfile(%r)' % self.strarg(a[0], scope))
        elif n == '$dumpvars':
            L.append(p + '_SIM.dumpvars()')
        elif n == '$fclose':
            L.append(p + '_SIM.fclose(%s)' % self.x(a[0], scope))
        elif n in ('$urandom', '$random'):
            L.append(p + '_SIM.urandom()')
        elif n == '$srandom':
            L.append(p + '_SIM.seed(%s)' % self.x(a[0], scope))
        elif n in ('$dumpoff', '$dumpon', '$timeformat', '$fflush', '$monitor'):
            L.append(p + 'pass')
        else:
            self.err(st, 'unsupported system task %s' % n)

    def fmtargs(self, a, scope):
        if not a:
            return '', ''
        fmt = ''
        rest = a
        if a[0] is not None and a[0].kind == 'str':
            fmt = a[0].s
            rest = a[1:]
        else:
            fmt = ' '.join(['%d'] * len(a))
        vals = []
        for e in rest:
            if e is None:
                vals.append('(0,1,False)')
                continue
            if e.kind == 'str':
                vals.append('(%r,0,False)' % e.s)
                continue
            w, s = self.info(e, scope)
            vals.append('(%s,%d,%s)' % (self.x(e, scope), w, s))
        return fmt, ''.join(v + ',' for v in vals)

    def assign(self, lhs, rhs, scope, L, ind, nb, lscope=None):
        p = '    ' * ind
        lscope = lscope or scope
        lw = self.lwidth(lhs, lscope)
        rw, rs = self.info(rhs, scope)
        W = max(lw, rw)
        val = self.x(rhs, scope, W, rs)
        val = '((%s)&%d)' % (val, mask(lw))
        self.store(lhs, val, lscope, L, p, nb)

    def lwidth(self, lhs, scope):
        if lhs.kind == 'concat':
            return sum(self.lwidth(x, scope) for x in lhs.parts)
        w, _ = self.info(lhs, scope)
        return w

    def mark_ff(self, o, nb=True):
        if self.collect_ff and nb:
            if o.arr is not None:
                self.el.stats['mem_sigs'][o.id] = (o.name, o.width, o.arr[1] - o.arr[0] + 1)
            else:
                self.el.stats['ff_sigs'][o.id] = (o.name, o.width)

    def store(self, lhs, val, scope, L, p, nb):
        k = lhs.kind
        W = 'N' if nb else 'W'
        if k in ('id', 'sigref'):
            o = self.sym(lhs, scope)
            if not isinstance(o, (Sig, View)):
                self.err(lhs, 'cannot assign to %r' % getattr(lhs, 'name', '?'))
            if o.arr is not None:
                self.err(lhs, 'cannot assign whole array')
            self.mark_ff(o, nb)
            L.append(p + '_%s(%d,%s)' % (W, o.id, val))
        elif k == 'index':
            o = self.sym(lhs.base, scope) if lhs.base.kind in ('id', 'sigref') else None
            if o is None:
                self.err(lhs, 'unsupported lvalue')
            idx = self.x(lhs.idx, scope)
            self.mark_ff(o, nb)
            if o.arr is not None:
                lo = o.arr[0]
                L.append(p + '_%sM(%d,(%s)-%d,%s)' % (W, o.id, idx, lo, val))
            else:
                L.append(p + '_%sP(%d,(%s)-%d,1,%s)' % (W, o.id, idx, o.lsb, val))
        elif k in ('part', 'ipart') and lhs.base.kind == 'index' and lhs.base.base.kind in ('id', 'sigref'):
            o = self.sym(lhs.base.base, scope)
            if o.arr is None:
                self.err(lhs, 'unsupported nested select lvalue')
            idx = self.x(lhs.base.idx, scope)
            if k == 'part':
                m = self.el.ceval(lhs.msb, scope)
                l = self.el.ceval(lhs.lsb, scope)
                off, w = str(min(m, l) - o.lsb), abs(m - l) + 1
            else:
                w = self.el.ceval(lhs.width, scope)
                st = self.x(lhs.start, scope)
                off = '(%s)-%d' % (st, o.lsb) if lhs.up else '(%s)-%d' % (st, o.lsb + w - 1)
            self.mark_ff(o, nb)
            L.append(p + '_%sMP(%d,(%s)-%d,%s,%d,%s)' % (W, o.id, idx, o.arr[0], off, w, val))
        elif k == 'part':
            o = self.sym(lhs.base, scope)
            if o.arr is not None:
                self.err(lhs, 'part-select of array element as lvalue is not supported')
            m = self.el.ceval(lhs.msb, scope)
            l = self.el.ceval(lhs.lsb, scope)
            self.mark_ff(o, nb)
            L.append(p + '_%sP(%d,%d,%d,%s)' % (W, o.id, min(m, l) - o.lsb, abs(m - l) + 1, val))
        elif k == 'ipart':
            o = self.sym(lhs.base, scope)
            if o.arr is not None:
                self.err(lhs, 'part-select of array element as lvalue is not supported')
            w = self.el.ceval(lhs.width, scope)
            st = self.x(lhs.start, scope)
            off = '(%s)-%d' % (st, o.lsb) if lhs.up else '(%s)-%d' % (st, o.lsb + w - 1)
            self.mark_ff(o, nb)
            L.append(p + '_%sP(%d,%s,%d,%s)' % (W, o.id, off, w, val))
        elif k == 'concat':
            t = self.el.fresh('v')
            L.append(p + '%s = %s' % (t, val))
            shift = 0
            for part in reversed(lhs.parts):
                pw = self.lwidth(part, scope)
                self.store(part, '((%s >> %d) & %d)' % (t, shift, mask(pw)), scope, L, p, nb)
                shift += pw
        else:
            self.err(lhs, 'unsupported lvalue %s' % k)
