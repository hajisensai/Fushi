"""Interop: a content file produced by the real Dart exporter (fixtures/gen_content_fixture.dart:
buildSrsDonationContent + FfiFsrsEngine.ageEncrypt) for a throwaway recipient parses with content.py."""

from __future__ import annotations

import unittest
from pathlib import Path

import pyrage

from fushi_rwkv_train.content import SCRIPT_HIRAGANA, SCRIPT_KANJI, SCRIPT_LATIN, SCRIPT_OTHER, parse_content, scripts_of
from fushi_rwkv_train.history import KIND_NAMES, SOURCE_NAMES
from fushi_rwkv_train.secure_loader import decrypt_content

FIX = Path(__file__).resolve().parent.parent / "fixtures"
NEXT_DAY_AT = 1791140400
SECRET_CARD = 1769714424027507  # in the excluded deck
EAT_CARD = 4388825752565005
MAIL_CARD = 7090739154924519
BASE_MS = 1791115380000  # time of the first lookup minus 1 s (generator's `base`)


class DartContentInteropTest(unittest.TestCase):
    def test_decrypt_and_parse(self) -> None:
        ident = pyrage.x25519.Identity.from_str((FIX / "fixture_identity.txt").read_text().strip())
        nda, cards, lk = parse_content(decrypt_content(FIX / "content_fixture.age", ident))
        self.assertEqual(nda, NEXT_DAY_AT)
        self.assertEqual(cards.card.tolist(), [SECRET_CARD, EAT_CARD, MAIL_CARD])  # sorted by id
        self.assertEqual([KIND_NAMES[k] for k in cards.kind], ["excluded", "word", "private"])
        self.assertEqual(cards.headword, [None, "食べる", None])
        self.assertEqual(cards.reading, [None, "たべる", None])
        self.assertEqual(cards.chars.tolist(), [-1, 3, 14])
        self.assertEqual(cards.scripts.tolist(), [-1, scripts_of("食べる"), scripts_of("me@example.com")])
        self.assertEqual(cards.scripts[1], SCRIPT_KANJI | SCRIPT_HIRAGANA)
        self.assertEqual(cards.scripts[2], SCRIPT_LATIN | SCRIPT_OTHER)
        self.assertEqual(lk.t_ms.tolist(), [BASE_MS + 1000 * i for i in range(1, 6)])
        self.assertEqual([SOURCE_NAMES[s] for s in lk.source], ["reader", "video", "srs_review", "reader", "galgame"])
        self.assertEqual(lk.headword, ["食べる", "猫", "食べる", None, None])
        self.assertEqual(lk.reading, ["たべる", "ねこ", "たべる", None, None])
        self.assertEqual(lk.dwell_ms.tolist(), [2500, 0, 700, 0, 900])
        self.assertEqual(lk.card.tolist(), [-1, EAT_CARD, -1, -1, -1])
        self.assertEqual([KIND_NAMES[k] for k in lk.kind], ["word", "word", "word", "private", "excluded"])
        # the excluded lookup (same word key as the secret-deck card) never reaches any word / card feature
        self.assertEqual(lk.headword[4], None)


if __name__ == "__main__":
    unittest.main()
