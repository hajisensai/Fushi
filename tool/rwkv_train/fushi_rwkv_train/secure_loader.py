"""Load Fushi donations into memory: ``.revlog`` + ``.extras.json.gz`` (plain, already shared with anki-rwkv)
and ``.content.age`` (age ciphertext, decrypted **in memory only**).

Rules this module keeps:
* the plaintext content payload exists only as ``bytes`` in this process and is turned into arrays right away;
* nothing derived from content is written to disk here, and errors carry no payload values;
* only counts are reported, through :func:`secure_log.metric`.
"""

from __future__ import annotations

import json
import os
import re
from collections.abc import Iterator
from pathlib import Path

import numpy as np

from . import secure_log
from .agecli import AgeToolBroken
from .content import ContentFormatError, parse_content
from .extras import parse_extras
from .history import CardContent, UserHistory
from .identity import AgeIdentity
from .revlog import RevlogData, to_reviews

DONOR_ID_RE = re.compile(r"^[0-9a-f]{32}$")
AGE_MAGIC = b"age-encryption.org/v1\n"
MAX_CONTENT_BYTES = 64 * 1024 * 1024


def donor_ids(data_dir: Path) -> list[str]:
    ids = []
    for p in data_dir.glob("*.revlog"):
        stem = p.name[: -len(".revlog")]
        if DONOR_ID_RE.match(stem):
            ids.append(stem)
    return sorted(ids)


def _read_version(path: Path, key: str) -> int | None:
    """``key`` of a small JSON sidecar as an int, ``None`` if the file/key is absent or unusable."""
    try:
        if path.stat().st_size > 4096:
            return None
        v = json.loads(path.read_bytes())[key]
    except Exception:
        return None
    return v if isinstance(v, int) and not isinstance(v, bool) else None


def content_is_current(data_dir: Path, donor_id: str, content_next_day_at: int, revlog_next_day_at: int) -> bool:
    """Does the content belong to the local ``.revlog``?

    ``nextDayAt`` must always match. The real version check compares the content's ``revlogUpdatedAt``
    (pull sidecar ``<id>.content.meta.json``) with the local ``.revlog``'s ``updatedAt`` (feed manifest value,
    kept in ``<id>.revlog.meta.json`` by whoever downloads the feed). If either side is missing only
    ``nextDayAt`` can be compared and a metric says so.
    """
    if content_next_day_at != revlog_next_day_at:
        return False
    want = _read_version(data_dir / f"{donor_id}.content.meta.json", "revlogUpdatedAt")
    have = _read_version(data_dir / f"{donor_id}.revlog.meta.json", "updatedAt")
    if want is None or have is None:
        secure_log.metric("load.content_version_unknown", content_side=int(want is not None), revlog_side=int(have is not None))
        return True
    return want == have


def decrypt_content(path: Path, identity: AgeIdentity) -> bytes:
    """age-decrypt a ``.content.age`` file into memory (pinned age CLI: identity on its stdin, plaintext on its
    stdout; the ciphertext is read from the file itself)."""
    with open(path, "rb") as f:
        head = f.read(len(AGE_MAGIC))
        size = os.fstat(f.fileno()).st_size
    if size > MAX_CONTENT_BYTES or head != AGE_MAGIC:
        raise ContentFormatError("not an age v1 file or too large")
    return identity.decrypt_file(path)


def _restrict_cards(content: CardContent, card_ids: np.ndarray) -> CardContent:
    keep = np.isin(content.card, card_ids)
    idx = np.nonzero(keep)[0]
    return CardContent(
        card=content.card[idx],
        kind=content.kind[idx],
        headword=[content.headword[i] for i in idx],
        reading=[content.reading[i] for i in idx],
        chars=content.chars[idx],
        scripts=content.scripts[idx],
    )


def load_donor(
    data_dir: Path, donor_id: str, identity: AgeIdentity | None
) -> UserHistory | None:
    """One donor's history; ``None`` if the ``.revlog`` is unusable. Content only when ``identity`` is given."""
    if not DONOR_ID_RE.match(donor_id):
        raise ValueError("invalid donor id")
    try:
        data = RevlogData((data_dir / f"{donor_id}.revlog").read_bytes())
    except Exception as exc:  # protobuf DecodeError etc.; message may quote bytes, so only the type
        secure_log.metric("load.revlog_rejected", exc_type=type(exc).__name__[:64])
        return None
    reviews = to_reviews(data)

    extras_path = data_dir / f"{donor_id}.extras.json.gz"
    if extras_path.exists():
        try:
            extras = parse_extras(extras_path.read_bytes())
            if extras.next_day_at != data.next_day_at or not np.array_equal(extras.revlog_id, data.id):
                secure_log.metric("load.extras_mismatch")
        except Exception:  # hostile/garbled extras: ignore the file
            secure_log.metric("load.extras_rejected")

    content = lookups = None
    content_path = data_dir / f"{donor_id}.content.age"
    if identity is not None and content_path.exists():
        try:
            next_day_at, cards, lk = parse_content(decrypt_content(content_path, identity))
            if content_is_current(data_dir, donor_id, next_day_at, data.next_day_at):
                content = _restrict_cards(cards, data.card_ids)
                lookups = lk
            else:
                # Content of an older/newer .revlog upload: ids/time anchors would not line up.
                secure_log.metric("load.content_stale")
        except AgeToolBroken:
            raise  # the pinned CLI is missing / altered: fail the job instead of silently dropping all content
        except Exception as exc:  # any hostile-input failure (bad age/gzip/JSON/index...): skip this donor's content
            content = lookups = None
            secure_log.metric("load.content_rejected", exc_type=type(exc).__name__[:64])
    return UserHistory(
        user=f"fushi:{donor_id}",
        reviews=reviews,
        card_note=data.card_note,
        card_deck=data.card_deck,
        content=content,
        lookups=lookups,
    )


def load_donations(data_dir: Path, identity: AgeIdentity | None) -> Iterator[UserHistory]:
    ids = donor_ids(data_dir)
    if identity is not None:
        identity.tool.verify()
    loaded = with_content = 0
    for donor_id in ids:
        try:
            user = load_donor(data_dir, donor_id, identity)
        except AgeToolBroken:
            raise
        except Exception as exc:  # one bad donor must never fail the job
            secure_log.metric("load.donor_failed", exc_type=type(exc).__name__[:64])
            continue
        if user is None:
            continue
        loaded += 1
        with_content += int(user.content is not None)
        yield user
    secure_log.metric("load.donations", donors=len(ids), loaded=loaded, with_content=with_content)
