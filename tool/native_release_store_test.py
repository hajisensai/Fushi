"""Per-crate reuse of the packaged release libraries. No Docker, toolchain installation or network."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import native_release_store as cache


ROOT = cache.repo_root()
BASH = (Path(os.environ.get("ProgramFiles", "C:/Program Files")) / "Git/bin/bash.exe"
        if os.name == "nt" else "bash")


class PackagedTest(unittest.TestCase):
    def test_every_desktop_platform_lists_its_libraries(self):
        for platform in ("windows", "macos", "linux"):
            libs = cache.packaged(ROOT, platform)
            crates = {crate for crate, _ in libs.values()}
            self.assertIn("fushi_compute", crates)
            self.assertEqual("fushi_p2p" in crates, platform == "linux")
            self.assertFalse(any("id_audit" in rel or "torrent" in rel for rel in libs))
            self.assertEqual(len({key for _, key in libs.values()}), len(libs))


class ReleaseStoreTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.store = self.root / "store"
        self.libs = cache.packaged(ROOT, "linux")
        fake = patch.object(cache, "packaged", side_effect=lambda root, platform: self.libs)
        fake.start()
        self.addCleanup(fake.stop)
        for rel in self.libs:
            path = self.root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(rel.encode())
            (path.parent / "stamp").write_text("excluded")
        self.crates = [crate for crate, _ in self.libs.values()]

    def stage_and_clear(self):
        cache.stage(self.root, "linux", self.store)
        for rel in self.libs:
            (self.root / rel).unlink()

    def restored(self):
        return [rel for rel in self.libs if (self.root / rel).exists()]

    def test_same_source_takes_every_library(self):
        self.stage_and_clear()
        self.assertEqual({p.name for p in self.store.iterdir()},
                         {Path(rel).name for rel in self.libs} | {cache.KEYS})
        self.assertEqual(cache.restore(self.root, "linux", self.store), self.crates)
        for rel in self.libs:
            self.assertEqual((self.root / rel).read_bytes(), rel.encode())

    def test_edited_crate_is_the_only_one_left_to_compile(self):
        self.stage_and_clear()
        edited = next(iter(self.libs))
        self.libs = dict(self.libs, **{edited: (self.libs[edited][0], "another source")})
        self.assertEqual(cache.restore(self.root, "linux", self.store), self.crates[1:])
        self.assertEqual(self.restored(), list(self.libs)[1:])

    def test_unusable_entries_are_compiled(self):
        self.stage_and_clear()
        names = [Path(rel).name for rel in self.libs]
        (self.store / names[0]).unlink()
        (self.store / names[1]).write_bytes(b"")
        self.assertEqual(cache.restore(self.root, "linux", self.store), self.crates[2:])

    def test_store_without_keys_or_without_entry(self):
        self.assertEqual(cache.restore(self.root, "linux", self.store), [])
        self.stage_and_clear()
        (self.store / cache.KEYS).unlink()
        self.assertEqual(cache.restore(self.root, "linux", self.store), [])
        self.assertEqual(self.restored(), [])

    def test_stage_replaces_the_restored_entry_and_rejects_a_hole(self):
        cache.stage(self.root, "linux", self.store)
        (self.store / "left over").touch()
        cache.stage(self.root, "linux", self.store)
        self.assertFalse((self.store / "left over").exists())
        self.assertEqual(json.loads((self.store / cache.KEYS).read_text()),
                         {Path(rel).name: key for rel, (_, key) in self.libs.items()})
        (self.root / next(iter(self.libs))).unlink()
        with self.assertRaises(ValueError):
            cache.stage(self.root, "linux", self.store)


class BundleTest(unittest.TestCase):
    def run_bundle(self, enabled, torrent, rust, anki, deps="libc.so.6", reused="fushi_a fushi_b"):
        source = (ROOT / "tool/linux/build_bundle.sh").read_text(encoding="utf8")
        # Run the real routing and install commands with compiler stubs.
        fragment = source[source.index("cache_hit()"):source.index('step "mihon_bridge')]
        fragment = fragment.replace("/src/", "$PWD/")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "fushi").mkdir()
            (root / "fushi/pubspec.yaml").write_text("version: 1.0.0")
            bridge = root / "build/linux-native-cache/torrent/libfushi_torrent_ffi.so"
            bridge.parent.mkdir(parents=True)
            bridge.write_bytes(b"fixture")
            script = (ROOT / "tool/native_release_store_fixture.sh").read_text(encoding="utf8")
            env = dict(os.environ, FUSHI_LINUX_CACHE=enabled,
                       FUSHI_LINUX_TORRENT_HIT=torrent, FUSHI_LINUX_RUST_HIT=rust,
                       FUSHI_LINUX_ANKI_HIT=anki, DEPENDENCIES=deps, REUSED=reused)
            env.pop("FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE", None)
            return subprocess.run([BASH, "-c", script + fragment], cwd=root,
                                  capture_output=True, text=True, env=env)

    def test_routing(self):
        for flags in [("false", "true", "true", "true"),
                      ("true", "true", "true", "true"),
                      ("true", "false", "false", "false"),
                      ("true", "true", "false", "true"),
                      ("true", "false", "true", "false")]:
            with self.subTest(flags=flags):
                r = self.run_bundle(*flags)
                self.assertEqual(r.returncode, 0, r.stderr)
                enabled, torrent, rust, anki = [flag == "true" for flag in flags]
                self.assertEqual("build_linux_so.sh" in r.stdout, not (enabled and torrent))
                self.assertNotIn("skip=1", r.stdout)
                self.assertEqual("tool/bootstrap.sh skip=0 reused=fushi_a fushi_b" in r.stdout, enabled and rust)
                self.assertEqual("native_release_store.py stage linux" in r.stdout, enabled and not rust)
                self.assertEqual("verify_abi.py linux --packaged" in r.stdout, enabled)
                self.assertIn("verify_raw_sql.sh", r.stdout)
                self.assertIn("native/fushi_anki_sync/build.sh --install-dir", r.stdout)
                self.assertEqual("--prebuilt-binary" in r.stdout, enabled and anki)

    def test_partial_reuse_compiles_the_rest_and_stages_the_new_set(self):
        r = self.run_bundle("true", "true", "true", "true", reused="fushi_b")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("tool/bootstrap.sh skip=0 reused=fushi_b", r.stdout)
        self.assertIn("native_release_store.py stage linux", r.stdout)

    def test_dynamic_torrent_rejected(self):
        r = self.run_bundle("true", "true", "true", "true", "libssl.so.3")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("unexpected torrent runtime dependencies", r.stderr)


class NativeLibsReleaseTest(unittest.TestCase):
    def test_release_build_skips_only_what_was_reused(self):
        source = (ROOT / "tool/native_libs.sh").read_text(encoding="utf8")
        block = source[source.index('if [ "$mode" = --release ]; then\n  # Do not hide'):]
        block = block[:block.index("\nfi\n") + 4]
        stub = """set -eu
mode=--release; platform=linux
nc() { case "$1" in list) printf 'fushi_a\\nfushi_b\\n' ;; *) echo "$*" ;; esac; }
crate_libs() { echo "$1.so"; }
build_crate() { echo "compiled $1"; }
"""
        r = subprocess.run([BASH, "-c", stub + block], capture_output=True, text=True,
                           env=dict(os.environ, FUSHI_RELEASE_NATIVE_REUSED="fushi_b"))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("compiled fushi_a", r.stdout)
        self.assertNotIn("compiled fushi_b", r.stdout)
        # Both lose their test stamp: neither is the library a test run wants.
        self.assertIn("stamp-write fushi_b.so", r.stdout)


if __name__ == "__main__":
    unittest.main()
