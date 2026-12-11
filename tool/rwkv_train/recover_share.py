"""Identity recovery helper (README "Backing up and recovering the identity").

Two commands, both runnable with any Python 3.10+ that has ``pyrage`` (``pip install pyrage==1.4.0``);
the toolkit's training venv is not needed:

``decrypt`` — run by a share *holder* on their own machine::

    python -I recover_share.py decrypt <name>.share.age -i <age identity file> [--manifest manifest.json]
                                       [--to <restore recipient age1...>]

  Decrypts the holder's share with their own age identity. With ``--to`` (the recipient the training
  machine published in ``public\\restore\\recipient.txt`` after a ``restore_prepare`` job) it prints the share
  re-encrypted to that key as armored age, never the share itself — this is the recommended path: the share
  plaintext then exists only in this process and in the training job. Without ``--to`` it prints the share
  text. Hardware / plugin identities (``AGE-PLUGIN-…``, e.g. YubiKey) cannot be used from here; the script
  prints the exact ``age`` CLI command instead.

``make-job`` — run by the operator on the training machine::

    python -I recover_share.py make-job --manifest manifest.json --out D:\\fushi-train\\jobs\\pending\\restore-identity.json
                                        <share-1.txt> <share-2.txt> ...

  Writes the ``restore_identity`` job (UTF-8, no BOM, refuses to overwrite). Each share file holds what a
  holder sent: armored age (from ``decrypt --to``) or a plain share line.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from fushi_rwkv_train import shamir  # noqa: E402  (dependency-free module)

ARMOR_BEGIN = "-----BEGIN AGE ENCRYPTED FILE-----"
JOB_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,80}\.json$")


def _identities(path: Path) -> tuple[list, list[str]]:
    import pyrage

    x25519, plugin = [], []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("AGE-SECRET-KEY-1"):
            x25519.append(pyrage.x25519.Identity.from_str(line))
        elif line.startswith("AGE-PLUGIN-"):
            plugin.append(line)
        else:
            raise SystemExit(f"{path}: unsupported identity line (only age X25519 or AGE-PLUGIN- identities)")
    return x25519, plugin


def _check_manifest(share: shamir.Share, manifest_path: Path | None) -> None:
    if manifest_path is None:
        return
    man = json.loads(manifest_path.read_text(encoding="utf-8"))
    if (share.set_id, share.k, share.n) != (man.get("setId"), man.get("threshold"), len(man.get("holders") or [])):
        raise SystemExit("this share does not belong to the backup set described by the manifest")


def cmd_decrypt(args: argparse.Namespace) -> int:
    import pyrage

    to = None
    if args.to:
        try:
            to = pyrage.x25519.Recipient.from_str(args.to.strip())
        except pyrage.RecipientError:
            raise SystemExit("--to must be the age1... recipient from public\\restore\\recipient.txt") from None
    x25519, plugin = _identities(args.identity)
    if not x25519:
        if not plugin:
            raise SystemExit(f"{args.identity}: no identity found")
        cmd = f'age --decrypt -i "{args.identity}" "{args.share}"'
        if args.to:
            cmd += f" | age --encrypt --armor -r {args.to.strip()}"
        sys.stderr.write("Plugin / hardware identity: decrypt with the age CLI (age-plugin-* must be on PATH):\n")
        print(cmd)
        return 2
    try:
        text = pyrage.decrypt(args.share.read_bytes(), x25519).decode("ascii").strip()
    except pyrage.DecryptError:
        raise SystemExit("decryption failed: this share was not encrypted to the given identity") from None
    share = shamir.Share.parse(text)
    _check_manifest(share, args.manifest)
    if to is not None:
        sys.stdout.write(pyrage.encrypt(text.encode("ascii"), [to], armored=True).decode("ascii").replace("\r\n", "\n"))
        return 0
    sys.stderr.write("Plain share follows. It is key material: send it only over a private channel, and prefer --to.\n")
    print(share.to_text())
    return 0


def cmd_make_job(args: argparse.Namespace) -> int:
    if not JOB_NAME_RE.match(args.out.name):
        raise SystemExit("--out file name must match [A-Za-z0-9][A-Za-z0-9_.-]*.json (the runner rejects others)")
    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    shares = []
    for p in args.shares:
        text = p.read_text(encoding="utf-8").strip()
        if not text.startswith(ARMOR_BEGIN):
            shamir.Share.parse(text)  # fail here, not in the job, on a garbled paste
        shares.append(text)
    doc = {"kind": "restore_identity", "config": {"manifest": manifest, "shares": shares}}
    fd = os.open(args.out, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0), 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(json.dumps(doc, ensure_ascii=True).encode("ascii"))
    print(f"wrote {args.out}")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="recover_share.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("decrypt", help="holder: decrypt your share (optionally re-encrypt it to the restore key)")
    d.add_argument("share", type=Path)
    d.add_argument("-i", "--identity", type=Path, required=True)
    d.add_argument("--manifest", type=Path)
    d.add_argument("--to", help="restore recipient (public\\restore\\recipient.txt on the training machine)")
    m = sub.add_parser("make-job", help="operator: write the restore_identity job file")
    m.add_argument("--manifest", type=Path, required=True)
    m.add_argument("--out", type=Path, required=True)
    m.add_argument("shares", type=Path, nargs="+")
    args = ap.parse_args(argv)
    return cmd_decrypt(args) if args.cmd == "decrypt" else cmd_make_job(args)


if __name__ == "__main__":
    sys.exit(main())
