"""Regenerate software_package.zip: a tiny "software release" archive with a Unix executable,
a plain file and a relative symlink (the shape of the VOICEVOX / AivisSpeech engine packages).

    python make_software_package.py

Deterministic (fixed timestamps), so re-running leaves the committed fixture unchanged.
"""

import pathlib
import zipfile

_STAMP = (2026, 1, 1, 0, 0, 0)


def _entry(name: str, mode: int) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(name, _STAMP)
    info.create_system = 3  # Unix
    info.external_attr = mode << 16
    return info


def main() -> None:
    out = pathlib.Path(__file__).with_name("software_package.zip")
    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
        z.writestr(_entry("engine/run", 0o100755), b"#!/bin/sh\necho ok\n")
        z.writestr(_entry("engine/lib/libfoo.so.1", 0o100644), b"elf")
        z.writestr(_entry("engine/lib/libfoo.so", 0o120777), b"libfoo.so.1")


if __name__ == "__main__":
    main()
