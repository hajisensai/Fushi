"""Plaintext content payload (age-decrypted) reader/writer.

Format: gzip-compressed UTF-8 JSON, ``fushi-srs-donation-content`` version 1, column-wise. The normative
definition is docs/specs/2026-12-11-srs-rwkv-content-lookup.md section C "明文格式"; keep both in sync.
The input here is always ``bytes`` already in memory (decrypted by :mod:`secure_loader`); this module has
no file I/O on purpose.
"""

from __future__ import annotations

import gzip
import json
import zlib
from typing import Any

import numpy as np

from .history import KEY_SRC_NAMES, KIND_EXCLUDED, KIND_NAMES, KIND_PRIVATE, KIND_NONE, KIND_WORD, SOURCE_NAMES, CardContent, Lookups

FORMAT = "fushi-srs-donation-content"
VERSION = 1
DAY_MS = 86_400_000
# The recipient key is public, so any donor can upload garbage: bound the plaintext (gzip bomb guard).
MAX_PLAINTEXT_BYTES = 256 * 1024 * 1024

# `scripts` bitmask
SCRIPT_HIRAGANA, SCRIPT_KATAKANA, SCRIPT_KANJI, SCRIPT_LATIN, SCRIPT_DIGIT, SCRIPT_OTHER = 1, 2, 4, 8, 16, 32
SCRIPT_BITS = 6


class ContentFormatError(ValueError):
    """Raised on malformed payloads. Messages never include payload values."""


def gunzip_capped(raw_gz: bytes, cap: int = MAX_PLAINTEXT_BYTES) -> bytes:
    """Streaming gzip decompression that never materializes more than ``cap`` bytes."""
    d = zlib.decompressobj(wbits=31)
    try:
        out = d.decompress(raw_gz, cap + 1)
    except zlib.error:
        raise ContentFormatError("corrupt gzip stream") from None
    if len(out) > cap:
        raise ContentFormatError("content payload too large")
    if not d.eof:
        raise ContentFormatError("truncated gzip stream")
    return out


def _remap(names: list[str], known: tuple[str, ...], what: str) -> np.ndarray:
    if not isinstance(names, list) or not all(isinstance(n, str) for n in names):
        raise ContentFormatError(f"bad {what}")
    try:
        return np.array([known.index(n) for n in names], dtype=np.int64)
    except ValueError:
        raise ContentFormatError(f"unknown name in {what}") from None


def _take(table: np.ndarray, idx: np.ndarray, what: str) -> np.ndarray:
    """``table[idx]`` with every index bounds-checked (negative indexes would silently wrap)."""
    if idx.size and (int(idx.min()) < 0 or int(idx.max()) >= table.shape[0]):
        raise ContentFormatError(f"index out of range in {what}")
    return table[idx]


def _col(cols: dict[str, Any], key: str, n: int | None) -> list[Any]:
    if key not in cols or not isinstance(cols[key], list):
        raise ContentFormatError(f"missing column {key}")
    v = cols[key]
    if n is not None and len(v) != n:
        raise ContentFormatError(f"column {key} has the wrong length")
    return v


def _ints(values: list[Any], null: int = -1) -> np.ndarray:
    return np.array([null if v is None else int(v) for v in values], dtype=np.int64)


def _strs(values: list[Any]) -> list[str | None]:
    out: list[str | None] = []
    for v in values:
        if v is not None and not isinstance(v, str):
            raise ContentFormatError("non-string word")
        out.append(v)
    return out


def parse_content(raw_gz: bytes) -> tuple[int, CardContent, Lookups]:
    """Return ``(next_day_at_s, cards, lookups)`` with lookup times converted to absolute ms.

    Hostile input only ever raises :class:`ContentFormatError` (type-only message, no payload values).
    """
    try:
        return _parse_content(raw_gz)
    except ContentFormatError:
        raise
    except Exception as exc:
        raise ContentFormatError(f"malformed content payload ({type(exc).__name__})") from None


def _parse_content(raw_gz: bytes) -> tuple[int, CardContent, Lookups]:
    doc = json.loads(gunzip_capped(raw_gz).decode("utf-8"))
    if not isinstance(doc, dict) or doc.get("format") != FORMAT:
        raise ContentFormatError("not a fushi content payload")
    if doc.get("version") != VERSION:
        raise ContentFormatError("unsupported content version")
    next_day_at = int(doc["nextDayAt"])
    kind_map = _remap(doc["kindNames"], KIND_NAMES, "kindNames")
    src_map = _remap(doc["sourceNames"], SOURCE_NAMES, "sourceNames")
    keysrc_map = _remap(doc["keySrcNames"], KEY_SRC_NAMES, "keySrcNames")

    c = doc["cards"]
    ids = _ints(_col(c, "id", None))
    n = ids.shape[0]
    order = np.argsort(ids, kind="stable")
    hw = _strs(_col(c, "headword", n))
    rd = _strs(_col(c, "reading", n))
    cards = CardContent(
        card=ids[order],
        kind=_take(kind_map, _ints(_col(c, "kind", n)), "cards.kind")[order].astype(np.int8),
        headword=[hw[i] for i in order],
        reading=[rd[i] for i in order],
        chars=_ints(_col(c, "chars", n))[order].astype(np.int32),
        scripts=_ints(_col(c, "scripts", n))[order].astype(np.int32),
    )
    if np.any(cards.card[1:] == cards.card[:-1]):
        raise ContentFormatError("duplicate card id")

    lk = doc["lookups"]
    day = _ints(_col(lk, "day", None))
    m = day.shape[0]
    ms_in_day = _ints(_col(lk, "msInDay", m))
    if np.any((ms_in_day < 0) | (ms_in_day >= DAY_MS)):
        raise ContentFormatError("msInDay out of range")
    t_ms = next_day_at * 1000 + day * DAY_MS + ms_in_day
    if np.any(t_ms[1:] < t_ms[:-1]):
        raise ContentFormatError("lookups are not in chronological order")
    lkind = _take(kind_map, _ints(_col(lk, "kind", m)), "lookups.kind")
    if np.any(lkind == KIND_NONE):
        raise ContentFormatError("lookup kind must be word, private or excluded")
    excluded = lkind == KIND_EXCLUDED
    # `excluded` rows carry only time / source / dwell: every word field must be null (a word that was
    # supposed to stay on the device is never trusted into the features, whatever the file says).
    hw = _strs(_col(lk, "headword", m))
    rd = _strs(_col(lk, "reading", m))
    key_raw = _ints(_col(lk, "keySrc", m))
    card_raw = _ints(_col(lk, "cardId", m))
    for i in np.nonzero(excluded)[0].tolist():
        hw[i] = rd[i] = None
    card_raw[excluded] = -1
    if np.any((key_raw < 0) & ~excluded):
        raise ContentFormatError("keySrc missing on a non-excluded lookup")
    key_raw[excluded] = 0
    _col(lk, "candidates", m)  # present per contract; not a model input yet
    lookups = Lookups(
        t_ms=t_ms,
        kind=lkind.astype(np.int8),
        headword=hw,
        reading=rd,
        source=_take(src_map, _ints(_col(lk, "source", m)), "lookups.source").astype(np.int8),
        key_src=_take(keysrc_map, key_raw, "lookups.keySrc").astype(np.int8),
        dwell_ms=_ints(_col(lk, "dwellMs", m), null=0),
        card=card_raw,
    )
    return next_day_at, cards, lookups


def scripts_of(text: str) -> int:
    """`scripts` bitmask of a string. Must stay identical to ``_scriptOf`` in
    packages/fushi_engine/lib/srs/apkg/srs_donation_content.dart (the Dart exporter); the table-driven test
    in tests/test_pipeline.py mirrors the Dart cases."""
    mask = 0
    for ch in text:
        o = ord(ch)
        if 0x3041 <= o <= 0x309F:
            mask |= SCRIPT_HIRAGANA
        elif 0x30A0 <= o <= 0x30FF or 0x31F0 <= o <= 0x31FF or 0xFF66 <= o <= 0xFF9F:
            mask |= SCRIPT_KATAKANA
        elif (
            0x4E00 <= o <= 0x9FFF
            or 0x3400 <= o <= 0x4DBF
            or 0xF900 <= o <= 0xFAFF
            or 0x20000 <= o <= 0x3FFFF
            or o in (0x3005, 0x3006, 0x3007, 0x303B)
        ):
            mask |= SCRIPT_KANJI
        elif 0x30 <= o <= 0x39 or 0xFF10 <= o <= 0xFF19:
            mask |= SCRIPT_DIGIT
        elif (
            0x41 <= o <= 0x5A
            or 0x61 <= o <= 0x7A
            or 0xFF21 <= o <= 0xFF3A
            or 0xFF41 <= o <= 0xFF5A
            or (0xC0 <= o <= 0x24F and o not in (0xD7, 0xF7))
        ):
            mask |= SCRIPT_LATIN
        else:
            mask |= SCRIPT_OTHER
    return mask


def encode_content(
    *,
    next_day_at: int,
    cards: list[dict[str, Any]],
    lookups: list[dict[str, Any]],
    app_version: str = "0.0.0+0",
    exported_at: int = 0,
    utc_offset_min: int = 0,
    rollover_hour: int = 4,
) -> bytes:
    """Build a v1 payload (gzip JSON). Used by the smoke test; mirrors the Dart exporter's output (srs_donation_content.dart).

    ``cards`` rows: ``{id, kind, headword?, reading?}``; ``lookups`` rows: ``{t_ms, kind, headword, reading,
    keySrc, source, dwellMs, cardId?, candidates?}`` with names (not indices) for kind/keySrc/source.
    """

    def attrs(hw: str | None) -> tuple[int | None, int | None]:
        return (None, None) if hw is None else (len(hw), scripts_of(hw))

    cards = sorted(cards, key=lambda r: r["id"])
    ccols: dict[str, list[Any]] = {k: [] for k in ("id", "kind", "headword", "reading", "chars", "scripts")}
    for r in cards:
        kind = r["kind"]
        hw = r.get("headword") if kind in ("word", "private") else None
        ch, sc = attrs(hw)
        ccols["id"].append(r["id"])
        ccols["kind"].append(KIND_NAMES.index(kind))
        ccols["headword"].append(hw if kind == "word" else None)
        ccols["reading"].append(r.get("reading") if kind == "word" else None)
        ccols["chars"].append(None if kind == "excluded" else ch)
        ccols["scripts"].append(None if kind == "excluded" else sc)
    lcols: dict[str, list[Any]] = {
        k: [] for k in ("day", "msInDay", "kind", "headword", "reading", "chars", "scripts", "keySrc", "source", "dwellMs", "cardId", "candidates")
    }
    for r in sorted(lookups, key=lambda r: r["t_ms"]):
        rel = r["t_ms"] - next_day_at * 1000
        day, ms = divmod(rel, DAY_MS)
        ch, sc = (None, None) if r["kind"] == "excluded" else attrs(r["headword"])
        private = r["kind"] == "private"
        excl = r["kind"] == "excluded"
        lcols["day"].append(day)
        lcols["msInDay"].append(ms)
        lcols["kind"].append(KIND_NAMES.index(r["kind"]))
        lcols["headword"].append(None if private or excl else r["headword"])
        lcols["reading"].append(None if private or excl else r.get("reading"))
        lcols["chars"].append(ch)
        lcols["scripts"].append(sc)
        lcols["keySrc"].append(None if excl else KEY_SRC_NAMES.index(r["keySrc"]))
        lcols["source"].append(SOURCE_NAMES.index(r["source"]))
        lcols["dwellMs"].append(r["dwellMs"])
        lcols["cardId"].append(None if excl else r.get("cardId"))
        lcols["candidates"].append(None if excl else r.get("candidates"))
    doc = {
        "format": FORMAT,
        "version": VERSION,
        "appVersion": app_version,
        "exportedAt": exported_at,
        "nextDayAt": next_day_at,
        "utcOffsetMin": utc_offset_min,
        "rolloverHour": rollover_hour,
        "kindNames": list(KIND_NAMES),
        "keySrcNames": list(KEY_SRC_NAMES),
        "sourceNames": list(SOURCE_NAMES),
        "cards": ccols,
        "lookups": lcols,
    }
    return gzip.compress(json.dumps(doc, ensure_ascii=False, separators=(",", ":")).encode("utf-8"), mtime=0)
