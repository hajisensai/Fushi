#!/usr/bin/env python3
"""BUG-5687 / #5592 Step 1 benchmark: measure fushi.db single-connection queuing.

Compares:
  1. Single serialized WAL connection (current DriftIsolate architecture):
     long statistics aggregations share a queue with short UI reads.
  2. Dedicated WAL read connection (1 writer/primary + 1 query_only reader):
     short UI reads execute without waiting behind long aggregations.
  3. WAL growth / checkpoint probe: verifies WAL byte behavior when a reader
     holds a snapshot while writes commit on the primary connection.

Always operates on a temporary copy (never touches a live DB). When --db is
omitted, generates a synthetic database matching the real table/index shapes
from packages/fushi_core/lib/src/database/tables.dart and the real SQL from
database_statistics.part.dart.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import platform
import shutil
import sqlite3
import statistics
import subprocess
import tempfile
import threading
import time
from pathlib import Path


LONG_QUERIES: tuple[tuple[str, str, tuple[object, ...]], ...] = (
    (
        "study_segments_lookup_agg",
        "SELECT media_kind, media_key, MAX(title) AS title, date_key, "
        "SUM(lookups) AS lookups FROM study_segments "
        "WHERE profile_id = ? AND lookups > 0 "
        "GROUP BY media_kind, media_key, date_key",
        (1,),
    ),
    (
        "study_segments_full_summary",
        "SELECT media_kind, media_key, date_key, hour, "
        "SUM(duration_ms), SUM(chars), SUM(pages), SUM(lookups) "
        "FROM study_segments WHERE profile_id = ? "
        "GROUP BY media_kind, media_key, date_key, hour",
        (1,),
    ),
    (
        "galgame_daily_seconds",
        "SELECT game_id, date_key, COALESCE(SUM(duration_seconds), 0) AS s "
        "FROM galgame_sessions WHERE profile_id = ? "
        "GROUP BY game_id, date_key",
        (1,),
    ),
    (
        "galgame_session_titles",
        "SELECT game_id, MAX(game_title) AS title FROM galgame_sessions "
        "WHERE game_title != '' GROUP BY game_id",
        (),
    ),
)

SHORT_QUERIES: tuple[tuple[str, str, tuple[object, ...]], ...] = (
    ("pref_lookup", 'SELECT "value" FROM preferences WHERE "key" = ?', ("active_profile_id",)),
    ("profile_lookup", "SELECT id FROM profiles WHERE id = ?", (1,)),
    (
        "first_profile",
        "SELECT id FROM profiles ORDER BY created_at ASC, id ASC LIMIT 1",
        (),
    ),
)


def percentile(values: list[float], p: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, int(round((len(ordered) - 1) * p)))
    return ordered[idx]


def open_conn(path: Path, *, query_only: bool = False) -> sqlite3.Connection:
    conn = sqlite3.connect(str(path), timeout=5.0, check_same_thread=False)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA foreign_keys=ON")
    if query_only:
        conn.execute("PRAGMA query_only=ON")
    return conn


def generate_synthetic_db(path: Path, segments: int, sessions: int) -> None:
    conn = open_conn(path)
    conn.executescript(
        """
        CREATE TABLE profiles (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            created_at INTEGER NOT NULL
        );
        CREATE TABLE preferences (
            "key" TEXT PRIMARY KEY,
            "value" TEXT NOT NULL
        );
        CREATE TABLE study_segments (
            uid TEXT PRIMARY KEY,
            device_id TEXT NOT NULL,
            media_kind TEXT NOT NULL,
            media_key TEXT NOT NULL,
            format TEXT NOT NULL DEFAULT '',
            title TEXT NOT NULL,
            start_at INTEGER NOT NULL,
            end_at INTEGER NOT NULL,
            date_key TEXT NOT NULL,
            hour INTEGER NOT NULL,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            chars INTEGER NOT NULL DEFAULT 0,
            pages INTEGER NOT NULL DEFAULT 0,
            lookups INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL,
            profile_id INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX idx_study_segments_profile_date
            ON study_segments (profile_id, date_key);
        CREATE INDEX idx_study_segments_profile_lookups
            ON study_segments (profile_id, media_key) WHERE lookups > 0;
        CREATE INDEX idx_study_segments_profile_media
            ON study_segments (profile_id, media_kind, media_key, title);
        CREATE TABLE galgame_sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            game_id TEXT NOT NULL,
            start_ms INTEGER NOT NULL,
            end_ms INTEGER NOT NULL,
            duration_seconds INTEGER NOT NULL,
            date_key TEXT NOT NULL,
            profile_id INTEGER NOT NULL DEFAULT 0,
            game_title TEXT NOT NULL DEFAULT '',
            device_id TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX idx_galgame_sessions_profile_date
            ON galgame_sessions (profile_id, date_key);
        """
    )
    conn.execute("INSERT INTO profiles (id, name, created_at) VALUES (1, 'Default', 1700000000000)")
    conn.execute('INSERT INTO preferences ("key", "value") VALUES (?, ?)', ("active_profile_id", "1"))
    for i in range(200):
        conn.execute(
            'INSERT INTO preferences ("key", "value") VALUES (?, ?)',
            (f"pref_{i}", f"value_{i}"),
        )

    kinds = ("book", "video", "game")
    formats = ("epub", "pdf", "manga", "")
    batch: list[tuple[object, ...]] = []
    base_ms = 1700000000000
    for i in range(segments):
        day = i % 730
        date_key = f"{2025 + day // 365:04d}-{(day % 365) // 30 + 1:02d}-{day % 28 + 1:02d}"
        kind = kinds[i % 3]
        key = f"{kind}_{i % 450}"
        uid = hashlib.md5(f"seg:{i}".encode()).hexdigest()
        lookups = (i % 7) if (i % 3 != 2) else 0
        start_at = base_ms + i * 60_000
        batch.append(
            (
                uid,
                "dev_main",
                kind,
                key,
                formats[i % 4] if kind == "book" else "",
                f"Title {key} 作品名テスト",
                start_at,
                start_at + 45_000,
                date_key,
                i % 24,
                45_000 + (i % 5000),
                120 + (i % 800),
                i % 6,
                lookups,
                start_at + 46_000,
                1,
            )
        )
        if len(batch) >= 10_000:
            conn.executemany(
                "INSERT INTO study_segments VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                batch,
            )
            batch.clear()
    if batch:
        conn.executemany(
            "INSERT INTO study_segments VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            batch,
        )
        batch.clear()

    sess_batch: list[tuple[object, ...]] = []
    for i in range(sessions):
        day = i % 730
        date_key = f"{2025 + day // 365:04d}-{(day % 365) // 30 + 1:02d}-{day % 28 + 1:02d}"
        gid = f"game_{i % 300}"
        start_ms = base_ms + i * 120_000
        sess_batch.append(
            (
                gid,
                start_ms,
                start_ms + 90_000,
                90 + (i % 600),
                date_key,
                1,
                f"Game Title {gid}" if (i % 4 == 0) else "",
                "",
            )
        )
        if len(sess_batch) >= 10_000:
            conn.executemany(
                "INSERT INTO galgame_sessions "
                "(game_id, start_ms, end_ms, duration_seconds, date_key, profile_id, game_title, device_id) "
                "VALUES (?,?,?,?,?,?,?,?)",
                sess_batch,
            )
            sess_batch.clear()
    if sess_batch:
        conn.executemany(
            "INSERT INTO galgame_sessions "
            "(game_id, start_ms, end_ms, duration_seconds, date_key, profile_id, game_title, device_id) "
            "VALUES (?,?,?,?,?,?,?,?)",
            sess_batch,
        )

    conn.commit()
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    conn.execute("ANALYZE")
    conn.close()


def run_benchmark(db_path: Path, rounds: int, *, split_reader: bool) -> dict[str, object]:
    primary = open_conn(db_path)
    reader = open_conn(db_path, query_only=True) if split_reader else primary
    lock = threading.Lock()
    stop_event = threading.Event()
    long_ms: list[float] = []
    short_ms: list[float] = []

    def long_worker() -> None:
        for r in range(rounds):
            for _, sql, params in LONG_QUERIES:
                t0 = time.perf_counter()
                if split_reader:
                    reader.execute(sql, params).fetchall()
                else:
                    with lock:
                        primary.execute(sql, params).fetchall()
                long_ms.append((time.perf_counter() - t0) * 1000.0)
        stop_event.set()

    def short_worker() -> None:
        idx = 0
        while not stop_event.is_set():
            _, sql, params = SHORT_QUERIES[idx % len(SHORT_QUERIES)]
            idx += 1
            t0 = time.perf_counter()
            if split_reader:
                primary.execute(sql, params).fetchall()
            else:
                with lock:
                    primary.execute(sql, params).fetchall()
            short_ms.append((time.perf_counter() - t0) * 1000.0)
            time.sleep(0.002)

    lt = threading.Thread(target=long_worker)
    st = threading.Thread(target=short_worker)
    lt.start()
    st.start()
    lt.join()
    st.join()

    if split_reader:
        reader.close()
    primary.close()

    return {
        "mode": "split_reader" if split_reader else "single_connection",
        "long_count": len(long_ms),
        "long_avg_ms": statistics.mean(long_ms) if long_ms else 0.0,
        "long_max_ms": max(long_ms) if long_ms else 0.0,
        "short_count": len(short_ms),
        "short_p50_ms": percentile(short_ms, 0.50),
        "short_p95_ms": percentile(short_ms, 0.95),
        "short_p99_ms": percentile(short_ms, 0.99),
        "short_max_ms": max(short_ms) if short_ms else 0.0,
    }


def probe_wal_growth(db_path: Path, write_batches: int = 200) -> dict[str, int]:
    wal_path = Path(f"{db_path}-wal")
    writer = open_conn(db_path)
    reader = open_conn(db_path, query_only=True)
    # Hold an open read transaction snapshot while writer commits batches.
    reader.execute("BEGIN")
    reader.execute("SELECT COUNT(*) FROM study_segments").fetchone()

    for i in range(write_batches):
        writer.execute(
            'INSERT OR REPLACE INTO preferences ("key", "value") VALUES (?, ?)',
            (f"wal_probe_{i}", "x" * 2048),
        )
        writer.commit()

    held_wal = wal_path.stat().st_size if wal_path.exists() else 0
    passive_held = writer.execute("PRAGMA wal_checkpoint(PASSIVE)").fetchone()

    reader.execute("COMMIT")
    reader.close()
    passive_after = writer.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
    after_wal = wal_path.stat().st_size if wal_path.exists() else 0
    writer.close()

    return {
        "wal_bytes_while_snapshot_held": held_wal,
        "checkpoint_held_log_frames": passive_held[1],
        "checkpoint_held_ckpt_frames": passive_held[2],
        "wal_bytes_after_release_truncate": after_wal,
        "checkpoint_after_log_frames": passive_after[1],
    }


def git_rev() -> str:
    try:
        return subprocess.check_output(
            ["git", "rev-parse", "--short", "HEAD"], text=True
        ).strip()
    except Exception:
        return "unknown"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, help="Optional path to a fushi.db COPY")
    parser.add_argument("--segments", type=int, default=200_000)
    parser.add_argument("--sessions", type=int, default=100_000)
    parser.add_argument("--rounds", type=int, default=4)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="fushi_db_bench_") as tmp:
        work_db = Path(tmp) / "fushi.db"
        if args.db:
            shutil.copy2(args.db, work_db)
            source = f"copy of {args.db}"
        else:
            t0 = time.perf_counter()
            generate_synthetic_db(work_db, args.segments, args.sessions)
            gen_s = time.perf_counter() - t0
            source = (
                f"synthetic ({args.segments:,} study_segments, "
                f"{args.sessions:,} galgame_sessions, built in {gen_s:.1f}s)"
            )

        size_mb = work_db.stat().st_size / (1024 * 1024)
        print(f"commit={git_rev()} sqlite={sqlite3.sqlite_version} os={platform.platform()}")
        print(f"db={source} size={size_mb:.1f} MiB rounds={args.rounds}")
        print("-" * 72)

        single = run_benchmark(work_db, args.rounds, split_reader=False)
        split = run_benchmark(work_db, args.rounds, split_reader=True)
        for res in (single, split):
            print(
                f"{res['mode']:18s} | short n={res['short_count']:4d} "
                f"p50={res['short_p50_ms']:7.2f}ms p95={res['short_p95_ms']:7.2f}ms "
                f"p99={res['short_p99_ms']:7.2f}ms max={res['short_max_ms']:7.2f}ms | "
                f"long avg={res['long_avg_ms']:6.1f}ms max={res['long_max_ms']:6.1f}ms"
            )
        wal = probe_wal_growth(work_db)
        print("-" * 72)
        print(
            f"WAL snapshot probe (200x 2KiB commits): "
            f"held_wal={wal['wal_bytes_while_snapshot_held'] / 1024:.1f} KiB "
            f"(ckpt {wal['checkpoint_held_ckpt_frames']}/{wal['checkpoint_held_log_frames']} frames) -> "
            f"after release+TRUNCATE={wal['wal_bytes_after_release_truncate'] / 1024:.1f} KiB"
        )


if __name__ == "__main__":
    main()
