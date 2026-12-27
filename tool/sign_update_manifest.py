#!/usr/bin/env python3
"""Sign an update manifest so clients can accept it from any mirror (BUG-6456).

  sign_update_manifest.py public-key KEY.pem
      Print the base64 public key to add to kUpdateManifestPublicKeys.

  UPDATE_MANIFEST_SIGNING_KEY="$(cat KEY.pem)" sign_update_manifest.py sign latest-X.json
      Write latest-X.signed.json next to it. No-op when that file already
      carries exactly these manifest bytes.

The signed file is one JSON object, so a caching mirror can never pair a new
manifest with an old signature:

  payload    base64 of the manifest file, byte for byte
  signedAt   ms since epoch; strictly increasing, clients refuse to go back
  signature  base64 P1363 r||s, ECDSA P-256/SHA-256 over
             "fushi-update-manifest-v1\\n<signedAt>\\n" + manifest bytes

The verifier is packages/fushi_engine/lib/updates/update_manifest_signature.dart.
Uses the openssl CLI because the Python standard library has no ECDSA.
Setup and key rotation: docs/agent/release.md.
"""

from __future__ import annotations

import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import time

# DER header of a P-256 SubjectPublicKeyInfo; the 65-byte point follows.
_P256_SPKI = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")
_CLIENT_KEYS = os.path.join(
    os.path.dirname(os.path.abspath(__file__)),
    "../packages/fushi_engine/lib/updates/update_manifest_signature.dart",
)


def _openssl(*args: str, stdin: bytes = b"") -> bytes:
    return subprocess.run(
        ["openssl", *args], input=stdin, stdout=subprocess.PIPE, check=True
    ).stdout


def public_key(pem: str) -> str:
    der = _openssl("pkey", "-in", pem, "-pubout", "-outform", "DER")
    if len(der) != len(_P256_SPKI) + 65 or not der.startswith(_P256_SPKI):
        sys.exit("signing key is not an uncompressed P-256 (prime256v1) key")
    return base64.b64encode(der[len(_P256_SPKI) :]).decode()


def _p1363(der: bytes) -> bytes:
    """DER SEQUENCE{r, s} -> 64-byte r||s (P-256 always fits short lengths)."""
    r_end = 4 + der[3]
    r, s = der[4:r_end], der[r_end + 2 :]
    return b"".join(int.from_bytes(x, "big").to_bytes(32, "big") for x in (r, s))


def _load(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def sign(manifest_path: str, pem: str) -> None:
    # A secret that matches none of the shipped keys would lock every client out
    # of updates. An empty list means clients do not verify yet.
    keys_file = os.environ.get("MANIFEST_CLIENT_KEYS_OVERRIDE", _CLIENT_KEYS)
    with open(keys_file, encoding="utf-8") as f:
        client_keys = re.findall(r"'(B[A-Za-z0-9+/]{86}=)'", f.read())
    own = public_key(pem)
    if client_keys and own not in client_keys:
        sys.exit("signing key is not in the client's kUpdateManifestPublicKeys")

    with open(manifest_path, "rb") as f:
        # A Windows checkout may hold CRLF while git stores (and serves) LF; the
        # payload must be the published bytes.
        manifest = f.read().replace(b"\r\n", b"\n")
    payload = base64.b64encode(manifest).decode()
    out = re.sub(r"\.json$", ".signed.json", manifest_path)
    previous = _load(out)
    if previous.get("payload") == payload:
        print(out + " already signs this manifest; delete it to sign again.")
        return
    # Runner clocks differ; never step back behind what clients already accepted.
    last = previous.get("signedAt")
    signed_at = max(int(time.time() * 1000), last + 1 if isinstance(last, int) else 0)
    message = b"fushi-update-manifest-v1\n%d\n" % signed_at + manifest
    signature = _p1363(_openssl("dgst", "-sha256", "-sign", pem, stdin=message))
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(
            {
                "payload": payload,
                "signedAt": signed_at,
                "signature": base64.b64encode(signature).decode(),
            },
            f,
            indent=2,
        )
        f.write("\n")
    print("Signed " + out + " (signedAt " + str(signed_at) + ").")


def main() -> None:
    if len(sys.argv) != 3 or sys.argv[1] not in ("public-key", "sign"):
        sys.exit(__doc__)
    if sys.argv[1] == "public-key":
        print(public_key(sys.argv[2]))
        return
    # mkstemp creates the file 0600; openssl can only read a key from a file.
    fd, pem = tempfile.mkstemp()
    try:
        with os.fdopen(fd, "w") as f:
            f.write(os.environ["UPDATE_MANIFEST_SIGNING_KEY"] + "\n")
        sign(sys.argv[2], pem)
    finally:
        os.unlink(pem)


if __name__ == "__main__":
    main()
