#!/usr/bin/env python3
"""Unit tests for release_promote.py. Run: python3 tool/release_promote_test.py

No GitHub and no platform tools: the API and the downloads are faked, the packages made here.
"""
import contextlib
import copy
import hashlib
import io
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_promote as p
import release_relabel
from release_relabel_test import manifest, manifest_version

ROOT = Path(__file__).resolve().parents[1]
REPO, SHA = "o/r", "a" * 40
BASE = re.search(r"^version:\s*([0-9.]+)", (ROOT / "fushi/pubspec.yaml").read_text(encoding="utf-8"), re.M)[1]
SEQ = 34000
OLD = f"{BASE}-debug.{SEQ}"
LABEL = "flutter_assets/" + release_relabel.LABEL


def zipped(files):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        for name, data in files.items():
            z.writestr(name, data)
    return out.getvalue()


def apk(abi, code):
    return zipped({"AndroidManifest.xml": manifest(name=OLD, code=code), f"lib/{abi}/libapp.so": "x",
                   "assets/" + LABEL: "{}"})


class GitHub:
    """One green develop run per workflow, with the artifacts of [files]: name -> zip."""

    def __init__(self, workflows, files):
        self.files, self.runs, self.jobs, self.artifacts = files, {}, {}, {}
        self.downloads = []
        for n, (workflow, jobs, names) in enumerate(workflows, 1):
            self.runs[workflow] = [{"id": n, "event": "push", "head_branch": "develop", "head_sha": SHA,
                                    "path": f".github/workflows/{workflow}",
                                    "repository": {"full_name": REPO, "id": 1}, "head_repository": {"id": 1}}]
            self.jobs[n] = [{"name": j, "conclusion": "success"} for j in jobs]
            self.artifacts[n] = [{"id": 100 * n + k, "name": name, "expired": False,
                                  "workflow_run": {"id": n, "head_sha": SHA},
                                  "digest": "sha256:" + hashlib.sha256(files.get(name, b"")).hexdigest()}
                                 for k, name in enumerate(names)]

    def api(self, path):
        m = re.match(rf"repos/{REPO}/actions/workflows/([^/]+)/runs\?", path)
        if m:
            return {"workflow_runs": copy.deepcopy(self.runs.get(m[1], []))}
        m = re.match(rf"repos/{REPO}/actions/runs/(\d+)/(jobs|artifacts)\?", path)
        return {m[2]: copy.deepcopy(getattr(self, m[2])[int(m[1])])}

    def download(self, repo, artifact, target):
        self.downloads.append(artifact["name"])
        target.write_bytes(self.files[artifact["name"]])


def everything(files=None):
    return GitHub([
        ("release-desktop.yml", ["windows / windows", "macos / macos", "linux / linux", "ios / ios", "testflight"],
         ["desktop-artifacts-windows", "desktop-artifacts-macos", "desktop-artifacts-linux", "desktop-artifacts-ios",
          f"windows-dart-symbols-{SEQ}"]),
        ("release.yml", ["build (combined) / build"], [f"fushi-debug-apk-{SHA}", f"android-dart-symbols-{SEQ}"]),
    ], files or {})


class TrustTest(unittest.TestCase):
    def find(self, hub, platform="windows"):
        return [a["name"] for a in p.find_artifacts(hub.api, REPO, SHA, SEQ, p.SOURCES[platform])]

    def test_every_platform_has_a_source(self):
        for platform in p.PROMOTE:
            self.assertTrue(self.find(everything(), platform), platform)

    def refused(self, change):
        hub = everything()
        change(hub)
        with self.assertRaises(p.NotPromotable):
            self.find(hub)

    def test_only_this_commit_pushed_to_develop_of_this_repository(self):
        for key, value in (("event", "pull_request"), ("event", "workflow_dispatch"), ("head_branch", "main"),
                           ("head_sha", "b" * 40), ("path", ".github/workflows/evil.yml"),
                           ("head_repository", {"id": 2}), ("repository", {"full_name": "fork/r", "id": 1})):
            with self.subTest(key=key, value=value):
                self.refused(lambda hub: hub.runs["release-desktop.yml"][0].update({key: value}))

    def test_only_a_green_job_and_a_live_artifact_with_a_digest(self):
        self.refused(lambda hub: hub.jobs[1][0].update(conclusion="failure"))
        for change in ({"expired": True}, {"digest": None}, {"workflow_run": {"id": 9, "head_sha": SHA}},
                       {"workflow_run": {"id": 1, "head_sha": "b" * 40}}):
            with self.subTest(change=change):
                self.refused(lambda hub: hub.artifacts[1][0].update(change))
        self.refused(lambda hub: hub.artifacts[1].append(dict(hub.artifacts[1][0], id=7)))

    def test_another_platforms_failure_does_not_matter(self):
        hub = everything()
        hub.jobs[1][1]["conclusion"] = "failure"
        self.assertEqual(self.find(hub), ["desktop-artifacts-windows", f"windows-dart-symbols-{SEQ}"])
        with self.assertRaises(p.NotPromotable):
            self.find(hub, "macos")

    def test_packages_without_their_symbols_are_not_taken(self):
        for platform, workflow in (("windows", 1), ("android", 2)):
            hub = everything()
            hub.artifacts[workflow].pop()
            with self.assertRaises(p.NotPromotable):
                self.find(hub, platform)

    def test_ios_needs_its_testflight_build(self):
        hub = everything()
        hub.jobs[1][4]["conclusion"] = "skipped"
        with self.assertRaises(p.NotPromotable):
            self.find(hub, "ios")

    def test_changed_bytes_and_paths_outside_are_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp, "a.zip")
            archive.write_bytes(zipped({"x": "1"}))
            with self.assertRaises(p.NotPromotable):
                p.unpack(archive, {"id": 1, "digest": "sha256:" + "0" * 64}, Path(tmp, "out"))
            for name in ("../x", "/x", "C:/x"):
                archive.write_bytes(zipped({name: "1"}))
                digest = "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()
                with self.assertRaises(p.NotPromotable):
                    p.unpack(archive, {"id": 1, "digest": digest}, Path(tmp, "out"))


class NamesTest(unittest.TestCase):
    def test_beta_and_formal_of_this_commit_only(self):
        self.assertEqual(p.released_as(BASE, SEQ), (OLD, BASE, SEQ))
        self.assertEqual(p.released_as(f"{BASE}-beta.{SEQ}", SEQ).new, f"{BASE}-beta.{SEQ}")
        for name in (f"{BASE}-beta.{SEQ + 1}", OLD, "99.0.0", f"{BASE}-rc.1", ""):
            with self.assertRaises(p.NotPromotable):
                p.released_as(name, SEQ)

    def test_version_codes_are_those_of_gradle_and_flutter(self):
        gradle = (ROOT / "fushi/android/app/build.gradle").read_text(encoding="utf-8")
        self.assertIn("def versionCodeBase = 1000000000", gradle)
        self.assertIn("versionCodeBase + (100 * project.android.defaultConfig.versionCode) + offset", gradle)
        chain = gradle[gradle.index('if (architecture == "armeabi") {\n'):]
        self.assertEqual(re.findall(r"offset = (\d+)", chain)[:3], ["1", "2", "3"])
        self.assertEqual(p.ARM64_OFFSET, 2)
        self.assertEqual(p.android_version_code(SEQ, 2), 1_003_400_002)


class ReadyTest(unittest.TestCase):
    def ready(self, tests, status="completed", sealed=False, change=lambda hub: None):
        hub = everything()
        hub.runs["release.yml"][0]["status"] = status
        hub.jobs[2].append({"name": "tests (3)", "conclusion": tests})
        change(hub)
        state = {"statuses": [{"context": "release-gate", "state": "success"}] if sealed else []}
        return p.ready(lambda path: state if "/commits/" in path else hub.api(path), REPO, SHA, SEQ)

    def test_gate_and_packages(self):
        self.assertEqual(self.ready("success", sealed=True), {"gate": "passed", "packages": ""})
        self.assertEqual(self.ready("failure")["gate"], "red")
        self.assertEqual(self.ready(None, "in_progress")["gate"], "open")
        self.assertEqual(self.ready("cancelled")["gate"], "open")
        said = self.ready("success", change=lambda hub: hub.artifacts[1].pop(1))
        self.assertIn("macos", said["packages"])

    def test_sequence_is_that_of_the_workflows(self):
        head = subprocess.run(["git", "rev-parse", "HEAD"], check=True, capture_output=True, text=True, cwd=ROOT)
        script = (ROOT / "tool/release_sequence.sh").read_text(encoding="utf-8")
        floor = int(re.search(r"^RELEASE_SEQUENCE_FLOOR=(\d+)$", script, re.M)[1])
        count = subprocess.run(["git", "rev-list", "--count", "HEAD"], check=True, capture_output=True, text=True, cwd=ROOT)
        self.assertEqual(p.sequence_of(head.stdout.strip()), int(count.stdout) + floor)


class PromoteTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.out = self.tmp / "out"
        self.addCleanup(mock.patch.stopall)
        # zipalign and aapt2 exist on the build machine only.
        mock.patch.object(p, "align_and_check", lambda apk, target, name, code: target.write_bytes(apk.read_bytes())).start()

    def promote(self, platform, version, files):
        hub = everything(files)
        with contextlib.redirect_stdout(io.StringIO()):
            p.promote(platform, version, SEQ, REPO, SHA, hub.api, hub.download, self.out, self.tmp)
        self.assertEqual([x for x in self.tmp.iterdir() if x.name.startswith("promote-")], [])

    def android(self, debug_abi="arm64-v8a"):
        return {
            f"fushi-debug-apk-{SHA}": zipped({f"fushi-{OLD}-aaaaaaa-debug.apk": apk(debug_abi, 1_003_400_000)}),
            f"android-dart-symbols-{SEQ}": zipped({"arm64-v8a/app.so": "symbols"}),
        }

    def test_android(self):
        folder = self.out / "fushi/build/app/outputs/flutter-apk"
        folder.mkdir(parents=True)
        (folder / "stale.apk").write_bytes(b"")
        self.promote("android", BASE, self.android())
        self.assertEqual([x.name for x in folder.iterdir()], ["app-arm64-v8a-release.apk"])
        with zipfile.ZipFile(folder / "app-arm64-v8a-release.apk") as z:
            self.assertEqual(manifest_version(z.read("AndroidManifest.xml")), (BASE, 1_003_400_002))
        self.assertEqual((self.out / "fushi/build/android-dart-symbols/arm64-v8a/app.so").read_text(), "symbols")

    def test_an_apk_of_another_abi_is_refused(self):
        with self.assertRaises(p.NotPromotable):
            self.promote("android", BASE, self.android("x86_64"))

    def test_windows_gets_back_the_tree_without_what_the_installation_wrote(self):
        commands = []

        def run(command, **_):
            commands.append(command)
            if command[0] == "reg":
                return
            self.assertTrue(Path(command[0]).is_file())
            self.assertIn("/FUSHINORELAUNCH", command)
            tree = Path(next(a for a in command if a.startswith("/DIR="))[5:])
            (tree / "data" / LABEL).parent.mkdir(parents=True)
            (tree / "data" / LABEL).write_text("{}")
            for name in ("fushi.exe", "a.dll", "unins000.exe", "unins000.dat", "data_root.bootstrap"):
                (tree / name).write_bytes(b"x")

        mock.patch.object(p.subprocess, "run", run).start()
        mock.patch.object(p.relabel, "relabel_exe", lambda data, old, new: f"{old} {new}".encode()).start()
        self.promote("windows", BASE, {
            "desktop-artifacts-windows": zipped({f"fushi-{OLD}-windows-setup.exe": "setup"}),
            f"windows-dart-symbols-{SEQ}": zipped({"app.so": "symbols"})})
        tree = self.out / "fushi/build/windows/x64/runner/Release"
        self.assertEqual(sorted(x.name for x in tree.iterdir()), ["a.dll", "data", "fushi.exe"])
        self.assertEqual((tree / "fushi.exe").read_text(), f"{OLD}+{SEQ} {BASE}+{SEQ}")
        self.assertEqual((self.out / "fushi/build/windows-dart-symbols/app.so").read_text(), "symbols")
        self.assertTrue(commands[-1][2].endswith("\\Uninstall\\{8F2C1A3E-7B4D-4E9A-9C21-0A1B2C3D4E5F}}_is1"))

    def test_macos_renames_the_app_and_its_extensions(self):
        apple = release_relabel.apple_name(OLD)

        def run(command, **_):
            self.assertEqual(command[0], "ditto")
            app = Path(command[-1]) / "fushi.app/Contents"
            for contents in (app, app / "PlugIns/FushiWidgets.appex/Contents"):
                contents.mkdir(parents=True)
                (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": apple}))
            (app / "CodeResources").write_text("ticket")
            (app / LABEL).parent.mkdir(parents=True)
            (app / LABEL).write_text("{}")

        mock.patch.object(p.subprocess, "run", run).start()
        self.promote("macos", BASE, {"desktop-artifacts-macos": zipped({f"fushi-{OLD}-macos-arm64.zip": "zip"})})
        app = self.out / "fushi/build/macos/Build/Products/Release/fushi.app/Contents"
        for contents in (app, app / "PlugIns/FushiWidgets.appex/Contents"):
            info = plistlib.loads((contents / "Info.plist").read_bytes())
            self.assertEqual(info["CFBundleShortVersionString"], BASE)
        self.assertFalse((app / "CodeResources").exists())

    def test_ios(self):
        version = f"{BASE}-beta.{SEQ}"
        ipa = zipped({"Payload/Runner.app/Frameworks/App.framework/" + LABEL: "{}"})
        self.promote("ios", version, {"desktop-artifacts-ios": zipped({f"fushi-{OLD}-ios.ipa": ipa})})
        self.assertEqual([x.name for x in (self.out / "fushi/build/release-artifacts").iterdir()],
                         [f"fushi-{version}-ios.ipa"])

    def test_main_turns_every_trouble_into_a_compile(self):
        environment = {"GITHUB_REPOSITORY": REPO, "GITHUB_SHA": SHA, "RUNNER_TEMP": str(self.tmp),
                       "GITHUB_OUTPUT": str(self.tmp / "output")}
        for trouble in (OSError("down"), KeyError("workflow_runs"), RuntimeError("encrypted"), NotImplementedError("zip"), p.NotPromotable("no")):
            (self.tmp / "output").write_text("")
            with mock.patch.dict(os.environ, environment), \
                    mock.patch.object(sys, "argv", ["x", "ios", "--version", BASE, "--sequence", str(SEQ)]), \
                    mock.patch.object(p.release_gate, "gh_api", side_effect=trouble), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(p.main(), 0)
            self.assertEqual((self.tmp / "output").read_text(), "hit=false\n")


if __name__ == "__main__":
    unittest.main()
