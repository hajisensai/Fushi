"""Copy only exact SHA-256 matches from the current signed Jammy PPA index."""

import hashlib
from pathlib import Path
import re
import sys


def copy_verified(index, source, destination):
    if source.is_symlink() or destination.is_symlink():
        raise ValueError("archive directory must not be a symlink")
    destination.mkdir(exist_ok=True)
    count = total = 0
    for stanza in index.split("\n\n"):
        fields = dict(line.split(": ", 1) for line in stanza.splitlines()
                      if not line.startswith(" ") and ": " in line)
        if not {"Package", "Version", "Architecture", "SHA256"} <= fields.keys():
            continue
        version = fields["Version"].replace(":", "%3a")
        name = f'{fields["Package"]}_{version}_{fields["Architecture"]}.deb'
        if not re.fullmatch(r"[A-Za-z0-9.+~%_-]+\.deb", name):
            continue
        archive = source / name
        if archive.is_symlink() or not archive.is_file():
            continue
        if str(archive.stat().st_size) != fields.get("Size"):
            continue
        data = archive.read_bytes()
        if hashlib.sha256(data).hexdigest() != fields["SHA256"]:
            continue
        target = destination / name
        if target.is_symlink():
            raise ValueError("archive target must not be a symlink")
        target.write_bytes(data)
        count += 1
        total += len(data)
    print(f"Verified {count} GCC archives ({total} bytes) from {source}")
    return count, total


if __name__ == "__main__":
    copy_verified(Path(sys.argv[1]).read_text(encoding="utf-8"),
                  Path(sys.argv[2]), Path(sys.argv[3]))
