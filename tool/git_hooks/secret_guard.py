#!/usr/bin/env python3
"""Keeps baked-in secrets out of git. Entry point: tool/git_hooks/secret_guard.sh.

Baked-in secrets (keys the app ships inside its binary) live in untracked,
gitignored `fushi/lib/**/*_secret.dart` files; only the `*_secret.example.dart`
templates next to them are tracked, with empty values
(fushi/tool/baked_secrets.dart materializes the targets; CI's
provide-baked-secrets writes the real values). The old scheme -- a tracked
placeholder hidden with `git update-index --skip-worktree` -- leaked twice
(merge commits 5fd180a60b and 28ddd5347e; docs/bugs/BUG-5786-secret-files-tracked.md).

What is checked ("a source" = the index, or one commit):
  1. no path named `*_secret.dart` is added or changed;
  2. a template lives under fushi/lib/ and the source's own .gitignore (the
     index or commit copy, never the working tree) has the line
     `/fushi/lib/**/*_secret.dart` (so its target is ignored), checked when a
     template or the .gitignore changes;
  3. a template holds no non-empty string literal (Dart lexing: raw, triple
     quoted, adjacent strings) and no credential-shaped token in its comments;
  4. no added / changed file assigns a non-empty string literal to a constant
     a template declares (kBuiltinTmdbApiKey, kGoogleOAuthClientSecret, ...),
     whatever the file is called;
  5. no added / changed text contains a Google OAuth client secret (GOCSPX-).

Modes:
  staged             the index entries that differ from HEAD (pre-commit and
                     pre-merge-commit hooks)
  tree               every entry of the index
  range BASE HEAD    every commit in BASE..HEAD, each against its first parent
                     (history: a value committed and deleted again still
                     reaches the public history through a real merge)
  ci BASE            tree, plus range BASE HEAD when BASE is a commit
                     (history-guard.yml; locally pre_push_check passes the
                     merge base)
Exit 0 clean, 1 a rule broken, 64 usage.
Guard of this script: fushi/test/build/baked_secret_files_untracked_guard_test.dart.
"""

from __future__ import annotations

import os
import re
import subprocess
import sys

TEMPLATE_SUFFIX = '_secret.example.dart'
TARGET_SUFFIX = '_secret.dart'
IGNORE_LINE = '/fushi/lib/**/*_secret.dart'
GOOGLE_SECRET = re.compile(r'GOCSPX-[A-Za-z0-9_-]{20,}')
# A credential-shaped run in a template comment: long, letters and digits.
CREDENTIAL_TOKEN = re.compile(r'[A-Za-z0-9_-]{16,}')
CONST_DECL = re.compile(r'\bconst\s+String\s+([A-Za-z_$][\w$]*)\s*=')


def git(*args: str, binary: bool = False) -> bytes | str:
    out = subprocess.run(
        ['git', *args], check=True, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    ).stdout
    return out if binary else out.decode('utf-8', 'replace')


def git_ok(*args: str) -> bool:
    return subprocess.run(
        ['git', *args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    ).returncode == 0


def split_z(raw: str) -> list[str]:
    return [p for p in raw.split('\0') if p]


class Source:
    """The index (rev ':') or one commit: its paths and blobs."""

    def __init__(self, label: str, rev: str | None) -> None:
        self.label = label
        self.rev = rev  # None = the index

    def all_paths(self) -> list[str]:
        if self.rev is None:
            return split_z(git('ls-files', '-z'))
        return split_z(git('ls-tree', '-r', '-z', '--name-only', self.rev))

    def blob(self, path: str) -> str | None:
        spec = f':{path}' if self.rev is None else f'{self.rev}:{path}'
        r = subprocess.run(
            ['git', 'cat-file', 'blob', spec], stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        if r.returncode != 0:
            return None
        return r.stdout.decode('utf-8', 'replace')

    def grep(self, patterns: list[str], paths: list[str], *,
             fixed: bool) -> list[str]:
        """Paths among [paths] whose text matches any of [patterns]
        (fixed strings, or extended regexes)."""
        if not paths:
            return []
        # Every pattern goes in as `-e`: git grep stops parsing options at the
        # first bare argument, so a bare pattern would turn a later `--cached`
        # into a tree name and the search into an error.
        cmd = ['git', 'grep', '-I', '-l', '-F' if fixed else '-E']
        for pat in patterns:
            cmd += ['-e', pat]
        cmd += ['--cached'] if self.rev is None else [self.rev, '--']
        # Grep the whole source and keep [paths]: a pathspec list as long as
        # the repository's file count would exceed the command line.
        wanted = set(paths)
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        # 0 = matches, 1 = none; anything else is an error that must not read
        # as "clean".
        if r.returncode not in (0, 1):
            raise RuntimeError(f'{" ".join(cmd)} failed: '
                               f'{r.stderr.decode("utf-8", "replace")}')
        hits: list[str] = []
        for line in r.stdout.decode('utf-8', 'replace').splitlines():
            # `git grep <rev>` prefixes the revision.
            if self.rev is not None and line.startswith(f'{self.rev}:'):
                line = line[len(self.rev) + 1:]
            if line in wanted:
                hits.append(line)
        return hits


# --- Dart lexing (just enough: strings, comments, identifiers, `=`) ---------

class Tok:
    __slots__ = ('kind', 'text', 'line')

    def __init__(self, kind: str, text: str, line: int) -> None:
        self.kind = kind  # 'str' | 'comment' | 'id' | 'op'
        self.text = text
        self.line = line


def lex_dart(src: str) -> list[Tok]:
    toks: list[Tok] = []
    i, n, line = 0, len(src), 1
    while i < n:
        c = src[i]
        if c == '\n':
            line += 1
            i += 1
            continue
        if c.isspace():
            i += 1
            continue
        if src.startswith('//', i):
            j = src.find('\n', i)
            j = n if j < 0 else j
            toks.append(Tok('comment', src[i:j], line))
            i = j
            continue
        if src.startswith('/*', i):
            depth, j = 1, i + 2
            while j < n and depth:
                if src.startswith('/*', j):
                    depth, j = depth + 1, j + 2
                elif src.startswith('*/', j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            toks.append(Tok('comment', src[i:j], line))
            line += src.count('\n', i, j)
            i = j
            continue
        raw = False
        k = i
        if c in 'rR' and k + 1 < n and src[k + 1] in '\'"':
            raw, k = True, k + 1
        if src[k] in '\'"':
            q = src[k]
            triple = src.startswith(q * 3, k)
            delim = q * 3 if triple else q
            j = k + len(delim)
            body: list[str] = []
            while j < n and not src.startswith(delim, j):
                if not raw and src[j] == '\\' and j + 1 < n:
                    body.append(src[j:j + 2])
                    j += 2
                    continue
                if not triple and src[j] == '\n':
                    break  # unterminated; stop at the line end
                body.append(src[j])
                j += 1
            end = min(n, j + len(delim))
            toks.append(Tok('str', ''.join(body), line))
            line += src.count('\n', i, end)
            i = end
            continue
        if c.isalpha() or c in '_$':
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] in '_$'):
                j += 1
            toks.append(Tok('id', src[i:j], line))
            i = j
            continue
        if c == '=' and src.startswith(('==', '=>'), i):
            toks.append(Tok('op', src[i:i + 2], line))
            i += 2
            continue
        toks.append(Tok('op', c, line))
        i += 1
    return toks


def non_empty_assignments(src: str, names: set[str]) -> list[tuple[str, int]]:
    """(name, line) for each `name = <non-empty string literal(s)>`."""
    toks = [t for t in lex_dart(src) if t.kind != 'comment']
    out: list[tuple[str, int]] = []
    for i, t in enumerate(toks):
        if t.kind != 'id' or t.text not in names:
            continue
        if i + 1 >= len(toks) or toks[i + 1].kind != 'op' or toks[i + 1].text != '=':
            continue
        j = i + 2
        value = ''
        while j < len(toks) and toks[j].kind == 'str':
            value += toks[j].text
            j += 1
        if j > i + 2 and value != '':
            out.append((t.text, t.line))
    return out


def template_problems(src: str) -> list[tuple[int, str]]:
    out: list[tuple[int, str]] = []
    for t in lex_dart(src):
        if t.kind == 'str' and t.text != '':
            out.append((t.line, 'non-empty string literal'))
        elif t.kind == 'comment':
            for m in CREDENTIAL_TOKEN.finditer(t.text):
                tok = m.group(0)
                if re.search(r'[A-Za-z]', tok) and re.search(r'\d', tok):
                    out.append((t.line, 'credential-shaped token in a comment'))
                    break
    return out


# --- checks -----------------------------------------------------------------

def check(source: Source, paths: list[str], problems: list[str]) -> None:
    def report(path: str, line: int | None, msg: str) -> None:
        where = f'{path}:{line}' if line else path
        problems.append(f'[{source.label}] {where}: {msg}')

    everything = source.all_paths()
    templates = [p for p in everything if p.endswith(TEMPLATE_SUFFIX)]
    names: set[str] = set()
    for t in templates:
        names.update(CONST_DECL.findall(source.blob(t) or ''))
    gitignore = (source.blob('.gitignore') or '').splitlines()
    ignored = any(l.strip() == IGNORE_LINE for l in gitignore)
    if '.gitignore' in paths and templates and not ignored:
        report('.gitignore', None, f'drops `{IGNORE_LINE}` while templates '
               'exist, so their real-value targets could be committed')

    for path in paths:
        base = path.rsplit('/', 1)[-1]
        if base.endswith(TARGET_SUFFIX):
            report(path, None, 'a baked-in secret file is tracked; it must stay '
                   f"untracked: git rm --cached -- '{path}' (the file stays, "
                   '.gitignore covers it)')
        elif base.endswith(TEMPLATE_SUFFIX):
            if not path.startswith('fushi/lib/'):
                report(path, None, 'a template must live under fushi/lib/, '
                       'where .gitignore covers its target')
            elif not ignored:
                report(path, None, f'.gitignore lacks `{IGNORE_LINE}`, so the '
                       "template's real-value target could be committed")
            for line, what in template_problems(source.blob(path) or ''):
                report(path, line, f'{what}; a template holds empty values '
                       'only, real values go in the untracked '
                       f'{base[:-len(".example.dart")]}.dart')

    # Rule 4: any file assigning a template's constant a non-empty literal.
    if names:
        dart = [p for p in paths if p.endswith('.dart')]
        for path in source.grep(sorted(names), dart, fixed=True):
            for name, line in non_empty_assignments(source.blob(path) or '',
                                                     names):
                report(path, line, f'assigns a non-empty value to {name}, a '
                       'baked-in secret constant; real values live only in '
                       'the untracked *_secret.dart')

    # Rule 5: Google OAuth client secret anywhere.
    for path in source.grep([GOOGLE_SECRET.pattern], paths, fixed=False):
        text = source.blob(path) or ''
        m = GOOGLE_SECRET.search(text)
        line = text.count('\n', 0, m.start()) + 1 if m else None
        report(path, line, 'contains a Google OAuth client secret (GOCSPX-); '
               'keep it in the untracked google_oauth_secret.dart')


def changed_in_commit(commit: str) -> list[str]:
    parents = git('rev-list', '--parents', '-n', '1', commit).split()[1:]
    if not parents:
        return split_z(git('ls-tree', '-r', '-z', '--name-only', commit))
    return split_z(git('diff', '--name-only', '-z', '--no-renames',
                       '--diff-filter=ACMT', parents[0], commit))


def check_range(base: str, head: str, problems: list[str]) -> None:
    commits = git('rev-list', '--reverse', f'{base}..{head}').split()
    for c in commits:
        check(Source(c[:10], c), changed_in_commit(c), problems)


def main(argv: list[str]) -> int:
    os.chdir(git('rev-parse', '--show-toplevel').strip())
    mode = argv[0] if argv else ''
    problems: list[str] = []
    if mode == 'staged' and len(argv) == 1:
        paths = split_z(git('diff', '--cached', '--name-only', '-z',
                            '--no-renames', '--diff-filter=ACMT'))
        check(Source('staged', None), paths, problems)
    elif mode == 'tree' and len(argv) == 1:
        src = Source('index', None)
        check(src, src.all_paths(), problems)
    elif mode == 'range' and len(argv) == 3:
        check_range(argv[1], argv[2], problems)
    elif mode == 'ci' and len(argv) == 2:
        src = Source('index', None)
        check(src, src.all_paths(), problems)
        base = argv[1]
        if base and set(base) != {'0'} and git_ok('cat-file', '-e',
                                                  f'{base}^{{commit}}'):
            check_range(base, 'HEAD', problems)
        else:
            print(f"secret guard (ci): base '{base}' is not a commit here; "
                  'checked the tree only')
    else:
        print('usage: bash tool/git_hooks/secret_guard.sh '
              'staged | tree | range BASE HEAD | ci BASE', file=sys.stderr)
        return 64

    if not problems:
        print(f'secret guard ({mode}): no baked-in secret in git')
        return 0
    for p in problems:
        if os.environ.get('GITHUB_ACTIONS'):
            print(f'::error title=Secret guard::{p}')
        else:
            print(f'secret guard ({mode}): {p}', file=sys.stderr)
    return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
