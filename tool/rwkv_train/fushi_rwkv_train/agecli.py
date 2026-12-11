"""The one age implementation of the toolkit: the pinned official age v1.4.0 CLI (``age_pin.json``).

Every age operation (identity generation, recipient derivation, encryption to donors' / holders' recipients,
decryption of content and shares) goes through :class:`AgeTool`, so post-quantum ``age1pq1…`` keys (ML-KEM-768
+ X25519 hybrid, the age >= 1.4 default) work everywhere and nothing depends on a second age library.

Rules this module keeps:

* The binaries are found only at ``<root>\\tools\\age\\`` (installed by ``setup_train_account.ps1``,
  Administrators-owned, read + execute for the training account and the operator), never on PATH. Each call
  re-hashes the binary it is about to run against the pin and refuses on any difference.
* Key material and plaintext travel only through pipes: identities go to the CLI on stdin (``-i -``), share /
  content plaintext on stdin or stdout. Nothing secret is written to a file.
* No plugin can run. Recipients are classified in-process (:func:`recipient_kind`) and plugin recipients are
  refused before any process is spawned; identities must be native ``AGE-SECRET-KEY-…`` lines, so ``-i -``
  never names a plugin; and the CLI runs with ``PATH`` = its own directory, which holds only ``age.exe`` and
  ``age-keygen.exe`` (the release zip's ``age-plugin-*`` binaries are not installed).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
import subprocess
import sys
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path
from typing import Any

from .errors import JobRejected

PIN_FILE = Path(__file__).resolve().parent.parent / "age_pin.json"
AGE_EXE = "age.exe"
KEYGEN_EXE = "age-keygen.exe"
AGE_MAGIC = b"age-encryption.org/v1\n"
ARMOR_BEGIN = b"-----BEGIN AGE ENCRYPTED FILE-----"

# Native recipient types the pinned CLI encrypts to without a plugin, with their bech32 payload length.
NATIVE_RECIPIENTS: dict[str, tuple[str, int]] = {
    "age": ("x25519", 32),
    "age1pq": ("pq", 1216),  # ML-KEM-768 encapsulation key (1184) + X25519 (32)
    "age1tag": ("tag", 33),  # compressed P-256 point
    "age1tagpq": ("tagpq", 1249),  # ML-KEM-768 (1184) + uncompressed P-256 point (65)
}
_SECRET_RE = re.compile(r"AGE-SECRET-KEY-(?:PQ-)?1[QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L]{20,200}")
_BECH32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"


class AgeToolError(JobRejected):
    """An age operation failed (``age_failed``) or was refused (recipient / identity checks)."""


class AgeToolBroken(AgeToolError):
    """The pinned binary is missing or differs from the pin: every further age call would fail the same way."""


@lru_cache(maxsize=1)
def load_pin() -> dict[str, Any]:
    pin = json.loads(PIN_FILE.read_text(encoding="ascii"))
    if set(pin["files"]) != {AGE_EXE, KEYGEN_EXE}:
        raise ValueError("age_pin.json must pin exactly age.exe and age-keygen.exe")
    return pin


def _bech32_decode(text: str) -> tuple[str, bytes] | None:
    """BIP-173 bech32 (no length cap, as age uses it); lowercase only. ``None`` if malformed."""
    pos = text.rfind("1")
    if pos < 1 or len(text) - pos < 7 or text != text.lower():
        return None
    hrp, data = text[:pos], text[pos + 1 :]
    if any(not (33 <= ord(c) <= 126) for c in hrp) or any(c not in _BECH32 for c in data):
        return None
    values = [ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp] + [_BECH32.index(c) for c in data]
    chk = 1
    for v in values:
        top = chk >> 25
        chk = (chk & 0x1FFFFFF) << 5 ^ v
        for i, g in enumerate((0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)):
            chk ^= g if (top >> i) & 1 else 0
    if chk != 1:
        return None
    acc = bits = 0
    out = bytearray()
    for w in (_BECH32.index(c) for c in data[:-6]):
        acc, bits = (acc << 5) | w, bits + 5
        if bits >= 8:
            bits -= 8
            out.append((acc >> bits) & 0xFF)
    if bits >= 5 or acc & ((1 << bits) - 1):
        return None  # non-zero padding
    return hrp, bytes(out)


def recipient_kind(text: Any) -> str:
    """Classify an age recipient in-process: ``x25519`` / ``pq`` / ``tag`` / ``tagpq``.

    Raises :class:`AgeToolError` ``recipient_invalid`` for anything malformed (incl. SSH keys) and
    ``recipient_plugin_unsupported`` for a well-formed plugin recipient (``age1<plugin>1…``): encrypting to it
    means executing an ``age-plugin-*`` binary.
    """
    if not isinstance(text, str) or not text.isascii() or len(text) > 4096:
        raise AgeToolError("recipient_invalid")
    decoded = _bech32_decode(text)
    if decoded is None:
        raise AgeToolError("recipient_invalid")
    hrp, payload = decoded
    native = NATIVE_RECIPIENTS.get(hrp)
    if native is not None:
        if len(payload) != native[1]:
            raise AgeToolError("recipient_invalid")
        return native[0]
    if hrp.startswith("age1") and len(hrp) > 4:
        raise AgeToolError("recipient_plugin_unsupported")
    raise AgeToolError("recipient_invalid")


def check_secret(secret: Any) -> str:
    """A native age secret key line (X25519 or PQ). Never a plugin identity, never more than one line."""
    if not isinstance(secret, str) or not _SECRET_RE.fullmatch(secret):
        raise AgeToolError("identity_invalid")
    return secret


@dataclass(frozen=True)
class AgeTool:
    directory: Path

    @classmethod
    def for_root(cls, root: Path) -> AgeTool:
        return cls(root / "tools" / "age")

    def verify(self) -> None:
        for name in (AGE_EXE, KEYGEN_EXE):
            self._checked(name)

    def _checked(self, name: str) -> Path:
        path = self.directory / name
        try:
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
        except FileNotFoundError:
            raise AgeToolBroken("age_tool_missing") from None
        if digest != load_pin()["files"][name]:
            raise AgeToolBroken("age_tool_hash_mismatch")
        return path

    def _run(self, name: str, args: list[str], stdin: bytes) -> bytes:
        exe = self._checked(name)  # re-verified right before every use
        env = {"PATH": str(self.directory)}
        if "SYSTEMROOT" in os.environ:
            env["SYSTEMROOT"] = os.environ["SYSTEMROOT"]
        proc = subprocess.run(
            [str(exe), *args],
            input=stdin,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=str(self.directory),
            env=env,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0) if sys.platform == "win32" else 0,
            check=False,
        )
        if proc.returncode != 0:
            raise AgeToolError("age_failed")  # stderr is not propagated: callers log reason codes only
        return proc.stdout

    def keygen(self) -> str:
        """A fresh native post-quantum identity (``AGE-SECRET-KEY-PQ-1…``), read from the CLI's stdout."""
        out = self._run(KEYGEN_EXE, [], b"").decode("ascii")
        keys = [line for line in out.splitlines() if line.startswith("AGE-SECRET-KEY-PQ-1")]
        if len(keys) != 1:
            raise AgeToolError("age_failed")
        return check_secret(keys[0])

    def recipient_of(self, secret: str) -> str:
        out = self._run(KEYGEN_EXE, ["-y"], (check_secret(secret) + "\n").encode("ascii")).decode("ascii").split()
        if len(out) != 1:
            raise AgeToolError("age_failed")
        recipient_kind(out[0])
        return out[0]

    def encrypt(self, recipient: str, plaintext: bytes, armor: bool = False) -> bytes:
        recipient_kind(recipient)  # plugin recipients are refused here, before any process starts
        out = self._run(AGE_EXE, ["--encrypt", *(["--armor"] if armor else []), "-r", recipient], plaintext)
        if not out.startswith(ARMOR_BEGIN if armor else AGE_MAGIC):
            raise AgeToolError("age_failed")
        return out

    def decrypt_file(self, secret: str, path: Path) -> bytes:
        """Decrypt the age file at ``path``; the identity goes in on stdin, the plaintext comes back on stdout."""
        return self._run(AGE_EXE, ["--decrypt", "-i", "-", str(Path(path).resolve())], (check_secret(secret) + "\n").encode("ascii"))

    def decrypt_bytes(self, secret: str, ciphertext: bytes, scratch_dir: Path) -> bytes:
        """Decrypt ciphertext held in memory. stdin carries the identity, so the *ciphertext* goes through a
        short-lived file in ``scratch_dir`` (``secrets\\``: training account only); it is deleted afterwards."""
        scratch_dir.mkdir(parents=True, exist_ok=True)
        tmp = scratch_dir / f".ct-{secrets.token_hex(8)}.age"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0), 0o600)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(ciphertext)
            return self.decrypt_file(secret, tmp)
        finally:
            tmp.unlink(missing_ok=True)
