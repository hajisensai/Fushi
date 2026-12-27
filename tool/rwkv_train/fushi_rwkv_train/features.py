"""Turn :class:`UserHistory` objects into per-review training rows (all in memory).

One row = one rated review. Every feature uses only information available **before** that answer:

* core (always): elapsed time, review index on the card, state before the answer, previous rating, lapses,
  prior success rate, previous answer duration, same-day counts, user activity;
* content (switch ``content``): word attributes (kind, length, scripts, optional word-frequency / kanji-grade
  tables) and the hashed characters of headword + reading for a character encoder;
* bucket (switch ``bucket``): ``hash(headword, reading) mod N`` id for an embedding;
* lookups (switch ``lookups``): per-card summaries of lookup events that match the card's word or were the
  popup the card was made in — count since the previous review, time since the last one, count before the
  card was made, totals, source mix, mean dwell — plus user-level lookup activity and a cross-user
  "how many other training users looked this word up" prior (leave-one-user-out, training users only).

Leakage rules (spec 第 3 步): the lookup in whose popup the card was made is never counted; a lookup with
source ``srs_review`` that falls after the previous answer of that card and at/before the current answer is
question-face and dropped entirely ("I don't know"). The show time is NOT reconstructed from
``taken_millis`` (the export truncates it to 60 s); all other lookups count only for reviews answered after
them. User-level counts use only non-``srs_review`` lookups strictly before the answer, which cannot depend on
the truncated durations.

Ablation = the channel is zero-filled and its flag bit is 0 for every row, which is exactly how
srs-benchmark rows (no content, no lookups) look.
"""

from __future__ import annotations

import hashlib
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from .content import SCRIPT_BITS, SCRIPT_KANJI, scripts_of
from .jmdict import JmdictIndex, fold_kana
from .history import KIND_NAMES, KIND_WORD, SOURCE_NAMES, SOURCE_SRS_REVIEW, CardContent, Lookups, UserHistory

CORE_DIM = 19
N_KINDS = len(KIND_NAMES)
CONTENT_DIM = N_KINDS + 1 + SCRIPT_BITS + 2 + 2  # kind one-hot, chars, scripts, freq(has, val), grade(has, val)
N_SOURCES = len(SOURCE_NAMES)
LOOKUP_DIM = 7 + N_SOURCES + 2  # see _lookup_features + user activity + cross-user prior
CHAR_LEN = 16
CHAR_VOCAB = 8192
CHAR_PAD, CHAR_SEP = 0, 1
DURATION_CAP_MS = 60_000  # srs-benchmark durations are capped at 60 s; cap Fushi's the same way


@dataclass(frozen=True)
class Ablation:
    content: bool = True
    bucket: bool = True
    lookups: bool = True

    def tag(self) -> str:
        return "c{}b{}l{}".format(int(self.content), int(self.bucket), int(self.lookups))


@dataclass
class AttributeTables:
    """Optional public tables looked up on the training side (never uploaded by the app).

    ``word_freq``: headword -> frequency rank (1 = most frequent). ``kanji_grade``: kanji -> school grade
    (1..6, 8 = secondary/jōyō, 9/10 = jinmeiyō / non-jōyō). TSV files: ``key<TAB>number`` per line.
    """

    word_freq: dict[str, int] = field(default_factory=dict)
    kanji_grade: dict[str, int] = field(default_factory=dict)
    jmdict: JmdictIndex = field(default_factory=JmdictIndex)

    @staticmethod
    def load(
        word_freq_tsv: Path | None, kanji_grade_tsv: Path | None, jmdict_tsv: Path | None = None
    ) -> "AttributeTables":
        def read(p: Path | None) -> dict[str, int]:
            out: dict[str, int] = {}
            if p is None:
                return out
            for line in p.read_text(encoding="utf-8").splitlines():
                parts = line.split("\t")
                if len(parts) >= 2 and parts[1].strip().lstrip("-").isdigit():
                    out.setdefault(parts[0], int(parts[1]))
            return out

        return AttributeTables(
            word_freq=read(word_freq_tsv), kanji_grade=read(kanji_grade_tsv), jmdict=JmdictIndex.load(jmdict_tsv)
        )

    def word_key(self, headword: str, reading: str | None) -> str:
        """One key per word: the JMdict entry when the pair names exactly one, else headword + reading."""
        entry = self.jmdict.entry(headword, norm_reading(reading))
        return word_key(headword, reading) if entry is None else f"\x1ejmdict\x1f{entry}"


@dataclass
class FeatureTable:
    users: list[str]
    user_idx: np.ndarray  # int32 [R]
    review_index: np.ndarray  # int32 [R] 0 = first review of the card
    label: np.ndarray  # float32 [R] 1 = recalled (rating > 1)
    core: np.ndarray  # float32 [R, CORE_DIM]
    content: np.ndarray  # float32 [R, CONTENT_DIM]
    chars: np.ndarray  # int32 [R, CHAR_LEN]
    bucket: np.ndarray  # int64 [R] 0 = none
    lookup: np.ndarray  # float32 [R, LOOKUP_DIM]
    flags: np.ndarray  # float32 [R, 2] (has_content, has_lookups)

    def __len__(self) -> int:
        return int(self.label.shape[0])


def _stable_hash(text: str) -> int:
    return int.from_bytes(hashlib.blake2b(text.encode("utf-8"), digest_size=8).digest(), "little")


def norm_reading(reading: str | None) -> str | None:
    """Reading for matching: kana-folded and lower-cased; ``None`` when empty or still containing kanji.

    Card readings are the kernel's ``reading_key`` (brackets/HTML stripped, lowercased, not kana-folded), so
    a ``食[た]べる`` field becomes ``食べる``: a kanji-bearing "reading" is not a reading, so matching falls
    back to the headword only. Lookup readings are JMdict hiragana.
    """
    if not reading:
        return None
    r = fold_kana(reading.lower())
    return None if scripts_of(r) & SCRIPT_KANJI else r


def word_key(headword: str, reading: str | None) -> str:
    return headword + "\x1f" + (norm_reading(reading) or "")


def _char_ids(headword: str, reading: str | None) -> np.ndarray:
    ids = [2 + (ord(ch) % (CHAR_VOCAB - 2)) for ch in headword]
    if reading:
        ids.append(CHAR_SEP)
        ids.extend(2 + (ord(ch) % (CHAR_VOCAB - 2)) for ch in reading)
    out = np.zeros(CHAR_LEN, dtype=np.int32)
    ids = ids[:CHAR_LEN]
    out[: len(ids)] = ids
    return out


def _group_starts(sorted_keys: np.ndarray) -> np.ndarray:
    """Boolean mask of positions that start a new group in an already sorted key array."""
    start = np.ones(sorted_keys.shape[0], dtype=bool)
    start[1:] = sorted_keys[1:] != sorted_keys[:-1]
    return start


def _cumcount_from_starts(start: np.ndarray) -> np.ndarray:
    """0,1,2,... within runs, given the run-start mask."""
    idx = np.arange(start.shape[0])
    return idx - np.maximum.accumulate(np.where(start, idx, 0))


def _cumcount(sorted_keys: np.ndarray) -> np.ndarray:
    """0,1,2,... within runs of equal keys."""
    return _cumcount_from_starts(_group_starts(sorted_keys))


def _core_features(u: UserHistory) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    r = u.reviews
    n = len(r)
    order = np.lexsort((r.t_ms, r.card))  # by card, then time
    card_s = r.card[order]
    start = _group_starts(card_s)
    k = _cumcount(card_s)

    def prev(a: np.ndarray, fill: float) -> np.ndarray:
        out = np.empty(n, dtype=np.float64)
        out[0:1] = fill
        out[1:] = a[:-1]
        out[start] = fill
        return out

    rating_s = r.rating[order].astype(np.int64)
    success_s = (rating_s > 1).astype(np.float64)
    lapse_s = ((rating_s == 1) & (k > 0)).astype(np.float64)

    def shifted_cumsum(x: np.ndarray) -> np.ndarray:
        c = np.cumsum(x)
        before = c - x
        group_base = np.maximum.accumulate(np.where(start, before, -np.inf))
        return before - group_base

    succ_before = shifted_cumsum(success_s)
    lapses_before = shifted_cumsum(lapse_s)
    prev_rating = prev(rating_s.astype(np.float64), 0.0).astype(np.int64)
    prev_dur = prev(np.minimum(r.duration_ms[order], DURATION_CAP_MS).astype(np.float64), 0.0)
    day_s = r.day[order]
    first_day = np.maximum.accumulate(np.where(start, np.arange(n), 0))
    days_since_first = (day_s - day_s[first_day]).astype(np.float64)
    same_day_prior = _cumcount_from_starts(start | _group_starts(day_s))

    # user-level, chronological
    chrono_rank = np.empty(n, dtype=np.int64)
    chrono = np.argsort(r.t_ms, kind="stable")
    chrono_rank[chrono] = np.arange(n)
    day_c = r.day[chrono]
    today_rank = np.empty(n, dtype=np.int64)
    today_rank[chrono] = _cumcount(day_c)

    f = np.zeros((n, CORE_DIM), dtype=np.float64)
    ed = r.elapsed_days[order].astype(np.float64)
    es = r.elapsed_s[order]
    f[:, 0] = np.log1p(np.maximum(ed, 0))
    f[:, 1] = np.log1p(np.maximum(es, 0) / 86400.0)
    f[:, 2] = k == 0
    f[:, 3] = np.log1p(k)
    st = r.state[order].astype(np.int64)
    f[np.arange(n), 4 + np.clip(st, 0, 3)] = 1.0
    has_prev = prev_rating > 0
    f[np.nonzero(has_prev)[0], 7 + prev_rating[has_prev]] = 1.0  # 8..11
    f[:, 12] = np.log1p(lapses_before)
    f[:, 13] = np.where(k > 0, succ_before / np.maximum(k, 1), 0.0)
    f[:, 14] = np.log1p(prev_dur / 1000.0)
    f[:, 15] = np.log1p(same_day_prior)
    f[:, 16] = np.log1p(chrono_rank[order])
    f[:, 17] = np.log1p(today_rank[order])
    f[:, 18] = np.log1p(days_since_first)
    label = success_s.astype(np.float32)
    return order, f.astype(np.float32), np.stack([k, label]).T  # k as float alongside label


def _content_features(
    u: UserHistory, order: np.ndarray, tables: AttributeTables, bucket_n: int
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, list[str | None]]:
    """Per-row content features; also returns per-row word keys (for the lookup prior)."""
    n = order.shape[0]
    feats = np.zeros((n, CONTENT_DIM), dtype=np.float32)
    chars = np.zeros((n, CHAR_LEN), dtype=np.int32)
    bucket = np.zeros(n, dtype=np.int64)
    has = np.zeros(n, dtype=np.float32)
    keys: list[str | None] = [None] * n
    c: CardContent | None = u.content
    if c is None:
        return feats, chars, bucket, has, keys
    if c.card.shape[0] == 0:
        return feats, chars, bucket, has, keys
    card_rows = u.reviews.card[order]
    pos_c = np.clip(np.searchsorted(c.card, card_rows), 0, c.card.shape[0] - 1)
    found = c.card[pos_c] == card_rows
    per_card: dict[int, tuple[np.ndarray, np.ndarray, int, str | None]] = {}
    for i in np.nonzero(found)[0]:
        ci = int(pos_c[i])
        cached = per_card.get(ci)
        if cached is None:
            vec = np.zeros(CONTENT_DIM, dtype=np.float32)
            kind = int(c.kind[ci])
            vec[kind] = 1.0
            if c.chars[ci] >= 0:
                vec[N_KINDS] = min(float(c.chars[ci]) / 10.0, 3.0)
            if c.scripts[ci] >= 0:
                for b in range(SCRIPT_BITS):
                    vec[N_KINDS + 1 + b] = float((int(c.scripts[ci]) >> b) & 1)
            ch = np.zeros(CHAR_LEN, dtype=np.int32)
            bk = 0
            key = None
            hw = c.headword[ci]
            if kind == KIND_WORD and hw:
                rd = c.reading[ci]
                base = N_KINDS + 1 + SCRIPT_BITS
                rank = tables.word_freq.get(hw)
                if rank is not None and rank > 0:
                    vec[base] = 1.0
                    vec[base + 1] = float(np.log(rank) / np.log(1e6))
                grades = [tables.kanji_grade[x] for x in hw if x in tables.kanji_grade]
                if grades:
                    vec[base + 2] = 1.0
                    vec[base + 3] = max(grades) / 10.0
                ch = _char_ids(hw, rd)
                key = tables.word_key(hw, rd)
                bk = 1 + _stable_hash(key) % bucket_n
            cached = (vec, ch, bk, key)
            per_card[ci] = cached
        feats[i], chars[i], bucket[i], keys[i] = cached
        has[i] = 1.0
    return feats, chars, bucket, has, keys


def _lookup_matches(u: UserHistory, tables: AttributeTables) -> dict[int, np.ndarray]:
    """card id -> indices of lookups that concern it: same headword (and reading, when both have one), the same
    JMdict entry under another spelling, or the card was made in that popup."""
    c, lk = u.content, u.lookups
    assert lk is not None
    by_hw: dict[str, list[tuple[int, str | None]]] = {}
    by_entry: dict[int, list[int]] = {}
    if c is not None:
        for card, kind, hw, rd in zip(c.card.tolist(), c.kind.tolist(), c.headword, c.reading):
            if kind == KIND_WORD and hw:
                by_hw.setdefault(hw, []).append((card, norm_reading(rd)))
                entry = tables.jmdict.entry(hw, norm_reading(rd))
                if entry is not None:
                    by_entry.setdefault(entry, []).append(card)
    out: dict[int, list[int]] = {}
    for i in range(len(lk)):
        hw, rd = lk.headword[i], norm_reading(lk.reading[i])
        if hw:
            for card, crd in by_hw.get(hw, ()):
                if rd is None or crd is None or rd == crd:
                    out.setdefault(card, []).append(i)
            entry = tables.jmdict.entry(hw, rd)
            if entry is not None:
                for card in by_entry.get(entry, ()):
                    out.setdefault(card, []).append(i)
        made = int(lk.card[i])
        if made >= 0:
            out.setdefault(made, []).append(i)
    return {card: np.unique(np.asarray(ix, dtype=np.int64)) for card, ix in out.items()}


def _lookup_features(
    u: UserHistory, order: np.ndarray, tables: AttributeTables
) -> tuple[np.ndarray, np.ndarray]:
    n = order.shape[0]
    f = np.zeros((n, LOOKUP_DIM), dtype=np.float32)
    has = np.zeros(n, dtype=np.float32)
    lk: Lookups | None = u.lookups
    if lk is None:
        return f, has
    has[:] = 1.0
    r = u.reviews
    card_s = r.card[order]
    t_s = r.t_ms[order]
    matches = _lookup_matches(u, tables)
    starts = np.nonzero(_group_starts(card_s))[0]
    ends = np.append(starts[1:], n)
    for s, e in zip(starts.tolist(), ends.tolist()):
        card = int(card_s[s])
        ix = matches.get(card)
        if ix is None or ix.size == 0:
            continue
        T = t_s[s:e]
        lt = lk.t_ms[ix]
        made_here = lk.card[ix] == card
        creation = int(lt[made_here].min()) if made_here.any() else None
        keep = ~made_here  # the popup the card was made in never counts
        srs = lk.source[ix] == SOURCE_SRS_REVIEW
        # Question face: an srs_review lookup after the previous answer of this card and at/before the current
        # one (first answer with T >= lt). No show time is reconstructed (taken_millis is truncated at export).
        q_idx = np.searchsorted(T, lt, side="left")
        keep &= ~(srs & (q_idx < T.shape[0]))
        nxt = np.searchsorted(T, lt, side="right")  # first answer strictly after the lookup
        lt, w = lt[keep], nxt[keep]
        src = lk.source[ix][keep].astype(np.int64)
        dwell = np.minimum(lk.dwell_ms[ix][keep], 60_000).astype(np.float64)
        k = e - s
        win = np.bincount(w, minlength=k + 1)[:k].astype(np.float64)
        total_before = np.cumsum(win)
        last_idx = np.searchsorted(lt, T, side="left") - 1  # lt is chronological (lookups are)
        has_last = last_idx >= 0
        if lt.size:
            since_last_days = np.where(has_last, (T - lt[np.maximum(last_idx, 0)]) / 86_400_000.0, 0.0)
        else:
            since_last_days = np.zeros(k)
        anchor = creation if creation is not None else int(T[0])
        pre_creation = float(np.count_nonzero(lt < anchor))
        dwell_sum = np.bincount(w, weights=dwell, minlength=k + 1)[:k]
        rows = slice(s, e)
        f[rows, 0] = np.log1p(win)
        f[rows, 1] = has_last
        f[rows, 2] = np.log1p(np.maximum(since_last_days, 0.0))
        f[rows, 3] = np.log1p(pre_creation)
        f[rows, 4] = np.log1p(total_before)
        f[rows, 5] = np.where(win > 0, np.log1p(dwell_sum / np.maximum(win, 1) / 1000.0), 0.0)
        f[rows, 6] = creation is not None
        for sidx in range(N_SOURCES):
            m = src == sidx
            if m.any():
                f[rows, 7 + sidx] = np.log1p(np.bincount(w[m], minlength=k + 1)[:k])
    # user activity: non-review lookups strictly before the answer (duration-independent, see module doc)
    outside = lk.t_ms[lk.source != SOURCE_SRS_REVIEW]
    f[:, 7 + N_SOURCES] = np.log1p(np.searchsorted(outside, t_s, side="left"))
    return f, has


def build_features(
    users: list[UserHistory],
    ablation: Ablation,
    tables: AttributeTables | None = None,
    bucket_n: int = 1 << 16,
    prior_users: set[str] | None = None,
) -> FeatureTable:
    """Rows for all users. ``prior_users`` = users whose lookups feed the cross-user word prior (train split)."""
    tables = tables or AttributeTables()
    parts: dict[str, list[np.ndarray]] = {k: [] for k in ("uidx", "kidx", "label", "core", "content", "chars", "bucket", "lookup", "flags")}
    row_keys: list[list[str | None]] = []
    user_key_sets: list[set[str]] = []
    for ui, u in enumerate(users):
        if len(u.reviews) == 0:
            row_keys.append([])
            user_key_sets.append(set())
            continue
        order, core, k_label = _core_features(u)
        cfeat, chars, bucket, has_c, keys = _content_features(u, order, tables, bucket_n)
        lfeat, has_l = _lookup_features(u, order, tables)
        n = order.shape[0]
        parts["uidx"].append(np.full(n, ui, dtype=np.int32))
        parts["kidx"].append(k_label[:, 0].astype(np.int32))
        parts["label"].append(k_label[:, 1].astype(np.float32))
        parts["core"].append(core)
        parts["content"].append(cfeat)
        parts["chars"].append(chars)
        parts["bucket"].append(bucket)
        parts["lookup"].append(lfeat)
        parts["flags"].append(np.stack([has_c, has_l], axis=1))
        row_keys.append(keys)
        lk = u.lookups
        kset: set[str] = set()
        if lk is not None:
            kset = {tables.word_key(hw, rd) for hw, rd in zip(lk.headword, lk.reading) if hw}
        user_key_sets.append(kset)

    if not parts["label"]:
        raise ValueError("no reviews")
    cat = {k: np.concatenate(v) for k, v in parts.items()}

    # cross-user prior: how many *other* prior users looked this word up (leave-one-user-out)
    prior_users = prior_users if prior_users is not None else {u.user for u in users}
    counts: dict[str, int] = {}
    for u, ks in zip(users, user_key_sets):
        if u.user in prior_users:
            for key in ks:
                counts[key] = counts.get(key, 0) + 1
    prior = np.zeros(cat["label"].shape[0], dtype=np.float32)
    off = 0
    for u, keys, ks in zip(users, row_keys, user_key_sets):
        own = 1 if u.user in prior_users else 0
        for j, key in enumerate(keys):
            if key is not None:
                prior[off + j] = np.log1p(max(counts.get(key, 0) - (own if key in ks else 0), 0))
        off += len(keys)
    lookup = cat["lookup"]
    lookup[:, LOOKUP_DIM - 1] = prior * (cat["flags"][:, 1] > 0)

    flags = cat["flags"]
    content, chars, bucket = cat["content"], cat["chars"], cat["bucket"]
    if not ablation.content:
        content[:] = 0
        chars[:] = 0
        flags[:, 0] = 0
    if not ablation.bucket:
        bucket[:] = 0
    if not ablation.lookups:
        lookup[:] = 0
        flags[:, 1] = 0
    return FeatureTable(
        users=[u.user for u in users],
        user_idx=cat["uidx"],
        review_index=cat["kidx"],
        label=cat["label"],
        core=cat["core"],
        content=content,
        chars=chars,
        bucket=bucket,
        lookup=lookup,
        flags=flags,
    )
