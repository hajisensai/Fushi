"""The training account's age identity: generate once, keep DPAPI-protected, export only the recipient.

New identities are native post-quantum (``AGE-SECRET-KEY-PQ-1…`` / ``age1pq1…``, ML-KEM-768 + X25519), made by
the pinned ``age-keygen.exe`` (``agecli.py``) and read from its stdout straight into a DPAPI blob. An X25519
identity stored earlier still loads and decrypts (the CLI handles both); ``retire`` moves it aside so the next
``keygen`` creates a PQ one.

The identity is created by :func:`keygen` or, after a machine loss, put back by :func:`store_identity` from a
Shamir backup (``keybackup.py``). Both write through :func:`_write_new_blob` (``O_EXCL``), so an existing
identity can never be overwritten by anything in this package.
"""

from __future__ import annotations

import os
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

from . import dpapi
from .agecli import AgeTool, check_secret
from .errors import JobRejected

IDENTITY_FILE = "age-identity.dpapi"
RECIPIENT_FILE = "recipient.txt"
RETIRED_DIR = "retired"


class IdentityExistsError(RuntimeError):
    pass


@dataclass(frozen=True, eq=False)
class AgeIdentity:
    """An age secret key held in this process only. ``repr`` never shows it."""

    secret: str
    tool: AgeTool

    def __repr__(self) -> str:
        return "AgeIdentity(<secret>)"

    __str__ = __repr__

    def recipient(self) -> str:
        return self.tool.recipient_of(self.secret)

    def decrypt_file(self, path: Path) -> bytes:
        return self.tool.decrypt_file(self.secret, path)


def keygen(tool: AgeTool, secrets_dir: Path, public_dir: Path) -> str:
    """Create a PQ identity if (and only if) none exists; return the public recipient (``age1pq1...``).

    Idempotent: an existing identity is never overwritten. If it exists, the recipient file is re-derived
    from it (so a lost/edited ``recipient.txt`` heals) and returned.
    """
    secrets_dir.mkdir(parents=True, exist_ok=True)
    public_dir.mkdir(parents=True, exist_ok=True)
    ident_path = secrets_dir / IDENTITY_FILE
    if ident_path.exists():
        ident = load_identity(tool, ident_path)
    else:
        ident = AgeIdentity(tool.keygen(), tool)
        # O_EXCL: two concurrent keygens can never both write; the loser re-reads the winner's identity.
        try:
            _write_new_blob(ident_path, dpapi.protect(ident.secret.encode("ascii")))
        except FileExistsError:
            ident = load_identity(tool, ident_path)
    recipient = ident.recipient()
    write_atomic(public_dir / RECIPIENT_FILE, recipient + "\n")
    return recipient


def store_identity(tool: AgeTool, secrets_dir: Path, public_dir: Path, secret: str) -> str:
    """Store a given identity (a restored backup) DPAPI-protected; refuse if one already exists.

    Returns the recipient and (re)writes ``recipient.txt``.
    """
    recipient = tool.recipient_of(secret)  # validates the key before anything is written
    secrets_dir.mkdir(parents=True, exist_ok=True)
    public_dir.mkdir(parents=True, exist_ok=True)
    try:
        _write_new_blob(secrets_dir / IDENTITY_FILE, dpapi.protect(secret.encode("ascii")))
    except FileExistsError:
        raise IdentityExistsError("an identity already exists; it is never overwritten") from None
    write_atomic(public_dir / RECIPIENT_FILE, recipient + "\n")
    return recipient


def reset_owned_acl(path: Path) -> None:
    """Make ``path`` (a file this account created under ``secrets\\``) inherit its directory's DACL again.

    ``secrets\\`` grants fushitrain + SYSTEM; its files are created and owned by fushitrain, so only fushitrain
    can repair their DACL (an owner always has WRITE_DAC; Administrators have no access to them). An elevated
    re-ACL of the directory cannot reach these children and once left the blob readable by nobody
    (2026-12-11, PermissionError in keygen / retire_identity), so the owner restores the invariant itself
    before every read. Idempotent; a no-op off Windows (tests on other platforms).
    """
    if sys.platform != "win32":
        return
    icacls = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "icacls.exe"
    subprocess.run(
        [str(icacls), str(path), "/reset", "/Q"],
        check=True,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def load_identity(tool: AgeTool, path: Path, entropy: bytes = dpapi.ENTROPY) -> AgeIdentity:
    """DPAPI-unprotect an identity in memory. Raises ``OSError`` when run as any other account."""
    if path.exists():
        reset_owned_acl(path)
    secret = dpapi.unprotect(path.read_bytes(), entropy).decode("ascii")
    return AgeIdentity(check_secret(secret), tool)


def generate_protected(tool: AgeTool, path: Path, entropy: bytes) -> AgeIdentity:
    """Create a fresh PQ identity at ``path`` under ``entropy`` unless one exists; return the stored one."""
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        return load_identity(tool, path, entropy)
    ident = AgeIdentity(tool.keygen(), tool)
    try:
        _write_new_blob(path, dpapi.protect(ident.secret.encode("ascii"), entropy))
    except FileExistsError:
        return load_identity(tool, path, entropy)
    return ident


def retire(tool: AgeTool, secrets_dir: Path, public_dir: Path, cfg: object) -> str:
    """Move the identity to ``secrets\\retired\\<timestamp>.dpapi`` (never deleted) and remove ``recipient.txt``.

    ``cfg`` must be ``{"confirm": "<current recipient>"}``: the recipient both in ``recipient.txt`` and derived
    from the stored identity. Returns the retired recipient.
    """
    if not isinstance(cfg, dict) or set(cfg) != {"confirm"} or not isinstance(cfg["confirm"], str):
        raise JobRejected("config_keys")
    ident_path = secrets_dir / IDENTITY_FILE
    if not ident_path.exists():
        raise JobRejected("no_identity")
    published = public_dir / RECIPIENT_FILE
    current = published.read_text(encoding="ascii").strip() if published.exists() else None
    actual = load_identity(tool, ident_path).recipient()
    if cfg["confirm"] != actual or current != actual:
        raise JobRejected("confirm_mismatch")
    retired_dir = secrets_dir / RETIRED_DIR
    retired_dir.mkdir(exist_ok=True)
    # os.rename never replaces an existing file on Windows: an earlier retiree is never overwritten.
    os.rename(ident_path, retired_dir / f"{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}-{os.urandom(3).hex()}.dpapi")
    published.unlink()
    return actual


def _write_new_blob(path: Path, blob: bytes) -> None:
    """Create ``path`` exclusively (``FileExistsError`` if it exists) and fsync ``blob`` into it."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0), 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(blob)
        f.flush()
        os.fsync(f.fileno())


def write_atomic(path: Path, text: str) -> None:
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="ascii")
    os.replace(tmp, path)
