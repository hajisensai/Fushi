#!/usr/bin/env python3
"""Tests of tool/ios_store_scan.py on small synthetic packages."""

from __future__ import annotations

from contextlib import redirect_stdout
import io
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ios_store_scan as scan  # noqa: E402

MACHO = b"\xcf\xfa\xed\xfe\x00"
CLEAN_APP = MACHO + scan.SENTINEL_LIBRARY.encode() + b"\x00"
RESTRICTED = ("package:fushi/src/media/torrent/", "package:fushi/src/one_file.dart")
SYMBOLS = ("abc_left_out",)


class IosStoreScanTest(unittest.TestCase):
    def scan(self, files: dict[str, bytes]) -> list[str]:
        with tempfile.TemporaryDirectory() as temp:
            ipa = Path(temp) / "app.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                for name, data in files.items():
                    archive.writestr("Payload/Runner.app/" + name, data)
            return scan.scan(ipa, RESTRICTED, SYMBOLS)

    def test_clean_package(self) -> None:
        self.assertEqual(
            self.scan(
                {
                    scan.APP_BINARY: CLEAN_APP + b"package:fushi/src/media/torrentless/a.dart",
                    # Licence texts name components; only Mach-O text counts.
                    scan._ASSETS + "licenses/native/index.json": b"libdvdcss nyaa.si",
                }
            ),
            [],
        )

    def test_every_text_rule_in_both_encodings_and_any_binary(self) -> None:
        for rule in scan.TEXT_RULES:
            for encoding in ("utf-8", "utf-16-le"):
                for path in ("Runner", "Frameworks/X.framework/X"):
                    with self.subTest(rule=rule.needle, encoding=encoding, path=path):
                        found = self.scan(
                            {
                                scan.APP_BINARY: CLEAN_APP,
                                path: MACHO + rule.needle.encode(encoding),
                            }
                        )
                        self.assertTrue(
                            any(repr(rule.needle) in f and path in f for f in found), found
                        )

    def test_every_path_rule(self) -> None:
        for rule in scan.PATH_RULES:
            with self.subTest(rule=rule.prefix):
                found = self.scan({scan.APP_BINARY: CLEAN_APP, rule.prefix + "x": b""})
                self.assertEqual(found, [f"file {rule.prefix}x: {rule.reason}"])

    def test_restricted_libraries(self) -> None:
        found = self.scan(
            {
                scan.APP_BINARY: CLEAN_APP
                + b"package:fushi/src/media/torrent/a.dart\x00package:fushi/src/one_file.dart"
            }
        )
        self.assertEqual(len(found), 2, found)

    def test_excluded_symbols(self) -> None:
        # The Dart snapshot may hold the lookup name; a native binary may not hold the symbol.
        self.assertEqual(self.scan({scan.APP_BINARY: CLEAN_APP + b"_abc_left_out"}), [])
        found = self.scan({scan.APP_BINARY: CLEAN_APP, "Runner": MACHO + b"_abc_left_out"})
        self.assertEqual(len(found), 1, found)
        self.assertTrue(all(s.isidentifier() for s in scan.excluded_symbols(scan.REPO)))

    def test_a_package_that_proves_nothing_is_an_error(self) -> None:
        for files in ({"Runner": MACHO}, {scan.APP_BINARY: MACHO}):
            with self.subTest(files=list(files)), self.assertRaises(ValueError):
                self.scan(files)

    def test_every_rule_has_a_reason(self) -> None:
        for rule in (*scan.TEXT_RULES, *scan.PATH_RULES):
            self.assertTrue(rule.reason.strip(), rule)

    def test_restricted_paths_come_from_the_guard(self) -> None:
        prefixes = scan.restricted_library_prefixes(scan.GUARD.read_text(encoding="utf-8"))
        self.assertIn("package:fushi/src/restricted/full/", prefixes)
        self.assertIn("package:fushi_engine/media/torrent/", prefixes)
        self.assertIn("package:fushi_torrent/", prefixes)
        for broken in ("", "kRestrictedPaths = <String>[\n];", "kRestrictedPaths = <String>[\n  x,\n];"):
            with self.subTest(broken=broken), self.assertRaises(ValueError):
                scan.restricted_library_prefixes(broken)

    def test_exit_code(self) -> None:
        with tempfile.TemporaryDirectory() as temp, redirect_stdout(io.StringIO()) as out:
            ipa = Path(temp) / "app.ipa"
            for extra, code in ((b"", 0), (b"https://nyaa.si", 1)):
                with zipfile.ZipFile(ipa, "w") as archive:
                    archive.writestr("Payload/Runner.app/" + scan.APP_BINARY, CLEAN_APP + extra)
                self.assertEqual(scan.main([str(ipa)]), code, out.getvalue())


if __name__ == "__main__":
    unittest.main()
