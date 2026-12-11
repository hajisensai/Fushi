"""The training account's age X25519 identity: generate once, keep DPAPI-protected, export only the recipient.

The identity is created by :func:`keygen` or, after a machine loss, put back by :func:`store_identity` from a
Shamir backup (``keybackup.py``). Both write through :func:`_write_new_blob` (``O_EXCL``), so an existing
identity can never be overwritten by anything in this package.
"""

from __future__ import annotations

import os
from pathlib import Path

import pyrage

from . import dpapi

IDENTITY_FILE = "age-identity.dpapi"
RECIPIENT_FILE = "recipient.txt"


class IdentityExistsError(RuntimeError):
    pass


def keygen(secrets_dir: Path, public_dir: Path) -> str:
    """Create the identity if (and only if) none exists; return the public recipient (``age1...``).

    Idempotent: an existing identity is never overwritten. If it exists, the recipient file is re-derived
    from it (so a lost/edited ``recipient.txt`` heals) and returned.
    """
    secrets_dir.mkdir(parents=True, exist_ok=True)
    public_dir.mkdir(parents=True, exist_ok=True)
    ident_path = secrets_dir / IDENTITY_FILE
    if ident_path.exists():
        identity = load_identity(ident_path)
    else:
        identity = pyrage.x25519.Identity.generate()
        # O_EXCL: two concurrent keygens can never both write; the loser re-reads the winner's identity.
        try:
            _write_new_blob(ident_path, dpapi.protect(str(identity).encode("ascii")))
        except FileExistsError:
            identity = load_identity(ident_path)
    recipient = str(identity.to_public())
    write_atomic(public_dir / RECIPIENT_FILE, recipient + "\n")
    return recipient


def store_identity(secrets_dir: Path, public_dir: Path, identity: pyrage.x25519.Identity) -> str:
    """Store a given identity (a restored backup) DPAPI-protected; refuse if one already exists.

    Returns the recipient and (re)writes ``recipient.txt``.
    """
    secrets_dir.mkdir(parents=True, exist_ok=True)
    public_dir.mkdir(parents=True, exist_ok=True)
    try:
        _write_new_blob(secrets_dir / IDENTITY_FILE, dpapi.protect(str(identity).encode("ascii")))
    except FileExistsError:
        raise IdentityExistsError("an identity already exists; it is never overwritten") from None
    recipient = str(identity.to_public())
    write_atomic(public_dir / RECIPIENT_FILE, recipient + "\n")
    return recipient


def load_identity(path: Path, entropy: bytes = dpapi.ENTROPY) -> pyrage.x25519.Identity:
    """DPAPI-unprotect an identity in memory. Raises ``OSError`` when run as any other account."""
    secret = dpapi.unprotect(path.read_bytes(), entropy).decode("ascii")
    return pyrage.x25519.Identity.from_str(secret)


def generate_protected(path: Path, entropy: bytes) -> pyrage.x25519.Identity:
    """Create a fresh identity at ``path`` under ``entropy`` unless one exists; return the stored one."""
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        return load_identity(path, entropy)
    identity = pyrage.x25519.Identity.generate()
    try:
        _write_new_blob(path, dpapi.protect(str(identity).encode("ascii"), entropy))
    except FileExistsError:
        return load_identity(path, entropy)
    return identity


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
