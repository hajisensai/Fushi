#!/usr/bin/env python3
"""Print the path-filter fragment for the headless server build (build-multiplatform.yml).

The server job must run when anything the server binary is built from changes. That set is
derived here, not hand-written in the workflow (a hand list drifted: it missed fushi_ffi_view,
fushi_music, ... that the server depends on):

* packages/<p>/ for every package reachable from packages/fushi_server/pubspec.yaml through
  `dependencies:` path entries (transitively; dev_dependencies do not ship);
* native/<crate>/ for every crate in native/crates.json that ships in the server bundle
  (`"server": true`: a library linux-server builds; `"server_helper": true`: a helper executable
  it builds into bundle/bin). A crate whose Dart package the server depends
  on but that is not in the bundle (fushi_music) is not built there;
* those crates' `key_extra_inputs` (their toolchain setup actions).

Output: `packages/(a|b|...)/|native/(x|y|...)/|<input>/|...` (an ERE alternation fragment, no
anchors).
Usage: server_path_filter.py [repo-root]
"""
import json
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


def server_crates() -> list[dict]:
    registry = json.loads((ROOT / 'native' / 'crates.json').read_text(encoding='utf-8'))
    return sorted(
        (c for c in registry['crates'] if c.get('server') is True or c.get('server_helper') is True),
        key=lambda c: c['name'],
    )


def main() -> None:
    packages = server_packages()
    crates = server_crates()
    inputs = sorted({i.rstrip('/') for c in crates for i in c.get('key_extra_inputs', [])})
    parts = [
        f"packages/({'|'.join(packages)})/",
        f"native/({'|'.join(c['name'] for c in crates)})/",
        *(i.replace('.', r'\.') + '/' for i in inputs),
    ]
    print('|'.join(parts))


if __name__ == '__main__':
    main()
