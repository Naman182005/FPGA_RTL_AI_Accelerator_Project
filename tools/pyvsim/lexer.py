import os
import re

class VError(Exception):
    pass

def strip_comments(text):
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                if text[j] == '\\':
                    j += 1
                j += 1
            out.append(text[i:j + 1])
            i = j + 1
        elif text.startswith('//', i):
            j = text.find('\n', i)
            if j < 0:
                j = n
            i = j
        elif text.startswith('/*', i):
            j = text.find('*/', i + 2)
            if j < 0:
                raise VError('unterminated block comment')
            out.append('\n' * text.count('\n', i, j))
            i = j + 2
        else:
            out.append(c)
            i += 1
    return ''.join(out)

_DIRECTIVE = re.compile(r'`(\w+)')

def preprocess(path, defines, incdirs, _depth=0):
    if _depth > 20:
        raise VError('include nesting too deep')
    with open(path, 'r') as f:
        text = strip_comments(f.read())
    lines = text.split('\n')
    out = []
    stack = []
    active = True
    for lineno, line in enumerate(lines, 1):
        s = line.strip()
        m = re.match(r'`(ifdef|ifndef|elsif|else|endif|define|undef|include|timescale|default_nettype|resetall|celldefine|endcelldefine)\b(.*)', s)
        if m:
            d, rest = m.group(1), m.group(2).strip()
            if d in ('ifdef', 'ifndef'):
                name = rest.split()[0]
                cond = (name in defines) == (d == 'ifdef')
                stack.append([active, cond, active])
                active = active and cond
            elif d == 'elsif':
                top = stack[-1]
                name = rest.split()[0]
                cond = (name in defines) and not top[1]
                top[1] = top[1] or cond
                active = top[2] and cond
            elif d == 'else':
                top = stack[-1]
                active = top[2] and not top[1]
                top[1] = True
            elif d == 'endif':
                active = stack.pop()[0]
            elif not active:
                pass
            elif d == 'define':
                parts = rest.split(None, 1)
                defines[parts[0]] = parts[1] if len(parts) > 1 else ''
            elif d == 'undef':
                defines.pop(rest.split()[0], None)
            elif d == 'include':
                fname = rest.strip().strip('"')
                found = None
                for dd in [os.path.dirname(path)] + list(incdirs):
                    cand = os.path.join(dd, fname)
                    if os.path.exists(cand):
                        found = cand
                        break
                if not found:
                    raise VError('%s:%d: include file not found: %s' % (path, lineno, fname))
                inc = preprocess(found, defines, incdirs, _depth + 1)
                out.extend(inc)
                continue
            out.append(('', (path, lineno)))
            continue
        if not active:
            out.append(('', (path, lineno)))
            continue

        def rep(mm):
            name = mm.group(1)
            if name in defines:
                return defines[name]
            raise VError('%s:%d: undefined macro `%s' % (path, lineno, name))
        if '`' in line:
            for _ in range(10):
                new = _DIRECTIVE.sub(rep, line)
                if new == line:
                    break
                line = new
        out.append((line, (path, lineno)))
    if stack:
        raise VError('%s: unterminated `ifdef' % path)
    return out

class Tok:
    __slots__ = ('kind', 'val', 'loc')

    def __init__(self, kind, val, loc):
        self.kind, self.val, self.loc = kind, val, loc

    def __repr__(self):
        return 'Tok(%s,%r)' % (self.kind, self.val)

class Num:
    __slots__ = ('value', 'width', 'signed', 'care', 'fill')

    def __init__(self, value, width, signed, care=None, fill=None):
        self.value, self.width, self.signed, self.care, self.fill = value, width, signed, care, fill

OPS = ['<<<=', '>>>=', '<<<', '>>>', '===', '!==', '<<=', '>>=',
       '==', '!=', '<=', '>=', '&&', '||', '<<', '>>', '~&', '~|', '~^', '^~',
       '+:', '-:', '**', '++', '--', '+=', '-=', '*=', '|=', '&=', '^=', '::',
       '(', ')', '[', ']', '{', '}', ';', ',', '.', ':', '#', '@', '?', '=',
       '+', '-', '*', '/', '%', '&', '|', '^', '~', '!', '<', '>', "'"]

_based = re.compile(r"(\d[\d_]*)?\s*'([sS]?)([bBoOdDhH])\s*([0-9a-fA-FxXzZ?_]+)")
_fill = re.compile(r"'([01xXzZ])(?![\w'])")
_dec = re.compile(r"\d[\d_]*")
_ident = re.compile(r"[A-Za-z_][A-Za-z0-9_$]*")
_sysid = re.compile(r"\$[A-Za-z_][A-Za-z0-9_$]*")

def parse_based(width_s, sflag, base, digits):
    digits = digits.replace('_', '')
    bits = {'b': 1, 'o': 3, 'h': 4}.get(base.lower())
    signed = bool(sflag)
    if bits is None:
        if any(c in 'xXzZ?' for c in digits):
            value, care = 0, 0
            width = int(width_s) if width_s else 32
            return Num(0, width, signed, 0)
        value = int(digits)
        width = int(width_s.replace('_', '')) if width_s else None
        if width is None:
            return Num(value, None, True)
        return Num(value & ((1 << width) - 1), width, signed)
    value, care, nb = 0, 0, 0
    for ch in digits:
        value <<= bits
        care <<= bits
        if ch in 'xXzZ?':
            pass
        else:
            value |= int(ch, 16)
            care |= (1 << bits) - 1
        nb += bits
    if width_s:
        width = int(width_s.replace('_', ''))
    else:
        width = max(32, nb)
    m = (1 << width) - 1
    full = m if nb >= width else ((1 << nb) - 1)
    care = (care & m) | (m & ~full)
    return Num(value & m, width, signed, care if care != m else None)

def lex(lines):
    toks = []
    for text, loc in lines:
        i, n = 0, len(text)
        while i < n:
            c = text[i]
            if c in ' \t\r\f':
                i += 1
                continue
            if c == '"':
                j = i + 1
                buf = []
                while j < n and text[j] != '"':
                    if text[j] == '\\' and j + 1 < n:
                        e = text[j + 1]
                        buf.append({'n': '\n', 't': '\t', '\\': '\\', '"': '"'}.get(e, '\\' + e))
                        j += 2
                        continue
                    buf.append(text[j])
                    j += 1
                toks.append(Tok('str', ''.join(buf), loc))
                i = j + 1
                continue
            m = _based.match(text, i)
            if m and (m.group(1) or True):
                toks.append(Tok('num', parse_based(m.group(1), m.group(2), m.group(3), m.group(4)), loc))
                i = m.end()
                continue
            m = _fill.match(text, i)
            if m:
                ch = m.group(1).lower()
                toks.append(Tok('num', Num(1 if ch == '1' else 0, None, False, None, fill=ch), loc))
                i = m.end()
                continue
            if c.isdigit():
                m = _dec.match(text, i)
                toks.append(Tok('num', Num(int(m.group(0).replace('_', '')), None, True), loc))
                i = m.end()
                continue
            if c.isalpha() or c == '_':
                m = _ident.match(text, i)
                toks.append(Tok('id', m.group(0), loc))
                i = m.end()
                continue
            if c == '$':
                m = _sysid.match(text, i)
                if m:
                    toks.append(Tok('sys', m.group(0), loc))
                    i = m.end()
                    continue
            for op in OPS:
                if text.startswith(op, i):
                    toks.append(Tok('op', op, loc))
                    i += len(op)
                    break
            else:
                raise VError('%s:%d: unexpected character %r' % (loc[0], loc[1], c))
    toks.append(Tok('eof', None, ('<eof>', 0)))
    return toks
