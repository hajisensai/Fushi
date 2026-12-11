"""In-memory, source-independent review history of one user (Fushi donor or srs-benchmark user).

All arrays of ``Reviews`` have one entry per review and are in **chronological order** for the user.
Nothing here is ever serialized to disk.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

# Review state *before* the answer (the srs-benchmark encoding).
STATE_NEW, STATE_LEARNING, STATE_REVIEW, STATE_RELEARNING = 0, 1, 2, 3

# Content kinds (spec section C, `kindNames`).
KIND_WORD, KIND_PRIVATE, KIND_NONE, KIND_EXCLUDED = 0, 1, 2, 3
KIND_NAMES: tuple[str, ...] = ("word", "private", "none", "excluded")

# Lookup sources (spec section C, `sourceNames`), and key sources (`keySrcNames`).
SOURCE_NAMES: tuple[str, ...] = ("reader", "video", "galgame", "global", "srs_review", "other")
SOURCE_SRS_REVIEW = SOURCE_NAMES.index("srs_review")
KEY_SRC_NAMES: tuple[str, ...] = ("jmdict", "local")


@dataclass(frozen=True)
class Reviews:
    card: np.ndarray  # int64 card id
    t_ms: np.ndarray  # int64 answer time (ms). Real epoch ms for Fushi; synthetic but order-consistent for benchmark.
    day: np.ndarray  # int64 review-day index (any origin; only differences matter)
    elapsed_s: np.ndarray  # float64 seconds since the previous review of the same card, -1 for the first
    elapsed_days: np.ndarray  # int64 review days since the previous review of the same card, -1 for the first
    rating: np.ndarray  # int8 1..4
    state: np.ndarray  # int8 STATE_* before the answer
    duration_ms: np.ndarray  # int64 answer duration (taken_millis)

    def __len__(self) -> int:
        return int(self.card.shape[0])


@dataclass(frozen=True)
class CardContent:
    """Per-card word (spec section C `cards`). Arrays aligned, sorted by ``card``."""

    card: np.ndarray  # int64
    kind: np.ndarray  # int8 KIND_*
    headword: list[str | None]
    reading: list[str | None]
    chars: np.ndarray  # int32, -1 = unknown
    scripts: np.ndarray  # int32 bitmask, -1 = unknown


@dataclass(frozen=True)
class Lookups:
    """Lookup events (spec section C `lookups`), chronological."""

    t_ms: np.ndarray  # int64 absolute ms on the same clock as Reviews.t_ms
    kind: np.ndarray  # int8 KIND_WORD / KIND_PRIVATE
    headword: list[str | None]
    reading: list[str | None]
    source: np.ndarray  # int8 index into SOURCE_NAMES
    key_src: np.ndarray  # int8 index into KEY_SRC_NAMES
    dwell_ms: np.ndarray  # int64
    card: np.ndarray  # int64, -1 = no card made in this popup

    def __len__(self) -> int:
        return int(self.t_ms.shape[0])


@dataclass(frozen=True)
class UserHistory:
    user: str  # "fushi:<donorId>" / "bench:<user_id>" (used for the user-level split only)
    reviews: Reviews
    card_note: dict[int, int] = field(default_factory=dict)
    card_deck: dict[int, int] = field(default_factory=dict)
    content: CardContent | None = None  # None = no content channel for this user
    lookups: Lookups | None = None  # None = no lookup channel for this user
