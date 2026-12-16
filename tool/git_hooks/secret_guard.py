#!/usr/bin/env python3
"""Keeps baked-in secrets out of git. Entry point: tool/git_hooks/secret_guard.sh.

Baked-in secrets (keys the app ships inside its binary) live in untracked,
gitignored `fushi/lib/**/*_secret.dart` files; only the `*_secret.example.dart`
templates next to them are tracked, with empty values
(fushi/tool/baked_secrets.dart materializes the targets; CI's
provide-baked-secrets writes the real values). The old scheme -- a tracked
placeholder hidden with `git update-index --skip-worktree` -- leaked twice
(merge commits 5fd180a60b and 28ddd5347e; docs/bugs/BUG-5786-secret-files-tracked.md).

What is checked, per changed file ("a source" = the index, or one commit):
  1. no path named `*_secret.dart` is added or changed;
  2. a template lives under fushi/lib/ and the source's own .gitignore (the
     index or commit copy, never the working tree) has the line
     `/fushi/lib/**/*_secret.dart` (so its target is ignored), checked when a
     template or the .gitignore changes;
  3. a template holds no non-empty string literal (Dart lexing: raw, triple
     quoted, adjacent strings) and no credential-shaped token (letters and
     digits, or 32+ hex digits) in its comments;
  4. no Dart file assigns a non-empty string literal to a constant a template
     declares (kBuiltinTmdbApiKey, kGoogleOAuthClientSecret, ...), whatever
     the file is called;
  5. no text contains a Google OAuth client secret (GOCSPX-...);
  6. no text contains a value from this checkout's own untracked
     `*_secret.dart` files (8+ characters), whatever the file type or constant
     name -- yaml, a map literal, `defaultValue:`. Local only: CI has no real
     values in this job, so there it is rules 1-5.

A finding the parent already had is not reported again: a commit (or the
staged change) is judged on what it introduces. A merge commit is judged only
on files that differ from every parent (`git diff-tree -c`), and only on
findings none of its parents had -- merging a base branch in brings nothing
new, a conflict resolution that writes a real value (28ddd5347e) does.

Modes:
  staged             the index against HEAD (pre-commit / pre-merge-commit;
                     a merge's incoming side counts as new here, so a branch
                     carrying a secret cannot be merged in locally)
  tree               every entry of the index, parents ignored
  range BASE HEAD    every commit in BASE..HEAD (a value committed and
                     deleted again still reaches the public history)
  ci BASE            tree, plus range BASE HEAD. An empty or all-zero BASE
                     (new branch, manual run) checks the tree only; any
                     other BASE that is not a commit here is an error, not a
                     pass (history-guard.yml; pre-push passes the merge base)

Blobs are read only for changed files, through one `git cat-file --batch`;
in a partial clone (CI: filter blob:none) the missing ones are fetched in one
round trip first. A blob git cannot produce is an error, never "empty".
Exit 0 clean, 1 a rule broken or git failed, 64 usage.
Guard of this script: fushi/test/build/baked_secret_files_untracked_guard_test.dart.
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from typing import Callable, Dict, Iterable, List, Optional, Set, Tuple

TEMPLATE_SUFFIX = '_secret.example.dart'
TARGET_SUFFIX = '_secret.dart'
IGNORE_LINE = '/fushi/lib/**/*_secret.dart'
GOOGLE_SECRET = re.compile(r'GOCSPX-[A-Za-z0-9_-]{20,}')
# A credential-shaped run in a template comment: long, letters and digits;
# or a long hex string (an all a-f one has no digit).
CREDENTIAL_TOKEN = re.compile(r'[A-Za-z0-9_-]{16,}')
HEX_TOKEN = re.compile(r'^[0-9A-Fa-f]{32,}$')
CONST_DECL = re.compile(r'\bconst\s+String\s+([A-Za-z_$][\w$]*)\s*=')
LOCAL_VALUE_MIN = 8
ZERO_OID = re.compile(r'^0+$')
EMPTY_TREE = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'


class GuardError(RuntimeError):
    """git could not answer. Never read as "clean"."""


# git subcommands whose output names paths. They run only through git_paths(),
# which forces -z: without it core.quotePath quotes and escapes non-ASCII,
# quote and control characters, the printed name no longer equals the real
# path, and a lookup keyed by path silently skips the file (an earlier version
# let a real value in a file named in Chinese through that way).
PATH_COMMANDS = frozenset({'ls-files', 'ls-tree', 'diff-tree', 'diff-index',
                           'diff', 'grep', 'log', 'show', 'status'})


def git(*args: str, stdin: Optional[str] = None) -> str:
    if args and args[0] in PATH_COMMANDS:
        raise AssertionError(f'git {args[0]} names paths: use git_paths()')
    r = subprocess.run(
        ['git', *args],
        input=None if stdin is None else stdin.encode('utf-8'),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    if r.returncode != 0:
        raise GuardError(f'git {" ".join(args[:4])} ... failed: '
                         f'{r.stderr.decode("utf-8", "replace").strip()}')
    return r.stdout.decode('utf-8', 'replace')


def git_paths(sub: str, *args: str, stdin: Optional[str] = None,
              ok: Tuple[int, ...] = (0,)) -> List[str]:
    """The one way to run a git command that names paths: always -z, output
    split at NUL (empty fields dropped). Exit codes outside [ok] raise."""
    assert sub in PATH_COMMANDS, sub
    r = subprocess.run(
        ['git', sub, '-z', *args],
        input=None if stdin is None else stdin.encode('utf-8'),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    if r.returncode not in ok:
        raise GuardError(f'git {sub} {" ".join(args[:3])} ... failed: '
                         f'{r.stderr.decode("utf-8", "replace").strip()}')
    return split_z(r.stdout.decode('utf-8', 'replace'))


def git_ok(*args: str) -> bool:
    return subprocess.run(
        ['git', *args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    ).returncode == 0


def split_z(raw: str) -> List[str]:
    return [p for p in raw.split('\0') if p]


def is_template(path: str) -> bool:
    return path.endswith(TEMPLATE_SUFFIX)


def is_target(path: str) -> bool:
    return path.endswith(TARGET_SUFFIX)


# --- blobs ------------------------------------------------------------------

class Blobs:
    """One long-lived `git cat-file --batch`; blobs by object id, cached."""

    def __init__(self) -> None:
        self._proc: Optional[subprocess.Popen] = None
        self._cache: Dict[str, bytes] = {}

    def read(self, oid: str) -> bytes:
        hit = self._cache.get(oid)
        if hit is not None:
            return hit
        if self._proc is None:
            self._proc = subprocess.Popen(
                ['git', 'cat-file', '--batch'],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            )
        p = self._proc
        assert p.stdin is not None and p.stdout is not None
        p.stdin.write(oid.encode('ascii') + b'\n')
        p.stdin.flush()
        header = p.stdout.readline().decode('utf-8', 'replace').split()
        if len(header) != 3 or header[1] != 'blob':
            raise GuardError(f'cannot read blob {oid}: '
                             f'{" ".join(header) or "no answer from git"}')
        size = int(header[2])
        data = p.stdout.read(size)
        p.stdout.read(1)
        if len(data) != size:
            raise GuardError(f'blob {oid}: short read')
        self._cache[oid] = data
        return data

    def text(self, oid: str) -> Optional[str]:
        """The blob as text; None for a binary blob."""
        data = self.read(oid)
        if b'\0' in data[:8000]:
            return None
        return data.decode('utf-8', 'replace')

    def prefetch(self, oids: Iterable[str]) -> None:
        """In a partial clone, fetch the missing blobs in one round trip
        instead of one lazy fetch per blob. Best effort: what this does not
        fetch, read() still gets through git's lazy fetch, or raises."""
        remote = subprocess.run(
            ['git', 'config', '--get', 'extensions.partialclone'],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        ).stdout.decode().strip()
        want = sorted({o for o in oids if o not in self._cache})
        if not want:
            return
        if not remote:
            # Modern filtered checkouts may record only remote.<name>.promisor.
            # Without it each historical blob incurs a separate lazy fetch.
            config = subprocess.run(
                ['git', 'config', '--bool', '--get-regexp', r'^remote\..+\.promisor$'],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            )
            candidates = [line[7:-len('.promisor true')]
                          for line in config.stdout.decode('utf-8', 'replace').splitlines()
                          if line.endswith('.promisor true')]
            # Let Git choose if there is more than one source.
            if len(candidates) != 1:
                return
            remote = candidates[0]
        check = subprocess.run(
            ['git', 'cat-file', '--batch-check'],
            input=('\n'.join(want) + '\n').encode('ascii'),
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            env=dict(os.environ, GIT_NO_LAZY_FETCH='1'),
        ).stdout.decode('utf-8', 'replace')
        missing = [l.split()[0] for l in check.splitlines()
                   if l.endswith(' missing')]
        if not missing:
            return
        subprocess.run(
            ['git', '-c', 'fetch.negotiationAlgorithm=noop', 'fetch',
             '--no-tags', '--no-write-fetch-head', '--recurse-submodules=no',
             '--filter=blob:none', '--stdin', remote],
            input=('\n'.join(missing) + '\n').encode('ascii'),
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )


BLOBS = Blobs()


# --- raw diffs --------------------------------------------------------------

# (path, blob id in the source, blob id in each parent or None if absent)
Item = Tuple[str, str, List[Optional[str]]]


def parse_raw(toks: List[str]) -> Dict[Optional[str], List[Item]]:
    """`git diff-tree -c --raw -z [--stdin]` / `git diff-index --raw -z`
    fields (from git_paths) -> {commit id (None without headers): items}.
    Deletions and submodules are dropped."""
    res: Dict[Optional[str], List[Item]] = {}
    cur: Optional[str] = None
    i = 0
    while i < len(toks):
        t = toks[i]
        if not t:
            i += 1
            continue
        if not t.startswith(':'):
            cur = t.strip()
            res.setdefault(cur, [])
            i += 1
            continue
        n = len(t) - len(t.lstrip(':'))
        fields = t[n:].split()
        modes, oids = fields[:n + 1], fields[n + 1:2 * n + 2]
        path = toks[i + 1]
        i += 2
        if ZERO_OID.match(oids[-1]) or modes[-1].startswith('160'):
            continue
        parents = [None if ZERO_OID.match(o) else o for o in oids[:-1]]
        res.setdefault(cur, []).append((path, oids[-1], parents))
    return res


def tree_blobs(rev: str) -> Dict[str, str]:
    """path -> blob id of every blob in a commit."""
    out: Dict[str, str] = {}
    for entry in git_paths('ls-tree', '-r', '--full-tree', rev):
        meta, path = entry.split('\t', 1)
        mode, kind, oid = meta.split()
        if kind == 'blob':
            out[path] = oid
    return out


def index_blobs() -> Dict[str, str]:
    """path -> blob id of every index entry (stage 0, else the highest)."""
    out: Dict[str, str] = {}
    for entry in git_paths('ls-files', '-s'):
        meta, path = entry.split('\t', 1)
        mode, oid, stage = meta.split()
        if mode.startswith('160'):
            continue
        if stage == '0' or path not in out:
            out[path] = oid
    return out


def template_names(oids: Iterable[str]) -> Set[str]:
    names: Set[str] = set()
    for oid in oids:
        names.update(CONST_DECL.findall(BLOBS.text(oid) or ''))
    return names


def has_ignore_line(gitignore_oid: Optional[str]) -> bool:
    if gitignore_oid is None:
        return False
    text = BLOBS.text(gitignore_oid) or ''
    return any(l.strip() == IGNORE_LINE for l in text.splitlines())


# --- local real values ------------------------------------------------------

def local_values(root: str) -> Dict[str, str]:
    """value -> file, for each 8+ character string literal in this
    checkout's untracked `fushi/lib/**/*_secret.dart` (the real values)."""
    out: Dict[str, str] = {}
    lib = os.path.join(root, 'fushi', 'lib')
    for dirpath, _dirs, files in os.walk(lib):
        for f in files:
            if not is_target(f):
                continue
            full = os.path.join(dirpath, f)
            rel = os.path.relpath(full, root).replace(os.sep, '/')
            try:
                src = open(full, encoding='utf-8', errors='replace').read()
            except OSError as e:
                raise GuardError(f'cannot read {rel}: {e}')
            for t in lex_dart(src):
                if t.kind == 'str' and len(t.text) >= LOCAL_VALUE_MIN:
                    out[t.text] = rel
    return out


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


def non_empty_assignments(src: str,
                          names: Set[str]) -> List[Tuple[str, int, str]]:
    """(name, line, value) for each `name = <non-empty string literal(s)>`."""
    toks = [t for t in lex_dart(src) if t.kind != 'comment']
    out: List[Tuple[str, int, str]] = []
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
            out.append((t.text, t.line, value))
    return out


def template_problems(src: str) -> List[Tuple[int, str, str]]:
    """(line, what, offending text) for a template's non-empty literals and
    credential-shaped comment tokens."""
    out: List[Tuple[int, str, str]] = []
    for t in lex_dart(src):
        if t.kind == 'str' and t.text != '':
            out.append((t.line, 'non-empty string literal', t.text))
        elif t.kind == 'comment':
            for m in CREDENTIAL_TOKEN.finditer(t.text):
                tok = m.group(0)
                mixed = re.search(r'[A-Za-z]', tok) and re.search(r'\d', tok)
                if mixed or HEX_TOKEN.match(tok):
                    out.append((t.line, 'credential-shaped token in a comment',
                                tok))
    return out


# --- findings ---------------------------------------------------------------

class Finding:
    __slots__ = ('key', 'line', 'msg')

    def __init__(self, key: tuple, line: Optional[int], msg: str) -> None:
        self.key = key  # what makes it "the same finding" in a parent
        self.line = line
        self.msg = msg


class Context:
    """What one source knows beyond the file at hand."""

    def __init__(self, label: str, names: Set[str],
                 values: Dict[str, str],
                 ignored: Callable[[], bool],
                 has_templates: Callable[[], bool]) -> None:
        self.label = label
        self.names = names
        self.values = values
        self.ignored = ignored
        self.has_templates = has_templates


def line_of(text: str, index: int) -> int:
    return text.count('\n', 0, index) + 1


def content_findings(path: str, text: str, ctx: Context) -> List[Finding]:
    out: List[Finding] = []
    base = path.rsplit('/', 1)[-1]
    if is_template(path):
        for line, what, bad in template_problems(text):
            out.append(Finding(
                ('template', what, bad), line,
                f'{what}; a template holds empty values only, real values go '
                f'in the untracked {base[:-len(".example.dart")]}.dart'))
    # Lexing is the slow part: only files that mention a name at all.
    if path.endswith('.dart') and any(n in text for n in ctx.names):
        for name, line, value in non_empty_assignments(text, ctx.names):
            out.append(Finding(
                ('assign', name, value), line,
                f'assigns a non-empty value to {name}, a baked-in secret '
                'constant; real values live only in the untracked '
                '*_secret.dart'))
    for m in GOOGLE_SECRET.finditer(text):
        out.append(Finding(
            ('google', m.group(0)), line_of(text, m.start()),
            'contains a Google OAuth client secret (GOCSPX-); keep it in the '
            'untracked google_oauth_secret.dart'))
    for value, origin in ctx.values.items():
        at = text.find(value)
        if at >= 0:
            out.append(Finding(
                ('local', value), line_of(text, at),
                f'contains a real value from the local {origin} (not '
                'printed); real values live only in the untracked file'))
    return out


def check_items(items: List[Item], ctx: Context, problems: List[str],
                read: Optional[Set[str]] = None) -> None:
    """[read]: when given, only these paths (and templates) are read for the
    content rules (tree mode prefilters with git grep)."""

    def report(path: str, line: Optional[int], msg: str) -> None:
        where = f'{path}:{line}' if line else path
        problems.append(f'[{ctx.label}] {where}: {msg}')

    paths = {p for p, _, _ in items}
    if '.gitignore' in paths and not ctx.ignored() and ctx.has_templates():
        report('.gitignore', None, f'drops `{IGNORE_LINE}` while templates '
               'exist, so their real-value targets could be committed')

    for path, oid, parents in items:
        base = path.rsplit('/', 1)[-1]
        if is_target(base):
            report(path, None, 'a baked-in secret file is tracked; it must '
                   f"stay untracked: git rm --cached -- '{path}' (the file "
                   'stays, .gitignore covers it)')
        elif is_template(base):
            if not path.startswith('fushi/lib/'):
                report(path, None, 'a template must live under fushi/lib/, '
                       'where .gitignore covers its target')
            elif not ctx.ignored():
                report(path, None, f'.gitignore lacks `{IGNORE_LINE}`, so '
                       "the template's real-value target could be committed")
        if read is not None and path not in read and not is_template(path):
            continue
        text = BLOBS.text(oid)
        if text is None:
            continue
        found = content_findings(path, text, ctx)
        if not found:
            continue
        inherited: Set[tuple] = set()
        for parent in parents:
            if parent is None:
                continue
            ptext = BLOBS.text(parent)
            if ptext is not None:
                inherited.update(f.key for f in
                                 content_findings(path, ptext, ctx))
        seen: Set[tuple] = set()
        for f in found:
            if f.key in inherited or f.key in seen:
                continue
            seen.add(f.key)
            report(path, f.line, f.msg)


# --- modes ------------------------------------------------------------------

def index_context(label: str, entries: Dict[str, str],
                  values: Dict[str, str]) -> Context:
    templates = [o for p, o in entries.items() if is_template(p)]
    names = template_names(templates)
    ignored = has_ignore_line(entries.get('.gitignore'))
    return Context(label, names, values, lambda: ignored,
                   lambda: bool(templates))


def check_staged(problems: List[str], values: Dict[str, str]) -> None:
    entries = index_blobs()
    head = 'HEAD' if git_ok('rev-parse', '-q', '--verify', 'HEAD') \
        else EMPTY_TREE
    raw = git_paths('diff-index', '--cached', '-r', '--no-renames',
                    '--no-abbrev', head)
    items = parse_raw(raw).get(None, [])
    BLOBS.prefetch([o for _, o, _ in items])
    check_items(items, index_context('staged', entries, values), problems)


def check_tree(problems: List[str], values: Dict[str, str]) -> None:
    entries = index_blobs()
    ctx = index_context('index', entries, values)
    items: List[Item] = [(p, o, []) for p, o in entries.items()]
    check_items(items, ctx, problems, prefilter(ctx, values, set(entries)))


def prefilter(ctx: Context, values: Dict[str, str],
              paths: Set[str]) -> Optional[Set[str]]:
    """The index paths worth reading for the content rules, from one git grep
    instead of reading every blob. Only a speed-up, never a pass: if grep
    fails, or names a path that is not an index path exactly (it would mean
    the two disagree on spelling, and a mismatch would skip a file), return
    None, which makes check_items read everything."""
    read: Set[str] = set()
    for fixed, patterns in ((True, sorted(ctx.names | set(values))),
                            (False, [GOOGLE_SECRET.pattern])):
        if not patterns:
            continue
        args = ['--cached', '-I', '-l', '-F' if fixed else '-E']
        for pat in patterns:
            args += ['-e', pat]  # -e: a bare pattern ends option parsing
        try:
            hits = git_paths('grep', *args, ok=(0, 1))  # 1 = no match
        except GuardError as e:
            print(f'secret guard: prefilter failed ({e}); reading every file',
                  file=sys.stderr)
            return None
        if not set(hits) <= paths:
            print('secret guard: prefilter paths do not match the index; '
                  'reading every file', file=sys.stderr)
            return None
        read.update(hits)
    return read


def check_range(base: str, head: str, problems: List[str],
                values: Dict[str, str]) -> None:
    commits = git('rev-list', '--reverse', f'{base}..{head}').split()
    if not commits:
        return
    # One process for the whole range. -c: a merge lists only the files that
    # differ from every parent, with each parent's blob id.
    per = parse_raw(git_paths('diff-tree', '--stdin', '-r', '--no-renames',
                              '--no-abbrev', '-c', '--root',
                              stdin='\n'.join(commits) + '\n'))
    # Template constant names: the templates at both ends plus every template
    # version the range writes.
    end_templates: List[str] = []
    for rev in (base, head):
        end_templates += [o for p, o in tree_blobs(rev).items()
                          if is_template(p)]
    wanted: Set[str] = set(end_templates)
    for items in per.values():
        for path, oid, parents in items:
            wanted.add(oid)
            wanted.update(p for p in parents if p is not None)
    BLOBS.prefetch(wanted)
    names = template_names(end_templates + [
        oid for items in per.values() for p, oid, _ in items
        if is_template(p)])

    for c in commits:
        items = per.get(c, [])
        if not items:
            continue

        def ignored(c: str = c) -> bool:
            entry = git_paths('ls-tree', c, '--', '.gitignore')
            oid = entry[0].split('\t', 1)[0].split()[2] if entry else None
            return has_ignore_line(oid)

        def has_templates(c: str = c) -> bool:
            return any(is_template(p) for p in tree_blobs(c))

        check_items(items, Context(c[:10], names, values, ignored,
                                   has_templates), problems)


def main(argv: List[str]) -> int:
    root = git('rev-parse', '--show-toplevel').strip()
    os.chdir(root)
    mode = argv[0] if argv else ''
    problems: List[str] = []
    try:
        values = local_values(root)
        if mode == 'staged' and len(argv) == 1:
            check_staged(problems, values)
        elif mode == 'tree' and len(argv) == 1:
            check_tree(problems, values)
        elif mode == 'range' and len(argv) == 3:
            check_range(argv[1], argv[2], problems, values)
        elif mode == 'ci' and len(argv) == 2:
            check_tree(problems, values)
            base = argv[1].strip()
            if base == '' or ZERO_OID.match(base):
                print(f"secret guard (ci): no base commit ('{base}'); "
                      'checked the tree only')
            elif git_ok('cat-file', '-e', f'{base}^{{commit}}'):
                check_range(base, 'HEAD', problems, values)
            else:
                problems.append(
                    f"[ci] base '{base}' is not a commit in this clone (a "
                    'force push drops it; fetch-depth: 0 is needed), so the '
                    'pushed commits cannot be checked')
        else:
            print('usage: bash tool/git_hooks/secret_guard.sh '
                  'staged | tree | range BASE HEAD | ci BASE', file=sys.stderr)
            return 64
    except GuardError as e:
        problems.append(f'[git] {e}')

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
