"""Fushi ``.extras.json.gz`` reader (docs/srs-donation-data-format.md section 5)."""

from __future__ import annotations

import json
from dataclasses import dataclass

import numpy as np

from .content import gunzip_capped

FORMAT = "fushi-srs-donation-extras"
VERSION = 1


class ExtrasFormatError(ValueError):
    pass


@dataclass(frozen=True)
class Extras:
    utc_offset_min: int
    rollover_hour: int
    next_day_at: int
    revlog_id: np.ndarray  # int64, same order as the .revlog's revlogs
    origin_anki: np.ndarray  # bool: imported from Anki
    question_ms: np.ndarray  # float64, NaN = not recorded


def parse_extras(raw_gz: bytes) -> Extras:
    doc = json.loads(gunzip_capped(raw_gz, 64 * 1024 * 1024).decode("utf-8"))
    if doc.get("format") != FORMAT or doc.get("version") != VERSION:
        raise ExtrasFormatError("unsupported extras format/version")
    names = doc["originNames"]
    unknown = set(names) - {"fushi", "anki"}
    if unknown:
        raise ExtrasFormatError("unknown origin name")
    rl = doc["revlogs"]
    ids = np.asarray(rl["id"], dtype=np.int64)
    origin = np.asarray(rl["origin"], dtype=np.int64)
    qms = np.asarray([np.nan if v is None else float(v) for v in rl["questionMs"]], dtype=np.float64)
    if not (ids.shape == origin.shape == qms.shape):
        raise ExtrasFormatError("extras columns differ in length")
    anki_idx = names.index("anki") if "anki" in names else -1
    return Extras(
        utc_offset_min=int(doc["utcOffsetMin"]),
        rollover_hour=int(doc["rolloverHour"]),
        next_day_at=int(doc["nextDayAt"]),
        revlog_id=ids,
        origin_anki=origin == anki_idx,
        question_ms=qms,
    )
