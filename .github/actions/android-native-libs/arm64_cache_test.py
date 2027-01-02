"""Exercise the cache against the actual registry and isolated stand-in payloads."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import arm64_cache as cache


class Arm64CacheTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.archive = self.root / "archive"
        self.env = dict(ImageOS="ubuntu", ImageVersion="1", RUNNER_ARCH="X64",
                        ANDROID_NDK_LATEST_HOME=temp.name)
        self.ndk = self.root / "source.properties"
        self.ndk.write_text("Pkg.Revision = 28")

    def test_identity_and_unidentified_runner(self):
        self.assertIsNone(cache.plan(cache.ROOT, {}))
        prefix, entries = cache.plan(cache.ROOT, self.env)
        self.assertTrue(entries)
        self.assertTrue(all("/android/arm64-v8a/" in path for path in entries))
        # Two image versions with the same NDK run side by side during a rollout.
        self.assertEqual((prefix, entries),
                         cache.plan(cache.ROOT, dict(self.env, ImageVersion="2")))
        for field in ("ImageOS", "RUSTFLAGS", "RUNNER_ARCH"):
            changed = cache.plan(cache.ROOT, dict(self.env, **{field: "changed"}))
            self.assertNotEqual(prefix, changed[0])
            self.assertTrue(set(entries.values()).isdisjoint(changed[1].values()))
        self.ndk.write_text("Pkg.Revision = 29")
        self.assertNotEqual(prefix, cache.plan(cache.ROOT, self.env)[0])
        self.ndk.unlink()
        self.assertIsNone(cache.plan(cache.ROOT, self.env))

    def test_source_closure_invalidates_consumers_only(self):
        crates = cache.registry.load(cache.ROOT)
        paths = {c.name: cache.registry.source_paths(cache.ROOT, crates, c)
                 for c in cache.registry.select(crates, android_local=True)}
        shared = next(p for ps in paths.values() for p in ps
                      if sum(p in group for group in paths.values()) > 1)
        for changed in (next(iter(paths.values()))[0], shared):
            with patch.object(cache.registry, "tree_key", return_value="old") as tree:
                before = cache.plan(cache.ROOT, self.env)
                tree.side_effect = lambda root, inputs, strict: "new" if changed in inputs else "old"
                after = cache.plan(cache.ROOT, self.env)
            self.assertEqual(before[0], after[0])
            self.assertEqual({p.split("/")[1] for p, key in before[1].items()
                              if after[1][p] != key},
                             {name for name, ps in paths.items() if changed in ps})

    def test_partial_restore_never_propagates_stale_or_damaged_files(self):
        entries = {"a.so": "a", "b.so": "b", "c.so": "c"}
        for path in entries:
            (self.root / path).write_text(path)
        cache.stage(self.root, self.archive, entries)
        dest = self.root / "dest"
        self.assertEqual(cache.restore(dest, self.archive, entries), 3)
        (self.archive / "b").write_bytes(b"corrupt")
        changed = dict(entries, **{"c.so": "new"})
        other = self.root / "other"
        self.assertEqual(cache.restore(other, self.archive, changed), 1)
        self.assertEqual([p.name for p in other.iterdir()], ["a.so"])
        cache.stage(self.root, self.archive, changed)
        self.assertFalse((self.archive / "c").exists())
        self.assertEqual(cache.restore(other, self.archive, changed), 3)

    def test_no_empty_payload(self):
        (self.root / "empty").touch()
        with self.assertRaises(ValueError):
            cache.stage(self.root, self.archive, {"empty": "key"})


if __name__ == "__main__":
    unittest.main()
