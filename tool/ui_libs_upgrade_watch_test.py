#!/usr/bin/env python3
"""tool/ui_libs_upgrade_watch.py 的离线单测（假 pub.dev，不联网）。"""

from __future__ import annotations

import io
import json
import shutil
import subprocess
import sys
import textwrap
import tarfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import ui_libs_upgrade_watch as w  # noqa: E402

LOCK = """packages:
  cupertino_ui:
    dependency: transitive
    description:
      name: cupertino_ui
      url: "https://pub.dev"
    source: hosted
    version: "1.1.6"
  liquid_glass_widgets:
    dependency: transitive
    description:
      name: liquid_glass_widgets
    source: hosted
    version: "1.20.0"
  material_ui:
    dependency: transitive
    source: hosted
    version: "1.11.0"
sdks:
  dart: ">=3.13.0 <4.0.0"
"""

PUBSPEC = """dependencies:
  cupertino_ui: ^1.1.6
  material_ui: ^1.11.0
  liquid_glass_widgets: ^1.20.0 # 注释保留
"""


def _archive(changelog: str) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz') as tar:
        data = changelog.encode('utf-8')
        info = tarfile.TarInfo('CHANGELOG.md')
        info.size = len(data)
        tar.addfile(info, io.BytesIO(data))
    return buf.getvalue()


class UiLibsUpgradeWatchTest(unittest.TestCase):
    def test_locked_versions_reads_each_package(self) -> None:
        self.assertEqual(
            w.locked_versions(LOCK),
            {'cupertino_ui': '1.1.6', 'liquid_glass_widgets': '1.20.0', 'material_ui': '1.11.0'},
        )

    def test_locked_versions_missing_package_fails(self) -> None:
        with self.assertRaises(ValueError):
            w.locked_versions(LOCK.replace('  material_ui:', '  other_pkg:'))

    def test_newest_same_major_skips_prerelease_and_major_jump(self) -> None:
        pub = ['1.10.0', '1.11.0', '1.12.0', '1.14.0', '1.15.0-dev.1', '2.0.0']
        self.assertEqual(w.newest_same_major('1.11.0', pub), '1.14.0')
        self.assertIsNone(w.newest_same_major('1.14.0', pub))

    def test_changelog_since_keeps_only_new_sections(self) -> None:
        log = '# Changelog\n\n## 1.14.0\n- c\n\n## [1.12.0]\n- b\n\n## 1.11.0\n- a\n'
        got = w.changelog_since(log, '1.11.0', '1.14.0')
        self.assertIn('- c', got)
        self.assertIn('- b', got)
        self.assertNotIn('- a', got)

    def test_bump_constraint_rewrites_only_that_package(self) -> None:
        out = w.bump_constraint(PUBSPEC, 'liquid_glass_widgets', '1.30.0')
        self.assertIn('liquid_glass_widgets: ^1.30.0 # 注释保留', out)
        self.assertIn('material_ui: ^1.11.0', out)
        with self.assertRaises(ValueError):
            w.bump_constraint(PUBSPEC, 'absent_pkg', '1.0.0')

    @unittest.skipUnless(shutil.which("bash"), "requires Bash like the hosted runner")
    def test_workflow_preserves_manual_commits(self) -> None:
        workflow = Path(__file__).resolve().parents[1] / ".github/workflows/ui-libs-upgrade-watch.yml"
        script = textwrap.dedent(workflow.read_text(encoding="utf-8").rsplit("run: |", 1)[1])
        # Exercise the actual workflow script with offline substitutes for GitHub and Git.
        def run(version: str, number: str = "", head: str = "") -> list[str]:
            stub = r"""
                REPO=owner/repo BASE=develop GH_TOKEN=dummy RUNNER_TEMP=/tmp
                UPDATES="$1" NUMBER="$2" HEAD_SHA="$3"
                gh() {
                    case "$2" in
                        list) echo "$NUMBER" ;;
                        create) echo "create $branch" ;;
                        *) exit 1 ;;
                    esac
                }
                git() {
                    case "$1" in
                        ls-remote) echo "$HEAD_SHA" ;;
                        config|add|commit) ;;
                        push) echo "push $2 $3" ;;
                        *) exit 1 ;;
                    esac
                }
            """
            result = subprocess.run(
                ["bash", "-c", stub + script, "_", version, number, head],
                capture_output=True, check=True, encoding="utf-8",
            )
            return result.stdout.splitlines()

        push, create = run("material_ui 1.14.0")
        branch = create.removeprefix("create ")
        self.assertTrue(branch.startswith("deps/ui-libs-upgrade-"))
        self.assertEqual(push, f"push https://x-access-token:dummy@github.com/owner/repo.git HEAD:refs/heads/{branch}")
        self.assertNotEqual(create, run("material_ui 1.15.0")[1])
        self.assertEqual([create], run("material_ui 1.14.0", head="manual"))
        self.assertEqual(["PR #42 已跟进这组版本。"], run("material_ui 1.14.0", number="42"))

    def test_find_updates_and_body(self) -> None:
        pub = {
            'material_ui': (['1.11.0', '1.14.0'], '## 1.14.0\n- new shapes\n## 1.11.0\n- old\n'),
            'cupertino_ui': (['1.1.6'], ''),
            'liquid_glass_widgets': (['1.20.0', '1.30.0'], '## 1.30.0\n- glass\n'),
        }

        def fake_get(url: str) -> bytes:
            if url.startswith(w.PUB_API):
                name = url[len(w.PUB_API):]
                return json.dumps(
                    {'versions': [{'version': v, 'archive_url': f'arc://{name}'} for v in pub[name][0]]}
                ).encode()
            return _archive(pub[url[len('arc://'):]][1])

        updates = w.find_updates(w.locked_versions(LOCK), get=fake_get)
        self.assertEqual([(u.package, u.latest) for u in updates],
                         [('material_ui', '1.14.0'), ('liquid_glass_widgets', '1.30.0')])
        self.assertNotIn('- old', updates[0].changelog)
        body = w.render_body(updates)
        self.assertIn('material-ui-upgrade.md', body)
        self.assertIn('先测速再合', body)
        self.assertIn('不能原样合并', body)


if __name__ == '__main__':
    unittest.main()
