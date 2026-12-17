#!/usr/bin/env python3
"""Unit tests for server_path_filter (the headless server job's Dart-package path filter).

Run:  python3 .github/scripts/server_path_filter_test.py   (no network, no framework)
"""

from __future__ import annotations

import os
import re
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import server_path_filter  # noqa: E402
from server_path_filter import dependencies_section  # noqa: E402

REPO = Path(__file__).resolve().parents[2]


class DependenciesSectionTest(unittest.TestCase):
    def deps(self, pubspec: str) -> list[str]:
        root = Path(self.tmp.name)
        pkg = root / 'packages' / 'demo'
        pkg.mkdir(parents=True, exist_ok=True)
        (pkg / 'pubspec.yaml').write_text(pubspec, encoding='utf-8', newline='')
        server_path_filter.ROOT = root
        return server_path_filter.path_deps('demo')

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        saved = server_path_filter.ROOT
        self.addCleanup(lambda: setattr(server_path_filter, 'ROOT', saved))

    def test_only_the_dependencies_section_ships(self) -> None:
        pubspec = (
            'name: demo\n'
            'dependencies:\n'
            '  fushi_core:\n'
            '    path: ../fushi_core\n'
            '  http: ^1.0.0\n'
            'dev_dependencies:\n'
            '  fushi_test_kit:\n'
            '    path: ../fushi_test_kit\n'
            'dependency_overrides:\n'
            '  fushi_override:\n'
            '    path: ../fushi_override\n'
        )
        self.assertEqual(self.deps(pubspec), ['fushi_core'])

    def test_section_runs_to_end_of_file(self) -> None:
        pubspec = (
            'name: demo\n'
            'dev_dependencies:\n'
            '  lints: ^4.0.0\n'
            'dependencies:\n'
            '  a:\n'
            '    path: ../a\n'
            '  b:\n'
            "    path: '../b'\n"
            '  c:\n'
            '    path: "../c.d-e"\n'
        )
        self.assertEqual(self.deps(pubspec), ['a', 'b', 'c.d-e'])

    def test_blank_lines_and_column_zero_comments_stay_inside(self) -> None:
        pubspec = (
            'dependencies:  # shipped\n'
            '  a:\n'
            '    path: ../a\n'
            '\n'
            '# grouped: native bindings\n'
            '  b:\n'
            '    path: ../b\n'
            'flutter:\n'
            '  c:\n'
            '    path: ../c\n'
        )
        self.assertEqual(self.deps(pubspec), ['a', 'b'])

    def test_crlf_line_endings(self) -> None:
        pubspec = 'dependencies:\r\n  a:\r\n    path: ../a\r\nenvironment:\r\n  sdk: ^3.0.0\r\n'
        self.assertEqual(self.deps(pubspec), ['a'])

    def test_no_dependencies_section(self) -> None:
        self.assertEqual(self.deps('name: demo\nenvironment:\n  sdk: ^3.0.0\n'), [])

    def test_nested_dependencies_key_is_not_top_level(self) -> None:
        section = dependencies_section(
            'flutter:\n'
            '  dependencies:\n'
            '    x:\n'
            '      path: ../x\n'
        )
        self.assertEqual(section, [])


class RepoTest(unittest.TestCase):
    def test_only_package_test_trees_are_excluded(self) -> None:
        saved = server_path_filter.ROOT
        server_path_filter.ROOT = REPO
        try:
            route = re.compile(f"^({server_path_filter.server_filter()})")
            for package in server_path_filter.server_packages():
                root = f"packages/{package}/"
                for path in ("t", "te", "tes", "test", "tests/a", "testdata/a", "test.dart",
                             "tool/a", "bin/tool.dart", "hook/build.dart", "lib/test/a.dart",
                             "pubspec.yaml", "dart_test.yaml", "build.yaml"):
                    self.assertIsNotNone(route.match(root + path), root + path)
                for path in ("test/other_test.dart", "test/support/built_cli.dart",
                             "test/dictionary_host_test.dart.bak"):
                    self.assertIsNone(route.match(root + path), root + path)
            self.assertIsNotNone(route.match("packages/fushi_server/test/dictionary_host_test.dart"))
        finally:
            server_path_filter.ROOT = saved

    def test_server_closure_on_this_repo(self) -> None:
        saved = server_path_filter.ROOT
        server_path_filter.ROOT = REPO
        try:
            packages = server_path_filter.server_packages()
        finally:
            server_path_filter.ROOT = saved
        self.assertIn('fushi_server', packages)
        self.assertIn('fushi_core', packages)
        self.assertEqual(packages, sorted(set(packages)))
        for package in packages:
            self.assertTrue((REPO / 'packages' / package / 'pubspec.yaml').is_file(), package)


if __name__ == '__main__':
    unittest.main()
