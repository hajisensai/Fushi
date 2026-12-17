#!/usr/bin/env python3
"""Print the Dart-package part of the headless server build's path filter (build-multiplatform.yml).

The server job must run when anything the server binary is built from changes. The Dart packages
are derived here, not hand-written in the workflow (a hand list drifted: it missed fushi_ffi_view,
fushi_music, ... that the server depends on): packages/<p>/ for every package reachable from
packages/fushi_server/pubspec.yaml through `dependencies:` path entries (transitively;
dev_dependencies do not ship).

Native inputs are not here: the workflow's `native_route server linux` derives them from
native/crates.json and names.sh (`tool/native_crates.py route-regex`), the single source for every
platform's native gate.

Output: an ERE fragment for the anchored server package route.
Usage: server_path_filter.py [repo-root]
"""
import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else '.')
SERVER = 'fushi_server'


_TOP_LEVEL_KEY = re.compile(r'([A-Za-z_][\w-]*):(?:\s|#|$)')
_SIBLING_PATH = re.compile(r'\s+path:\s*["\']?\.\./([\w.-]+)')


def dependencies_section(pubspec: str) -> list[str]:
    """Lines of the top-level `dependencies:` mapping (not dev_/dependency_overrides).

    YAML block structure, line by line: the section starts at a column-0 `dependencies:` key and
    runs until the next column-0 key. Blank lines and column-0 comments do not end it (a comment
    between two dependencies is still inside the mapping).
    """
    section: list[str] = []
    inside = False
    for line in pubspec.splitlines():
        top = _TOP_LEVEL_KEY.match(line)
        if top is not None:
            inside = top.group(1) == 'dependencies'
            continue
        if inside:
            section.append(line)
    return section


def path_deps(package: str) -> list[str]:
    text = (ROOT / 'packages' / package / 'pubspec.yaml').read_text(encoding='utf-8')
    return [m.group(1) for line in dependencies_section(text)
            if (m := _SIBLING_PATH.match(line)) is not None]


def server_packages() -> list[str]:
    seen: set[str] = set()
    stack = [SERVER]
    while stack:
        package = stack.pop()
        if package in seen:
            continue
        seen.add(package)
        stack.extend(path_deps(package))
    return sorted(seen)


def server_filter() -> str:
    # grep -E has no negative lookahead. Accept every package path except
    # the literal prefix "test/", including short names and testdata/.
    # Native binding packages keep their full routes from native_route.
    outside_tests = r"([^t]|t($|[^e])|te($|[^s])|tes($|[^t])|test($|[^/]))"
    packages = "|".join(re.escape(name) for name in server_packages())
    # The bundled dictionary smoke runs this suite. The routing guard checks
    # the actual Linux test commands and the suite's relative imports.
    smoke = r"packages/fushi_server/test/dictionary_host_test\.dart$"
    return f"packages/({packages})/{outside_tests}|{smoke}"


def main() -> None:
    print(server_filter())


if __name__ == '__main__':
    main()
