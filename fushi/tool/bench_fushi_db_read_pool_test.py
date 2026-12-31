"""Regression tests for the SQLite-only BUG-5687 contention benchmark."""

import io
import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing, redirect_stdout
from pathlib import Path
from unittest.mock import patch

import bench_fushi_db_read_pool as bench


class ReadPoolBenchmarkTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.db = Path(temp.name) / "private #1 日本語.db"
        bench.generate_synthetic_db(self.db, segments=64, sessions=32)

    def test_cli_includes_uncheckpointed_rows_without_modifying_input(self):
        with closing(bench.open_conn(self.db)) as source:
            source.execute("PRAGMA wal_autocheckpoint=0")
            source.execute("UPDATE study_segments SET profile_id=7")
            source.execute(
                "INSERT INTO profiles (id, name, created_at, updated_at) "
                "VALUES (7, 'private-name', 2, 2)"
            )
            source.execute("UPDATE preferences SET value='7' WHERE key='active_profile_id'")
            source.commit()
            self.assertGreater(Path(f"{self.db}-wal").stat().st_size, 0)
            original = self.db.read_bytes()
            output = io.StringIO()
            args = ["bench", "--db", str(self.db), "--rounds", "1"]
            with patch.object(sys, "argv", args), redirect_stdout(output):
                bench.main()
            self.assertIn("study_segments=64 galgame_sessions=0", output.getvalue())
            self.assertNotIn(self.db.name, output.getvalue())
            self.assertNotIn("private-name", output.getvalue())
            self.assertEqual(original, self.db.read_bytes())
            self.assertIsNone(
                source.execute("SELECT 1 FROM preferences WHERE key='wal_probe_0'").fetchone()
            )

    def test_active_profile_fallback_matches_dao(self):
        with closing(bench.open_conn(self.db)) as conn:
            conn.execute(
                "INSERT INTO profiles (id, name, created_at, updated_at) "
                "VALUES (7, 'earlier', 2, 2)"
            )
            self.assertEqual(bench.active_profile_id(conn), 1)
            for stale in ("999", "invalid", "999999999999999999999"):
                conn.execute(
                    "UPDATE preferences SET value=? WHERE key='active_profile_id'", (stale,)
                )
                self.assertEqual(bench.active_profile_id(conn), 7)
            conn.execute("DELETE FROM preferences")
            self.assertEqual(bench.active_profile_id(conn), 7)
            conn.execute("DELETE FROM profiles")
            self.assertEqual(bench.active_profile_id(conn), 0)

    def test_modes_pair_the_same_reads_and_record_dispatch_separately(self):
        for split in (False, True):
            with self.subTest(split=split), patch.object(
                bench, "timed_read", wraps=bench.timed_read
            ) as reads:
                result = bench.run_benchmark(self.db, 3, split_reader=split, paired=True)
                self.assertEqual(result["short_count"], 3 * len(bench.LONG_QUERIES))
                self.assertEqual(result["long_count"], result["short_count"])
                self.assertLessEqual(result["wait_p95_ms"], result["short_p95_ms"])
                self.assertEqual(result["by_query"]["study_segments_initial_load"]["rows"], 64)
                calls = [c.args for c in reads.call_args_list if c.args[1] != "SELECT 1"]
                for i in range(0, len(calls), 2):
                    long, short = calls[i:i + 2]
                    self.assertEqual(long[0] is short[0], not split)
                    index = (i // 2) % len(bench.LONG_QUERIES)
                    self.assertEqual(long[1], bench.LONG_QUERIES[index][1])
                    self.assertEqual(
                        short[1],
                        (bench.PREF_SQL, bench.PROFILE_SQL, bench.PROFILES_SQL)[(i // 2) % 3],
                    )

    def test_default_stream_reports_both_dispatch_and_latency(self):
        for split in (False, True):
            result = bench.run_benchmark(self.db, 2, split_reader=split)
            self.assertEqual(result["long_count"], 2 * len(bench.LONG_QUERIES))
            self.assertGreater(result["short_count"], 0)
            self.assertLessEqual(result["wait_p95_ms"], result["short_p95_ms"])
            self.assertEqual(result["by_query"], {})

    def test_sql_failures_propagate_from_either_worker(self):
        for split in (False, True):
            for attr, invalid in (
                ("LONG_QUERIES", (("broken", "SELECT * FROM missing_table"),)),
                ("PREF_SQL", "SELECT * FROM missing_table"),
            ):
                for paired in (False, True):
                    with self.subTest(split=split, attr=attr, paired=paired):
                        with patch.object(bench, attr, invalid), self.assertRaisesRegex(
                            sqlite3.OperationalError, "missing_table"
                        ):
                            bench.run_benchmark(self.db, 1, split_reader=split, paired=paired)

    def test_reader_cannot_write_and_pinned_wal_can_be_truncated_after_release(self):
        with closing(bench.open_conn(self.db, query_only=True)) as reader:
            with self.assertRaises(sqlite3.OperationalError):
                reader.execute("DELETE FROM preferences")
        wal = bench.probe_wal_growth(self.db, write_batches=5)
        self.assertGreater(wal["wal_bytes_while_snapshot_held"], 0)
        self.assertGreater(
            wal["checkpoint_held_log_frames"], wal["checkpoint_held_ckpt_frames"]
        )
        self.assertEqual(wal["checkpoint_after_busy"], 0)
        self.assertEqual(wal["wal_bytes_after_release_truncate"], 0)


if __name__ == "__main__":
    unittest.main()
