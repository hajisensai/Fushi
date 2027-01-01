"""Regression checks for the iOS SDK release floor (ITMS-90725)."""

from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import ios_sdk


class IosSdkTest(unittest.TestCase):
    def test_device_sdk_and_compiler_are_independent(self):
        for compiler, sdk in [("26.5", "27.0"), ("27.1", "26.5"), ("27.1", "")]:
            with self.subTest(compiler=compiler, sdk=sdk), patch(
                "subprocess.check_output", side_effect=[f"Xcode {compiler}\nBuild version XYZ", sdk]
            ), self.assertRaises(ValueError):
                ios_sdk.check_toolchain()
        with patch("subprocess.check_output", side_effect=["Xcode 27.1\nBuild version 27A9275", "27.1"]):
            ios_sdk.check_toolchain()

    def test_app_and_widget_must_both_use_device_sdk(self):
        app = "Payload/Runner.app/"
        good = {"DTSDKName": "iphoneos27.1", "DTXcode": "2710"}
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "test.ipa"

            def build(main, widget):
                with zipfile.ZipFile(path, "w") as ipa:
                    ipa.writestr(app + "Info.plist", plistlib.dumps(main, fmt=plistlib.FMT_BINARY))
                    ipa.writestr(app + "PlugIns/Widget.appex/Info.plist", plistlib.dumps(widget))

            build(good, good)
            ios_sdk.check_ipa(path)
            for bad in [{}, dict(good, DTSDKName="iphonesimulator27.1"),
                        dict(good, DTSDKName="iphoneos26.5"), dict(good, DTXcode="2650")]:
                for main, widget in [(bad, good), (good, bad)]:
                    build(main, widget)
                    with self.assertRaises(ValueError):
                        ios_sdk.check_ipa(path)

    def test_empty_archive_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "empty.ipa"
            with zipfile.ZipFile(path, "w"):
                pass
            with self.assertRaises(ValueError):
                ios_sdk.check_ipa(path)

    def test_workflows_check_before_delivery(self):
        workflows = Path(__file__).resolve().parents[1] / ".github/workflows"

        def job(filename, name):
            text = (workflows / filename).read_text(encoding="utf-8")
            return text.split(f"\n  {name}:\n", 1)[1].split("\n  #", 1)[0]

        build = job("_build-ios.yml", "ios")
        ffmpeg = job("ffmpeg-unified-mobile.yml", "ios")
        upload = job("release-desktop.yml", "testflight")
        for workflow in (build, ffmpeg, upload):
            self.assertIn(f"runs-on: xcode-{ios_sdk.MIN_MAJOR}", workflow)
        # The binary fetch must immediately follow checkout in every consumer.
        steps = build.split("\n      - ")[1:]
        self.assertIn("actions/checkout@", steps[0])
        self.assertIn("./.github/actions/fetch-vendored-binaries", steps[1])
        # Only channel resolution and taking an already built package may come before the
        # toolchain check: nothing is compiled until the check has passed.
        check = next(i for i, step in enumerate(steps) if "python3 ci/ios_sdk.py" in step)
        for step in steps[2:check]:
            self.assertRegex(step, r"resolve-desktop-channel|tool/release_promote\.py ios")
        self.assertLess(build.index("python3 ci/ios_sdk.py"), build.index("setup-fushi-flutter"))
        self.assertLess(ffmpeg.index("python3 ci/ios_sdk.py"), ffmpeg.index("build_ios.sh"))
        for packaging, delivery in [("zip -qry", "Upload iOS IPA artifact"),
                                    ("xcodebuild -exportArchive", "Upload signed TestFlight IPA artifact")]:
            self.assertIn("ci/ios_sdk.py", build[build.index(packaging):build.index(delivery)])


if __name__ == "__main__":
    unittest.main()
