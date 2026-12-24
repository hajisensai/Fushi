#!/usr/bin/env python3
"""Generate deterministic synthetic media libraries for #5558 scan benchmarking.

Supports all three benchmark scenarios described in issue #5558:
1. ``init``        - build a fresh large library (first scan) + ``bench_manifest.json``
2. ``verify-noop`` - verify the library is unchanged (no-op rescan baseline)
3. ``mutate``      - apply a small add/modify/remove delta + ``bench_mutation.json``

Uses only the Python 3 standard library and creates tiny stub files (no copyrighted
content). Naming patterns mirror ``source_library_scanner.dart``:
- Videos: ``.mkv`` / ``.mp4`` / ``.strm``, fansub tags, multi-season, SP/OVA/NCOP/NCED
- Subtitles: sidecar ``.ja.ass`` / ``.zh-Hans.srt`` in the same directory
- Books: ``.epub`` / ``.pdf`` (some with sidecar audio + ``.lrc``)
- Manga: ``.cbz`` / ``.mokuro``
- Noise: macOS AppleDouble ``._*.mkv`` files
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import time
from typing import Any

MANIFEST_NAME = "bench_manifest.json"
MUTATION_NAME = "bench_mutation.json"

SUBGROUPS = ("FushiRaw", "ZeroSub", "KazeFansub", "SakuraRaws", "NekoEnc")
VIDEO_TAGS = ("1080p", "BD 1080p", "WEBRip 1080p", "HEVC 10bit")
SERIES_NOUNS = (
    "Chronicle",
    "Garden",
    "Voyage",
    "Horizon",
    "Nocturne",
    "Atelier",
    "Solstice",
    "Archive",
    "Compass",
    "Mirage",
)
SERIES_ADJS = (
    "Amber",
    "Silent",
    "Winter",
    "Silver",
    "Autumn",
    "Cobalt",
    "Distant",
    "Wandering",
    "Twilight",
    "Glass",
)


class _DeterministicGen:
    """Hash-counter deterministic generator (no PRNG module needed for fixtures)."""

    def __init__(self, seed: int) -> None:
        self._seed = str(seed).encode("utf-8")
        self._counter = 0

    def next_int(self, bound: int) -> int:
        self._counter += 1
        digest = hashlib.sha256(self._seed + b":" + str(self._counter).encode("ascii")).digest()
        return int.from_bytes(digest[:8], "big") % bound

    def shuffle(self, items: list[str]) -> None:
        for i in range(len(items) - 1, 0, -1):
            j = self.next_int(i + 1)
            items[i], items[j] = items[j], items[i]


def _resolve_root(root: Path) -> Path:
    resolved = root.resolve()
    if resolved == Path(resolved.anchor):
        raise ValueError(f"Refusing to operate on filesystem root: {resolved}")
    return resolved


def _safe_child(root_resolved: Path, rel: str) -> Path:
    candidate = (root_resolved / rel).resolve()
    if not candidate.is_relative_to(root_resolved):
        raise ValueError(f"Path escapes library root: {rel}")
    return candidate


def _series_name(rng: _DeterministicGen, index: int) -> str:
    adj = SERIES_ADJS[index % len(SERIES_ADJS)]
    noun = SERIES_NOUNS[(index // len(SERIES_ADJS)) % len(SERIES_NOUNS)]
    # Use a realistic 4-digit year rather than a random 3-digit tag so the Rust
    # filename parser doesn't mistake the salt for an episode number.
    year = 2005 + rng.next_int(21)
    return f"{adj} {noun} {index:03d} ({year})"


def _write_stub(path: Path, payload: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(payload)


def _stub_bytes(tag: str, size: int) -> bytes:
    head = (tag + "\n").encode("utf-8")
    if size <= len(head):
        return head[:size] if size > 0 else b""
    return head + (b"\0" * (size - len(head)))


def _crc_tag(rng: _DeterministicGen) -> str:
    return f"{rng.next_int(0x100000000):08X}"


def generate_library(
    root: Path,
    *,
    series_count: int = 80,
    episodes_per_series: int = 12,
    movies_count: int = 20,
    books_count: int = 200,
    manga_series: int = 20,
    volumes_per_manga: int = 6,
    seed: int = 5558,
    include_noise: bool = True,
    clean: bool = False,
    video_bytes: int = 64,
    book_bytes: int = 64,
) -> dict[str, Any]:
    """Create a deterministic synthetic library under ``root`` and return its manifest."""
    root = _resolve_root(root)
    if root.exists():
        if clean:
            for dirpath, dirnames, filenames in os.walk(root, topdown=False):
                dp = Path(dirpath)
                for fn in filenames:
                    _safe_child(root, str((dp / fn).relative_to(root))).unlink()
                for dn in dirnames:
                    _safe_child(root, str((dp / dn).relative_to(root))).rmdir()
        elif any(root.iterdir()):
            raise FileExistsError(f"Target directory is not empty: {root} (pass --clean to reset)")
    root.mkdir(parents=True, exist_ok=True)

    rng = _DeterministicGen(seed)
    t0 = time.perf_counter()
    counts = {
        "video_episodes": 0,
        "video_specials": 0,
        "video_movies": 0,
        "video_strm": 0,
        "subtitles": 0,
        "books_epub": 0,
        "books_pdf": 0,
        "book_audio_sidecars": 0,
        "manga_cbz": 0,
        "manga_mokuro": 0,
        "noise_appledouble": 0,
    }
    videos_root = root / "videos"
    books_root = root / "books"
    manga_root = root / "manga"

    for s_idx in range(series_count):
        title = _series_name(rng, s_idx)
        subgroup = SUBGROUPS[s_idx % len(SUBGROUPS)]
        tag = VIDEO_TAGS[s_idx % len(VIDEO_TAGS)]
        seasons = 2 if s_idx % 4 == 0 else 1
        for season in range(1, seasons + 1):
            season_dir = videos_root / title / f"Season {season:02d}"
            season_label = f"S{season:02d}"
            for ep in range(1, episodes_per_series + 1):
                ext = ".mkv" if (ep + s_idx) % 5 != 0 else ".mp4"
                stem = f"[{subgroup}] {title} {season_label}E{ep:02d} [{tag}][{_crc_tag(rng)}]"
                _write_stub(season_dir / f"{stem}{ext}", _stub_bytes(f"VIDEO {s_idx}/{season}/{ep}", video_bytes))
                counts["video_episodes"] += 1
                if ep % 2 == 1:
                    sub_ext = ".ja.ass" if s_idx % 2 == 0 else ".zh-Hans.srt"
                    _write_stub(season_dir / f"{stem}{sub_ext}", _stub_bytes(f"SUB {s_idx}/{season}/{ep}", 48))
                    counts["subtitles"] += 1
                if include_noise and ep == 1:
                    _write_stub(season_dir / f"._{stem}{ext}", b"AppleDouble")
                    counts["noise_appledouble"] += 1

        if s_idx % 3 == 0:
            sp_dir = videos_root / title / "SPs"
            for sp_name in ("NCOP", "NCED", "OVA 01"):
                stem = f"[{subgroup}] {title} - {sp_name} [{tag}][{_crc_tag(rng)}]"
                _write_stub(sp_dir / f"{stem}.mkv", _stub_bytes(f"SP {s_idx}/{sp_name}", video_bytes))
                counts["video_specials"] += 1

    movies_dir = videos_root / "Movies"
    for m_idx in range(movies_count):
        year = 2010 + (m_idx % 16)
        title = f"Cinema Work {m_idx:03d} ({year})"
        if m_idx % 5 == 0:
            _write_stub(movies_dir / f"{title}.strm", f"https://example.invalid/stream/{m_idx}.m3u8\n".encode("utf-8"))
            counts["video_strm"] += 1
        else:
            _write_stub(movies_dir / f"{title}.mp4", _stub_bytes(f"MOVIE {m_idx}", video_bytes))
            counts["video_movies"] += 1
        _write_stub(movies_dir / f"{title}.ja.srt", _stub_bytes(f"MSUB {m_idx}", 48))
        counts["subtitles"] += 1

    for b_idx in range(books_count):
        shelf = books_root / f"Author_{b_idx % 25:02d}"
        is_pdf = b_idx % 6 == 0
        stem = f"Novel_{b_idx:04d}_Vol_{(b_idx % 5) + 1:02d}"
        if is_pdf:
            _write_stub(shelf / f"{stem}.pdf", _stub_bytes(f"%PDF-stub {b_idx}", book_bytes))
            counts["books_pdf"] += 1
        else:
            _write_stub(shelf / f"{stem}.epub", _stub_bytes(f"EPUB-stub {b_idx}", book_bytes))
            counts["books_epub"] += 1
            if b_idx % 10 == 0:
                _write_stub(shelf / f"{stem}.mp3", _stub_bytes(f"AUDIO-stub {b_idx}", 48))
                _write_stub(shelf / f"{stem}.lrc", _stub_bytes(f"[00:00.00]Line {b_idx}", 32))
                counts["book_audio_sidecars"] += 2

    for ms_idx in range(manga_series):
        m_dir = manga_root / f"Manga_Series_{ms_idx:03d}"
        for vol in range(1, volumes_per_manga + 1):
            stem = f"Manga_Series_{ms_idx:03d}_v{vol:02d}"
            _write_stub(m_dir / f"{stem}.cbz", _stub_bytes(f"CBZ-stub {ms_idx}/{vol}", book_bytes))
            counts["manga_cbz"] += 1
            if vol % 2 == 0:
                _write_stub(m_dir / f"{stem}.mokuro", _stub_bytes("{}", 2))
                counts["manga_mokuro"] += 1

    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
    files = snapshot_tree(root)
    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "issue": 5558,
        "seed": seed,
        "createdAtUnix": round(time.time(), 3),
        "generationMs": elapsed_ms,
        "params": {
            "seriesCount": series_count,
            "episodesPerSeries": episodes_per_series,
            "moviesCount": movies_count,
            "booksCount": books_count,
            "mangaSeries": manga_series,
            "volumesPerManga": volumes_per_manga,
            "includeNoise": include_noise,
        },
        "counts": counts,
        "totalFiles": len(files),
        "files": files,
    }
    _safe_child(root, MANIFEST_NAME).write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    return manifest


def snapshot_tree(root: Path) -> dict[str, dict[str, int]]:
    """Walk ``root`` and return relative path -> ``{size, mtimeNs}`` excluding manifest files."""
    out: dict[str, dict[str, int]] = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        filenames.sort()
        dp = Path(dirpath)
        for fn in filenames:
            if fn in (MANIFEST_NAME, MUTATION_NAME):
                continue
            full = dp / fn
            st = full.stat()
            rel = full.relative_to(root).as_posix()
            out[rel] = {"size": st.st_size, "mtimeNs": st.st_mtime_ns}
    return out


def verify_noop(root: Path) -> dict[str, Any]:
    """Compare current tree against ``bench_manifest.json`` and measure walk time."""
    root = _resolve_root(root)
    manifest_path = _safe_child(root, MANIFEST_NAME)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    expected: dict[str, dict[str, int]] = manifest["files"]
    t0 = time.perf_counter()
    actual = snapshot_tree(root)
    walk_ms = round((time.perf_counter() - t0) * 1000.0, 2)

    added = sorted(set(actual) - set(expected))
    removed = sorted(set(expected) - set(actual))
    modified = sorted(
        rel
        for rel in (set(actual) & set(expected))
        if actual[rel]["size"] != expected[rel]["size"]
        or actual[rel]["mtimeNs"] != expected[rel]["mtimeNs"]
    )
    return {
        "ok": not (added or removed or modified),
        "walkMs": walk_ms,
        "totalFiles": len(actual),
        "added": added,
        "removed": removed,
        "modified": modified,
    }


def mutate_library(
    root: Path,
    *,
    add_episodes: int = 5,
    modify_files: int = 5,
    remove_files: int = 3,
    seed: int = 5559,
) -> dict[str, Any]:
    """Apply a deterministic small add/modify/remove mutation for incremental rescan tests."""
    root = _resolve_root(root)
    manifest_path = _safe_child(root, MANIFEST_NAME)
    if not manifest_path.exists():
        raise FileNotFoundError(f"Missing {MANIFEST_NAME} in {root}; run 'init' first")
    rng = _DeterministicGen(seed)
    current = snapshot_tree(root)
    candidates = sorted(
        rel for rel in current if rel.endswith((".mkv", ".mp4", ".epub", ".pdf", ".cbz"))
    )
    rng.shuffle(candidates)

    removed: list[str] = []
    for rel in candidates[:remove_files]:
        target = _safe_child(root, rel)
        if target.exists():
            target.unlink()
            removed.append(rel)

    modified: list[str] = []
    for rel in candidates[remove_files : remove_files + modify_files]:
        target = _safe_child(root, rel)
        if target.exists():
            data = target.read_bytes() + b"\nMUTATED\n"
            target.write_bytes(data)
            modified.append(rel)

    added: list[str] = []
    inc_dir = _safe_child(root, "videos/Incremental_New_Series/Season 01")
    for i in range(1, add_episodes + 1):
        stem = f"[FushiRaw] Incremental_New_Series S01E{i:02d} [1080p][{_crc_tag(rng)}]"
        vid_rel = f"videos/Incremental_New_Series/Season 01/{stem}.mkv"
        sub_rel = f"videos/Incremental_New_Series/Season 01/{stem}.ja.ass"
        _write_stub(inc_dir / f"{stem}.mkv", _stub_bytes(f"INC VIDEO {i}", 64))
        _write_stub(inc_dir / f"{stem}.ja.ass", _stub_bytes(f"INC SUB {i}", 48))
        added.extend([vid_rel, sub_rel])

    record: dict[str, Any] = {
        "schemaVersion": 1,
        "issue": 5558,
        "seed": seed,
        "mutatedAtUnix": round(time.time(), 3),
        "added": sorted(added),
        "modified": sorted(modified),
        "removed": sorted(removed),
    }
    _safe_child(root, MUTATION_NAME).write_text(
        json.dumps(record, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    return record


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Generate synthetic libraries for #5558 scan benchmarking.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_init = sub.add_parser("init", help="Create a fresh synthetic library and write bench_manifest.json")
    p_init.add_argument("root", type=Path, help="Destination library root directory")
    p_init.add_argument("--series", type=int, default=80)
    p_init.add_argument("--episodes-per-series", type=int, default=12)
    p_init.add_argument("--movies", type=int, default=20)
    p_init.add_argument("--books", type=int, default=200)
    p_init.add_argument("--manga-series", type=int, default=20)
    p_init.add_argument("--volumes-per-manga", type=int, default=6)
    p_init.add_argument("--seed", type=int, default=5558)
    p_init.add_argument("--no-noise", action="store_true", help="Skip AppleDouble ._ noise files")
    p_init.add_argument("--clean", action="store_true", help="Remove existing contents in root before generating")

    p_noop = sub.add_parser("verify-noop", help="Verify library matches bench_manifest.json with zero drift")
    p_noop.add_argument("root", type=Path)

    p_mut = sub.add_parser("mutate", help="Apply a small add/modify/remove delta and write bench_mutation.json")
    p_mut.add_argument("root", type=Path)
    p_mut.add_argument("--add-episodes", type=int, default=5)
    p_mut.add_argument("--modify-files", type=int, default=5)
    p_mut.add_argument("--remove-files", type=int, default=3)
    p_mut.add_argument("--seed", type=int, default=5559)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    if args.command == "init":
        manifest = generate_library(
            args.root,
            series_count=args.series,
            episodes_per_series=args.episodes_per_series,
            movies_count=args.movies,
            books_count=args.books,
            manga_series=args.manga_series,
            volumes_per_manga=args.volumes_per_manga,
            seed=args.seed,
            include_noise=not args.no_noise,
            clean=args.clean,
        )
        print(json.dumps({
            "root": str(args.root),
            "totalFiles": manifest["totalFiles"],
            "generationMs": manifest["generationMs"],
            "counts": manifest["counts"],
        }, ensure_ascii=False, indent=2))
        return 0
    if args.command == "verify-noop":
        report = verify_noop(args.root)
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return 0 if report["ok"] else 1
    if args.command == "mutate":
        record = mutate_library(
            args.root,
            add_episodes=args.add_episodes,
            modify_files=args.modify_files,
            remove_files=args.remove_files,
            seed=args.seed,
        )
        print(json.dumps({
            "added": len(record["added"]),
            "modified": len(record["modified"]),
            "removed": len(record["removed"]),
            "mutationFile": str(args.root / MUTATION_NAME),
        }, ensure_ascii=False, indent=2))
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
