"""Reader for srs-benchmark's ``open-spaced-repetition/anki-revlogs-10k`` (Hugging Face, gated).

Layout (hive-partitioned parquet, as published): ``<root>/revlogs/user_id=<n>/*.parquet`` with columns
``card_id, day_offset, rating, state, duration, elapsed_days, elapsed_seconds`` (rows in review order, the
same assumption srs-benchmark makes when it numbers ``review_th``), ``<root>/cards/user_id=<n>/*.parquet``
(``card_id, note_id, deck_id``) and ``<root>/decks/...``. No content and no lookups: users from here get
``content=None`` / ``lookups=None`` and the model sees the "no content" / "no lookups" flag bits.

Its terms constrain whether weights trained on it may be redistributed; check before mixing it into a
shipped model (spec 拍板结论 1). Download: ``python -m fushi_rwkv_train download-benchmark``.
"""

from __future__ import annotations

import re
from collections.abc import Iterator
from pathlib import Path

import numpy as np
import pyarrow.parquet as pq

from .history import Reviews, UserHistory

_USER_DIR_RE = re.compile(r"^user_id=(\d+)$")


def user_ids(root: Path) -> list[int]:
    out = []
    revlogs = root / "revlogs"
    if revlogs.is_dir():
        for p in revlogs.iterdir():
            m = _USER_DIR_RE.match(p.name)
            if m and p.is_dir():
                out.append(int(m.group(1)))
    return sorted(out)


def _read_dir(d: Path, columns: list[str]) -> dict[str, np.ndarray]:
    files = sorted(d.glob("*.parquet"))
    if not files:
        raise FileNotFoundError(f"no parquet files in {d}")
    tables = [pq.read_table(f, columns=columns) for f in files]
    return {c: np.concatenate([t.column(c).to_numpy(zero_copy_only=False) for t in tables]) for c in columns}


def load_user(root: Path, uid: int) -> UserHistory:
    rv = _read_dir(
        root / "revlogs" / f"user_id={uid}",
        ["card_id", "day_offset", "rating", "state", "duration", "elapsed_days", "elapsed_seconds"],
    )
    keep = (rv["rating"] >= 1) & (rv["rating"] <= 4)
    rv = {k: v[keep] for k, v in rv.items()}
    order = np.argsort(rv["day_offset"], kind="stable")  # file order is review order; stable keeps it
    rv = {k: v[order] for k, v in rv.items()}
    n = order.shape[0]
    day = rv["day_offset"].astype(np.int64)
    # Synthetic but order-consistent clock: only lookups need real times and benchmark users have none.
    t_ms = day * 86_400_000 + np.arange(n, dtype=np.int64)
    elapsed_s = rv["elapsed_seconds"].astype(np.float64)
    elapsed_s[elapsed_s < 0] = -1.0
    reviews = Reviews(
        card=rv["card_id"].astype(np.int64),
        t_ms=t_ms,
        day=day,
        elapsed_s=elapsed_s,
        elapsed_days=rv["elapsed_days"].astype(np.int64),
        rating=rv["rating"].astype(np.int8),
        state=rv["state"].astype(np.int8),
        duration_ms=rv["duration"].astype(np.int64),
    )
    card_note: dict[int, int] = {}
    card_deck: dict[int, int] = {}
    cards_dir = root / "cards" / f"user_id={uid}"
    if cards_dir.is_dir():
        cd = _read_dir(cards_dir, ["card_id", "note_id", "deck_id"])
        card_note = dict(zip(cd["card_id"].tolist(), cd["note_id"].tolist()))
        card_deck = dict(zip(cd["card_id"].tolist(), cd["deck_id"].tolist()))
    return UserHistory(user=f"bench:{uid}", reviews=reviews, card_note=card_note, card_deck=card_deck)


def load_users(root: Path, limit: int | None = None) -> Iterator[UserHistory]:
    for i, uid in enumerate(user_ids(root)):
        if limit is not None and i >= limit:
            return
        yield load_user(root, uid)


def download(dest: Path, token: str | None) -> Path:
    """Fetch the dataset with ``huggingface_hub`` (accept the dataset's terms on its HF page first)."""
    try:
        from huggingface_hub import snapshot_download
    except ImportError as exc:  # optional dependency, not needed for training
        raise SystemExit("pip install huggingface_hub (into the training venv, elevated) to download") from exc
    dest.mkdir(parents=True, exist_ok=True)
    path = snapshot_download(
        repo_id="open-spaced-repetition/anki-revlogs-10k",
        repo_type="dataset",
        local_dir=str(dest),
        token=token,
        allow_patterns=["revlogs/*", "cards/*", "decks/*", "LICENSE*", "README*"],
    )
    return Path(path)
