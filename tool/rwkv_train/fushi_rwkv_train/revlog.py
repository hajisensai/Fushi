"""Fushi ``.revlog`` reader/writer: the protobuf encoding of ``anki.stats.Dataset``.

The schema is built at runtime from a ``FileDescriptorProto`` that mirrors ankitects/anki
``proto/anki/stats.proto`` (only the messages the file uses), so no generated code or protoc is needed.
Field numbers/types must stay identical to docs/srs-donation-data-format.md section 2.
"""

from __future__ import annotations

import numpy as np
from google.protobuf import descriptor_pb2, descriptor_pool, message_factory

from .history import STATE_LEARNING, STATE_NEW, STATE_RELEARNING, STATE_REVIEW, Reviews

_F = descriptor_pb2.FieldDescriptorProto

# Anki ReviewKind (before the answer).
KIND_LEARNING, KIND_REVIEW, KIND_RELEARNING, KIND_FILTERED, KIND_MANUAL, KIND_RESCHEDULED = 0, 1, 2, 3, 4, 5


def _build_dataset_class() -> type:
    fdp = descriptor_pb2.FileDescriptorProto(name="fushi_anki_stats_dataset.proto", package="anki.stats", syntax="proto3")

    def msg(name: str, fields: list[tuple[str, int, int, int, str | None]]) -> descriptor_pb2.DescriptorProto:
        m = fdp.message_type.add(name=name)
        for fname, num, ftype, label, type_name in fields:
            f = m.field.add(name=fname, number=num, type=ftype, label=label)
            if type_name:
                f.type_name = type_name
        return m

    opt, rep = _F.LABEL_OPTIONAL, _F.LABEL_REPEATED
    rev = msg(
        "RevlogEntry",
        [
            ("id", 1, _F.TYPE_INT64, opt, None),
            ("cid", 2, _F.TYPE_INT64, opt, None),
            ("usn", 3, _F.TYPE_INT32, opt, None),
            ("button_chosen", 4, _F.TYPE_UINT32, opt, None),
            ("interval", 5, _F.TYPE_INT32, opt, None),
            ("last_interval", 6, _F.TYPE_INT32, opt, None),
            ("ease_factor", 7, _F.TYPE_UINT32, opt, None),
            ("taken_millis", 8, _F.TYPE_UINT32, opt, None),
            ("review_kind", 9, _F.TYPE_ENUM, opt, ".anki.stats.RevlogEntry.ReviewKind"),
        ],
    )
    enum = rev.enum_type.add(name="ReviewKind")
    for i, n in enumerate(["LEARNING", "REVIEW", "RELEARNING", "FILTERED", "MANUAL", "RESCHEDULED"]):
        enum.value.add(name=n, number=i)
    msg(
        "CardEntry",
        [
            ("id", 1, _F.TYPE_INT64, opt, None),
            ("note_id", 2, _F.TYPE_INT64, opt, None),
            ("deck_id", 3, _F.TYPE_INT64, opt, None),
            ("template_idx", 4, _F.TYPE_UINT32, opt, None),
            ("notetype_id", 5, _F.TYPE_INT64, opt, None),
        ],
    )
    msg("DeckEntry", [("id", 1, _F.TYPE_INT64, opt, None), ("parent_id", 2, _F.TYPE_INT64, opt, None), ("preset_id", 3, _F.TYPE_INT64, opt, None)])
    msg(
        "Dataset",
        [
            ("revlogs", 1, _F.TYPE_MESSAGE, rep, ".anki.stats.RevlogEntry"),
            ("cards", 2, _F.TYPE_MESSAGE, rep, ".anki.stats.CardEntry"),
            ("decks", 3, _F.TYPE_MESSAGE, rep, ".anki.stats.DeckEntry"),
            ("next_day_at", 4, _F.TYPE_INT64, opt, None),
        ],
    )
    pool = descriptor_pool.DescriptorPool()
    pool.Add(fdp)
    return message_factory.GetMessageClass(pool.FindMessageTypeByName("anki.stats.Dataset"))


Dataset = _build_dataset_class()


class RevlogData:
    """Decoded ``.revlog``: reviews in the file's order (cid, id) plus card/deck maps."""

    def __init__(self, raw: bytes) -> None:
        ds = Dataset()
        ds.ParseFromString(raw)
        n = len(ds.revlogs)
        self.id = np.fromiter((r.id for r in ds.revlogs), dtype=np.int64, count=n)
        self.cid = np.fromiter((r.cid for r in ds.revlogs), dtype=np.int64, count=n)
        self.button = np.fromiter((r.button_chosen for r in ds.revlogs), dtype=np.int64, count=n)
        self.taken = np.fromiter((r.taken_millis for r in ds.revlogs), dtype=np.int64, count=n)
        self.kind = np.fromiter((r.review_kind for r in ds.revlogs), dtype=np.int64, count=n)
        self.next_day_at = int(ds.next_day_at)
        self.card_note = {int(c.id): int(c.note_id) for c in ds.cards}
        self.card_deck = {int(c.id): int(c.deck_id) for c in ds.cards}
        self.card_ids = np.array(sorted(self.card_note), dtype=np.int64)
        self.deck_preset = {int(d.id): int(d.preset_id) for d in ds.decks}


def day_of(t_ms: np.ndarray, next_day_at_s: int) -> np.ndarray:
    """Review-day index relative to "tomorrow" (−1 = export day), docs/srs-donation-data-format.md §4.1."""
    return np.floor_divide(t_ms - next_day_at_s * 1000, 86_400_000)


def to_reviews(data: RevlogData) -> Reviews:
    """Rated reviews in chronological order with per-card elapsed time and benchmark-style state."""
    keep = (data.button >= 1) & (data.button <= 4) & (data.kind != KIND_MANUAL) & (data.kind != KIND_RESCHEDULED)
    order = np.lexsort((data.cid[keep], data.id[keep]))  # by time, ties by card
    t = data.id[keep][order]
    card = data.cid[keep][order]
    kind = data.kind[keep][order]
    day = day_of(t, data.next_day_at)
    n = t.shape[0]
    elapsed_s = np.full(n, -1.0)
    elapsed_days = np.full(n, -1, dtype=np.int64)
    first = np.ones(n, dtype=bool)
    by_card = np.lexsort((t, card))
    c_sorted = card[by_card]
    same = np.zeros(n, dtype=bool)
    same[1:] = c_sorted[1:] == c_sorted[:-1]
    prev_idx = by_card[:-1][same[1:]]
    cur_idx = by_card[1:][same[1:]]
    elapsed_s[cur_idx] = (t[cur_idx] - t[prev_idx]) / 1000.0
    elapsed_days[cur_idx] = day[cur_idx] - day[prev_idx]
    first[cur_idx] = False
    state = np.select(
        [first, kind == KIND_LEARNING, kind == KIND_RELEARNING],
        [STATE_NEW, STATE_LEARNING, STATE_RELEARNING],
        default=STATE_REVIEW,  # REVIEW and Anki-imported FILTERED
    ).astype(np.int8)
    return Reviews(
        card=card,
        t_ms=t,
        day=day,
        elapsed_s=elapsed_s,
        elapsed_days=elapsed_days,
        rating=data.button[keep][order].astype(np.int8),
        state=state,
        duration_ms=data.taken[keep][order],
    )


def encode_dataset(
    revlogs: list[dict[str, int]], cards: list[dict[str, int]], decks: list[dict[str, int]], next_day_at: int
) -> bytes:
    """Build ``.revlog`` bytes (used by the synthetic smoke test and by reader tests)."""
    ds = Dataset(next_day_at=next_day_at)
    for r in sorted(revlogs, key=lambda r: (r["cid"], r["id"])):
        ds.revlogs.add(**r)
    for c in sorted(cards, key=lambda c: c["id"]):
        ds.cards.add(**c)
    for d in sorted(decks, key=lambda d: d["id"]):
        ds.decks.add(**d)
    return ds.SerializeToString()
