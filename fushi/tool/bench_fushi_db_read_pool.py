#!/usr/bin/env python3
"""BUG-5687 / #5592 Step 1 benchmark: measure fushi.db single-connection queuing.

Compares:
  1. Single serialized WAL connection (current DriftIsolate architecture):
     long statistics aggregations share a queue with short UI reads.
  2. Dedicated WAL read connection (1 writer/primary + 1 query_only reader):
     short UI reads execute without waiting behind long aggregations.
  3. WAL growth / checkpoint probe: verifies WAL byte behavior when a reader
     holds a snapshot while writes commit on the primary connection.

Give --db a private, consistent COPY, never a live DB. Measurements and the
write probe run on a temporary SQLite backup. Without --db the relevant
tables and indexes mirror packages/fushi_core/lib/src/database/tables.dart.

Default: issue another UI read 2 ms after each response. --paired: submit
exactly one UI read when each statistics query starts (early contention).
Wait = submit to worker start, including dispatch. Latency includes SQLite
and Python fetchall, excluding Dart/Drift, IPC and rendering.
"""

from __future__ import annotations

import argparse
import platform
import sqlite3
import statistics
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, closing
from datetime import date, timedelta
from pathlib import Path
from threading import Event


# database_statistics.part.dart: getStudySegmentLookupCounters, getStudySegments
# (initial resident load, not a subsequent delta), getGalgameDailySecondsByGame
# and getGalgameSessionTitles. Bind the resolved profile to all scoped reads.
LONG_QUERIES = (
    (
        "study_segments_lookup_agg",
        "SELECT media_kind, media_key, MAX(title) AS title, date_key, "
        "SUM(lookups) AS lookups FROM study_segments "
        "WHERE profile_id = :profile AND lookups > 0 "
        "GROUP BY media_kind, media_key, date_key",
    ),
    (
        "study_segments_initial_load",
        "SELECT * FROM study_segments WHERE profile_id = :profile",
    ),
    (
        "galgame_daily_seconds",
        "SELECT game_id, date_key, COALESCE(SUM(duration_seconds), 0) AS s "
        "FROM galgame_sessions WHERE profile_id = :profile "
        "GROUP BY game_id, date_key",
    ),
    (
        "galgame_session_titles",
        "SELECT game_id, MAX(game_title) AS title FROM galgame_sessions "
        "WHERE game_title != '' GROUP BY game_id",
    ),
)

# HomeProfileChip: getPref / getProfileById / getAllProfiles. The narrower
# ID-only queries in _statOwnerProfileForV105 are migration-only.
PREF_SQL = 'SELECT * FROM preferences WHERE "key" = ?'
PROFILE_SQL = "SELECT * FROM profiles WHERE id = ?"
PROFILES_SQL = "SELECT * FROM profiles ORDER BY created_at ASC"
ACTIVE_PREF = ("active_profile_id",)


def active_profile_id(conn: sqlite3.Connection) -> int:
    """Mirror resolveActiveProfileId, including a deleted profile's stale pref."""
    row = conn.execute(
        'SELECT "value" FROM preferences WHERE "key" = ?', ACTIVE_PREF
    ).fetchone()
    try:
        profile = int(row[0]) if row else -1
    except ValueError:
        profile = -1
    if 0 < profile <= 2**63 - 1 and conn.execute(PROFILE_SQL, (profile,)).fetchone():
        return profile
    first = conn.execute(
        "SELECT id FROM profiles ORDER BY created_at ASC LIMIT 1"
    ).fetchone()
    return first[0] if first else 0


def backup_copy(source: Path, work_db: Path) -> None:
    # A file copy loses committed pages still in the WAL. mode=ro also
    # prevents silently creating an empty input on a typo.
    uri = source.resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as src, closing(
        sqlite3.connect(work_db)
    ) as dest:
        src.backup(dest)


def percentile(values: list[float], p: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, int(round((len(ordered) - 1) * p)))
    return ordered[idx]


def open_conn(path: Path, *, query_only: bool = False) -> sqlite3.Connection:
    conn = sqlite3.connect(str(path), timeout=5.0, check_same_thread=False)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA synchronous=NORMAL")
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
            name TEXT NOT NULL UNIQUE,
            uid TEXT,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE UNIQUE INDEX idx_profiles_uid ON profiles (uid)
            WHERE uid IS NOT NULL AND uid != '';
        CREATE TABLE preferences (
            "key" TEXT PRIMARY KEY,
            "value" TEXT NOT NULL,
            updated_at INTEGER NOT NULL DEFAULT 0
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
    conn.execute(
        "INSERT INTO profiles (id, name, created_at, updated_at) "
        "VALUES (1, 'Default', 1700000000000, 1700000000000)"
    )
    conn.execute('INSERT INTO preferences ("key", "value") VALUES (?, ?)', ("active_profile_id", "1"))
    for i in range(200):
        conn.execute(
            'INSERT INTO preferences ("key", "value") VALUES (?, ?)',
            (f"pref_{i}", f"value_{i}"),
        )

    kinds = ("book", "video", "game")
    formats = ("epub", "pdf", "manga", "")
    batch: list[tuple[object, ...]] = []
    dates = [(date(2025, 1, 1) + timedelta(days=i)).isoformat() for i in range(730)]
    base_ms = 1700000000000
    for i in range(segments):
        date_key = dates[i % len(dates)]
        kind = kinds[i % 3]
        key = f"{kind}_{i % 450}"
        uid = f"seg_{i:032x}"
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
        date_key = dates[i % len(dates)]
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


def timed_read(
    conn: sqlite3.Connection,
    sql: str,
    params: tuple | dict,
    started: Event | None = None,
) -> tuple[float, float, int]:
    start = time.perf_counter()
    if started is not None:
        started.set()
    count = len(conn.execute(sql, params).fetchall())
    return start, time.perf_counter(), count


def run_benchmark(
    db_path: Path, rounds: int, *, split_reader: bool, paired: bool = False
) -> dict:
    if rounds < 1:
        raise ValueError("rounds must be positive")
    stop_event = Event()
    long_ms: list[float] = []
    short_ms: list[float] = []
    wait_ms: list[float] = []
    by_query = {name: [] for name, _ in LONG_QUERIES} if paired else {}
    rows = {}
    overlaps = {name: 0 for name in by_query}

    with ExitStack() as stack:
        primary = stack.enter_context(closing(open_conn(db_path)))
        reader = primary
        if split_reader:
            reader = stack.enter_context(closing(open_conn(db_path, query_only=True)))
        # One outstanding request per connection. A single FIFO worker prevents
        # the long producer from reacquiring a lock ahead of a queued UI read.
        pool = stack.enter_context(ThreadPoolExecutor(max_workers=2 if split_reader else 1))
        profile = active_profile_id(primary)
        short_queries = (
            (PREF_SQL, ACTIVE_PREF),
            (PROFILE_SQL, (profile,)),
            (PROFILES_SQL, ()),
        )

        def short_read() -> float:
            sql, params = short_queries[len(short_ms) % len(short_queries)]
            submitted = time.perf_counter()
            begin, end, _ = pool.submit(timed_read, primary, sql, params).result()
            wait_ms.append((begin - submitted) * 1000)
            short_ms.append((end - submitted) * 1000)
            return submitted

        def short_worker() -> None:
            while True:
                short_read()
                if stop_event.wait(0.002):
                    return

        stream = None
        if not paired:
            producer = stack.enter_context(ThreadPoolExecutor(max_workers=1))
            stream = producer.submit(short_worker)
        try:
            for _ in range(rounds):
                for name, sql in LONG_QUERIES:
                    if stream is not None and stream.done():
                        stream.result()
                    started = Event() if paired else None
                    long = pool.submit(timed_read, reader, sql, {"profile": profile}, started)
                    if started is not None:
                        started.wait()
                        submitted = short_read()
                        by_query[name].append(wait_ms[-1])
                    begin, end, rows[name] = long.result()
                    if paired:
                        overlaps[name] += int(submitted < end)
                    long_ms.append((end - begin) * 1000)
        finally:
            stop_event.set()
        if stream is not None:
            stream.result()  # Propagate UI worker SQL errors to the CLI.

    return {
        "mode": "split_reader" if split_reader else "single_connection",
        "long_count": len(long_ms),
        "long_avg_ms": statistics.mean(long_ms),
        "long_max_ms": max(long_ms),
        "short_count": len(short_ms),
        "short_p50_ms": percentile(short_ms, 0.50),
        "short_p95_ms": percentile(short_ms, 0.95),
        "short_p99_ms": percentile(short_ms, 0.99),
        "short_max_ms": max(short_ms),
        "wait_p50_ms": percentile(wait_ms, 0.50),
        "wait_p95_ms": percentile(wait_ms, 0.95),
        "by_query": {
            name: {
                "rows": rows[name],
                "overlap": overlaps[name],
                "wait_p95_ms": percentile(waits, 0.95),
            }
            for name, waits in by_query.items()
        },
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
        "checkpoint_after_busy": passive_after[0],
    }


def git_rev() -> str:
    try:
        return subprocess.check_output(
            ["git", "rev-parse", "--short", "HEAD"],
            cwd=Path(__file__).parent,
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, help="Optional path to a fushi.db COPY")
    parser.add_argument("--segments", type=int, default=200_000)
    parser.add_argument("--sessions", type=int, default=100_000)
    parser.add_argument("--rounds", type=int, default=4)
    parser.add_argument(
        "--paired", action="store_true",
        help="Submit one UI read per statistics query instead of a continuous stream",
    )
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")

    with tempfile.TemporaryDirectory(prefix="fushi_db_bench_") as tmp:
        work_db = Path(tmp) / "fushi.db"
        if args.db:
            backup_copy(args.db, work_db)
            source = "private copy"
        else:
            t0 = time.perf_counter()
            generate_synthetic_db(work_db, args.segments, args.sessions)
            gen_s = time.perf_counter() - t0
            source = (
                f"synthetic ({args.segments:,} study_segments, "
                f"{args.sessions:,} galgame_sessions, built in {gen_s:.1f}s)"
            )

        size_mb = work_db.stat().st_size / (1024 * 1024)
        with closing(open_conn(work_db, query_only=True)) as conn:
            profile = active_profile_id(conn)
            schema = conn.execute("PRAGMA user_version").fetchone()[0]
            segments, sessions = (
                conn.execute(
                    f"SELECT count(*) FROM {table} WHERE profile_id = ?", (profile,)
                ).fetchone()[0]
                for table in ("study_segments", "galgame_sessions")
            )
        print(
            f"commit={git_rev()} python={platform.python_version()} "
            f"sqlite={sqlite3.sqlite_version} os={platform.platform()}"
        )
        mode = "paired" if args.paired else "continuous"
        print(f"db={source} schema={schema} size={size_mb:.1f} MiB rounds={args.rounds} {mode}")
        print(f"active profile: study_segments={segments} galgame_sessions={sessions}")
        print("-" * 72)

        for split in (False, True):
            res = run_benchmark(work_db, args.rounds, split_reader=split, paired=args.paired)
            print(
                f"{res['mode']:18s} | short n={res['short_count']:4d} "
                f"wait p50={res['wait_p50_ms']:.3f}ms p95={res['wait_p95_ms']:.3f}ms | "
                f"latency p50={res['short_p50_ms']:.3f}ms p95={res['short_p95_ms']:.3f}ms "
                f"p99={res['short_p99_ms']:.3f}ms max={res['short_max_ms']:.3f}ms | "
                f"long avg={res['long_avg_ms']:6.1f}ms max={res['long_max_ms']:6.1f}ms"
            )
            for name, details in res["by_query"].items():
                print(
                    f"  {name:30s} rows={details['rows']} "
                    f"overlap={details['overlap']}/{args.rounds} "
                    f"short wait p95={details['wait_p95_ms']:.3f}ms"
                )
        wal = probe_wal_growth(work_db)
        print("-" * 72)
        print(
            f"WAL snapshot probe (200x 2KiB commits): "
            f"held_wal={wal['wal_bytes_while_snapshot_held'] / 1024:.1f} KiB "
            f"(ckpt {wal['checkpoint_held_ckpt_frames']}/{wal['checkpoint_held_log_frames']} frames) -> "
            f"after release+TRUNCATE={wal['wal_bytes_after_release_truncate'] / 1024:.1f} KiB "
            f"(busy={wal['checkpoint_after_busy']})"
        )


if __name__ == "__main__":
    main()
