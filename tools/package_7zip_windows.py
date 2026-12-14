#!/usr/bin/env python3
"""Pack the Windows 7-Zip console (7z.exe + 7z.dll + License.txt) into the zip
that the app downloads when no usable 7-Zip is found at run time.

The official Windows package (ip7z/7zip `7z<ver>-x64.exe`) is an installer that
only 7-Zip itself can unpack, so the app cannot bootstrap from it. This script
repacks the three files `tools/bundle_7za.ps1` extracts from that SHA-256
pinned installer; the result is hosted in the `vendored-binaries` release of
hajisensai/Fushi under a content-addressed name and pinned (size + sha256) in
packages/fushi_engine/lib/utils/archive/seven_zip_tool.dart.

The zip is byte-reproducible: entries are stored (no compression, so the zlib
version does not matter), in a fixed order, with a fixed timestamp and fixed
header fields. Re-running it on the same 7-Zip version must print the sha256
already pinned in seven_zip_tool.dart.

Usage:
  pwsh -File tools/bundle_7za.ps1 -BundleDirectory <dir>
  python3 tools/package_7zip_windows.py <dir>/7za <out dir> --version 26.02
  gh release upload vendored-binaries <out dir>/<printed asset name> --repo hajisensai/Fushi

Bumping 7-Zip: change $Version / $ExpectedSha256 in tools/bundle_7za.ps1, run
the three commands above, then update kSevenZipTool in seven_zip_tool.dart
(version, and url / sizeBytes / sha256 of every platform package).
"""

from __future__ import annotations

import argparse
import hashlib
import sys
import zipfile
from pathlib import Path

MEMBERS = ("7z.dll", "7z.exe", "License.txt")
FIXED_TIME = (1980, 1, 1, 0, 0, 0)


def build(source: Path, out_dir: Path, version: str) -> Path:
    staging = out_dir / f"7zip-{version}-windows-x64.zip"
    out_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(staging, "w", compression=zipfile.ZIP_STORED) as archive:
        for name in MEMBERS:
            data = (source / name).read_bytes()
            info = zipfile.ZipInfo(name, date_time=FIXED_TIME)
            info.compress_type = zipfile.ZIP_STORED
            info.create_system = 0
            info.external_attr = 0
            archive.writestr(info, data)
    digest = hashlib.sha256(staging.read_bytes()).hexdigest()
    target = out_dir / f"{digest[:16]}-{staging.name}"
    staging.replace(target)
    print(f"asset  {target.name}")
    print(f"size   {target.stat().st_size}")
    print(f"sha256 {digest}")
    return target


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", type=Path, help="directory holding 7z.exe, 7z.dll and License.txt")
    parser.add_argument("out_dir", type=Path)
    parser.add_argument("--version", required=True, help="7-Zip version, e.g. 26.02")
    args = parser.parse_args(argv)
    missing = [name for name in MEMBERS if not (args.source / name).is_file()]
    if missing:
        print(f"missing in {args.source}: {', '.join(missing)}", file=sys.stderr)
        return 1
    build(args.source, args.out_dir, args.version)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
