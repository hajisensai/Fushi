"""JMdict word keys: which dictionary entry a (headword, reading) pair names.

The app records whatever headword the user's own dictionaries show (``key_src = local`` when no JMdict-family
dictionary is installed), so the same word can arrive as ``鯨``/``くじら`` from one user and as ``くじら`` from
another. The mapping is a pure function of the pair, so it lives here, on the training side: nothing extra ships
in the app and events recorded before this existed are covered too.

Table (public data, ``<root>/data/tables``): ``headword<TAB>reading<TAB>entry id`` per line, built by::

    python -I tool/rwkv_train/build_jmdict_table.py JMdict_e.gz jmdict.tsv

A pair that names several entries (kana homophones such as はし) is **not** resolved: guessing would file one
word's lookups under another.
"""

from __future__ import annotations

import gzip
import re
import xml.etree.ElementTree as ET
from collections.abc import Iterator
from pathlib import Path


def fold_kana(s: str) -> str:
    """Katakana ァ..ヶ -> hiragana (same rule as ``_foldKana`` / ``katakanaToHiragana`` in fushi/lib)."""
    return "".join(chr(o - 0x60) if 0x30A1 <= o <= 0x30F6 else ch for ch in s for o in (ord(ch),))


class JmdictIndex:
    def __init__(self, rows: Iterator[tuple[str, str, int]] | list[tuple[str, str, int]] = ()) -> None:
        self._pair: dict[tuple[str, str], set[int]] = {}
        self._head: dict[str, set[int]] = {}
        for headword, reading, entry in rows:
            head = fold_kana(headword)
            self._pair.setdefault((head, fold_kana(reading)), set()).add(entry)
            self._head.setdefault(head, set()).add(entry)

    @staticmethod
    def load(path: Path | None) -> "JmdictIndex":
        if path is None:
            return JmdictIndex()
        rows: list[tuple[str, str, int]] = []
        for line in path.read_text(encoding="utf-8").splitlines():
            parts = line.split("\t")
            if len(parts) != 3 or not parts[2].isdigit():
                raise ValueError("bad JMdict table line")
            rows.append((parts[0], parts[1], int(parts[2])))
        return JmdictIndex(rows)

    def entry(self, headword: str, reading: str | None) -> int | None:
        """The one entry this pair names; ``None`` = not in JMdict, or ambiguous. ``reading`` None = unknown."""
        head = fold_kana(headword)
        ids = self._head.get(head) if reading is None else self._pair.get((head, fold_kana(reading)))
        return next(iter(ids)) if ids is not None and len(ids) == 1 else None


def table_rows(xml_gz: Path) -> Iterator[tuple[str, str, int]]:
    """(headword, reading, ent_seq) of every spelling, plus (reading, reading, ent_seq) for kana look-ups."""
    with gzip.open(xml_gz, "rb") as f:
        text = f.read().decode("utf-8")
    # Entities only appear in part-of-speech / misc tags, which are not read here; dropping the DTD and the
    # references keeps the parser from expanding anything.
    text = re.sub(r"<!DOCTYPE.*?\]>", "", text, count=1, flags=re.S)
    text = re.sub(r"&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[0-9A-Fa-f]+);)[^;\s]+;", "", text)
    for entry in ET.fromstring(text).iter("entry"):
        seq = int(entry.findtext("ent_seq") or 0)
        kanji = [k.findtext("keb") or "" for k in entry.iter("k_ele")]
        for r in entry.iter("r_ele"):
            reading = r.findtext("reb") or ""
            only = {x.text for x in r.iter("re_restr")}
            yield reading, reading, seq
            if r.find("re_nokanji") is None:
                for k in kanji:
                    if not only or k in only:
                        yield k, reading, seq
