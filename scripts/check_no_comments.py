import ast
import io
import os
import sys
import tokenize

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKIP_DIRS = {'build', '__pycache__', '.git'}
HASH_EXT = {'.sh', '.ps1', '.tcl', '.ys', '.xdc', '.sdc', '.txt', '.gitignore'}
SLASH_EXT = {'.sv', '.svh', '.v', '.h', '.c', '.cpp'}


def python_findings(path, text):
    found = []
    for tok in tokenize.generate_tokens(io.StringIO(text).readline):
        if tok.type == tokenize.COMMENT:
            found.append((tok.start[0], 'comment'))
    tree = ast.parse(text)
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            body = node.body
            if body and isinstance(body[0], ast.Expr) and isinstance(getattr(body[0], 'value', None), ast.Constant) and isinstance(body[0].value.value, str):
                found.append((body[0].lineno, 'docstring'))
    return found


def slash_findings(text):
    found = []
    line = 1
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if c == '\n':
            line += 1
            i += 1
        elif c == '"':
            i += 1
            while i < n and text[i] != '"':
                i += 2 if text[i] == '\\' else 1
            i += 1
        elif text.startswith('//', i) or text.startswith('/*', i):
            found.append((line, 'comment'))
            while i < n and text[i] != '\n':
                i += 1
        else:
            i += 1
    return found


def hash_findings(text):
    found = []
    for number, line in enumerate(text.split('\n'), 1):
        if '#' in line:
            quoted = line.count('"') % 2 == 1 or line.count("'") % 2 == 1
            if line.lstrip().startswith('#') or (not quoted and ' #' in line):
                found.append((number, 'comment'))
    return found


def main():
    bad = 0
    checked = 0
    for directory, dirs, files in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for name in files:
            path = os.path.join(directory, name)
            ext = os.path.splitext(name)[1] or name
            if name.endswith('.py'):
                finder = lambda t: python_findings(path, t)
            elif ext in SLASH_EXT:
                finder = slash_findings
            elif ext in HASH_EXT:
                finder = hash_findings
            else:
                continue
            checked += 1
            with open(path, encoding='utf-8') as handle:
                text = handle.read()
            for number, kind in finder(text):
                bad += 1
                print('%s:%d: %s' % (os.path.relpath(path, ROOT), number, kind))
    print('checked %d source files, %d comments found' % (checked, bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
