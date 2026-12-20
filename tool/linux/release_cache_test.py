"""Linux bundle cache checks. No Docker, toolchain installation or network."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import release_cache as cache


ROOT = cache.repo_root()
BASH = (Path(os.environ.get("ProgramFiles", "C:/Program Files")) / "Git/bin/bash.exe"
        if os.name == "nt" else "bash")


class ReleaseCacheTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.paths = {n: self.root / p.relative_to(ROOT)
                      for n, p in cache.release_paths(ROOT).items()}
        self.assertNotIn("libfushi_torrent_ffi.so", self.paths)
        for name, path in self.paths.items():
            self.assertNotIn("id_audit", path.parts)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(name.encode())
            (path.parent / "stamp").write_text("excluded")
        fake = patch.object(cache, "release_paths", return_value=self.paths)
        fake.start()
        self.addCleanup(fake.stop)
        cache.transfer(self.root, False)
        self.source = self.root / "build/linux-native-cache/rust"
        self.source.parent.mkdir()
        (self.root / "build/linux-native-staged").rename(self.source)
        for path in self.paths.values():
            path.unlink()

    def test_restore_plain_files(self):
        cache.transfer(self.root, True)
        for name, path in self.paths.items():
            self.assertEqual(path.read_bytes(), name.encode())

    def test_reject_partial_empty_or_unexpected_before_copy(self):
        first = next(self.source.iterdir())
        extra = self.source / "other"
        extra.touch()
        for invalid in ("extra", "empty", "missing"):
            if invalid == "empty":
                extra.unlink()
                first.write_bytes(b"")
            if invalid == "missing":
                first.unlink()
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                cache.transfer(self.root, True)
            self.assertFalse(any(p.exists() for p in self.paths.values()))

    def test_preserve_existing_staging_directory(self):
        stage = self.root / "build/linux-native-staged"
        stage.mkdir()
        with self.assertRaises(FileExistsError):
            cache.transfer(self.root, False)


class BundleTest(unittest.TestCase):
    def run_bundle(self, enabled, torrent, rust, anki, deps="libc.so.6"):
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
            script = """
set -euo pipefail
SKIP_NATIVE=0
VCPKG_ROOT=/vcpkg
step() { :; }
ldd() { echo "$DEPENDENCIES"; }
bash() { echo "bash $* skip=${FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE:-0}"; }
python3() {
  if [[ "$1" == tool/native_crates.py ]]; then echo libfushi_torrent_ffi.so; else echo "python $*"; fi
}
flutter() { :; }
"""
            env = dict(os.environ, FUSHI_LINUX_CACHE=enabled,
                       FUSHI_LINUX_TORRENT_HIT=torrent, FUSHI_LINUX_RUST_HIT=rust,
                       FUSHI_LINUX_ANKI_HIT=anki, DEPENDENCIES=deps)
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
                self.assertEqual("tool/bootstrap.sh skip=1" in r.stdout, enabled and rust)
                self.assertEqual("release_cache.py restore" in r.stdout, enabled and rust)
                self.assertEqual("release_cache.py stage" in r.stdout, enabled and not rust)
                self.assertEqual("verify_abi.py linux --packaged" in r.stdout, enabled)
                self.assertIn("verify_raw_sql.sh", r.stdout)
                self.assertIn("native/fushi_anki_sync/build.sh --install-dir", r.stdout)
                self.assertEqual("--prebuilt-binary" in r.stdout, enabled and anki)

    def test_dynamic_torrent_rejected(self):
        r = self.run_bundle("true", "true", "true", "true", "libssl.so.3")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("unexpected torrent runtime dependencies", r.stderr)


if __name__ == "__main__":
    unittest.main()
