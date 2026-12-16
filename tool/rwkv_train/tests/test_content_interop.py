"""Interop: a content file produced by the real Dart exporter (fixtures/gen_content_fixture.dart:
buildSrsDonationContent + FfiFsrsEngine.ageEncrypt) for a throwaway recipient parses with content.py."""

from __future__ import annotations

import unittest
from pathlib import Path

from fushi_rwkv_train.content import SCRIPT_HIRAGANA, SCRIPT_KANJI, SCRIPT_LATIN, SCRIPT_OTHER, parse_content, scripts_of
from fushi_rwkv_train.history import KIND_NAMES, SOURCE_NAMES
from fushi_rwkv_train.identity import AgeIdentity
from fushi_rwkv_train.secure_loader import decrypt_content

from . import _agetool

FIX = Path(__file__).resolve().parent.parent / "fixtures"
NEXT_DAY_AT = 1791140400
# Card ids come from the generator's random per-device mapping (fixtures/gen_content_fixture.dart): update them
# on every regeneration. The assertions below are written in id order, whatever that order is.
SECRET_CARD = 8974773858289619  # in the excluded deck
EAT_CARD = 8679246071001469
MAIL_CARD = 3175704368580108
BASE_MS = 1791115380000  # time of the first lookup minus 1 s (generator's `base`)


class DartContentInteropTest(unittest.TestCase):
    def test_decrypt_and_parse(self) -> None:
        secret = next(line for line in (FIX / "fixture_identity.txt").read_text().splitlines() if line.startswith("AGE-SECRET-KEY-"))
        ident = AgeIdentity(secret.strip(), _agetool.cached_tool())
        nda, cards, lk = parse_content(decrypt_content(FIX / "content_fixture.age", ident))
        self.assertEqual(nda, NEXT_DAY_AT)
        expected = {  # card id -> (kind, headword, reading, chars, scripts)
            SECRET_CARD: ("excluded", None, None, -1, -1),
            EAT_CARD: ("word", "食べる", "たべる", 3, SCRIPT_KANJI | SCRIPT_HIRAGANA),
            MAIL_CARD: ("private", None, None, 14, SCRIPT_LATIN | SCRIPT_OTHER),
        }
        order = sorted(expected)
        self.assertEqual(cards.card.tolist(), order)  # sorted by id
        self.assertEqual([KIND_NAMES[k] for k in cards.kind], [expected[c][0] for c in order])
        self.assertEqual(cards.headword, [expected[c][1] for c in order])
        self.assertEqual(cards.reading, [expected[c][2] for c in order])
        self.assertEqual(cards.chars.tolist(), [expected[c][3] for c in order])
        self.assertEqual(cards.scripts.tolist(), [expected[c][4] for c in order])
        self.assertEqual(expected[EAT_CARD][4], scripts_of("食べる"))
        self.assertEqual(expected[MAIL_CARD][4], scripts_of("me@example.com"))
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
