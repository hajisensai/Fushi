"""Shamir k-of-n backup of the training identity, and its restore (README "Backing up and recovering the identity").

Runs only inside jobs of the training account (``jobs.py``), so the identity is plaintext only in that
process's memory:

* ``backup_identity`` — DPAPI-unprotect the identity, split it (``shamir.py``), age-encrypt each share to its
  holder's recipient, publish ``public\\backup\\<setId>\\{<name>.share.age, manifest.json}`` (ciphertext +
  public keys only; ``backup_upload.ps1`` pushes that directory to a private GitHub repo).
* ``restore_prepare`` — on a machine without an identity, create a one-off *restore transport* key
  (DPAPI-protected, own entropy) and publish its recipient as ``public\\restore\\recipient.txt``. Holders
  encrypt their decrypted share to it (``recover_share.py --to``), so share plaintext never sits in a job
  file the operator account can read.
* ``restore_identity`` — combine the shares (plain share text or armored age to the transport key), check that
  the result's recipient equals ``manifest.identityRecipient`` (and the existing ``recipient.txt`` if any),
  store it (never over an existing identity), drop the transport key.

Every refusal is a :class:`BackupRejected` with a fixed ``reason`` code; ``jobs.py`` turns it into a metric.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import pyrage

from . import identity, shamir
from .paths import TrainPaths

BACKUP_FORMAT = "fushi-identity-backup-v1"
BACKUP_DIR = "backup"
RESTORE_DIR = "restore"
TRANSPORT_FILE = "restore-transport.dpapi"
TRANSPORT_ENTROPY = b"fushi-rwkv-train/restore-transport/v1"
ARMOR_BEGIN = "-----BEGIN AGE ENCRYPTED FILE-----"
MAX_HOLDERS = 10

_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$")
_WINDOWS_RESERVED = frozenset(
    {"con", "prn", "aux", "nul", *(f"com{i}" for i in range(10)), *(f"lpt{i}" for i in range(10))}
)
_MANIFEST_KEYS = frozenset({"format", "setId", "threshold", "holders", "identityRecipient", "createdAt"})


class BackupRejected(ValueError):
    """A backup / restore request refused before (or instead of) touching the identity.

    ``reason`` is a short code safe to log as a metric; the message never contains key or share material.
    """

    def __init__(self, reason: str, index: int | None = None) -> None:
        super().__init__(reason if index is None else f"{reason} (item {index})")
        self.reason = reason
        self.index = index


@dataclass(frozen=True)
class Holder:
    name: str
    recipient: str
    parsed: Any  # pyrage recipient object


def parse_recipient(text: Any, index: int | None = None) -> Any:
    """An age recipient the job can encrypt to *without running any external program*.

    Accepted: X25519 ``age1…``, and the native hardware-key recipients ``age1tag1…`` / ``age1tagpq1…``.
    Plugin recipients (``age1yubikey1…`` and every other ``age1<plugin>1…``) are refused: encrypting to them
    means executing an ``age-plugin-*`` binary found on PATH inside the account that holds the identity,
    i.e. code outside the reviewed deployment.
    Native post-quantum ``age1pq1…`` keys (age >= 1.4 ``age-keygen`` default) are refused with their own
    reason: pyrage 1.4 cannot encrypt to them, so holders generate with ``age-keygen -pq=false``.
    """
    if not isinstance(text, str) or not text.isascii() or len(text) > 4096:
        raise BackupRejected("recipient_invalid", index)
    if text.startswith("age1pq1"):
        raise BackupRejected("recipient_pq_unsupported", index)
    for mod in (pyrage.x25519, pyrage.tag, pyrage.tagpq):
        try:
            return mod.Recipient.from_str(text)
        except pyrage.RecipientError:
            pass
    try:
        pyrage.plugin.Recipient.from_str(text)
    except pyrage.RecipientError:
        raise BackupRejected("recipient_invalid", index) from None
    raise BackupRejected("recipient_plugin_unsupported", index)


def parse_backup_config(cfg: Any) -> tuple[list[Holder], int]:
    """``{"holders": [{"name", "recipient"}, ...], "threshold": k}``; everything validated up front."""
    if not isinstance(cfg, dict) or set(cfg) != {"holders", "threshold"}:
        raise BackupRejected("config_keys")
    holders_in, k = cfg["holders"], cfg["threshold"]
    if not isinstance(holders_in, list) or not (2 <= len(holders_in) <= MAX_HOLDERS):
        raise BackupRejected("holders_count")
    if not isinstance(k, int) or isinstance(k, bool) or not (2 <= k <= len(holders_in)):
        raise BackupRejected("threshold")
    holders: list[Holder] = []
    names: set[str] = set()
    recipients: set[str] = set()
    for i, h in enumerate(holders_in):
        if not isinstance(h, dict) or set(h) != {"name", "recipient"}:
            raise BackupRejected("holder_keys", i)
        name = h["name"]
        if not isinstance(name, str) or not _NAME_RE.match(name) or name.lower() in _WINDOWS_RESERVED:
            raise BackupRejected("holder_name", i)
        if name.lower() in names:
            raise BackupRejected("holder_name_duplicate", i)
        parsed = parse_recipient(h["recipient"], i)
        if h["recipient"] in recipients:
            raise BackupRejected("recipient_duplicate", i)
        names.add(name.lower())
        recipients.add(h["recipient"])
        holders.append(Holder(name, h["recipient"], parsed))
    return holders, k


def backup_identity(paths: TrainPaths, cfg: Any) -> dict[str, Any]:
    """Split the stored identity k-of-n and publish the encrypted shares + manifest. Returns the manifest."""
    holders, k = parse_backup_config(cfg)  # before the identity is even loaded
    ident_path = paths.secrets / identity.IDENTITY_FILE
    if not ident_path.exists():
        raise BackupRejected("no_identity")
    ident = identity.load_identity(ident_path)
    secret = str(ident).encode("ascii")
    shares = shamir.split(secret, len(holders), k)
    if shamir.combine(shares[-k:]) != secret:  # self-check of the arithmetic before anything is published
        raise RuntimeError("shamir self-check failed")
    set_id = shares[0].set_id
    backup_root = paths.public / BACKUP_DIR
    backup_root.mkdir(parents=True, exist_ok=True)
    final = backup_root / set_id
    staging = backup_root / f".staging-{set_id}"
    staging.mkdir()
    try:
        entries = []
        for holder, share in zip(holders, shares):
            file_name = f"{holder.name}.share.age"
            (staging / file_name).write_bytes(pyrage.encrypt(share.to_text().encode("ascii"), [holder.parsed]))
            entries.append({"name": holder.name, "recipient": holder.recipient, "x": share.x, "file": file_name})
        manifest = {
            "format": BACKUP_FORMAT,
            "setId": set_id,
            "threshold": k,
            "holders": entries,
            "identityRecipient": str(ident.to_public()),
            "createdAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        (staging / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=True) + "\n", encoding="ascii")
        os.rename(staging, final)  # the set appears complete or not at all
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise
    return manifest


def restore_prepare(paths: TrainPaths) -> str:
    """Create (or reuse) the restore transport key; publish and return its recipient."""
    if (paths.secrets / identity.IDENTITY_FILE).exists():
        raise BackupRejected("identity_exists")
    transport = identity.generate_protected(paths.secrets / TRANSPORT_FILE, TRANSPORT_ENTROPY)
    recipient = str(transport.to_public())
    out = paths.public / RESTORE_DIR
    out.mkdir(parents=True, exist_ok=True)
    identity.write_atomic(out / identity.RECIPIENT_FILE, recipient + "\n")
    return recipient


@dataclass(frozen=True)
class _Manifest:
    set_id: str
    k: int
    n: int
    identity_recipient: str


def _parse_manifest(doc: Any) -> _Manifest:
    if not isinstance(doc, dict) or set(doc) - _MANIFEST_KEYS or doc.get("format") != BACKUP_FORMAT:
        raise BackupRejected("manifest_invalid")
    set_id, k, holders, rec = doc.get("setId"), doc.get("threshold"), doc.get("holders"), doc.get("identityRecipient")
    if not isinstance(set_id, str) or not re.fullmatch(r"[0-9a-f]{16}", set_id):
        raise BackupRejected("manifest_invalid")
    if not isinstance(holders, list) or not (2 <= len(holders) <= 255):
        raise BackupRejected("manifest_invalid")
    if not isinstance(k, int) or isinstance(k, bool) or not (2 <= k <= len(holders)):
        raise BackupRejected("manifest_invalid")
    try:
        pyrage.x25519.Recipient.from_str(rec if isinstance(rec, str) else "")
    except pyrage.RecipientError:
        raise BackupRejected("manifest_invalid") from None
    return _Manifest(set_id, k, len(holders), rec)


def restore_identity(paths: TrainPaths, cfg: Any) -> str:
    """Reconstruct the identity from ``cfg["shares"]``, verify it against the manifest, store it."""
    if (paths.secrets / identity.IDENTITY_FILE).exists():
        raise BackupRejected("identity_exists")
    if not isinstance(cfg, dict) or set(cfg) != {"manifest", "shares"}:
        raise BackupRejected("config_keys")
    man = _parse_manifest(cfg["manifest"])
    published = paths.public / identity.RECIPIENT_FILE
    if published.exists() and published.read_text(encoding="ascii").strip() != man.identity_recipient:
        raise BackupRejected("recipient_conflict")
    raw_shares = cfg["shares"]
    if not isinstance(raw_shares, list) or not raw_shares or len(raw_shares) > man.n:
        raise BackupRejected("shares_count")

    transport = None
    shares: list[shamir.Share] = []
    for i, item in enumerate(raw_shares):
        if not isinstance(item, str) or not item.isascii():
            raise BackupRejected("share_invalid", i)
        text = item
        if item.lstrip().startswith(ARMOR_BEGIN):
            if transport is None:
                tpath = paths.secrets / TRANSPORT_FILE
                if not tpath.exists():
                    raise BackupRejected("no_restore_key", i)
                transport = identity.load_identity(tpath, TRANSPORT_ENTROPY)
            try:
                text = pyrage.decrypt(item.encode("ascii"), [transport]).decode("ascii")
            except (pyrage.DecryptError, UnicodeDecodeError):
                raise BackupRejected("share_decrypt_failed", i) from None
        try:
            share = shamir.Share.parse(text)
        except shamir.ShareError:
            raise BackupRejected("share_invalid", i) from None
        if (share.set_id, share.k, share.n) != (man.set_id, man.k, man.n):
            raise BackupRejected("share_wrong_set", i)
        shares.append(share)
    if len(shares) < man.k:
        raise BackupRejected("shares_insufficient")
    try:
        secret = shamir.combine(shares)
    except shamir.ShareError:
        raise BackupRejected("shares_inconsistent") from None
    try:
        ident = pyrage.x25519.Identity.from_str(secret.decode("ascii"))
    except (UnicodeDecodeError, pyrage.IdentityError):
        raise BackupRejected("reconstruct_failed") from None
    if str(ident.to_public()) != man.identity_recipient:
        raise BackupRejected("recipient_mismatch")
    try:
        recipient = identity.store_identity(paths.secrets, paths.public, ident)
    except identity.IdentityExistsError:
        raise BackupRejected("identity_exists") from None
    drop_restore_transport(paths)
    return recipient


def drop_restore_transport(paths: TrainPaths) -> None:
    (paths.secrets / TRANSPORT_FILE).unlink(missing_ok=True)
    (paths.public / RESTORE_DIR / identity.RECIPIENT_FILE).unlink(missing_ok=True)
