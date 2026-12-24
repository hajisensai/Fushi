"""Unit tests: python -I tool/rwkv_train/run_tests.py (training venv)."""

from __future__ import annotations

import gzip
import io
import json
import logging
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

from fushi_rwkv_train import dpapi, identity, secure_log
from fushi_rwkv_train.content import (
    SCRIPT_DIGIT, SCRIPT_HIRAGANA, SCRIPT_KANJI, SCRIPT_KATAKANA, SCRIPT_LATIN, SCRIPT_OTHER,
    ContentFormatError, encode_content, parse_content, scripts_of,
)
from fushi_rwkv_train.features import LOOKUP_DIM, N_SOURCES, Ablation, AttributeTables, build_features, norm_reading
from fushi_rwkv_train.history import SOURCE_NAMES, UserHistory
from fushi_rwkv_train.jmdict import table_rows
from fushi_rwkv_train.jobs import read_job
from fushi_rwkv_train.revlog import KIND_LEARNING, KIND_RELEARNING, KIND_REVIEW, RevlogData, encode_dataset, to_reviews
from fushi_rwkv_train.secure_loader import load_donations, load_donor
from fushi_rwkv_train.train import TrainConfig, split_of

from . import _agetool


def _pq_identity() -> identity.AgeIdentity:
    """A throwaway post-quantum identity from the real pinned age CLI (skips only when offline)."""
    tool = _agetool.cached_tool()
    return identity.AgeIdentity(tool.keygen(), tool)


def _encrypt(ident: identity.AgeIdentity, plaintext: bytes) -> bytes:
    return ident.tool.encrypt(ident.recipient(), plaintext)

DAY = 86_400_000
T0 = 1_760_000_000_000
NDA = (T0 + 30 * DAY) // 1000  # nextDayAt (s)


def _rev(cid: int, t: int, rating: int, kind: int, taken: int = 5000) -> dict:
    return {"id": t, "cid": cid, "button_chosen": rating, "interval": 1, "last_interval": 0, "ease_factor": 2500,
            "taken_millis": taken, "review_kind": kind}


def _user(lookups: list[dict], revs: list[dict], cards: list[dict]) -> UserHistory:
    data = RevlogData(encode_dataset(revs, [{"id": c["id"], "note_id": 1, "deck_id": 1} for c in cards], [], NDA))
    _, cc, lk = parse_content(encode_content(next_day_at=NDA, cards=cards, lookups=lookups))
    return UserHistory(user="fushi:x", reviews=to_reviews(data), content=cc, lookups=lk)


class RevlogTest(unittest.TestCase):
    def test_roundtrip_and_elapsed(self) -> None:
        revs = [_rev(5, T0, 3, KIND_LEARNING), _rev(5, T0 + 2 * DAY, 1, KIND_REVIEW), _rev(6, T0 + DAY, 4, KIND_LEARNING),
                _rev(5, T0 + 2 * DAY + 600_000, 3, KIND_RELEARNING)]
        r = to_reviews(RevlogData(encode_dataset(revs, [{"id": 5}, {"id": 6}], [], NDA)))
        self.assertEqual(r.t_ms.tolist(), sorted(x["id"] for x in revs))
        self.assertEqual(r.card.tolist(), [5, 6, 5, 5])
        self.assertEqual(r.state.tolist(), [0, 0, 2, 3])
        self.assertEqual(r.elapsed_days.tolist(), [-1, -1, 2, 0])
        self.assertAlmostEqual(float(r.elapsed_s[3]), 600.0)


class ContentTest(unittest.TestCase):
    def test_roundtrip(self) -> None:
        raw = encode_content(next_day_at=NDA, cards=[{"id": 2, "kind": "word", "headword": "食べる", "reading": "たべる"},
                                                     {"id": 1, "kind": "private", "headword": "a@b.co"}],
                             lookups=[{"t_ms": T0 + 5, "kind": "word", "headword": "飲む", "reading": "のむ", "keySrc": "local",
                                       "source": "video", "dwellMs": 10, "candidates": [["呑む", "のむ"]]}])
        nda, cards, lk = parse_content(raw)
        self.assertEqual(nda, NDA)
        self.assertEqual(cards.card.tolist(), [1, 2])
        self.assertEqual(cards.headword, [None, "食べる"])
        self.assertEqual(int(cards.chars[0]), 6)
        self.assertEqual(int(cards.scripts[1]), scripts_of("食べる"))
        self.assertEqual(lk.t_ms.tolist(), [T0 + 5])
        self.assertEqual(int(lk.source[0]), SOURCE_NAMES.index("video"))

    def test_rejects(self) -> None:
        doc = json.loads(gzip.decompress(encode_content(next_day_at=NDA, cards=[], lookups=[])))
        for mutate in (lambda d: d.update(version=2), lambda d: d.update(sourceNames=["x"]),
                       lambda d: d["lookups"].update(day=[0, -1], msInDay=[5, 5])):
            d = json.loads(json.dumps(doc))
            mutate(d)
            with self.assertRaises((ContentFormatError, KeyError)):
                parse_content(gzip.compress(json.dumps(d).encode()))


class LeakageTest(unittest.TestCase):
    """Spec 第 3 步 leakage rules on one card reviewed at T0+1d, T0+3d, T0+6d (taken 10 s)."""

    def setUp(self) -> None:
        self.revs = [_rev(7, T0 + DAY, 3, KIND_LEARNING, 10_000), _rev(7, T0 + 3 * DAY, 1, KIND_REVIEW, 10_000),
                     _rev(7, T0 + 6 * DAY, 3, KIND_RELEARNING, 10_000)]
        self.cards = [{"id": 7, "kind": "word", "headword": "猫", "reading": "ねこ"}]

    def lk(self, t: int, source: str, card: int | None = None, hw: str = "猫") -> dict:
        return {"t_ms": t, "kind": "word", "headword": hw, "reading": "ねこ", "keySrc": "jmdict", "source": source,
                "dwellMs": 1000, "cardId": card}

    def feats(self, lookups: list[dict]) -> np.ndarray:
        return build_features([_user(lookups, self.revs, self.cards)], Ablation()).lookup

    def test_creation_popup_not_counted(self) -> None:
        f = self.feats([self.lk(T0 - DAY, "reader"), self.lk(T0, "reader", card=7)])
        self.assertAlmostEqual(float(f[0, 0]), np.log1p(1))  # only the earlier reader lookup
        self.assertEqual(float(f[0, 6]), 1.0)  # creation known
        self.assertAlmostEqual(float(f[0, 3]), np.log1p(1))  # one lookup before creation

    def test_question_face_srs_review_dropped(self) -> None:
        # inside the display window of the 2nd review: [T0+3d-10s, T0+3d)
        f = self.feats([self.lk(T0 + 3 * DAY - 4000, "srs_review")])
        self.assertTrue(np.all(f[:, 0] == 0) and np.all(f[:, 4] == 0))

    def test_question_face_with_truncated_duration(self) -> None:
        # taken_millis was truncated to 60 s at export; the real question face lasted 5 min.
        revs = [_rev(7, T0 + DAY, 3, KIND_LEARNING, 60_000), _rev(7, T0 + 3 * DAY, 1, KIND_REVIEW, 60_000)]
        lk = [self.lk(T0 + 3 * DAY - 300_000, "srs_review"), self.lk(T0 + 3 * DAY, "srs_review")]
        f = build_features([_user(lk, revs, self.cards)], Ablation()).lookup
        self.assertTrue(np.all(f[:, 0] == 0) and np.all(f[:, 4] == 0))
        # the user-activity column is duration-independent too: no review-source lookup is counted
        self.assertTrue(np.all(f[:, 7 + N_SOURCES] == 0))

    def test_srs_review_between_answers_is_question_face(self) -> None:
        # conservative rule: any srs_review lookup of the word after the previous answer and before the next
        # one is dropped, even 3 s after the 1st answer (the show time is unknowable from truncated durations).
        f = self.feats([self.lk(T0 + DAY + 3000, "srs_review")])
        self.assertTrue(np.all(f[:, 0] == 0) and np.all(f[:, 4] == 0))

    def test_reader_between_reviews(self) -> None:
        f = self.feats([self.lk(T0 + 4 * DAY, "reader"), self.lk(T0 + 5 * DAY, "video", hw="犬")])
        self.assertAlmostEqual(float(f[2, 0]), np.log1p(1))  # 犬 does not match the card
        self.assertAlmostEqual(float(f[2, 2]), np.log1p(2.0))  # 2 days since the reader lookup
        self.assertAlmostEqual(float(f[2, 7 + N_SOURCES]), np.log1p(2))  # user activity counts both

    def test_ablation_zeroes_channels(self) -> None:
        ft = build_features([_user([self.lk(T0 + 4 * DAY, "reader")], self.revs, self.cards)],
                            Ablation(content=False, bucket=False, lookups=False))
        self.assertFalse(ft.content.any() or ft.chars.any() or ft.bucket.any() or ft.lookup.any() or ft.flags.any())
        self.assertEqual(ft.lookup.shape[1], LOOKUP_DIM)


    def test_excluded_counts_only_for_user_activity(self) -> None:
        ex = {"t_ms": T0 + 4 * DAY, "kind": "excluded", "headword": None, "reading": None, "keySrc": "jmdict",
              "source": "reader", "dwellMs": 1}
        f = self.feats([ex])
        self.assertTrue(np.all(f[:, :7] == 0))  # no card feature
        self.assertAlmostEqual(float(f[2, 7 + N_SOURCES]), np.log1p(1))  # user activity does count it
        self.assertEqual(float(f[2, LOOKUP_DIM - 1]), 0.0)  # no word-key prior

    def test_reading_normalization_matches(self) -> None:
        def lookups(rd: str | None) -> list[dict]:
            return [{"t_ms": T0 + 4 * DAY, "kind": "word", "headword": "食べる", "reading": rd, "keySrc": "jmdict",
                     "source": "reader", "dwellMs": 1, "cardId": None}]

        def count(card_reading: str | None, lookup_reading: str | None) -> float:
            cards = [{"id": 7, "kind": "word", "headword": "食べる", "reading": card_reading}]
            return float(build_features([_user(lookups(lookup_reading), self.revs, cards)], Ablation()).lookup[2, 0])

        one = float(np.log1p(1))
        self.assertAlmostEqual(count("タベル", "たべる"), one)  # katakana card reading
        self.assertAlmostEqual(count("たべる", "タベル"), one)
        self.assertAlmostEqual(count(None, "たべる"), one)  # unknown reading: headword only
        self.assertAlmostEqual(count("食べる", "たべる"), one)  # `食[た]べる` -> 食べる (kanji): headword only
        self.assertAlmostEqual(count("たべる", "のむ"), 0.0)  # real mismatch still rejected
        self.assertEqual(norm_reading("食べる"), None)
        self.assertEqual(norm_reading("ABC"), "abc")


class JmdictKeyTest(unittest.TestCase):
    XML = (
        '<?xml version="1.0"?><!DOCTYPE JMdict [<!ENTITY n "noun">]><JMdict>'
        "<entry><ent_seq>1</ent_seq><k_ele><keb>鯨</keb></k_ele><r_ele><reb>くじら</reb></r_ele>"
        "<r_ele><reb>クジラ</reb><re_nokanji/></r_ele><sense><pos>&n;</pos></sense></entry>"
        "<entry><ent_seq>2</ent_seq><k_ele><keb>箸</keb></k_ele><r_ele><reb>はし</reb></r_ele></entry>"
        "<entry><ent_seq>3</ent_seq><k_ele><keb>橋</keb></k_ele><r_ele><reb>はし</reb></r_ele></entry></JMdict>"
    )

    def _tables(self) -> AttributeTables:
        with tempfile.TemporaryDirectory() as d:
            src, out = Path(d) / "j.gz", Path(d) / "j.tsv"
            src.write_bytes(gzip.compress(self.XML.encode("utf-8")))
            out.write_text("".join(f"{h}\t{r}\t{e}\n" for h, r, e in table_rows(src)), encoding="utf-8")
            return AttributeTables.load(None, None, out)

    def test_entry_is_named_only_when_unique(self) -> None:
        j = self._tables().jmdict
        self.assertEqual(j.entry("鯨", "くじら"), 1)
        self.assertEqual(j.entry("クジラ", None), 1)
        self.assertEqual(j.entry("箸", "はし"), 2)
        self.assertIsNone(j.entry("はし", "はし"))
        self.assertIsNone(j.entry("存在しない", None))

    def test_kana_lookup_reaches_the_kanji_card(self) -> None:
        def total(card: tuple[str, str], looked: tuple[str, str], tables: AttributeTables | None) -> float:
            u = _user(
                [{"t_ms": T0 + 2 * DAY, "kind": "word", "headword": looked[0], "reading": looked[1],
                  "keySrc": "local", "source": "reader", "dwellMs": 1000, "cardId": None}],
                [_rev(1, T0, 3, KIND_LEARNING), _rev(1, T0 + 3 * DAY, 3, KIND_REVIEW)],
                [{"id": 1, "kind": "word", "headword": card[0], "reading": card[1]}],
            )
            return float(build_features([u], Ablation(), tables).lookup[1, 4])

        self.assertEqual(total(("鯨", "くじら"), ("くじら", "くじら"), None), 0.0)
        self.assertGreater(total(("鯨", "くじら"), ("くじら", "くじら"), self._tables()), 0.0)
        # 同音词分不清就不认，不替用户猜。
        self.assertEqual(total(("箸", "はし"), ("はし", "はし"), self._tables()), 0.0)


class ScriptsTest(unittest.TestCase):
    def test_matches_dart_cases(self) -> None:
        H, K, J, L, D, O = SCRIPT_HIRAGANA, SCRIPT_KATAKANA, SCRIPT_KANJI, SCRIPT_LATIN, SCRIPT_DIGIT, SCRIPT_OTHER
        cases = [
            ("", 0), ("食べる", J | H), ("人々", J), ("コーヒー", K), ("ｺｰﾋｰ", K), ("Tシャツ", L | K),
            ("\uF900", J), ("\uFAFF", J), ("\u3007", J), ("\u303B", J), ("\u3005", J), ("\u3006", J),
            ("\U0002FA20", J), ("\U0003FFFF", J), ("\U00040000", O), ("\u4DC0", O),
            ("é", L), ("ÿ", L), ("\u024F", L), ("\u0250", O), ("\u00D7", O), ("\u00F7", O), ("\u00C0", L),
            ("ＡＢｃ", L), ("0123", D), ("０９", D), ("\u0660", O), ("\u00B2", O), ("-", O), ("a1", L | D),
        ]
        for text, want in cases:
            self.assertEqual(scripts_of(text), want, repr(text))


class CrossUserPriorTest(unittest.TestCase):
    def test_leave_one_user_out(self) -> None:
        cards = [{"id": 7, "kind": "word", "headword": "猫", "reading": "ねこ"}]
        revs = [_rev(7, T0 + DAY, 3, KIND_LEARNING)]
        lk = [{"t_ms": T0, "kind": "word", "headword": "猫", "reading": "ねこ", "keySrc": "jmdict", "source": "global",
               "dwellMs": 1}]
        users = []
        for name in ("a", "b", "c"):
            u = _user(lk, revs, cards)
            users.append(UserHistory(user=name, reviews=u.reviews, content=u.content, lookups=u.lookups))
        ft = build_features(users, Ablation(), prior_users={"a", "b"})
        prior = ft.lookup[:, LOOKUP_DIM - 1]
        self.assertAlmostEqual(float(prior[0]), np.log1p(1))  # a: only b counts
        self.assertAlmostEqual(float(prior[2]), np.log1p(2))  # c (held out): a and b


class SecureLogTest(unittest.TestCase):
    def test_validate(self) -> None:
        secure_log.validate("eval", {"logloss": 0.5, "split": "test"})
        for bad in ({"split": "食べる"}, {"logloss": "0.5"}, {"note": "x"}, {"v": [1, 2]}):
            with self.assertRaises(secure_log.MetricError):
                secure_log.validate("eval", bad)

    def test_filter_refuses_plain_records(self) -> None:
        rec = logging.LogRecord("torch", logging.WARNING, __file__, 1, "row %s", ("食べる",), None)
        self.assertFalse(secure_log.MetricOnlyFilter().filter(rec))


class DpapiTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "win32", "windows only")
    def test_roundtrip_and_entropy_binding(self) -> None:
        blob = dpapi.protect(b"secret")
        self.assertNotIn(b"secret", blob)
        self.assertEqual(dpapi.unprotect(blob), b"secret")
        with self.assertRaises(OSError):
            dpapi.unprotect(blob, entropy=b"other")

    @unittest.skipUnless(sys.platform == "win32", "windows only")
    def test_keygen_idempotent(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            tool = _agetool.install(Path(d))
            r1 = identity.keygen(tool, Path(d) / "s", Path(d) / "p")
            self.assertTrue(r1.startswith("age1pq1"))  # native post-quantum identity
            blob = (Path(d) / "s" / identity.IDENTITY_FILE).read_bytes()
            self.assertNotIn(b"AGE-SECRET-KEY", blob)
            (Path(d) / "p" / identity.RECIPIENT_FILE).write_text("tampered", encoding="ascii")
            r2 = identity.keygen(tool, Path(d) / "s", Path(d) / "p")
            self.assertEqual(r1, r2)
            self.assertEqual(blob, (Path(d) / "s" / identity.IDENTITY_FILE).read_bytes())
            self.assertEqual((Path(d) / "p" / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip(), r1)


class LoaderTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "win32", "windows only")
    def test_stale_content_is_dropped(self) -> None:
        ident = _pq_identity()
        with tempfile.TemporaryDirectory() as d:
            donor = "ab" * 16
            Path(d, f"{donor}.revlog").write_bytes(encode_dataset([_rev(7, T0, 3, KIND_LEARNING)], [{"id": 7}], [], NDA))
            content = encode_content(next_day_at=NDA + 86400, cards=[], lookups=[])
            Path(d, f"{donor}.content.age").write_bytes(_encrypt(ident, content))
            secure_log.install(None, None)
            u = load_donor(Path(d), donor, ident)
            self.assertIsNotNone(u)
            self.assertIsNone(u.content)
            content = encode_content(next_day_at=NDA, cards=[{"id": 7, "kind": "none"}], lookups=[])
            Path(d, f"{donor}.content.age").write_bytes(_encrypt(ident, content))
            self.assertIsNotNone(load_donor(Path(d), donor, ident).content)


    @unittest.skipUnless(sys.platform == "win32", "windows only")
    def test_pq_content_and_broken_tool(self) -> None:
        from fushi_rwkv_train import agecli

        with tempfile.TemporaryDirectory() as d:
            tool = _agetool.install(Path(d) / "root")
            ident = identity.AgeIdentity(tool.keygen(), tool)
            self.assertTrue(ident.recipient().startswith("age1pq1"))
            self.assertNotIn(ident.secret, repr(ident) + str(ident))
            donor = "cd" * 16
            data = Path(d) / "data"
            data.mkdir()
            Path(data, f"{donor}.revlog").write_bytes(encode_dataset([_rev(7, T0, 3, KIND_LEARNING)], [{"id": 7}], [], NDA))
            content = encode_content(next_day_at=NDA, cards=[{"id": 7, "kind": "word", "headword": "猫", "reading": "ねこ"}],
                                     lookups=[])
            Path(data, f"{donor}.content.age").write_bytes(_encrypt(ident, content))
            secure_log.install(None, None)
            (u,) = list(load_donations(data, ident))
            self.assertEqual(u.content.headword, ["猫"])
            exe = tool.directory / agecli.AGE_EXE
            exe.write_bytes(exe.read_bytes() + b"\0")
            with self.assertRaises(agecli.AgeToolBroken):  # an altered CLI fails the job, not silently each donor
                list(load_donations(data, ident))
            with self.assertRaises(agecli.AgeToolBroken):
                load_donor(data, donor, ident)


class HostileContentTest(unittest.TestCase):
    def _valid_doc(self) -> dict:
        return json.loads(gzip.decompress(encode_content(
            next_day_at=NDA, cards=[{"id": 1, "kind": "word", "headword": "猫", "reading": "ねこ"}],
            lookups=[{"t_ms": T0, "kind": "word", "headword": "猫", "reading": "ねこ", "keySrc": "jmdict",
                      "source": "reader", "dwellMs": 1}])))

    def test_only_content_format_error(self) -> None:
        import zlib

        def gz(d: dict) -> bytes:
            return gzip.compress(json.dumps(d).encode())

        bad: list[bytes] = [b"", b"not gzip", gzip.compress(b"{")[:-6], gzip.compress(b"\xff\xfe"), gzip.compress(b"[]"),
                            zlib.compress(b"{}")]
        for mut in (lambda d: d["cards"].update(kind=[99]), lambda d: d["cards"].update(kind=[-1]),
                    lambda d: d["lookups"].update(source=[99]), lambda d: d["lookups"].update(source=[-1]),
                    lambda d: d["lookups"].update(keySrc=[7]), lambda d: d["lookups"].update(kind=[-1]),
                    lambda d: d.update(kindNames=[1]), lambda d: d.update(kindNames="x"),
                    lambda d: d["cards"].update(id=["x"]), lambda d: d.update(nextDayAt="x"),
                    lambda d: d["cards"].update(kind=[1.5e300]), lambda d: d.pop("lookups")):
            d = self._valid_doc()
            mut(d)
            bad.append(gz(d))
        for raw in bad:
            with self.assertRaises(ContentFormatError):
                parse_content(raw)

    def test_excluded_lookups(self) -> None:
        raw = encode_content(
            next_day_at=NDA, cards=[{"id": 7, "kind": "word", "headword": "猫", "reading": "ねこ"}],
            lookups=[{"t_ms": T0, "kind": "excluded", "headword": "猫", "reading": "ねこ", "keySrc": "jmdict",
                      "source": "reader", "dwellMs": 5, "cardId": 7},
                     {"t_ms": T0 + 1, "kind": "word", "headword": "猫", "reading": "ねこ", "keySrc": "jmdict",
                      "source": "reader", "dwellMs": 5}])
        _, _, lk = parse_content(raw)
        self.assertEqual(lk.headword, [None, "猫"])
        self.assertEqual(lk.card.tolist(), [-1, -1])
        # even if a hostile file puts words on an excluded row, they are dropped
        d = json.loads(gzip.decompress(raw))
        d["lookups"]["headword"][0] = "猫"
        d["lookups"]["cardId"][0] = 7
        d["lookups"]["keySrc"][0] = None
        _, _, lk = parse_content(gzip.compress(json.dumps(d).encode()))
        self.assertEqual((lk.headword[0], int(lk.card[0])), (None, -1))
        d["lookups"]["keySrc"][1] = None  # a word row without keySrc is malformed
        with self.assertRaises(ContentFormatError):
            parse_content(gzip.compress(json.dumps(d).encode()))

    def test_gzip_bomb_is_capped(self) -> None:
        from fushi_rwkv_train import content

        bomb = gzip.compress(b"0" * 5_000_000)
        old = content.MAX_PLAINTEXT_BYTES
        try:
            content.MAX_PLAINTEXT_BYTES = 1_000_000
            with self.assertRaises(ContentFormatError):
                content.gunzip_capped(bomb, content.MAX_PLAINTEXT_BYTES)
        finally:
            content.MAX_PLAINTEXT_BYTES = old
        self.assertEqual(len(content.gunzip_capped(bomb)), 5_000_000)

    @unittest.skipUnless(sys.platform == "win32", "windows only")
    def test_bad_donor_never_fails_job(self) -> None:
        ident = _pq_identity()
        secure_log.install(None, None)
        with tempfile.TemporaryDirectory() as d:
            rl = encode_dataset([_rev(7, T0, 3, KIND_LEARNING)], [{"id": 7}], [], NDA)
            for donor, payload in (("a" * 32, gzip.compress(b"{")[:-4]), ("b" * 32, b"\x1f\x8b garbage"),
                                   ("c" * 32, gzip.compress(json.dumps({"format": "x"}).encode()))):
                Path(d, f"{donor}.revlog").write_bytes(rl)
                Path(d, f"{donor}.content.age").write_bytes(_encrypt(ident, payload))
            Path(d, f"{'d' * 32}.revlog").write_bytes(rl)
            Path(d, f"{'d' * 32}.content.age").write_bytes(b"age-encryption.org/v1\nxxxx")
            users = list(load_donations(Path(d), ident))
            self.assertEqual(len(users), 4)
            self.assertTrue(all(u.content is None for u in users))

    @unittest.skipUnless(sys.platform == "win32", "windows only")
    def test_version_sidecars(self) -> None:
        ident = _pq_identity()
        secure_log.install(None, None)
        donor = "ab" * 16
        with tempfile.TemporaryDirectory() as d:
            Path(d, f"{donor}.revlog").write_bytes(encode_dataset([_rev(7, T0, 3, KIND_LEARNING)], [{"id": 7}], [], NDA))
            content = encode_content(next_day_at=NDA, cards=[{"id": 7, "kind": "none"}], lookups=[])
            Path(d, f"{donor}.content.age").write_bytes(_encrypt(ident, content))

            def put(name: str, doc: dict) -> None:
                Path(d, f"{donor}.{name}.meta.json").write_text(json.dumps(doc))

            put("content", {"updatedAt": 5, "revlogUpdatedAt": 100})
            put("revlog", {"updatedAt": 100})
            self.assertIsNotNone(load_donor(Path(d), donor, ident).content)  # versions agree
            put("revlog", {"updatedAt": 101})
            self.assertIsNone(load_donor(Path(d), donor, ident).content)  # same nextDayAt, newer revlog: stale
            Path(d, f"{donor}.revlog.meta.json").unlink()
            self.assertIsNotNone(load_donor(Path(d), donor, ident).content)  # unknown: nextDayAt fallback


class JobTest(unittest.TestCase):
    def test_strict_job_and_config(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "j.json"
            p.write_text(json.dumps({"kind": "train", "config": {"run": "r1"}, "out": "C:/x"}))
            with self.assertRaises(ValueError):
                read_job(p)
        with self.assertRaises(ValueError):
            TrainConfig.from_json({"run": "r", "data_dir": "C:/elsewhere"})
        with self.assertRaises(ValueError):
            TrainConfig.from_json({"run": "r", "word_freq_table": "../../secrets/x"})
        with self.assertRaises(ValueError):
            TrainConfig.from_json({"run": "r", "steps": True})
        cfg = TrainConfig.from_json({"run": "r", "lr": 1, "ablation": {"content": False}})
        self.assertEqual(cfg.lr, 1.0)
        self.assertFalse(cfg.ablation.content)

    def test_split_deterministic(self) -> None:
        a = [split_of(f"u{i}", 1, 0.2, 0.1) for i in range(2000)]
        self.assertEqual(a, [split_of(f"u{i}", 1, 0.2, 0.1) for i in range(2000)])
        self.assertTrue(0.15 < a.count("test") / 2000 < 0.25)


class BenchmarkReaderTest(unittest.TestCase):
    def test_reads_partitioned_parquet(self) -> None:
        import pyarrow as pa
        import pyarrow.parquet as pq

        from fushi_rwkv_train import benchmark

        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "revlogs" / "user_id=3").mkdir(parents=True)
            (root / "cards" / "user_id=3").mkdir(parents=True)
            pq.write_table(pa.table({"card_id": [1, 2, 1], "day_offset": [0, 0, 3], "rating": [3, 1, 4],
                                     "state": [0, 0, 2], "duration": [100, 200, 300], "elapsed_days": [-1, -1, 3],
                                     "elapsed_seconds": [-1, -1, 259200]}), root / "revlogs" / "user_id=3" / "data.parquet")
            pq.write_table(pa.table({"card_id": [1, 2], "note_id": [10, 20], "deck_id": [5, 5]}),
                           root / "cards" / "user_id=3" / "data.parquet")
            self.assertEqual(benchmark.user_ids(root), [3])
            u = benchmark.load_user(root, 3)
            self.assertEqual(u.reviews.card.tolist(), [1, 2, 1])
            self.assertEqual(u.reviews.elapsed_days.tolist(), [-1, -1, 3])
            self.assertIsNone(u.content)
            ft = build_features([u], Ablation())
            self.assertFalse(ft.flags.any())
            self.assertEqual(ft.review_index.tolist(), [0, 1, 0])  # rows are card-major: card 1 (k=0,1), card 2


if __name__ == "__main__":
    unittest.main()
