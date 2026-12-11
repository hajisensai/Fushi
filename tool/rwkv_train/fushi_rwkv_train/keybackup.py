"""Shamir k-of-n backup of the training identity, and its restore (README "Backing up and recovering the identity").

Runs only inside jobs of the training account (``jobs.py``), so the identity is plaintext only in that
process's memory:

* ``backup_identity`` — DPAPI-unprotect the identity, split it (``shamir.py``), age-encrypt each share to its
  holder's recipient with the pinned age CLI (``agecli.py``; share plaintext on its stdin), publish ``public\\backup\\<setId>\\{<name>.share.age, manifest.json}`` (ciphertext +
  public keys only; ``backup_upload.ps1`` pushes that directory to a private GitHub repo).
* ``restore_prepare`` — on a machine without an identity, create a one-off post-quantum *restore transport*
  key (DPAPI-protected, own entropy) and publish its recipient as ``public\\restore\\recipient.txt``. Holders
  encrypt their decrypted share to it (``recover_share.py --to``), so share plaintext never sits in a job
  file the operator account can read.
* ``restore_identity`` — combine the shares (plain share text or armored age to the transport key), check that
  the result's recipient equals ``manifest.identityRecipient`` (and the existing ``recipient.txt`` if any),
  store it (never over an existing identity), drop the transport key.

Holder recipients may be native post-quantum ``age1pq1…`` (the age >= 1.4 ``age-keygen`` default), X25519
``age1…`` or hardware ``age1tag1…`` / ``age1tagpq1…``; all go through the same CLI call.

Every refusal is a :class:`BackupRejected` (= :class:`errors.JobRejected`) with a fixed ``reason`` code;
``jobs.py`` turns it into a metric.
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

from . import identity, shamir
from .agecli import AgeToolBroken, AgeToolError, recipient_kind
from .errors import JobRejected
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


BackupRejected = JobRejected


@dataclass(frozen=True)
class Holder:
    name: str
    recipient: str
    kind: str  # agecli.recipient_kind


def parse_recipient(text: Any, index: int | None = None) -> str:
    """Classify a holder recipient without running any program; returns its kind.

    Accepted: post-quantum ``age1pq1…``, X25519 ``age1…``, native hardware ``age1tag1…`` / ``age1tagpq1…`` —
    everything the pinned age CLI encrypts to by itself. Plugin recipients (``age1yubikey1…`` and every other
    ``age1<plugin>1…``) are refused: encrypting to them means executing an ``age-plugin-*`` binary inside the
    account that holds the identity, i.e. code outside the reviewed deployment.
    """
    try:
        return recipient_kind(text)
    except AgeToolError as exc:
        raise BackupRejected(exc.reason, index) from None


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
    tool = paths.age_tool
    tool.verify()  # a missing / altered CLI refuses before the identity is loaded (and again before each call)
    ident_path = paths.secrets / identity.IDENTITY_FILE
    if not ident_path.exists():
        raise BackupRejected("no_identity")
    ident = identity.load_identity(tool, ident_path)
    identity_recipient = ident.recipient()
    secret = ident.secret.encode("ascii")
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
            (staging / file_name).write_bytes(tool.encrypt(holder.recipient, share.to_text().encode("ascii")))
            entries.append({"name": holder.name, "recipient": holder.recipient, "x": share.x, "file": file_name})
        manifest = {
            "format": BACKUP_FORMAT,
            "setId": set_id,
            "threshold": k,
            "holders": entries,
            "identityRecipient": identity_recipient,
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
    transport = identity.generate_protected(paths.age_tool, paths.secrets / TRANSPORT_FILE, TRANSPORT_ENTROPY)
    recipient = transport.recipient()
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
        if recipient_kind(rec) not in ("pq", "x25519"):
            raise BackupRejected("manifest_invalid")
    except AgeToolError:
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

    tool = paths.age_tool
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
                transport = identity.load_identity(tool, tpath, TRANSPORT_ENTROPY)
            try:
                text = tool.decrypt_bytes(transport.secret, item.encode("ascii"), paths.secrets).decode("ascii")
            except AgeToolBroken:
                raise
            except (AgeToolError, UnicodeDecodeError):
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
        secret_text = secret.decode("ascii")
        rebuilt = tool.recipient_of(secret_text)
    except AgeToolBroken:
        raise
    except (UnicodeDecodeError, AgeToolError):
        raise BackupRejected("reconstruct_failed") from None
    if rebuilt != man.identity_recipient:
        raise BackupRejected("recipient_mismatch")
    try:
        recipient = identity.store_identity(tool, paths.secrets, paths.public, secret_text)
    except identity.IdentityExistsError:
        raise BackupRejected("identity_exists") from None
    drop_restore_transport(paths)
    return recipient


def drop_restore_transport(paths: TrainPaths) -> None:
    (paths.secrets / TRANSPORT_FILE).unlink(missing_ok=True)
    (paths.public / RESTORE_DIR / identity.RECIPIENT_FILE).unlink(missing_ok=True)
