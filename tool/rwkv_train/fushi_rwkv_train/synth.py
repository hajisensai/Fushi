"""Synthetic Fushi donations (``.revlog`` + ``.extras.json.gz`` + age-encrypted content) for the smoke test.

The generator plants a real signal in the content and lookup channels — harder words (more kanji, longer)
are forgotten faster and are looked up more — so a working pipeline shows those channels mattering.
"""

from __future__ import annotations

import gzip
import json
import math
from pathlib import Path

import numpy as np

from .agecli import AgeTool
from .content import encode_content
from .revlog import KIND_LEARNING, KIND_RELEARNING, KIND_REVIEW, encode_dataset

_KANA = "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわん"
_KANJI = "日本語食飲読書見聞話行来学生先時間年月人大小中山川田木水火金土天気電車会社店物"
DAY_MS = 86_400_000
BASE_MS = 1_760_000_000_000  # 2025-10


def _word(rng: np.random.Generator) -> tuple[str, str, float]:
    n_kanji = int(rng.integers(0, 4))
    n_kana = int(rng.integers(1, 4))
    hw = "".join(rng.choice(list(_KANJI), n_kanji)) + "".join(rng.choice(list(_KANA), n_kana))
    rd = "".join(rng.choice(list(_KANA), n_kanji * 2 + n_kana))
    difficulty = 0.6 * n_kanji + 0.2 * len(hw)
    return hw, rd, difficulty


def make_donor(rng: np.random.Generator, n_cards: int, days: int) -> tuple[bytes, bytes, bytes, list[str]]:
    """Return (revlog bytes, extras gz bytes, content plaintext gz bytes, headwords used)."""
    revlogs: list[dict[str, int]] = []
    cards: list[dict[str, int]] = []
    content_cards: list[dict[str, object]] = []
    lookups: list[dict[str, object]] = []
    ability = float(rng.normal(0, 0.5))
    words = []
    for ci in range(n_cards):
        cid = 10_000_000 + ci * 7 + int(rng.integers(0, 7))
        hw, rd, diff = _word(rng)
        words.append(hw)
        cards.append({"id": cid, "note_id": cid + 1, "deck_id": 1, "template_idx": 0, "notetype_id": 99})
        kind = "word" if rng.random() > 0.05 else ("private" if rng.random() < 0.5 else "none")
        content_cards.append({"id": cid, "kind": kind, "headword": hw, "reading": rd})
        start = BASE_MS + int(rng.integers(0, days // 2)) * DAY_MS + int(rng.integers(8, 22)) * 3_600_000
        # pre-creation lookups (reading), then the creating popup
        for _ in range(int(rng.poisson(diff))):
            lookups.append({"t_ms": start - int(rng.integers(1, 20)) * DAY_MS, "kind": "word", "headword": hw, "reading": rd,
                            "keySrc": "jmdict", "source": str(rng.choice(["reader", "video", "galgame"])),
                            "dwellMs": int(rng.integers(300, 9000))})
        lookups.append({"t_ms": start - 60_000, "kind": "word", "headword": hw, "reading": rd, "keySrc": "jmdict",
                        "source": "reader", "dwellMs": 4000, "cardId": cid})
        stability = max(0.3, 2.0 - diff + ability + float(rng.normal(0, 0.3)))
        t = start
        last = None
        kind_q = KIND_LEARNING
        while t < BASE_MS + days * DAY_MS:
            if last is None:
                p = 1 / (1 + math.exp(-(1.5 - diff + ability)))
            else:
                p = 0.9 ** ((t - last) / DAY_MS / stability)
            ok = rng.random() < p
            rating = int(rng.choice([2, 3, 4], p=[0.15, 0.7, 0.15])) if ok else 1
            taken = int(rng.integers(1500, 15000))
            if not ok and rng.random() < 0.5:  # question-face lookup in the review screen (leaky, must be dropped)
                lookups.append({"t_ms": t - taken // 2, "kind": "word", "headword": hw, "reading": rd, "keySrc": "jmdict",
                                "source": "srs_review", "dwellMs": 2500})
            revlogs.append({"id": t, "cid": cid, "button_chosen": rating, "interval": 1, "last_interval": 0,
                            "ease_factor": 2500, "taken_millis": taken, "review_kind": kind_q})
            stability = min(stability * (1.8 if ok else 0.5), 120.0)
            kind_q = KIND_REVIEW if ok else KIND_RELEARNING
            last = t
            gap = max(1, int(round(stability * float(rng.uniform(0.7, 1.4)))))
            t = t + gap * DAY_MS + int(rng.integers(-3, 4)) * 3_600_000
            if rng.random() < 0.2 * diff:  # reading-time lookups between reviews
                lookups.append({"t_ms": last + int(rng.integers(1, max(2, gap))) * DAY_MS // 2, "kind": "word",
                                "headword": hw, "reading": rd, "keySrc": "jmdict", "source": "reader",
                                "dwellMs": int(rng.integers(200, 8000))})
    # unrelated lookups (no card)
    for _ in range(n_cards):
        hw, rd, _ = _word(rng)
        lookups.append({"t_ms": BASE_MS + int(rng.integers(0, days * DAY_MS)), "kind": "word", "headword": hw,
                        "reading": rd, "keySrc": "local", "source": "global", "dwellMs": int(rng.integers(100, 5000))})
    lookups.append({"t_ms": BASE_MS + DAY_MS, "kind": "private", "headword": "someone@example.com", "reading": None,
                    "keySrc": "local", "source": "other", "dwellMs": 100})
    last_t = max(r["id"] for r in revlogs) if revlogs else BASE_MS
    next_day_at = (last_t // DAY_MS + 1) * DAY_MS // 1000 + 4 * 3600 - 9 * 3600
    revlog_bytes = encode_dataset(revlogs, cards, [{"id": 1, "parent_id": 0, "preset_id": 1}], next_day_at)
    ordered = sorted(revlogs, key=lambda r: (r["cid"], r["id"]))
    extras = {
        "format": "fushi-srs-donation-extras", "version": 1, "appVersion": "0.0.0+0", "exportedAt": last_t,
        "utcOffsetMin": 540, "rolloverHour": 4, "nextDayAt": next_day_at, "originNames": ["fushi"],
        "revlogs": {"id": [r["id"] for r in ordered], "origin": [0] * len(ordered),
                    "questionMs": [r["taken_millis"] // 2 for r in ordered]},
    }
    extras_gz = gzip.compress(json.dumps(extras).encode("utf-8"), mtime=0)
    content_gz = encode_content(next_day_at=next_day_at, cards=content_cards, lookups=lookups)
    return revlog_bytes, extras_gz, content_gz, words


def write_donations(
    tool: AgeTool, out_dir: Path, recipient: str, n_donors: int, n_cards: int, days: int, seed: int
) -> list[str]:
    """Write synthetic donations; content is encrypted (pinned age CLI, plaintext on its stdin) before it
    touches disk. Returns all headwords used."""
    out_dir.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(seed)
    words: list[str] = []
    for i in range(n_donors):
        donor = f"{rng.integers(0, 2**63):016x}{i:016x}"
        rv, ex, content, w = make_donor(rng, n_cards, days)
        (out_dir / f"{donor}.revlog").write_bytes(rv)
        (out_dir / f"{donor}.extras.json.gz").write_bytes(ex)
        (out_dir / f"{donor}.content.age").write_bytes(tool.encrypt(recipient, content))
        words.extend(w)
    return words
