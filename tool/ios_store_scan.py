#!/usr/bin/env python3
"""Refuse an iOS package that still contains a store-restricted feature.

App Store 2.5.19 (build 32563, 2026-12-01): features that iOS only hides at run
time were still compiled into the binary. The split is described in
docs/agent/ios-store-split.md; the import-graph guard proves it on the source,
this script proves it on the finished .ipa, right before the TestFlight upload.

    python3 tool/ios_store_scan.py build/ios/ipa/fushi.ipa

Any hit of these checks fails:

* Dart libraries. A release AOT snapshot keeps the URI of every library that has a
  class in it, so a restricted source file betrays itself by its own path. The
  restricted paths come from the import-graph guard's kRestrictedPaths, the one
  list there is. (Files with only top-level functions leave no URI; the guard
  covers those.)
* C symbols. What native/crates.json leaves out of iOS (`platforms.ios.without`)
  must not be in any native binary.
* Text in Mach-O files: endpoints and binding names of restricted features.
* Files: resources only restricted features read, libraries that must not ship.

Every hand-written rule matched the last package built before the split
(fushi-3.4.2-debug.38535-ios.ipa): a rule that cannot match proves nothing.
Licence texts are not scanned; they name components without containing them.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import sys
import zipfile

import native_crates

REPO = Path(__file__).resolve().parent.parent
GUARD = REPO / "fushi/test/build/ios_import_graph_guard_test.dart"

APP_BINARY = "Frameworks/App.framework/App"
# A library every build has. If its URI is missing, the snapshot does not keep
# library URIs (e.g. --obfuscate was turned on) and the library check is blind.
SENTINEL_LIBRARY = "package:fushi/src/models/app_model.dart"

MACHO_MAGICS = (
    b"\xcf\xfa\xed\xfe",  # 64-bit
    b"\xce\xfa\xed\xfe",  # 32-bit
    b"\xca\xfe\xba\xbe",  # universal
)


@dataclass(frozen=True)
class TextRule:
    """A string no Mach-O file in the package may contain."""

    needle: str
    reason: str


@dataclass(frozen=True)
class PathRule:
    """A path prefix (relative to the .app) no packaged file may have."""

    prefix: str
    reason: str


# Not rules, because the string is legitimate on iOS:
#   "qbittorrent", "torrent"  download tasks of a paired computer are shown on iOS;
#   bare "mokuro.moe"         engine signature stored in existing libraries;
#   "Hitomi", other sites     names of saved entries (web_comic_site_names.dart);
#   "aacs_*" status labels    error table shared by the whole compute library;
#   "libaacs"                 libbluray / mpv messages, they contain no decryption.
TEXT_RULES: tuple[TextRule, ...] = (
    TextRule("nyaa.si", "built-in torrent index (also matches sukebei.nyaa.si)"),
    TextRule("apibay.org", "built-in torrent index"),
    TextRule("api.knaben.org", "built-in torrent index"),
    TextRule("cf.trackerslist.com", "public BitTorrent tracker list"),
    TextRule("nyaa.tracker.wf", "public BitTorrent tracker"),
    TextRule("https://mokuro.moe", "built-in online manga catalogue endpoint"),
    TextRule("LNReader/lnreader-plugins", "default LNReader plugin repository"),
    TextRule("ht_session_create", "Dart binding or symbol of the torrent engine"),
    TextRule("dvdcss", "CSS decryption: the library, or a reference that loads it"),
)

_ASSETS = "Frameworks/App.framework/flutter_assets/assets/"
PATH_RULES: tuple[PathRule, ...] = (
    PathRule(_ASSETS + "lnreader/", "LNReader plugin host scripts"),
    PathRule(_ASSETS + "tracking_plugins/", "bundled tracking plugins"),
    PathRule(_ASSETS + "web_comic/", "site rules of the web comic importer"),
    PathRule("Frameworks/libdvdcss.framework/", "CSS decryption library"),
)

_LIBRARY = re.compile(rb"package:([a-z0-9_]+)/([A-Za-z0-9_./-]+\.dart)")
_GUARD_LIST = re.compile(r"kRestrictedPaths = <String>\[(.*?)\];", re.DOTALL)
_GUARD_ITEM = re.compile(r"'((?:fushi|packages/[a-z0-9_]+)/lib/[^']*)'")


def restricted_library_prefixes(guard: str) -> tuple[str, ...]:
    """kRestrictedPaths of the import-graph guard as `package:` URI prefixes."""
    block = _GUARD_LIST.search(guard)
    if block is None:
        raise ValueError("kRestrictedPaths not found in the import-graph guard")
    lines = [
        line.strip()
        for line in block[1].splitlines()
        if line.strip() and not line.strip().startswith("//")
    ]
    prefixes: list[str] = []
    for line in lines:
        item = _GUARD_ITEM.fullmatch(line.removesuffix(","))
        if item is None:
            raise ValueError(f"kRestrictedPaths: cannot read {line!r}")
        root, _, path = item[1].partition("/lib/")
        prefixes.append(f"package:{root.rsplit('/', 1)[-1]}/{path}")
    if not prefixes:
        raise ValueError("kRestrictedPaths is empty")
    return tuple(prefixes)


def excluded_symbols(root: Path) -> tuple[str, ...]:
    """The C symbols the native registry leaves out of the iOS build."""
    symbols = {
        symbol
        for crate in native_crates.load(root)
        if (entry := crate.platforms.get("ios")) is not None and entry.without
        for symbol in native_crates.abi_excluded(root, crate, entry.without)
    }
    if not symbols:
        raise ValueError("native/crates.json leaves nothing out of iOS")
    return tuple(sorted(symbols))


def _contains(data: bytes, needle: str) -> bool:
    # Dart stores a string that has any non-Latin-1 character as UTF-16.
    return needle.encode() in data or needle.encode("utf-16-le") in data


def scan(
    ipa: Path, restricted: tuple[str, ...], symbols: tuple[str, ...]
) -> list[str]:
    """Every violation in [ipa], one line each. Raises ValueError when the file
    is not a package these checks can judge."""
    found: list[str] = []
    saw_app = False
    with zipfile.ZipFile(ipa) as archive:
        for info in archive.infolist():
            inside = re.fullmatch(r"Payload/[^/]+\.app/(.+)", info.filename)
            if inside is None or info.is_dir():
                continue
            path = inside[1]
            for rule in PATH_RULES:
                if path.startswith(rule.prefix):
                    found.append(f"file {path}: {rule.reason}")
            data = archive.read(info)
            if not data.startswith(MACHO_MAGICS):
                continue
            for text in TEXT_RULES:
                if _contains(data, text.needle):
                    found.append(f"text {text.needle!r} in {path}: {text.reason}")
            if path != APP_BINARY:
                # Mach-O spells a C symbol with a leading underscore. The Dart snapshot
                # only holds lookup names; its bindings are judged by library.
                found.extend(
                    f"symbol {symbol} in {path}: left out of iOS by native/crates.json"
                    for symbol in symbols
                    if b"_" + symbol.encode() in data
                )
            else:
                saw_app = True
                libraries = {match[0].decode() for match in _LIBRARY.finditer(data)}
                if SENTINEL_LIBRARY not in libraries:
                    raise ValueError(
                        f"{path} has no {SENTINEL_LIBRARY}: library URIs are gone "
                        "(obfuscated or not a release build), nothing can be concluded"
                    )
                found.extend(
                    f"library {library}: restricted by kRestrictedPaths"
                    for library in sorted(libraries)
                    if library.startswith(restricted)
                )
    if not saw_app:
        raise ValueError(f"{ipa}: no {APP_BINARY} (Mach-O) inside")
    return found


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args(argv)
    restricted = restricted_library_prefixes(GUARD.read_text(encoding="utf-8"))
    symbols = excluded_symbols(REPO)
    found = scan(args.ipa, restricted, symbols)
    for line in found:
        print(line)
    if found:
        print(
            f"::error title=Store-restricted code in the iOS package::{len(found)} "
            "finding(s), see docs/agent/ios-store-split.md"
        )
        return 1
    print(
        f"{args.ipa}: clean ({len(restricted)} restricted paths, "
        f"{len(symbols)} symbols, {len(TEXT_RULES)} texts, {len(PATH_RULES)} files)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
