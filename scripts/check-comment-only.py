#!/usr/bin/env python3
"""Check that a change touches comments only (AGENTS.md section 11).

Usage: scripts/check-comment-only.py [BASE]   (default BASE: HEAD, i.e. uncommitted changes)
       scripts/check-comment-only.py origin/main   (everything the branch changed)

Fails if any changed source file differs from BASE in anything but comments.
Use it after a comment or documentation cleanup, before pushing.

C-family (.h .hh .cc .cpp .c .swift .m .mm): removes // and /* */ outside
string/char literals (Swift: also handles triple-quoted strings and nested
block comments). Shell/YAML/Python/CMake: removes whole-line '#' comments and
trailing ' # ...' comments when the '#' is outside quotes. Whitespace is
normalized before comparing.
"""
import re
import subprocess
import sys

C_EXT = ('.h', '.hh', '.hpp', '.cc', '.cpp', '.c', '.swift', '.m', '.mm', '.def')
HASH_EXT = ('.sh', '.yml', '.yaml', '.py', '.cmake', '.txt', '.in')


def strip_c(src: str, swift: bool) -> str:
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        two = src[i:i + 2]
        if swift and src.startswith('"""', i):
            j = src.find('"""', i + 3)
            j = n if j < 0 else j + 3
            out.append(src[i:j]); i = j; continue
        # C++14 digit separator (0x4001'000BU): not a character literal.
        if (c == "'" and not swift and i > 0 and src[i - 1].isalnum()
                and i + 1 < n and src[i + 1].isalnum()):
            out.append(c); i += 1; continue
        if c == '"' or (c == "'" and not swift):
            q = c; j = i + 1
            while j < n and src[j] != q:
                if src[j] == '\\':
                    j += 1
                if src[j:j + 1] == '\n':
                    break
                j += 1
            out.append(src[i:j + 1]); i = j + 1; continue
        if not swift and src.startswith('R"', i):
            m = re.match(r'R"([^(\s]*)\(', src[i:])
            if m:
                end = ')' + m.group(1) + '"'
                j = src.find(end, i)
                j = n if j < 0 else j + len(end)
                out.append(src[i:j]); i = j; continue
        if two == '//':
            j = src.find('\n', i)
            i = n if j < 0 else j
            out.append(' '); continue
        if two == '/*':
            depth, j = 1, i + 2
            while j < n and depth:
                if swift and src.startswith('/*', j):
                    depth += 1; j += 2; continue
                if src.startswith('*/', j):
                    depth -= 1; j += 2; continue
                j += 1
            out.append(' '); i = j; continue
        out.append(c); i += 1
    return ''.join(out)


def strip_hash(src: str) -> str:
    lines = []
    for line in src.splitlines():
        s = line.lstrip()
        if s.startswith('#') and not s.startswith('#!'):
            continue
        # trailing comment: ' #' outside quotes
        q = None
        cut = None
        for k, ch in enumerate(line):
            if q:
                if ch == q:
                    q = None
            elif ch in '"\'':
                q = ch
            elif ch == '#' and k > 0 and line[k - 1] in ' \t':
                cut = k
                break
        lines.append(line[:cut] if cut is not None else line)
    return '\n'.join(lines)


def norm(s: str) -> str:
    return re.sub(r'\s+', ' ', s).strip()


def main() -> int:
    base = sys.argv[1] if len(sys.argv) > 1 else 'HEAD'
    if base != 'HEAD':
        # Against a branch (origin/main), compare with the merge base, so changes that
        # landed on that branch since this one forked are not reported as ours.
        base = subprocess.run(['git', 'merge-base', base, 'HEAD'], capture_output=True, text=True,
                              check=True).stdout.strip()
    files = subprocess.run(['git', 'diff', '--name-only', base, '--diff-filter=M'],
                           capture_output=True, text=True, check=True).stdout.split()
    bad = 0
    checked = 0
    for f in files:
        if f.endswith('.md'):
            continue
        try:
            old = subprocess.run(['git', 'show', f'{base}:{f}'], capture_output=True,
                                 text=True, check=True).stdout
        except subprocess.CalledProcessError:
            continue
        new = open(f, encoding='utf-8').read()
        if f.endswith(C_EXT) or f.endswith(tuple(e + '.in' for e in C_EXT)):
            a, b = strip_c(old, f.endswith('.swift')), strip_c(new, f.endswith('.swift'))
        elif f.endswith(HASH_EXT) or 'CMakeLists' in f:
            a, b = strip_hash(old), strip_hash(new)
        else:
            print(f'SKIP (unknown type) {f}')
            continue
        checked += 1
        if norm(a) != norm(b):
            bad += 1
            na, nb = norm(a), norm(b)
            k = next((i for i in range(min(len(na), len(nb))) if na[i] != nb[i]), min(len(na), len(nb)))
            print(f'CODE CHANGED: {f}\n   old: ...{na[max(0,k-60):k+80]}\n   new: ...{nb[max(0,k-60):k+80]}')
    print(f'checked {checked} files, {bad} with non-comment changes')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
