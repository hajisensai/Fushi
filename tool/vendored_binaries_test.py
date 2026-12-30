#!/usr/bin/env python3
"""Standalone tests for tool/vendored_binaries.py (standard library only).

Run:  python3 tool/vendored_binaries_test.py
Exits non-zero on any failure. Run by
fushi/test/build/vendored_binaries_manifest_guard_test.dart, so CI
(ci-config-gate, unit-tests) and the dist_test workers enforce it.

Covers:
  * `identity` writes LF-only bytes (names.sh hashes them into store names that
    must not depend on the runner OS);
  * the network retry: HTTP 5xx / truncated bodies are retried and logged,
    HTTP 4xx and content mismatches are not retried;
  * the shared cache: several processes materializing the same entry from an
    empty cache download it exactly once and all succeed (cross-process lock),
    and a waiter past its timeout fails loudly naming the lock file.
"""

from __future__ import annotations

import contextlib
import hashlib
import http.server
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
from pathlib import Path
from typing import Callable, Iterator, Optional

HERE: Path = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

# The local test server must not be reached through a developer's proxy.
for _name in ("HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy", "ALL_PROXY", "all_proxy"):
    os.environ.pop(_name, None)
os.environ["NO_PROXY"] = os.environ["no_proxy"] = "127.0.0.1,localhost"

import vendored_binaries as vb  # noqa: E402

PAYLOAD: bytes = os.urandom(300_000)
PAYLOAD_SHA: str = hashlib.sha256(PAYLOAD).hexdigest()


class _Server:
    """Threaded HTTP server whose response per request is chosen by `behaviour`."""

    def __init__(self, behaviour: Callable[[int, http.server.BaseHTTPRequestHandler], None]) -> None:
        self.hits: int = 0
        self._lock = threading.Lock()
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802 (http.server API)
                with outer._lock:
                    outer.hits += 1
                    hit = outer.hits
                behaviour(hit, self)

            def log_message(self, format: str, *args: object) -> None:  # noqa: A002
                pass

        self._httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._httpd.daemon_threads = True
        self.url: str = f"http://127.0.0.1:{self._httpd.server_address[1]}/asset"
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)

    def __enter__(self) -> "_Server":
        self._thread.start()
        return self

    def __exit__(self, *exc: object) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()


def _send(handler: http.server.BaseHTTPRequestHandler, body: bytes, *, length: Optional[int] = None,
          chunk_delay: float = 0.0) -> None:
    handler.send_response(200)
    handler.send_header("Content-Length", str(len(body) if length is None else length))
    handler.end_headers()
    for start in range(0, len(body), 64 * 1024):
        handler.wfile.write(body[start : start + 64 * 1024])
        handler.wfile.flush()
        if chunk_delay:
            time.sleep(chunk_delay)


def _entry(url: str, data: bytes = PAYLOAD) -> dict:
    return {
        "path": "third_party/test/asset.bin",
        "group": "test",
        "size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "url": url,
    }


@contextlib.contextmanager
def _captured_log() -> Iterator[list[str]]:
    lines: list[str] = []
    original = vb.log
    vb.log = lines.append  # type: ignore[assignment]
    try:
        yield lines
    finally:
        vb.log = original  # type: ignore[assignment]


class IdentityTest(unittest.TestCase):
    def test_identity_is_lf_only_bytes(self) -> None:
        result = subprocess.run(
            [sys.executable, str(HERE / "vendored_binaries.py"), "identity", "native/galgame_hook"],
            capture_output=True,
            check=True,
        )
        self.assertNotIn(b"\r", result.stdout)
        lines = result.stdout.decode("utf-8").splitlines()
        self.assertGreaterEqual(len(lines), 1)
        for line in lines:
            path, sha = line.split(" ")
            self.assertTrue(path.startswith("native/galgame_hook/"), line)
            self.assertRegex(sha, r"^[0-9a-f]{64}$")
        self.assertTrue(result.stdout.endswith(b"\n"))


class GroupSelectionTest(unittest.TestCase):
    """--group wins, then $FUSHI_VENDORED_GROUPS, then every group."""

    _MANIFEST: dict = {
        "files": [
            {"path": "a/one", "group": "mihon", "sha256": "1" * 64},
            {"path": "b/two", "group": "ios", "sha256": "2" * 64},
            {"path": "c/three", "group": "android", "sha256": "3" * 64},
        ]
    }

    def _select(self, groups: Optional[list[str]], env: Optional[str]) -> list[str]:
        saved = os.environ.pop("FUSHI_VENDORED_GROUPS", None)
        try:
            if env is not None:
                os.environ["FUSHI_VENDORED_GROUPS"] = env
            return [entry["path"] for entry in vb.select(self._MANIFEST, groups)]
        finally:
            os.environ.pop("FUSHI_VENDORED_GROUPS", None)
            if saved is not None:
                os.environ["FUSHI_VENDORED_GROUPS"] = saved

    def test_env_limits_the_default_selection(self) -> None:
        # The Linux bundle container: bootstrap must not pull the iOS binaries.
        self.assertEqual(self._select(None, "mihon"), ["a/one"])
        self.assertEqual(self._select(None, " mihon  android "), ["a/one", "c/three"])

    def test_explicit_group_beats_env(self) -> None:
        self.assertEqual(self._select(["ios"], "mihon"), ["b/two"])

    def test_no_env_means_all(self) -> None:
        self.assertEqual(self._select(None, None), ["a/one", "b/two", "c/three"])
        self.assertEqual(self._select(None, "  "), ["a/one", "b/two", "c/three"])

    def test_unknown_env_group_fails_loudly(self) -> None:
        with self.assertRaises(vb.VendoredError):
            self._select(None, "nope")


class DigestTest(unittest.TestCase):
    def _digest(self, *groups: str) -> bytes:
        args = [arg for group in groups for arg in ("--group", group)]
        env = {k: v for k, v in os.environ.items() if k != "FUSHI_VENDORED_GROUPS"}
        return subprocess.run(
            [sys.executable, str(HERE / "vendored_binaries.py"), "digest", *args],
            capture_output=True,
            check=True,
            env=env,
        ).stdout

    def test_digest_is_one_lf_terminated_sha256_independent_of_group_order(self) -> None:
        out = self._digest("mihon", "ios")
        self.assertRegex(out.decode("ascii"), r"^[0-9a-f]{64}\n$")
        self.assertEqual(out, self._digest("ios", "mihon"))

    def test_digest_covers_the_pinned_bytes(self) -> None:
        manifest = json.loads((HERE / "vendored_binaries.json").read_text(encoding="utf-8"))
        entries = sorted((e for e in manifest["files"] if e["group"] == "mihon"), key=lambda e: e["path"])
        listing = "".join(f"{e['path']} {e['sha256']}\n" for e in entries)
        expected = hashlib.sha256(listing.encode("utf-8")).hexdigest()
        self.assertEqual(self._digest("mihon").decode("ascii").strip(), expected)
        self.assertNotEqual(self._digest("mihon"), self._digest("ios"))


class DownloadRetryTest(unittest.TestCase):
    def setUp(self) -> None:
        self._backoff = vb.RETRY_BACKOFF_SECONDS
        vb.RETRY_BACKOFF_SECONDS = 0.0
        self._tmp = tempfile.TemporaryDirectory(prefix="vendored-test-")
        self.dest = Path(self._tmp.name) / "out.bin"

    def tearDown(self) -> None:
        vb.RETRY_BACKOFF_SECONDS = self._backoff
        self._tmp.cleanup()

    def test_5xx_then_success_is_retried_and_logged(self) -> None:
        def behaviour(hit: int, handler: http.server.BaseHTTPRequestHandler) -> None:
            if hit == 1:
                handler.send_error(503)
            else:
                _send(handler, PAYLOAD)

        with _Server(behaviour) as server, _captured_log() as lines:
            vb.download(server.url, self.dest, _entry(server.url))
        self.assertEqual(server.hits, 2)
        self.assertEqual(self.dest.read_bytes(), PAYLOAD)
        self.assertTrue(any("attempt 1/3" in l and "503" in l and "retrying" in l for l in lines), lines)

    def test_truncated_body_is_retried(self) -> None:
        def behaviour(hit: int, handler: http.server.BaseHTTPRequestHandler) -> None:
            if hit == 1:
                # Announce the full length, send half, close: IncompleteRead.
                _send(handler, PAYLOAD[: len(PAYLOAD) // 2], length=len(PAYLOAD))
                handler.close_connection = True
            else:
                _send(handler, PAYLOAD)

        with _Server(behaviour) as server, _captured_log() as lines:
            vb.download(server.url, self.dest, _entry(server.url))
        self.assertEqual(server.hits, 2)
        self.assertTrue(any("attempt 1/3" in l for l in lines), lines)

    def test_persistent_5xx_gives_up_after_bounded_attempts(self) -> None:
        with _Server(lambda hit, handler: handler.send_error(502)) as server, _captured_log() as lines:
            with self.assertRaises(vb.VendoredError):
                vb.download(server.url, self.dest, _entry(server.url))
        self.assertEqual(server.hits, vb.DOWNLOAD_ATTEMPTS)
        self.assertEqual(len([l for l in lines if "download attempt" in l]), vb.DOWNLOAD_ATTEMPTS)
        self.assertIn("giving up", lines[-1])

    def test_4xx_is_not_retried(self) -> None:
        with _Server(lambda hit, handler: handler.send_error(404)) as server, _captured_log():
            with self.assertRaisesRegex(vb.VendoredError, "HTTP 404"):
                vb.download(server.url, self.dest, _entry(server.url))
        self.assertEqual(server.hits, 1)

    def test_content_mismatch_is_not_retried(self) -> None:
        wrong = bytes(reversed(PAYLOAD))
        with _Server(lambda hit, handler: _send(handler, wrong)) as server, _captured_log() as lines:
            with self.assertRaisesRegex(vb.VendoredError, "does not match the manifest"):
                vb.download(server.url, self.dest, _entry(server.url))
        self.assertEqual(server.hits, 1)
        self.assertFalse(any("download attempt" in l for l in lines), lines)


_CHILD = r"""
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import vendored_binaries as vb
vb.ROOT = Path(sys.argv[2])
entry = json.loads(sys.argv[4])
print(vb.materialize(entry, Path(sys.argv[3])), flush=True)
"""


class LinkTest(unittest.TestCase):
    """One copy per machine: what shares its data with the cache, and that no
    ordinary write to a checkout reaches the cache or another checkout."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory(prefix="vendored-link-test-")
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.cache = self.tmp / "cache"
        self.cache.mkdir()
        self.cached = self.cache / PAYLOAD_SHA
        self.env = {k: v for k, v in os.environ.items() if k != "FUSHI_VENDORED_LINK"}
        self.env["FUSHI_VENDORED_CACHE"] = str(self.cache)

    def fetch(self, name: str, path: str = "bin/a.zip", link: str = "", url: str = "http://127.0.0.1:9") -> Path:
        entry = {**_entry(url), "path": path}
        child = subprocess.run(
            [sys.executable, "-c", _CHILD, str(HERE), str(self.tmp / name), str(self.cache), json.dumps(entry)],
            capture_output=True,
            env={**self.env, "FUSHI_VENDORED_LINK": link} if link else self.env,
        )
        self.assertEqual(child.returncode, 0, child.stderr.decode("utf-8", "replace"))
        return self.tmp / name / path

    def run_tool(self, *args: str) -> dict:
        child = subprocess.run(
            [sys.executable, str(HERE / "vendored_binaries.py"), *args, "--json"], capture_output=True, env=self.env
        )
        self.assertEqual(child.returncode, 0, child.stderr.decode("utf-8", "replace"))
        return json.loads(child.stdout)

    def manifest(self, name: str, path: str, sha256: str = PAYLOAD_SHA) -> str:
        root = self.tmp / name
        (root / "tool").mkdir(parents=True, exist_ok=True)
        entry = {**_entry("http://127.0.0.1:9"), "path": path, "sha256": sha256}
        (root / "tool" / "vendored_binaries.json").write_text(json.dumps({"files": [entry]}))
        return str(root)

    def test_one_that_cannot_be_shared_stops_no_other(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        roots = [self.manifest(name, "bin/a.zip") for name in ("one", "two")]
        targets = [self.fetch(name, link="0") for name in ("one", "two")]
        # Its lock cannot be made: the disk is full.
        code = (
            "import sys, contextlib; sys.path.insert(0, sys.argv[1]); import vendored_binaries as v\n"
            "real = v._target_lock\n"
            "def lock(cache, target):\n"
            "    if 'one' in target.parts: raise OSError(28, 'No space left on device')\n"
            "    return real(cache, target)\n"
            "v._target_lock = lock; sys.exit(v.main(sys.argv[2:]))"
        )
        child = subprocess.run(
            [sys.executable, "-c", code, str(HERE), "share", "--json", *roots], capture_output=True, env=self.env
        )
        self.assertEqual(child.returncode, 0, child.stderr.decode("utf-8", "replace"))
        self.assertIn("No space left", child.stderr.decode("utf-8", "replace"))
        self.assertEqual(json.loads(child.stdout)["paths"], [str(targets[1])])
        self.assertFalse(os.path.samefile(targets[0], self.cached))
        self.assertTrue(os.path.samefile(targets[1], self.cached))

    def test_a_manifest_that_cannot_be_read_stops_no_other(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        roots = [self.manifest(name, "bin/a.zip") for name in ("one", "two", "three")]
        targets = [self.fetch(name, link="0") for name in ("one", "two", "three")]
        for root, text in ((roots[0], '{"files": [\n<<<<<<< HEAD\n'), (roots[1], '{"files": [3]}')):
            (Path(root) / "tool" / "vendored_binaries.json").write_text(text)
        self.assertEqual(self.run_tool("share", *roots)["paths"], [str(targets[2])])
        self.assertEqual(targets[0].read_bytes(), PAYLOAD)
        self.assertFalse(os.path.samefile(targets[0], self.cached))

    def test_archives_are_links_and_loose_binaries_copies(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        for i, (path, link, linked) in enumerate(
            [("bin/a.zip", "", True), ("bin/a.dll", "", False), ("bin/a", "1", True), ("bin/a.zip", "0", False)]
        ):
            target = self.fetch(f"r{i}", path, link)
            self.assertEqual(target.read_bytes(), PAYLOAD)
            self.assertEqual(os.path.samefile(target, self.cached), linked, (path, link))

    def test_a_copy_where_the_file_system_cannot_link(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        entry = {**_entry("http://127.0.0.1:9"), "path": "a.zip"}
        old = vb.ROOT
        vb.ROOT = self.tmp / "r"
        with mock.patch.object(vb.os, "link", side_effect=OSError("cross-device")):
            try:
                vb.materialize(entry, self.cache)
            finally:
                vb.ROOT = old
        self.assertEqual((self.tmp / "r" / "a.zip").read_bytes(), PAYLOAD)
        self.assertFalse(os.path.samefile(self.tmp / "r" / "a.zip", self.cached))

    def test_replacing_a_checkouts_file_leaves_cache_and_others_alone(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        a, b = self.fetch("a"), self.fetch("b")
        new = self.tmp / "new"
        new.write_bytes(b"new version")
        os.replace(new, a)
        self.assertEqual((a.read_bytes(), b.read_bytes(), self.cached.read_bytes()), (b"new version", PAYLOAD, PAYLOAD))
        a.unlink()
        self.assertEqual((b.read_bytes(), self.cached.read_bytes()), (PAYLOAD, PAYLOAD))
        self.assertEqual(self.fetch("a").read_bytes(), PAYLOAD)

    @unittest.skipIf(os.name == "nt", "read-only is not used on Windows")
    def test_what_is_shared_is_read_only(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        a = self.fetch("a")
        self.assertEqual(a.stat().st_mode & 0o777, 0o444)
        if os.geteuid() != 0:
            with self.assertRaises(PermissionError):
                a.open("r+b")

    def test_a_write_that_got_through_is_found_and_undone(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        a, b = self.fetch("a"), self.fetch("b")
        os.chmod(a, 0o644)
        a.write_bytes(b"x" * len(PAYLOAD))
        self.assertNotEqual(b.read_bytes(), PAYLOAD, "one file: the write reaches both")
        with _Server(lambda hit, handler: _send(handler, PAYLOAD)) as server:
            for name in ("b", "a"):
                self.assertEqual(self.fetch(name, url=server.url).read_bytes(), PAYLOAD)
            self.assertEqual(server.hits, 1)
        self.assertEqual(self.cached.read_bytes(), PAYLOAD)

    def test_existing_copies_become_links_and_a_dry_run_changes_nothing(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        roots = []
        for name in ("a", "b"):
            roots.append(self.manifest(name, "bin/a.zip"))
            self.fetch(name, link="0")
        files = [Path(r) / "bin/a.zip" for r in roots]
        would = self.run_tool("share", "--dry-run", *roots)
        self.assertEqual((len(would["paths"]), would["bytes"]), (2, 2 * len(PAYLOAD)))
        self.assertFalse(any(os.path.samefile(f, self.cached) for f in files))
        self.assertEqual(self.run_tool("share", *roots), would)
        self.assertTrue(all(os.path.samefile(f, self.cached) for f in files))
        self.assertEqual(self.run_tool("share", *roots)["paths"], [])
        self.assertEqual([p.name for p in files[0].parent.iterdir()], ["a.zip"])

    def test_a_locally_changed_file_is_not_replaced_by_share(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        root = self.manifest("a", "bin/a.zip")
        target = self.fetch("a", link="0")
        target.write_bytes(b"y" * len(PAYLOAD))
        self.assertEqual(self.run_tool("share", root)["paths"], [])
        self.assertEqual(target.read_bytes(), b"y" * len(PAYLOAD))

    def test_the_only_copy_becomes_the_cache_entry(self) -> None:
        self.cached.write_bytes(PAYLOAD)
        root = self.manifest("a", "bin/a.zip")
        target = self.fetch("a", link="0")
        self.cached.unlink()
        self.assertEqual(self.run_tool("share", root)["bytes"], 0)
        self.assertTrue(os.path.samefile(target, self.cached))

    def test_gc_drops_only_what_nobody_names_links_or_used(self) -> None:
        old = time.time() - 30 * 86400
        contents = {name: hashlib.sha256(name.encode()).hexdigest() for name in ("named", "linked", "unused")}
        for name, sha in contents.items():
            (self.cache / sha).write_bytes(name.encode())
            os.utime(self.cache / sha, (old, old))
        os.link(self.cache / contents["linked"], self.tmp / "somewhere")
        root = self.manifest("a", "bin/a.zip", contents["named"])
        self.assertEqual(self.run_tool("gc", "--unused-days", "1", root)["paths"], [], "all just made (ctime)")
        would = self.run_tool("gc", "--unused-days", "-1", "--dry-run", root)
        self.assertEqual(would["paths"], [str(self.cache / contents["unused"])])
        self.assertTrue((self.cache / contents["unused"]).exists())
        self.run_tool("gc", "--unused-days", "-1", root)
        left = {p.name for p in self.cache.iterdir() if len(p.name) == 64}
        self.assertEqual(left, {contents["named"], contents["linked"]})
        no_manifest = self.tmp / "empty"
        no_manifest.mkdir()
        self.assertEqual(self.run_tool("gc", "--unused-days", "-1", str(no_manifest))["paths"], [])


    def test_packing_an_archive_again_leaves_cache_and_others_alone(self) -> None:
        # The procedure of third_party/mihon_build/README.md, whose output is a
        # hard link. It opened that for writing: every checkout and the cache
        # changed (as root, and on Windows; else it failed).
        self.cached.write_bytes(PAYLOAD)
        path = "third_party/mihon_build/gradle-ro-dep-cache.tar.gz"
        a, b = self.fetch("a", path), self.fetch("b", path)
        self.assertTrue(os.path.samefile(a, b))
        files = self.tmp / "home" / "caches" / "modules-2" / "files-2.1"
        files.mkdir(parents=True)
        (files / "x.jar").write_bytes(b"x")
        pack = [sys.executable, str(HERE / "mihon" / "pack_gradle_dep_cache.py"), str(self.tmp / "home"), str(a)]
        child = subprocess.run(pack, capture_output=True, env=self.env)
        self.assertEqual(child.returncode, 0, child.stderr.decode("utf-8", "replace"))
        self.assertEqual((b.read_bytes(), self.cached.read_bytes()), (PAYLOAD, PAYLOAD))
        packed = a.read_bytes()
        self.assertEqual(packed[:2], b"\x1f\x8b")
        subprocess.run(pack, capture_output=True, check=True, env=self.env)
        self.assertEqual(a.read_bytes(), packed, "the same bytes each time")
        self.assertEqual([p.name for p in a.parent.iterdir()], [a.name])
        if os.name != "nt":
            self.assertEqual(a.stat().st_mode & 0o777, 0o644)

    def test_a_new_version_that_fails_leaves_the_old_one(self) -> None:
        target = self.tmp / "a.zip"
        target.write_bytes(PAYLOAD)
        with self.assertRaises(ValueError):
            with vb.replacing(target) as new:
                new.write_bytes(b"half")
                raise ValueError
        self.assertEqual(target.read_bytes(), PAYLOAD)
        self.assertEqual([p.name for p in self.tmp.glob("a.zip*")], ["a.zip"])


class SharedCacheTest(unittest.TestCase):
    def test_parallel_processes_download_once_and_all_succeed(self) -> None:
        workers = 4
        with tempfile.TemporaryDirectory(prefix="vendored-cache-test-") as tmp, _Server(
            # Slow body so the processes overlap while the first one downloads.
            lambda hit, handler: _send(handler, PAYLOAD, chunk_delay=0.05)
        ) as server:
            cache = Path(tmp) / "cache"
            entry = _entry(server.url)
            env = dict(os.environ)
            children = [
                subprocess.Popen(
                    [sys.executable, "-c", _CHILD, str(HERE), str(Path(tmp) / f"root{i}"), str(cache),
                     json.dumps(entry)],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    env=env,
                )
                for i in range(workers)
            ]
            results = [child.communicate(timeout=120) for child in children]
            for child, (out, err) in zip(children, results):
                self.assertEqual(child.returncode, 0, err.decode("utf-8", "replace"))
            actions = sorted(out.decode().strip().splitlines()[-1] for out, _ in results)
            self.assertEqual(actions, ["fetched"] + ["fetched from cache"] * (workers - 1))
            self.assertEqual(server.hits, 1, "the shared cache entry must be downloaded once")
            for i in range(workers):
                target = Path(tmp) / f"root{i}" / entry["path"]
                self.assertEqual(target.read_bytes(), PAYLOAD)
                leftovers = [p.name for p in target.parent.iterdir() if p.name != target.name]
                self.assertEqual(leftovers, [], "staging files must not be left behind")
            self.assertEqual((cache / PAYLOAD_SHA).read_bytes(), PAYLOAD)
            self.assertEqual([p for p in cache.iterdir() if p.suffix == ".part"], [])

    def test_lock_wait_times_out_loudly(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vendored-lock-test-") as tmp:
            cache = Path(tmp)
            held = threading.Event()
            release = threading.Event()

            def holder() -> None:
                with vb.cache_lock(cache, PAYLOAD_SHA):
                    held.set()
                    release.wait(10)

            thread = threading.Thread(target=holder)
            with _captured_log() as lines:
                thread.start()
                self.assertTrue(held.wait(10))
                started = time.monotonic()
                try:
                    with self.assertRaisesRegex(vb.VendoredError, r"timed out .*\.lock"):
                        with vb.cache_lock(cache, PAYLOAD_SHA, timeout=0.5):
                            self.fail("acquired a lock another holder has")
                finally:
                    release.set()
                    thread.join(10)
            self.assertLess(time.monotonic() - started, 5)
            self.assertTrue(any("waiting for" in l for l in lines), lines)
            # Released by its holder: the next taker gets it at once.
            with vb.cache_lock(cache, PAYLOAD_SHA, timeout=1):
                pass


if __name__ == "__main__":
    runner = unittest.TextTestRunner(stream=sys.stdout, verbosity=2)
    result = runner.run(unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__]))
    print(f"ran {result.testsRun} test(s)")
    sys.exit(0 if result.wasSuccessful() and result.testsRun > 0 else 1)
