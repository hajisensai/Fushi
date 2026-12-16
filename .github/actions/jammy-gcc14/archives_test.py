import hashlib
from pathlib import Path
import tempfile
import unittest

from archives import candidates, copy_verified, main


class ArchivesTest(unittest.TestCase):
    def test_rejects_arbitrary_paths(self):
        with tempfile.TemporaryDirectory() as root:
            outside = Path(root).resolve() / "outside"
            for args in (["restore", "../escape"], ["save", str(outside)], ["../cache"]):
                with self.assertRaises(SystemExit):
                    main(args)
            for name in ("../outside", outside.as_posix(), "a\\b"):
                stanza = f"Package: {name}\nVersion: 1\nArchitecture: amd64\nSHA256: abc"
                self.assertEqual(list(candidates(stanza)), [])
            self.assertFalse(outside.exists())

    def test_round_trip_missing_corrupt_stale_and_unlisted(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            cache, fresh = root / "cache", root / "fresh"
            name = "g++-14_14.3.0-12ubuntu1~22~ppa2_amd64.deb"
            data = b"compiler"
            index = ("Package: g++-14\nVersion: 14.3.0-12ubuntu1~22~ppa2\n"
                     "Architecture: amd64\nSize: 8\nSHA256: " +
                     hashlib.sha256(data).hexdigest() + "\n")
            self.assertEqual(copy_verified(index, cache, fresh), (0, 0))
            (fresh / name).write_bytes(data)
            (fresh / "extra.deb").write_bytes(data)
            self.assertEqual(copy_verified(index, fresh, cache), (1, 8))
            self.assertEqual(list(cache.iterdir()), [cache / name])
            new = root / "new"
            self.assertEqual(copy_verified(index, cache, new), (1, 8))
            self.assertEqual((new / name).read_bytes(), data)
            for bad in (b"tampered", b"short"):
                (cache / name).write_bytes(bad)
                self.assertEqual(copy_verified(index, cache, root / "bad"), (0, 0))
            self.assertEqual(list((root / "bad").iterdir()), [])
            self.assertEqual(copy_verified(index.replace("ppa2", "ppa3"), fresh, cache), (0, 0))


if __name__ == "__main__":
    unittest.main()
