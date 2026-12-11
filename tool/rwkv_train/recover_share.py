"""Identity recovery helper (README "Backing up and recovering the identity").

Two commands, both runnable with any Python 3.10+ (standard library only; the toolkit's training venv is not
needed):

``decrypt`` — run by a share *holder* on their own machine; needs the age CLI >= 1.4 (``age1pq1…`` holder keys)::

    python -I recover_share.py decrypt <name>.share.age -i <age identity file> [--manifest manifest.json]
                                       [--to <restore recipient age1pq1...>] [--age <path to age>]

  Runs ``age --decrypt -i <identity file>`` on the holder's share, reading the share from its stdout into
  this process. With ``--to`` (the recipient the training machine published in ``public\\restore\\recipient.txt``
  after a ``restore_prepare`` job) it pipes the share straight into ``age --encrypt --armor -r <to>`` and
  prints only that armored age text — the recommended path: the share plaintext then exists only in this
  process, in the two age processes' pipes, and in the training job; never in a file. Without ``--to`` it
  prints the share text. The holder's own age setup is used as is (an identity that needs an
  ``age-plugin-*`` works when that plugin is installed).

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
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from fushi_rwkv_train import shamir  # noqa: E402  (dependency-free modules)
from fushi_rwkv_train.agecli import AgeToolError, recipient_kind  # noqa: E402

ARMOR_BEGIN = "-----BEGIN AGE ENCRYPTED FILE-----"
JOB_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,80}\.json$")
MIN_AGE = (1, 4)


def _find_age(explicit: str | None) -> str:
    age = explicit or shutil.which("age")
    if not age:
        raise SystemExit("age CLI not found: install age >= 1.4 (https://age-encryption.org) or pass --age <path>")
    out = subprocess.run([age, "--version"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    m = re.match(rb"v?(\d+)\.(\d+)", out.stdout.strip())
    if out.returncode != 0 or not m or (int(m[1]), int(m[2])) < MIN_AGE:
        raise SystemExit(f"{age}: age >= 1.4 is required (post-quantum age1pq1 keys); got {out.stdout.strip()!r}")
    return age


def _check_manifest(share: shamir.Share, manifest_path: Path | None) -> None:
    if manifest_path is None:
        return
    man = json.loads(manifest_path.read_text(encoding="utf-8"))
    if (share.set_id, share.k, share.n) != (man.get("setId"), man.get("threshold"), len(man.get("holders") or [])):
        raise SystemExit("this share does not belong to the backup set described by the manifest")


def cmd_decrypt(args: argparse.Namespace) -> int:
    to = None
    if args.to:
        to = args.to.strip()
        try:
            if recipient_kind(to) not in ("pq", "x25519"):
                raise AgeToolError("recipient_invalid")
        except AgeToolError:
            raise SystemExit("--to must be the age1... recipient from public\\restore\\recipient.txt") from None
    age = _find_age(args.age)
    dec = subprocess.run([age, "--decrypt", "-i", str(args.identity), str(args.share)],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if dec.returncode != 0:
        sys.stderr.write(dec.stderr.decode("utf-8", "replace"))
        raise SystemExit("decryption failed: is this share encrypted to the given identity?")
    try:
        text = dec.stdout.decode("ascii").strip()
        share = shamir.Share.parse(text)
    except (UnicodeDecodeError, shamir.ShareError):
        raise SystemExit("decrypted data is not a fushi share") from None
    _check_manifest(share, args.manifest)
    if to is not None:
        enc = subprocess.run([age, "--encrypt", "--armor", "-r", to], input=text.encode("ascii"),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        if enc.returncode != 0 or not enc.stdout.startswith(ARMOR_BEGIN.encode("ascii")):
            sys.stderr.write(enc.stderr.decode("utf-8", "replace"))
            raise SystemExit("re-encryption to the restore key failed")
        sys.stdout.write(enc.stdout.decode("ascii").replace("\r\n", "\n"))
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
    d.add_argument("--age", help="path to the age CLI (>= 1.4); default: age on PATH")
    m = sub.add_parser("make-job", help="operator: write the restore_identity job file")
    m.add_argument("--manifest", type=Path, required=True)
    m.add_argument("--out", type=Path, required=True)
    m.add_argument("shares", type=Path, nargs="+")
    args = ap.parse_args(argv)
    return cmd_decrypt(args) if args.cmd == "decrypt" else cmd_make_job(args)


if __name__ == "__main__":
    sys.exit(main())
