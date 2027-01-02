"""The archive compiled once is signed bundle by bundle, and the export is held to it."""
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
from typing import Any, Dict, List, Sequence
import unittest

import ios_sign_archive as tool

TEAM = "TEAM123456"
GROUPS = "com.apple.security.application-groups"
MEMORY = "com.apple.developer.kernel.increased-memory-limit"


def profile(bundle_id: str, **grants: Any) -> bytes:
    return plistlib.dumps({
        "Name": bundle_id, "ApplicationIdentifierPrefix": [TEAM], "TeamIdentifier": [TEAM],
        "Entitlements": {"application-identifier": f"{TEAM}.{bundle_id}", "com.apple.developer.team-identifier": TEAM,
                         "get-task-allow": False, "beta-reports-active": True, **grants},
    })


class Tools:
    """codesign / security / ditto: remembers what was signed with what."""

    def __init__(self) -> None:
        self.order: List[str] = []
        self.signed: Dict[str, Any] = {}
        self.exported: Dict[str, Any] = {}

    def __call__(self, command: Sequence[str]) -> bytes:
        target = Path(command[-1])
        if command[0] == "security":
            return Path(command[-1]).read_bytes()
        if "--sign" in command:
            self.order.append(target.name)
            self.signed[target.name] = (plistlib.loads(Path(command[command.index("--entitlements") + 1]).read_bytes())
                                        if "--entitlements" in command else None)
        elif command[0] == "ditto":
            shutil.copytree(command[-2], target, dirs_exist_ok=True)
        elif "-d" in command:
            return plistlib.dumps(self.exported[target.name])
        return b""


class SignArchiveTest(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.archive = self.root / "Runner.xcarchive"
        self.app = self.archive / "Products/Applications/Runner.app"
        self.appex = self.app / "PlugIns/FushiWidgets.appex"
        self.bundle(self.app, "app.x")
        self.bundle(self.appex, "app.x.widgets")
        self.bundle(self.app / "Frameworks/App.framework", "io.flutter.app")
        self.bundle(self.app / "Frameworks/Outer.framework/Frameworks/Inner.framework", "inner")
        self.bundle(self.app / "Frameworks/Outer.framework", "outer")
        (self.app / "Frameworks/libswift.dylib").write_bytes(b"x")
        resources = self.app / "Texts.bundle"
        resources.mkdir()
        (resources / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "texts"}))
        (self.archive / "dSYMs/FushiWidgets.appex.dSYM").mkdir(parents=True)
        (self.archive / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": {"CFBundleVersion": "7"}}))
        self.tools = Tools()

    @staticmethod
    def bundle(path: Path, bundle_id: str) -> None:
        path.mkdir(parents=True, exist_ok=True)
        (path / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": bundle_id, "CFBundleExecutable": path.stem,
            "CFBundleShortVersionString": "3.5.0", "CFBundleVersion": "42336"}))

    def signer(self, name: str, grants: bytes, wanted: Dict[str, Any]) -> tool.Signer:
        paths = self.root / f"{name}.mobileprovision", self.root / f"{name}.entitlements"
        paths[0].write_bytes(grants)
        paths[1].write_bytes(plistlib.dumps(wanted))
        return paths

    def sign(self, app: tool.Signer, extensions: Dict[str, tool.Signer]) -> Dict[str, Any]:
        return tool.sign(self.archive, "ID", "chain", TEAM, app, extensions, self.tools)

    def both(self) -> Dict[str, Any]:
        group = {GROUPS: ["group.x"]}
        return self.sign(self.signer("app", profile("app.x", **group, **{MEMORY: True}), {**group, MEMORY: True}),
                         {"app.x.widgets": self.signer("widgets", profile("app.x.widgets", **group), group)})

    def test_inside_out_with_each_bundles_own_entitlements(self) -> None:
        bundles = self.both()
        order = self.tools.order
        self.assertEqual(order[-1], "Runner.app")
        self.assertLess(order.index("Inner.framework"), order.index("Outer.framework"))
        self.assertEqual(sorted(order), sorted(["App.framework", "Inner.framework", "Outer.framework", "libswift.dylib",
                                                "FushiWidgets.appex", "Runner.app"]))
        signed = self.tools.signed
        self.assertIsNone(signed["App.framework"])
        self.assertEqual(signed["Runner.app"][MEMORY], True)
        self.assertEqual(signed["Runner.app"]["application-identifier"], f"{TEAM}.app.x")
        self.assertNotIn(MEMORY, signed["FushiWidgets.appex"])
        self.assertEqual(signed["FushiWidgets.appex"]["application-identifier"], f"{TEAM}.app.x.widgets")
        for bundle in (self.app, self.appex):
            self.assertTrue((bundle / "embedded.mobileprovision").is_file())
        self.assertEqual(set(bundles), {"Payload/Runner.app", "Payload/Runner.app/PlugIns/FushiWidgets.appex"})
        info = plistlib.loads((self.archive / "Info.plist").read_bytes())["ApplicationProperties"]
        self.assertEqual(info, {"CFBundleVersion": "7", "SigningIdentity": "ID", "Team": TEAM})

    def test_an_extension_without_a_profile_leaves_the_archive(self) -> None:
        bundles = self.sign(self.signer("app", profile("app.x"), {}), {})
        self.assertFalse(self.appex.exists())
        self.assertFalse((self.archive / "dSYMs/FushiWidgets.appex.dSYM").exists())
        self.assertEqual(set(bundles), {"Payload/Runner.app"})

    def test_refuses_what_the_profile_does_not_cover(self) -> None:
        cases = {
            "does not grant": (profile("app.x"), {MEMORY: True}),
            "build variable": (profile("app.x", **{GROUPS: ["group.x"]}), {GROUPS: ["$(FUSHI_APP_GROUP)"]}),
            "the profile is for": (profile("app.y"), {}),
        }
        for why, (grants, wanted) in cases.items():
            with self.subTest(why), self.assertRaisesRegex(tool.SignError, why):
                self.sign(self.signer("app", grants, wanted), {})
        self.assertNotIn("Runner.app", self.tools.signed)
        other = plistlib.loads(profile("app.x"))
        other["TeamIdentifier"] = ["OTHER"]
        with self.assertRaisesRegex(tool.SignError, "another team"):
            self.sign(self.signer("app", plistlib.dumps(other), {}), {})

    def test_refuses_a_profile_of_an_extension_that_is_not_there(self) -> None:
        shutil.rmtree(self.appex)
        with self.assertRaisesRegex(tool.SignError, "no extension app.x.widgets"):
            self.both()

    def test_granted(self) -> None:
        self.assertTrue(tool.granted(["group.a"], ["group.a", "group.b"]))
        self.assertTrue(tool.granted(["T.app.x"], ["T.*"]))
        self.assertFalse(tool.granted(["group.a", "group.c"], ["group.a"]))
        self.assertFalse(tool.granted(True, 1))
        self.assertFalse(tool.granted("production", "development"))

    def export(self, bundles: Dict[str, Any]) -> Path:
        ipa = self.root / "Fushi.ipa"
        (ipa / "Payload").mkdir(parents=True)
        shutil.copytree(self.app, ipa / "Payload/Runner.app")
        self.tools.exported = {Path(p).name: dict(b["entitlements"]) for p, b in bundles.items()}
        return ipa

    def test_the_export_must_carry_the_same(self) -> None:
        bundles = json.loads(json.dumps(self.both()))
        ipa = self.export(bundles)
        self.tools.exported["Runner.app"]["added-by-xcode"] = True
        tool.check_ipa(ipa, bundles, self.tools)
        # The export signed anew without reading ours: what an unsigned archive ends in.
        lost = self.tools.exported["Runner.app"].pop(MEMORY)
        with self.assertRaisesRegex(tool.SignError, "lacks"):
            tool.check_ipa(ipa, bundles, self.tools)
        self.tools.exported["Runner.app"][MEMORY] = lost
        info = ipa / "Payload/Runner.app/Info.plist"
        changed = plistlib.loads(info.read_bytes())
        changed["CFBundleVersion"] = "1"
        kept = info.read_bytes()
        info.write_bytes(plistlib.dumps(changed))
        with self.assertRaisesRegex(tool.SignError, "archived as"):
            tool.check_ipa(ipa, bundles, self.tools)
        info.write_bytes(kept)
        shutil.rmtree(ipa / "Payload/Runner.app/PlugIns")
        with self.assertRaisesRegex(tool.SignError, "was signed for"):
            tool.check_ipa(ipa, bundles, self.tools)

    @unittest.skipUnless(sys.platform == "darwin", "codesign is macOS only")
    def test_real_codesign_carries_the_entitlements(self) -> None:
        """Ad hoc (`-`): no certificate needed, the signature format is the real one."""
        shutil.rmtree(self.app)
        source = self.root / "main.c"
        source.write_text("int main(void) { return 0; }\n", encoding="utf-8")
        for bundle, bundle_id in ((self.app, "app.x"), (self.appex, "app.x.widgets"),
                                  (self.app / "Frameworks/App.framework", "io.flutter.app")):
            self.bundle(bundle, bundle_id)
            kind = ["-dynamiclib"] if bundle.suffix == ".framework" else []
            subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios16.0", *kind,
                            "-o", str(bundle / bundle.stem), str(source)], check=True)

        def real(command: Sequence[str]) -> bytes:
            if command[0] == "security":  # the test profiles are bare plists, not CMS envelopes
                return Path(command[-1]).read_bytes()
            kept = [a for i, a in enumerate(command) if "--keychain" not in (a, command[i - 1] if i else "")]
            return tool.run(["-" if a == "ID" else a for a in kept])

        self.tools = real  # type: ignore[assignment]
        bundles = self.both()
        ipa = self.root / "Fushi.ipa"
        payload = self.root / "ipa"
        shutil.copytree(self.app, payload / "Payload/Runner.app", symlinks=True)
        subprocess.run(["ditto", "-c", "-k", str(payload), str(ipa)], check=True)
        tool.check_ipa(ipa, bundles, real)


if __name__ == "__main__":
    unittest.main()
