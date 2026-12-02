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

Output: `packages/(a|b|...)/` (an ERE alternation fragment, no anchors).
Usage: server_path_filter.py [repo-root]
"""
import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else '.')
SERVER = 'fushi_server'


def path_deps(package: str) -> list[str]:
    text = (ROOT / 'packages' / package / 'pubspec.yaml').read_text(encoding='utf-8')
    block = re.search(r'^dependencies:\n(.*?)(?=^\S|\Z)', text, re.S | re.M)
    if block is None:
        return []
    return re.findall(r'^\s+path:\s*["\']?\.\./([\w.-]+)', block.group(1), re.M)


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


def main() -> None:
    print(f"packages/({'|'.join(server_packages())})/")


if __name__ == '__main__':
    main()
