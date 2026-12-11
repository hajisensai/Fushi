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
from fushi_rwkv_train.content import ContentFormatError, encode_content, parse_content, scripts_of
from fushi_rwkv_train.features import LOOKUP_DIM, N_SOURCES, Ablation, build_features
from fushi_rwkv_train.history import SOURCE_NAMES, UserHistory
from fushi_rwkv_train.jobs import read_job
from fushi_rwkv_train.revlog import KIND_LEARNING, KIND_RELEARNING, KIND_REVIEW, RevlogData, encode_dataset, to_reviews
from fushi_rwkv_train.secure_loader import load_donor
from fushi_rwkv_train.train import TrainConfig, split_of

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

    def test_srs_review_after_answer_counts_for_next(self) -> None:
        f = self.feats([self.lk(T0 + DAY + 3000, "srs_review")])  # just after the 1st answer
        self.assertEqual(float(f[0, 0]), 0.0)
        self.assertAlmostEqual(float(f[1, 0]), np.log1p(1))
        self.assertAlmostEqual(float(f[1, 7 + SOURCE_NAMES.index("srs_review")]), np.log1p(1))
        self.assertEqual(float(f[2, 0]), 0.0)
        self.assertAlmostEqual(float(f[2, 4]), np.log1p(1))  # still in the running total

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
            r1 = identity.keygen(Path(d) / "s", Path(d) / "p")
            blob = (Path(d) / "s" / identity.IDENTITY_FILE).read_bytes()
            (Path(d) / "p" / identity.RECIPIENT_FILE).write_text("tampered", encoding="ascii")
            r2 = identity.keygen(Path(d) / "s", Path(d) / "p")
            self.assertEqual(r1, r2)
            self.assertEqual(blob, (Path(d) / "s" / identity.IDENTITY_FILE).read_bytes())
            self.assertEqual((Path(d) / "p" / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip(), r1)


class LoaderTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "win32", "windows only")
    def test_stale_content_is_dropped(self) -> None:
        import pyrage

        ident = pyrage.x25519.Identity.generate()
        with tempfile.TemporaryDirectory() as d:
            donor = "ab" * 16
            Path(d, f"{donor}.revlog").write_bytes(encode_dataset([_rev(7, T0, 3, KIND_LEARNING)], [{"id": 7}], [], NDA))
            content = encode_content(next_day_at=NDA + 86400, cards=[], lookups=[])
            Path(d, f"{donor}.content.age").write_bytes(pyrage.encrypt(content, [ident.to_public()]))
            secure_log.install(None, None)
            u = load_donor(Path(d), donor, ident)
            self.assertIsNotNone(u)
            self.assertIsNone(u.content)
            content = encode_content(next_day_at=NDA, cards=[{"id": 7, "kind": "none"}], lookups=[])
            Path(d, f"{donor}.content.age").write_bytes(pyrage.encrypt(content, [ident.to_public()]))
            self.assertIsNotNone(load_donor(Path(d), donor, ident).content)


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
