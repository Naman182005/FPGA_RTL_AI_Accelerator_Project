from .lexer import VError, Num

class N:

    def __init__(self, kind, loc=None, **kw):
        self.kind = kind
        self.loc = loc
        self.__dict__.update(kw)

    def __repr__(self):
        items = ', '.join('%s=%r' % (k, v) for k, v in self.__dict__.items() if k not in ('kind', 'loc'))
        return 'N(%s, %s)' % (self.kind, items)

DIRS = ('input', 'output', 'inout')
NETTYPES = ('wire', 'logic', 'reg', 'bit', 'tri')
VARTYPES = ('integer', 'int', 'genvar', 'byte', 'shortint', 'longint')

BINPREC = [
    ['||'], ['&&'], ['|'], ['^', '~^', '^~'], ['&'],
    ['==', '!=', '===', '!=='], ['<', '<=', '>', '>='],
    ['<<', '>>', '<<<', '>>>'], ['+', '-'], ['*', '/', '%'], ['**'],
]

class Parser:
    def __init__(self, toks):
        self.t = toks
        self.i = 0

    @property
    def cur(self):
        return self.t[self.i]

    def peek(self, k=1):
        return self.t[min(self.i + k, len(self.t) - 1)]

    def err(self, msg):
        loc = self.cur.loc
        raise VError('%s:%s: parse error: %s (near %r)' % (loc[0], loc[1], msg, self.cur.val))

    def at(self, *vals):
        c = self.cur
        return c.kind in ('op', 'id') and c.val in vals

    def accept(self, *vals):
        if self.at(*vals):
            v = self.cur.val
            self.i += 1
            return v
        return None

    def expect(self, val):
        if not self.at(val):
            self.err('expected %r' % val)
        self.i += 1

    def ident(self):
        if self.cur.kind != 'id':
            self.err('expected identifier')
        v = self.cur.val
        self.i += 1
        return v

    def parse(self):
        mods = {}
        while self.cur.kind != 'eof':
            if self.accept('module'):
                m = self.module()
                mods[m.name] = m
            else:
                self.err('expected module')
        return mods

    def module(self):
        loc = self.cur.loc
        name = self.ident()
        params, ports, items = [], [], []
        if self.accept('#'):
            self.expect('(')
            if not self.at(')'):
                while True:
                    self.accept('parameter')
                    params.extend(self.param_assignments('parameter', in_header=True))
                    if not self.accept(','):
                        break
            self.expect(')')
        if self.accept('('):
            if not self.at(')'):
                d = None
                ntype, signed, rng = None, False, None
                while True:
                    if self.at(*DIRS):
                        d = self.accept(*DIRS)
                        ntype = self.accept(*NETTYPES)
                        while self.at(*NETTYPES):
                            t2 = self.accept(*NETTYPES)
                            if d == 'output':
                                ntype = t2
                        signed = bool(self.accept('signed'))
                        rng = self.opt_range()
                    elif d is None:
                        self.err('non-ANSI port lists are not supported')
                    pname = self.ident()
                    ports.append(N('port', self.cur.loc, dir=d, name=pname, ntype=ntype or 'wire',
                                   signed=signed, rng=rng))
                    if not self.accept(','):
                        break
            self.expect(')')
        self.expect(';')
        while not self.accept('endmodule'):
            items.extend(self.module_item())
        return N('module', loc, name=name, params=params, ports=ports, items=items)

    def opt_range(self):
        if self.at('['):
            self.expect('[')
            msb = self.expr()
            if self.accept(':'):
                lsb = self.expr()
            else:
                self.expect(']')
                return ('size', msb)
            self.expect(']')
            return (msb, lsb)
        return None

    def param_assignments(self, kind, in_header=False):
        ptype = self.accept('int', 'integer', 'logic', 'bit', 'string', 'reg')
        signed = bool(self.accept('signed'))
        rng = self.opt_range()
        out = []
        while True:
            loc = self.cur.loc
            name = self.ident()
            self.expect('=')
            val = self.expr()
            out.append(N('param', loc, pkind=kind, name=name, ptype=ptype, signed=signed, rng=rng, value=val))
            if in_header:
                if self.at(',') and self.peek().kind == 'id' and self.peek().val not in ('parameter', 'localparam', 'int', 'integer', 'logic', 'bit', 'string') \
                        and self.peek(2).kind == 'op' and self.peek(2).val == '=':
                    self.expect(',')
                    continue
                break
            if not self.accept(','):
                break
        return out

    def module_item(self):
        c = self.cur
        loc = c.loc
        if self.at('parameter', 'localparam'):
            k = self.accept('parameter', 'localparam')
            ps = self.param_assignments(k)
            self.expect(';')
            return ps
        if self.at(*DIRS):
            self.err('non-ANSI port declarations are not supported')
        if self.at(*(NETTYPES + VARTYPES)):
            return self.declaration()
        if self.accept('assign'):
            out = []
            while True:
                lhs = self.lvalue()
                self.expect('=')
                rhs = self.expr()
                out.append(N('assign', loc, lhs=lhs, rhs=rhs))
                if not self.accept(','):
                    break
            self.expect(';')
            return out
        if self.at('always', 'always_ff', 'always_comb', 'always_latch'):
            k = self.accept('always', 'always_ff', 'always_comb', 'always_latch')
            if k in ('always_comb', 'always_latch'):
                return [N('always', loc, sens='*', body=self.stmt())]
            if self.at('@'):
                self.expect('@')
                sens = self.sensitivity()
                return [N('always', loc, sens=sens, body=self.stmt())]
            return [N('always', loc, sens=None, body=self.stmt())]
        if self.accept('initial'):
            return [N('initial', loc, body=self.stmt())]
        if self.accept('generate'):
            items = []
            while not self.accept('endgenerate'):
                items.extend(self.module_item())
            return items
        if self.at('for'):
            return [self.gen_for()]
        if self.at('if'):
            return [self.gen_if()]
        if self.at('begin'):
            return [self.gen_block()]
        if self.accept('task'):
            return [self.task_or_func('task', loc)]
        if self.accept('function'):
            return [self.task_or_func('function', loc)]
        if c.kind == 'id':
            return [self.instance()]
        self.err('unexpected token in module body')

    def declaration(self, allow_init=True):
        loc = self.cur.loc
        t = self.accept(*(NETTYPES + VARTYPES))
        signed = bool(self.accept('signed'))
        if self.accept('unsigned'):
            signed = False
        rng = self.opt_range()
        if t in ('integer', 'int'):
            signed, rng = True, None
            width = 32
        elif t == 'byte':
            signed, rng, width = True, None, 8
        else:
            width = None
        out = []
        while True:
            name = self.ident()
            dims = []
            while self.at('['):
                dims.append(self.opt_range())
            init = None
            if self.accept('='):
                init = self.expr()
            out.append(N('decl', loc, dtype=t, signed=signed, rng=rng, width=width, name=name, dims=dims, init=init))
            if not self.accept(','):
                break
        self.expect(';')
        return out

    def sensitivity(self):
        if self.accept('*'):
            return '*'
        self.expect('(')
        if self.accept('*'):
            self.expect(')')
            return '*'
        evs = []
        while True:
            edge = self.accept('posedge', 'negedge')
            e = self.expr()
            evs.append((edge or 'any', e))
            if not (self.accept('or') or self.accept(',')):
                break
        self.expect(')')
        return evs

    def gen_block(self):
        loc = self.cur.loc
        self.expect('begin')
        label = None
        if self.accept(':'):
            label = self.ident()
        items = []
        while not self.accept('end'):
            items.extend(self.module_item())
        if self.accept(':'):
            self.ident()
        return N('genblock', loc, label=label, items=items)

    def gen_body(self):
        if self.at('begin'):
            return self.gen_block()
        return N('genblock', self.cur.loc, label=None, items=self.module_item())

    def gen_for(self):
        loc = self.cur.loc
        self.expect('for')
        self.expect('(')
        self.accept('genvar')
        var = self.ident()
        self.expect('=')
        init = self.expr()
        self.expect(';')
        cond = self.expr()
        self.expect(';')
        v2 = self.ident()
        if self.accept('++'):
            step = N('binop', loc, op='+', a=N('id', loc, name=v2), b=N('num', loc, num=Num(1, None, True)))
        elif self.accept('+='):
            step = N('binop', loc, op='+', a=N('id', loc, name=v2), b=self.expr())
        else:
            self.expect('=')
            step = self.expr()
        self.expect(')')
        body = self.gen_body()
        return N('genfor', loc, var=var, init=init, cond=cond, step=step, body=body)

    def gen_if(self):
        loc = self.cur.loc
        self.expect('if')
        self.expect('(')
        cond = self.expr()
        self.expect(')')
        then = self.gen_body()
        els = None
        if self.accept('else'):
            els = self.gen_if() if self.at('if') else self.gen_body()
            if els.kind == 'genif':
                els = N('genblock', loc, label=None, items=[els])
        return N('genif', loc, cond=cond, then=then, els=els)

    def task_or_func(self, kind, loc):
        self.accept('automatic', 'static')
        rsigned, rrng = False, None
        if kind == 'function':
            t = self.accept('logic', 'reg', 'bit', 'integer', 'int', 'void')
            rsigned = bool(self.accept('signed'))
            rrng = self.opt_range()
            if t in ('integer', 'int'):
                rsigned, rrng = True, (N('num', loc, num=Num(31, None, True)), N('num', loc, num=Num(0, None, True)))
        name = self.ident()
        args, decls = [], []
        if self.accept('('):
            if not self.at(')'):
                d = 'input'
                t, s, r = None, False, None
                while True:
                    if self.at(*DIRS):
                        d = self.accept(*DIRS)
                        t = self.accept('logic', 'reg', 'bit', 'integer', 'int')
                        s = bool(self.accept('signed'))
                        r = self.opt_range()
                        if t in ('integer', 'int'):
                            s, r = True, None
                    an = self.ident()
                    args.append(N('decl', loc, dtype=t or 'logic', signed=s, rng=r, width=32 if t in ('integer', 'int') else None,
                                  name=an, dims=[], init=None, argdir=d))
                    if not self.accept(','):
                        break
            self.expect(')')
        self.expect(';')
        body = []
        end = 'endtask' if kind == 'task' else 'endfunction'
        while not self.at(end):
            if self.at(*DIRS):
                d = self.accept(*DIRS)
                t = self.accept('logic', 'reg', 'bit', 'integer', 'int')
                s = bool(self.accept('signed'))
                r = self.opt_range()
                if t in ('integer', 'int'):
                    s, r = True, None
                while True:
                    an = self.ident()
                    args.append(N('decl', loc, dtype=t or 'logic', signed=s, rng=r, width=32 if t in ('integer', 'int') else None,
                                  name=an, dims=[], init=None, argdir=d))
                    if not self.accept(','):
                        break
                self.expect(';')
            elif self.at(*(NETTYPES + VARTYPES)):
                decls.extend(self.declaration())
            else:
                body.append(self.stmt())
        self.expect(end)
        if self.accept(':'):
            self.ident()
        return N(kind, loc, name=name, args=args, decls=decls, body=N('block', loc, label=None, decls=[], stmts=body),
                 rsigned=rsigned, rrng=rrng)

    def instance(self):
        loc = self.cur.loc
        mod = self.ident()
        params = []
        if self.accept('#'):
            self.expect('(')
            if not self.at(')'):
                while True:
                    if self.accept('.'):
                        pn = self.ident()
                        self.expect('(')
                        pv = self.expr()
                        self.expect(')')
                        params.append((pn, pv))
                    else:
                        params.append((None, self.expr()))
                    if not self.accept(','):
                        break
            self.expect(')')
        iname = self.ident()
        self.expect('(')
        conns = []
        if not self.at(')'):
            while True:
                if self.accept('.'):
                    pn = self.ident()
                    if self.accept('('):
                        pv = None if self.at(')') else self.expr()
                        self.expect(')')
                    else:
                        pv = N('id', loc, name=pn)
                    conns.append((pn, pv))
                else:
                    conns.append((None, self.expr()))
                if not self.accept(','):
                    break
        self.expect(')')
        self.expect(';')
        return N('inst', loc, mod=mod, name=iname, params=params, conns=conns)

    def stmt(self):
        c = self.cur
        loc = c.loc
        if self.accept(';'):
            return N('null', loc)
        if self.accept('begin'):
            label = None
            if self.accept(':'):
                label = self.ident()
            decls, stmts = [], []
            while not self.accept('end'):
                if self.at(*(NETTYPES + VARTYPES)):
                    decls.extend(self.declaration())
                else:
                    stmts.append(self.stmt())
            if self.accept(':'):
                self.ident()
            return N('block', loc, label=label, decls=decls, stmts=stmts)
        if self.accept('unique', 'priority', 'unique0'):
            return self.stmt()
        if self.accept('if'):
            self.expect('(')
            cond = self.expr()
            self.expect(')')
            then = self.stmt()
            els = self.stmt() if self.accept('else') else None
            return N('if', loc, cond=cond, then=then, els=els)
        if self.at('case', 'casez', 'casex'):
            k = self.accept('case', 'casez', 'casex')
            self.expect('(')
            sel = self.expr()
            self.expect(')')
            items, default = [], None
            while not self.accept('endcase'):
                if self.accept('default'):
                    self.accept(':')
                    default = self.stmt()
                else:
                    labels = [self.expr()]
                    while self.accept(','):
                        labels.append(self.expr())
                    self.expect(':')
                    items.append((labels, self.stmt()))
            return N('case', loc, ckind=k, sel=sel, items=items, default=default)
        if self.accept('for'):
            self.expect('(')
            init = None
            if self.at('int', 'integer', 'genvar'):
                self.accept('int', 'integer', 'genvar')
                vn = self.ident()
                self.expect('=')
                init = N('ba', loc, lhs=N('id', loc, name=vn), rhs=self.expr(), decl_int=vn)
            else:
                init = self.simple_assign()
            self.expect(';')
            cond = self.expr()
            self.expect(';')
            step = self.simple_assign()
            self.expect(')')
            body = self.stmt()
            return N('for', loc, init=init, cond=cond, step=step, body=body)
        if self.accept('while'):
            self.expect('(')
            cond = self.expr()
            self.expect(')')
            return N('while', loc, cond=cond, body=self.stmt())
        if self.accept('repeat'):
            self.expect('(')
            cnt = self.expr()
            self.expect(')')
            return N('repeat', loc, count=cnt, body=self.stmt())
        if self.accept('forever'):
            return N('forever', loc, body=self.stmt())
        if self.accept('#'):
            if self.accept('('):
                d = self.expr()
                self.expect(')')
            else:
                d = self.primary()
            return N('delay', loc, delay=d, body=self.stmt())
        if self.accept('@'):
            sens = self.sensitivity() if not (self.cur.kind == 'id') else [('any', N('id', loc, name=self.ident()))]
            return N('event', loc, sens=sens, body=self.stmt())
        if self.accept('wait'):
            self.expect('(')
            cond = self.expr()
            self.expect(')')
            return N('wait', loc, cond=cond, body=self.stmt())
        if self.accept('disable'):
            self.ident()
            self.expect(';')
            return N('null', loc)
        if self.accept('return'):
            e = None if self.at(';') else self.expr()
            self.expect(';')
            return N('return', loc, value=e)
        if self.accept('assert'):
            self.expect('(')
            cond = self.expr()
            self.expect(')')
            els = None
            if self.accept('else'):
                els = self.stmt()
            else:
                self.expect(';')
            return N('assert', loc, cond=cond, els=els)
        if c.kind == 'sys':
            name = c.val
            self.i += 1
            args = []
            if self.accept('('):
                if not self.at(')'):
                    while True:
                        args.append(self.expr() if not self.at(',') else None)
                        if not self.accept(','):
                            break
                self.expect(')')
            self.expect(';')
            return N('syscall', loc, name=name, args=args)
        if c.kind == 'id' and (self.peek().val == ';' or self.peek().val == '(') and self.peek().kind == 'op':
            name = self.ident()
            args = []
            if self.accept('('):
                if not self.at(')'):
                    while True:
                        args.append(self.expr())
                        if not self.accept(','):
                            break
                self.expect(')')
            self.expect(';')
            return N('taskcall', loc, name=name, args=args)
        s = self.simple_assign(allow_nb=True)
        self.expect(';')
        return s

    def simple_assign(self, allow_nb=False):
        loc = self.cur.loc
        lhs = self.lvalue()
        if self.accept('++'):
            return N('ba', loc, lhs=lhs, rhs=N('binop', loc, op='+', a=lhs, b=N('num', loc, num=Num(1, None, True))))
        if self.accept('--'):
            return N('ba', loc, lhs=lhs, rhs=N('binop', loc, op='-', a=lhs, b=N('num', loc, num=Num(1, None, True))))
        for op in ('+=', '-=', '*=', '|=', '&=', '^=', '<<=', '>>=', '>>>='):
            if self.accept(op):
                return N('ba', loc, lhs=lhs, rhs=N('binop', loc, op=op[:-1], a=lhs, b=self.expr()))
        if self.accept('='):
            return N('ba', loc, lhs=lhs, rhs=self.expr())
        if allow_nb and self.accept('<='):
            return N('nba', loc, lhs=lhs, rhs=self.expr())
        self.err('expected assignment')

    def lvalue(self):
        if self.at('{'):
            loc = self.cur.loc
            self.expect('{')
            parts = [self.lvalue()]
            while self.accept(','):
                parts.append(self.lvalue())
            self.expect('}')
            return N('concat', loc, parts=parts)
        return self.postfix(N('id', self.cur.loc, name=self.ident()))

    def expr(self):
        loc = self.cur.loc
        c = self.binary(0)
        if self.accept('?'):
            a = self.expr()
            self.expect(':')
            b = self.expr()
            return N('cond', loc, c=c, a=a, b=b)
        return c

    def binary(self, lvl):
        if lvl == len(BINPREC):
            return self.unary()
        loc = self.cur.loc
        a = self.binary(lvl + 1)
        while self.cur.kind == 'op' and self.cur.val in BINPREC[lvl]:
            op = self.cur.val
            self.i += 1
            b = self.binary(lvl + 1)
            a = N('binop', loc, op=op, a=a, b=b)
        return a

    def unary(self):
        loc = self.cur.loc
        if self.cur.kind == 'op' and self.cur.val in ('!', '~', '-', '+', '&', '|', '^', '~&', '~|', '~^', '^~'):
            op = self.cur.val
            self.i += 1
            return N('unop', loc, op=op, a=self.unary())
        return self.primary()

    def primary(self):
        c = self.cur
        loc = c.loc
        if c.kind == 'num':
            self.i += 1
            return N('num', loc, num=c.val)
        if c.kind == 'str':
            self.i += 1
            return N('str', loc, s=c.val)
        if c.kind == 'sys':
            self.i += 1
            args = []
            if self.accept('('):
                if not self.at(')'):
                    while True:
                        args.append(self.expr())
                        if not self.accept(','):
                            break
                self.expect(')')
            return self.postfix(N('sysfunc', loc, name=c.val, args=args))
        if self.accept('('):
            e = self.expr()
            self.expect(')')
            return self.postfix(e) if self.at('[') else e
        if self.accept('{'):
            first = self.expr()
            if self.accept('{'):
                inner = [self.expr()]
                while self.accept(','):
                    inner.append(self.expr())
                self.expect('}')
                self.expect('}')
                return N('repl', loc, count=first, parts=inner)
            parts = [first]
            while self.accept(','):
                parts.append(self.expr())
            self.expect('}')
            return N('concat', loc, parts=parts)
        if c.kind == 'id':
            name = self.ident()
            if self.at('(') and self.cur.kind == 'op':
                self.expect('(')
                args = []
                if not self.at(')'):
                    while True:
                        args.append(self.expr())
                        if not self.accept(','):
                            break
                self.expect(')')
                return N('fcall', loc, name=name, args=args)
            return self.postfix(N('id', loc, name=name))
        self.err('expected expression')

    def postfix(self, e):
        while self.at('['):
            loc = self.cur.loc
            self.expect('[')
            a = self.expr()
            if self.accept(':'):
                b = self.expr()
                self.expect(']')
                e = N('part', loc, base=e, msb=a, lsb=b)
            elif self.at('+:', '-:'):
                op = self.accept('+:', '-:')
                w = self.expr()
                self.expect(']')
                e = N('ipart', loc, base=e, start=a, width=w, up=(op == '+:'))
            else:
                self.expect(']')
                e = N('index', loc, base=e, idx=a)
        return e
