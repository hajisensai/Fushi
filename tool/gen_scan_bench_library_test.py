"""Tests for the #5558 synthetic scan benchmark library generator."""

from __future__ import annotations

import json
from pathlib import Path
import tempfile
import unittest

import gen_scan_bench_library as gen


class GenScanBenchLibraryTest(unittest.TestCase):
    def test_init_is_deterministic_and_passes_noop_verify(self) -> None:
        with tempfile.TemporaryDirectory() as tmp1, tempfile.TemporaryDirectory() as tmp2:
            r1 = Path(tmp1) / "lib"
            r2 = Path(tmp2) / "lib"
            m1 = gen.generate_library(
                r1,
                series_count=6,
                episodes_per_series=4,
                movies_count=5,
                books_count=12,
                manga_series=2,
                volumes_per_manga=3,
                seed=42,
            )
            m2 = gen.generate_library(
                r2,
                series_count=6,
                episodes_per_series=4,
                movies_count=5,
                books_count=12,
                manga_series=2,
                volumes_per_manga=3,
                seed=42,
            )
            self.assertEqual(m1["counts"], m2["counts"])
            self.assertEqual(sorted(m1["files"].keys()), sorted(m2["files"].keys()))
            self.assertGreater(m1["counts"]["video_episodes"], 0)
            self.assertGreater(m1["counts"]["video_specials"], 0)
            self.assertGreater(m1["counts"]["video_strm"], 0)
            self.assertGreater(m1["counts"]["subtitles"], 0)
            self.assertGreater(m1["counts"]["books_epub"], 0)
            self.assertGreater(m1["counts"]["books_pdf"], 0)
            self.assertGreater(m1["counts"]["manga_cbz"], 0)
            self.assertGreater(m1["counts"]["manga_mokuro"], 0)
            self.assertGreater(m1["counts"]["noise_appledouble"], 0)

            noop = gen.verify_noop(r1)
            self.assertTrue(noop["ok"])
            self.assertEqual(noop["added"], [])
            self.assertEqual(noop["modified"], [])
            self.assertEqual(noop["removed"], [])

    def test_mutate_applies_exact_delta_detected_by_verify_noop(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "lib"
            gen.generate_library(
                root,
                series_count=4,
                episodes_per_series=3,
                movies_count=2,
                books_count=6,
                manga_series=1,
                volumes_per_manga=2,
                seed=99,
            )
            mut = gen.mutate_library(root, add_episodes=2, modify_files=3, remove_files=2, seed=100)
            self.assertEqual(len(mut["added"]), 4)  # 2 mkv + 2 ass
            self.assertEqual(len(mut["modified"]), 3)
            self.assertEqual(len(mut["removed"]), 2)
            self.assertTrue((root / gen.MUTATION_NAME).exists())

            diff = gen.verify_noop(root)
            self.assertFalse(diff["ok"])
            self.assertEqual(diff["added"], mut["added"])
            self.assertEqual(diff["modified"], mut["modified"])
            self.assertEqual(diff["removed"], mut["removed"])
            persisted = json.loads((root / gen.MUTATION_NAME).read_text(encoding="utf-8"))
            self.assertEqual(persisted["added"], mut["added"])

    def test_refuses_non_empty_dir_without_clean(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "lib"
            root.mkdir()
            (root / "existing.txt").write_text("hi", encoding="utf-8")
            with self.assertRaises(FileExistsError):
                gen.generate_library(root, series_count=1, episodes_per_series=1)
            # clean=True resets safely
            m = gen.generate_library(root, series_count=1, episodes_per_series=1, clean=True)
            self.assertGreater(m["totalFiles"], 0)
            self.assertFalse((root / "existing.txt").exists())


if __name__ == "__main__":
    unittest.main()
