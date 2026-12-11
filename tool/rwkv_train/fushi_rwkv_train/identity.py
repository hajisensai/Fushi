"""The training account's age X25519 identity: generate once, keep DPAPI-protected, export only the recipient."""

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
        blob = dpapi.protect(str(identity).encode("ascii"))
        # O_EXCL: two concurrent keygens can never both write; the loser re-reads the winner's identity.
        try:
            fd = os.open(ident_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0), 0o600)
        except FileExistsError:
            identity = load_identity(ident_path)
        else:
            with os.fdopen(fd, "wb") as f:
                f.write(blob)
                f.flush()
                os.fsync(f.fileno())
    recipient = str(identity.to_public())
    _write_atomic(public_dir / RECIPIENT_FILE, recipient + "\n")
    return recipient


def load_identity(path: Path) -> pyrage.x25519.Identity:
    """DPAPI-unprotect the identity in memory. Raises ``OSError`` when run as any other account."""
    secret = dpapi.unprotect(path.read_bytes()).decode("ascii")
    return pyrage.x25519.Identity.from_str(secret)


def _write_atomic(path: Path, text: str) -> None:
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="ascii")
    os.replace(tmp, path)
