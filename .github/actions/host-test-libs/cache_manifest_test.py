"""Exercise the host cache receipt with real registry paths and isolated payloads."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import cache_manifest as cache


TOOLS = {"gcc": "gcc 15", "ldd": "ldd 2.43"}


class HostCacheTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.stage = Path(temp.name)
        self.env = {"ImageOS": "linux", "ImageVersion": "1", "RUNNER_ARCH": "X64"}
        self.prefix, self.entries = cache.plan(cache.ROOT, "linux", "1.0.0", self.env, TOOLS)
        self.pair = next(n for n, v in self.entries.items() if len(v["paths"]) == 2)
        self.others = set(self.entries) - {self.pair}
        self.assertTrue(self.others)
        for name, entry in self.entries.items():
            for path in entry["paths"]:
                lib = self.stage / path
                lib.parent.mkdir(parents=True, exist_ok=True)
                lib.write_bytes(path.encode())
        cache.record(self.stage, self.entries)

    def matched(self):
        return set(cache.hits(self.stage, self.entries))

    def test_partitions_are_disjoint_and_cover_both_variants(self):
        crates = cache.registry.load(cache.ROOT)
        self.assertEqual(cache.partition(crates, "linux", "all"), (True, []))
        halves = []
        for part in ("audit-cpp", "rust"):
            supported, items = cache.partition(crates, "linux", part)
            self.assertTrue(supported)
            self.assertTrue(items)
            halves.append({name for name, _, _ in items})
            for name, plain, loaded in items:
                self.assertEqual({plain, loaded}, set(self.entries[name]["paths"]))
                expect_paired = plain != loaded or self.entries[name]["language"] != "rust"
                self.assertEqual(expect_paired, part == "audit-cpp")
        self.assertFalse(halves[0] & halves[1])
        self.assertEqual(halves[0] | halves[1], set(self.entries))
        one_side = [c for c in crates if c.name in halves[1]]
        self.assertEqual(cache.partition(one_side, "linux", "all"), (False, []))
        for part in ("audit-cpp", "rust", "unknown"):
            with self.assertRaises(ValueError):
                cache.partition(one_side, "linux", part)

    def test_complete_and_server(self):
        self.assertEqual(self.matched(), set(self.entries))
        subset = {k: v for k, v in self.entries.items() if v["server"]}
        self.assertTrue(subset)
        self.assertEqual(set(cache.hits(self.stage, subset)), set(subset))

    def test_only_skip_setup_for_whole_languages(self):
        rust = [name for name, e in self.entries.items() if e["language"] == "rust"]
        cpp = [name for name, e in self.entries.items() if e["language"] == "cpp"]
        self.assertTrue(rust and cpp)
        self.assertEqual(cache.ready_languages(self.entries, []), [])
        self.assertEqual(cache.ready_languages(self.entries, rust), ["rust"])
        self.assertEqual(cache.ready_languages(self.entries, cpp), ["cpp"])
        self.assertEqual(cache.ready_languages(self.entries, self.others), ["cpp"])

    def test_other_source_key_invalidates_both_variants(self):
        self.entries[self.pair]["key"] = "unrelated"
        self.assertEqual(self.matched(), self.others)

    def test_missing_empty_or_corrupted_variant(self):
        for path in self.entries[self.pair]["paths"]:
            lib = self.stage / path
            lib.unlink()
            self.assertEqual(self.matched(), self.others)
            for payload in (b"", b"corrupt"):
                lib.write_bytes(payload)
                self.assertEqual(self.matched(), self.others)
            lib.write_bytes(path.encode())

    def test_legacy_or_bad_receipt_is_a_miss(self):
        receipt = self.stage / cache.RECEIPT
        receipt.unlink()
        self.assertFalse(self.matched())
        for value in ("[]", "null", "{", "{}", json.dumps({self.pair: 7})):
            receipt.write_text(value, encoding="utf8")
            self.assertFalse(self.matched())

    def test_symlink_never_counts_as_verified(self):
        with patch.object(Path, "is_symlink", return_value=True):
            self.assertFalse(self.matched())
            with self.assertRaises(ValueError):
                cache.record(self.stage, self.entries)

    def test_change_to_shared_source_invalidates_all_dependents(self):
        original = cache.registry.tree_key
        shared = "native/fushi_ffi_core"

        def changed(root, paths, strict):
            if shared in paths:
                return "modified"
            return original(root, paths, strict)

        crates = cache.registry.load(cache.ROOT)
        expected = {c.name for c, _, _ in cache.registry.host_test_libs(crates, "linux", False)
                    if shared in cache.registry.source_paths(cache.ROOT, crates, c)}
        self.assertGreater(len(expected), 1)
        with patch.object(cache.registry, "tree_key", changed):
            prefix, current = cache.plan(cache.ROOT, "linux", "1.0.0", self.env, TOOLS)
        self.assertEqual(prefix, self.prefix)
        self.assertEqual(set(cache.hits(self.stage, current)), set(current) - expected)

    def test_toolchain_change_invalidates_every_library(self):
        for pin, env, tools in [("1.1.0", self.env, TOOLS),
                                ("1.0.0", dict(self.env, ImageOS="other"), TOOLS),
                                ("1.0.0", dict(self.env, RUSTFLAGS="-C opt-level=2"), TOOLS),
                                ("1.0.0", self.env, dict(TOOLS, gcc="gcc 16")),
                                ("1.0.0", self.env, dict(TOOLS, ldd="ldd 2.44"))]:
            prefix, current = cache.plan(cache.ROOT, "linux", pin, env, tools)
            self.assertNotEqual(prefix, self.prefix)
            self.assertFalse(cache.hits(self.stage, current))
        with self.assertRaises(ValueError):
            cache.plan(cache.ROOT, "linux", "1.0.0", {}, TOOLS)

    def test_two_linux_images_with_the_same_compilers_share_the_libraries(self):
        """A rollout runs two image versions at once; the plan job restores what the other saved."""
        real = subprocess.run

        def tools(versions):
            def run(command, **kw):
                if command[0] == "git":  # the sources' part of the key
                    return real(command, **kw)
                if command[0] not in versions:
                    raise FileNotFoundError(command[0])
                return subprocess.CompletedProcess(command, 0, versions[command[0]] + "\nmore\n", "")
            return patch.object(cache.subprocess, "run", run)

        newer = dict(self.env, ImageVersion="2")
        with tools(TOOLS):
            first = cache.plan(cache.ROOT, "linux", "1.0.0", self.env)
            self.assertEqual(first, cache.plan(cache.ROOT, "linux", "1.0.0", newer))
        with tools(dict(TOOLS, gcc="gcc 16")):
            self.assertNotEqual(first[0], cache.plan(cache.ROOT, "linux", "1.0.0", newer)[0])
        with tools({}), self.assertRaises(ValueError):
            cache.plan(cache.ROOT, "linux", "1.0.0", self.env)
        # Xcode / Visual Studio come with the image and have no version of their own here.
        for platform in ("macos", "windows"):
            self.assertNotEqual(cache.plan(cache.ROOT, platform, "1.0.0", self.env)[0],
                                cache.plan(cache.ROOT, platform, "1.0.0", newer)[0])


if __name__ == "__main__":
    unittest.main()
