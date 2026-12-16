"""Copy only exact SHA-256 matches from the current signed Jammy PPA index."""

import hashlib
from pathlib import Path
import re
import sys


def candidates(index):
    for stanza in index.split("\n\n"):
        fields = {
            k: v for line in stanza.splitlines()
            if not line.startswith(" ") and ": " in line
            for k, v in [line.split(": ", 1)]
        }
        if not {"Package", "Version", "Architecture", "SHA256"} <= fields.keys():
            continue
        version = fields["Version"].replace(":", "%3a")
        name = f'{fields["Package"]}_{version}_{fields["Architecture"]}.deb'
        if not re.fullmatch(r"[A-Za-z0-9.+~%_-]+\.deb", name):
            continue
        yield name, fields


def copy_verified(index, source, destination):
    if source.is_symlink() or destination.is_symlink():
        raise ValueError("archive directory must not be a symlink")
    destination.mkdir(exist_ok=True)
    count = total = 0
    for name, fields in candidates(index):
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
        # Never overwrite a linked inode from a restored cache.
        target.unlink(missing_ok=True)
        with target.open("xb") as output:
            output.write(data)
        count += 1
        total += len(data)
    print(f"Verified {count} GCC archives ({total} bytes) from {source}")
    return count, total


def main(args):
    # The action runs inside RUNNER_TEMP. Only the direction is selectable.
    cache = Path("jammy-gcc14")
    staging = Path("jammy-gcc14-archives")
    if args == ["restore"]:
        copy_verified(sys.stdin.read(), cache, staging)
    elif args == ["save"]:
        copy_verified(sys.stdin.read(), staging, cache)
    else:
        raise SystemExit("expected restore or save")


if __name__ == "__main__":
    main(sys.argv[1:])
