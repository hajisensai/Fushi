#!/usr/bin/env python3
"""Tests for tool/native_crates.py (the native registry reader and the one source-key implementation).

  python tool/native_crates_test.py        (stdlib unittest; no third-party packages)

What is pinned:
  * the real native/crates.json passes `check`: the registry matches the tree, every crate's build
    scripts honour the registry fields consumers act on, and the hand-written wiring equals its
    baseline (native/crates_wiring_baseline.json; it only shrinks);
  * the registry rejects what no consumer could interpret (unknown keys, an "optional" member of an
    aggregate library);
  * `test_features` / `id_audit` are generic: `build-env` derives the variable names from the crate
    name and `check` fails a crate whose build scripts read another name;
  * the hand-written wiring ratchet flags growth and refuses to record it;
  * the source key has ONE implementation, `native_crates.py key` (fushi/tool/dist_test/worker_*.sh and
    tool/native_libs.ps1 call it, names.sh calls `tree-key` over `paths`). The entry points are checked
    to reach that implementation with the same inputs -- this is a wiring check, not two
    implementations compared;
  * the key changes when an external source changes (BUG-4988), and does not change for a Markdown edit;
  * uncommitted input changes make `key --require-clean` refuse (exit 3, no output).
"""

from __future__ import annotations

import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, Dict, List

ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tool" / "native_crates.py"

_spec = importlib.util.spec_from_file_location("native_crates", TOOL)
assert _spec is not None and _spec.loader is not None
native_crates = importlib.util.module_from_spec(_spec)
sys.modules["native_crates"] = native_crates
_spec.loader.exec_module(native_crates)


def run(args: List[str], cwd: Path, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(args, cwd=str(cwd), stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=check)


class RealRegistryTest(unittest.TestCase):
    def test_registry_matches_tree(self) -> None:
        proc = run([sys.executable, str(TOOL), "check"], ROOT, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr.decode("utf-8", "replace"))

    def test_lists_are_not_empty(self) -> None:
        for flag in ("--host-test", "--android-local", "--ios-umbrella", "--server"):
            out = run([sys.executable, str(TOOL), "list", flag], ROOT).stdout.decode().split()
            self.assertTrue(out, flag)

    def test_local_tooling_prepares_everything_a_build_requires(self) -> None:
        # bootstrap / native_libs.ps1 / the dist worker prepare `list --host-local <platform>` and
        # `list --android-local`. Whatever the platform build refuses to do without (required: always)
        # must be in there, or a fresh checkout cannot build even a Debug app.
        crates = native_crates.load(ROOT)
        host_test = run([sys.executable, str(TOOL), "list", "--host-test"], ROOT).stdout.decode().split()
        for platform in native_crates.HOST_PLATFORMS:
            listed = run([sys.executable, str(TOOL), "list", "--host-local", platform], ROOT).stdout.decode().split()
            self.assertLessEqual(set(host_test), set(listed), platform)
            for c in crates:
                entry = c.platforms.get(platform)
                if c.language == "rust" and entry and entry.required == "always" and entry.bundled_by == "app":
                    self.assertIn(c.name, listed, f"{c.name} is required on {platform} but not prepared locally")
        android = run([sys.executable, str(TOOL), "list", "--android-local"], ROOT).stdout.decode().split()
        for c in crates:
            entry = c.platforms.get("android")
            if c.language == "rust" and entry and entry.required == "always":
                self.assertIn(c.name, android)

    def test_rust_crates_with_a_dart_binding_are_hard_dependencies(self) -> None:
        # Scale sentinel for the load-time rule (RegistryRulesTest): it has something to bite on.
        bound = [c for c in native_crates.load(ROOT) if c.language == "rust" and c.dart_package]
        self.assertGreaterEqual(len(bound), 7)
        for c in bound:
            for platform, entry in c.platforms.items():
                self.assertEqual(entry.required, "always", f"{c.name}.{platform}")

    def test_wiring_scan_is_not_empty(self) -> None:
        scan = native_crates.scan_wiring(ROOT, native_crates.load(ROOT))
        self.assertGreaterEqual(len(scan["per_crate_files"]), 40)
        self.assertIn(".github/workflows/build-multiplatform.yml", scan["multi_crate_files"])
        self.assertIn(".github/workflows/release-desktop.yml", scan["verify_abi_calls"])
        # The registry-driven consumers name no library at all.
        for derived in ("tool/bootstrap.sh", "tool/native_libs.ps1", "native/fushi_native_libs.cmake"):
            self.assertNotIn(derived, scan["multi_crate_files"])


class FixtureTest(unittest.TestCase):
    """A throwaway git repo with the real tool files and a two-crate registry."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="native-crates-test-"))
        repo = self.tmp
        (repo / "tool").mkdir()
        for name in ("native_crates.py", "native_libs.ps1", "python3.ps1"):
            shutil.copy2(ROOT / "tool" / name, repo / "tool" / name)
        self.registry: Dict[str, Any] = {
            "schema": 1,
            "crates": [
                {
                    "name": "fushi_a",
                    "language": "rust",
                    "host_test_lib": True,
                    "build": {"windows": "b.ps1", "linux": "b.sh", "macos": "b.sh"},
                    "platforms": {},
                },
                {
                    "name": "fushi_b",
                    "language": "rust",
                    "host_test_lib": True,
                    "test_features": "raw_sql",
                    "id_audit": True,
                    "external_sources": ["native/fushi_a/src/shared.rs"],
                    "build": {"windows": "b.ps1", "linux": "b.sh", "macos": "b.sh"},
                    "platforms": {},
                },
            ],
        }
        (repo / "native").mkdir()
        self.write_registry()
        for crate in ("fushi_a", "fushi_b"):
            src = repo / "native" / crate / "src"
            src.mkdir(parents=True)
            (src / "lib.rs").write_text(f"// {crate}\n", encoding="utf-8")
            (repo / "native" / crate / "README.md").write_text("readme\n", encoding="utf-8")
        (repo / "native" / "fushi_a" / "src" / "shared.rs").write_text("pub fn f() {}\n", encoding="utf-8")
        self.git("init", "-q")
        self.git("config", "user.email", "t@example.invalid")
        self.git("config", "user.name", "t")
        self.git("config", "core.autocrlf", "false")
        self.commit("init")

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def write_registry(self) -> None:
        (self.tmp / "native" / "crates.json").write_text(json.dumps(self.registry), encoding="utf-8")

    def write(self, rel: str, text: str) -> None:
        path = self.tmp / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def git(self, *args: str) -> str:
        return run(["git", *args], self.tmp).stdout.decode()

    def commit(self, message: str) -> None:
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)

    def tool(self, *args: str, check: bool = True) -> subprocess.CompletedProcess:
        return run([sys.executable, str(self.tmp / "tool" / "native_crates.py"), *args], self.tmp, check=check)

    def key(self, crate: str, *flags: str) -> str:
        return self.tool("key", crate, *flags).stdout.decode().strip()


class SourceKeyTest(FixtureTest):
    def test_key_is_tree_key_over_registry_paths(self) -> None:
        for crate in ("fushi_a", "fushi_b"):
            key = self.key(crate)
            self.assertRegex(key, r"^[0-9a-f]{64}$")
            paths = self.tool("paths", crate).stdout.decode().split()
            self.assertEqual(self.tool("tree-key", *paths).stdout.decode().strip(), key, crate)
        self.assertEqual(self.key("fushi_b", "--features"), self.key("fushi_b") + "+raw_sql")

    def test_native_libs_ps1_prints_the_same_keys(self) -> None:
        # Its own test, so a host without PowerShell shows up as a skip of exactly this wiring check.
        powershell = shutil.which("powershell") or shutil.which("pwsh")
        if powershell is None:
            self.skipTest("no PowerShell: tool/native_libs.ps1 -PrintKeys not exercised on this host")
        script = str(self.tmp / "tool" / "native_libs.ps1")
        out = run([powershell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, "-PrintKeys"], self.tmp).stdout.decode()
        printed = dict(line.split(" ", 1) for line in out.splitlines() if line.strip())
        self.assertEqual(printed, {"fushi_a": self.key("fushi_a"), "fushi_b": self.key("fushi_b")})

    def test_external_source_changes_key(self) -> None:
        before_a, before_b = self.key("fushi_a"), self.key("fushi_b")
        self.write("native/fushi_a/src/shared.rs", "pub fn g() {}\n")
        self.commit("shared")
        self.assertNotEqual(self.key("fushi_b"), before_b, "BUG-4988: external source edit must change the key")
        self.assertNotEqual(self.key("fushi_a"), before_a)

    def test_markdown_does_not_change_key(self) -> None:
        before = self.key("fushi_a")
        self.write("native/fushi_a/README.md", "changed\n")
        self.commit("readme")
        self.assertEqual(self.key("fushi_a"), before)

    def test_dirty_input_refuses(self) -> None:
        self.write("native/fushi_a/src/shared.rs", "dirty\n")
        for crate in ("fushi_a", "fushi_b"):
            proc = self.tool("key", crate, "--require-clean", check=False)
            self.assertEqual(proc.returncode, 3, crate)
            self.assertEqual(proc.stdout, b"", crate)

    def test_missing_input_fails(self) -> None:
        self.registry["crates"][1]["external_sources"] = ["native/fushi_a/src/gone.rs"]
        self.write_registry()
        proc = self.tool("key", "fushi_b", check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn(b"gone.rs", proc.stderr)


class RegistryRulesTest(FixtureTest):
    def assert_rejected(self, needle: str) -> None:
        self.write_registry()
        proc = self.tool("list", check=False)
        self.assertEqual(proc.returncode, 1)
        self.assertIn(needle.encode(), proc.stderr)

    def test_unknown_crate_key_is_rejected(self) -> None:
        self.registry["crates"][0]["test_feature"] = "raw_sql"  # typo of test_features
        self.assert_rejected("unknown key(s) ['test_feature']")

    def test_unknown_platform_key_is_rejected(self) -> None:
        self.registry["crates"][0]["platforms"] = {"linux": {"artifact": "liba.so", "required": "always", "bundle_by": "app"}}
        self.assert_rejected("unknown key(s) ['bundle_by']")

    def test_aggregate_member_is_always_linked(self) -> None:
        self.registry["crates"][0]["platforms"] = {
            "ios": {"via": "fushi_b", "required": "optional", "fallback": "not a real degradation path"}
        }
        self.assert_rejected('required must be "always"')

    def test_rust_crate_with_dart_binding_cannot_be_optional(self) -> None:
        self.write("packages/fushi_a/pubspec.yaml", "name: fushi_a\n")
        self.registry["crates"][0]["dart_package"] = "packages/fushi_a"
        for mode in ({"required": "optional", "fallback": "feature hidden"}, {"required": "release"}):
            self.registry["crates"][0]["platforms"] = {"linux": {"artifact": "libfushi_a.so", "bundled_by": "app", **mode}}
            self.assert_rejected("is a hard dependency")
        # Without a Dart binding package (an installer-only helper, a C++ module) the modes stay available.
        del self.registry["crates"][0]["dart_package"]
        self.write_registry()
        self.assertEqual(self.tool("list", "--platform", "linux", "--required", "release").stdout.decode().split(), ["fushi_a"])

    def test_host_local_follows_required(self) -> None:
        # Not a test library, but the Linux app build cannot do without it: prepared on Linux only.
        self.registry["crates"].append(
            {
                "name": "fushi_c",
                "language": "rust",
                "build": {"linux": "b.sh", "macos": "b.sh"},
                "platforms": {
                    "linux": {"artifact": "libfushi_c.so", "required": "always", "bundled_by": "app"},
                    "macos": {"artifact": "libfushi_c.dylib", "required": "optional", "bundled_by": "app", "fallback": "hidden"},
                    "android": {"artifact": "libfushi_c.so", "required": "always", "bundled_by": "gradle"},
                },
            }
        )
        self.write_registry()

        def listed(*flags: str) -> list:
            return self.tool("list", *flags).stdout.decode().split()

        self.assertEqual(listed("--host-local", "linux"), ["fushi_a", "fushi_b", "fushi_c"])
        self.assertEqual(listed("--host-local", "macos"), ["fushi_a", "fushi_b"])
        self.assertEqual(listed("--host-local", "windows"), ["fushi_a", "fushi_b"])
        self.assertEqual(listed("--android-local"), ["fushi_c"])
        self.assertEqual(self.tool("list", "--host-local", "android", check=False).returncode, 1)

    def test_android_local_is_what_gradle_checks(self) -> None:
        # gradle checks `always` in every variant and `release` in release variants; both are prepared.
        for required in ("always", "release", "optional"):
            self.registry["crates"][0]["build"]["android"] = "b.sh"
            entry = {"artifact": "libfushi_a.so", "required": required, "bundled_by": "gradle"}
            if required == "optional":
                entry["fallback"] = "hidden"
            self.registry["crates"][0]["platforms"] = {"android": entry}
            self.write_registry()
            listed = self.tool("list", "--android-local").stdout.decode().split()
            self.assertEqual(listed, [] if required == "optional" else ["fushi_a"], required)

    def test_android_required_non_rust_library_must_be_built_by_the_gradle_build(self) -> None:
        # A C module may be required on Android only when the gradle build compiles it from source:
        # nothing prepares a prebuilt non-Rust .so, so that combination is refused; and the named
        # owner has to be a real build file that references the module's directory.
        self.registry["crates"].append(
            {
                "name": "fushi_c",
                "language": "c",
                "build": {},
                "platforms": {"android": {"artifact": "libfushi_c.so", "required": "always", "bundled_by": ""}},
            }
        )
        entry = self.registry["crates"][-1]["platforms"]["android"]
        self.write("native/fushi_c/src/fushi_c.c", "int fushi_c(void) { return 0; }\n")

        def problems() -> str:
            self.write_registry()
            proc = self.tool("check", check=False)
            return (proc.stdout + proc.stderr).decode("utf-8", "replace")

        entry["bundled_by"] = "fushi/android/app/build.gradle"
        self.assertIn("fushi_c.platforms.android: required=always for a prebuilt non-Rust library", problems())
        entry["bundled_by"] = "native/other/CMakeLists.txt (externalNativeBuild)"
        self.assertIn("must be an existing build file that references native/fushi_c", problems())
        self.write("native/other/CMakeLists.txt", "add_subdirectory(../fushi_a)\n")
        self.assertIn("must be an existing build file that references native/fushi_c", problems())
        self.write("native/other/CMakeLists.txt", 'add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../fushi_c")\n')
        self.assertNotIn("fushi_c.platforms.android", problems())
        # Built by gradle itself: not something the local tooling / CI action prepares.
        self.assertNotIn("fushi_c", self.tool("list", "--android-local").stdout.decode().split())

    def test_host_test_libs_and_env(self) -> None:
        for crate in self.registry["crates"]:
            name = crate["name"]
            crate["platforms"] = {
                "linux": {"artifact": f"lib{name}.so", "required": "always", "bundled_by": "app"},
                "windows": {"artifact": f"{name}.dll", "required": "always", "bundled_by": "app"},
            }
        self.registry["crates"][0]["server"] = True
        self.write_registry()

        def rows(*args: str) -> List[List[str]]:
            return [line.split("\t") for line in self.tool("host-test-libs", *args).stdout.decode().splitlines()]

        self.assertEqual(
            rows("linux"),
            [
                ["fushi_a", "b.sh", "native/fushi_a/prebuilt/linux-x64/libfushi_a.so", "native/fushi_a/prebuilt/linux-x64/libfushi_a.so"],
                [
                    "fushi_b",
                    "b.sh",
                    "native/fushi_b/prebuilt/linux-x64/libfushi_b.so",
                    "native/fushi_b/prebuilt/linux-x64/id_audit/libfushi_b.so",
                ],
            ],
        )
        self.assertEqual([r[0] for r in rows("linux", "--server")], ["fushi_a"])
        self.assertEqual(rows("windows")[1][1:], [
            "b.ps1",
            "native/fushi_b/prebuilt/windows-x64/fushi_b.dll",
            "native/fushi_b/prebuilt/windows-x64/id_audit/fushi_b.dll",
        ])
        # No macOS artifact registered, no Android host: an error, not an empty list.
        self.assertEqual(self.tool("host-test-libs", "macos", check=False).returncode, 1)
        self.assertEqual(self.tool("host-test-libs", "android", check=False).returncode, 1)

        # host-test-env refuses to point a test at a library that is not there.
        missing = self.tool("host-test-env", "linux", "--root", str(self.tmp), check=False)
        self.assertEqual(missing.returncode, 1)
        self.assertEqual(missing.stdout.decode(), "")
        self.write("native/fushi_a/prebuilt/linux-x64/libfushi_a.so", "a")
        self.write("native/fushi_b/prebuilt/linux-x64/libfushi_b.so", "plain")
        # The plain library alone is not enough for an id_audit crate: tests load the audited one.
        self.assertEqual(self.tool("host-test-env", "linux", "--root", str(self.tmp), check=False).returncode, 1)
        self.write("native/fushi_b/prebuilt/linux-x64/id_audit/libfushi_b.so", "audited")
        env = self.tool("host-test-env", "linux", "--root", str(self.tmp)).stdout.decode().splitlines()
        self.assertEqual(
            env,
            [
                f"FUSHI_A_LIB={self.tmp / 'native/fushi_a/prebuilt/linux-x64/libfushi_a.so'}",
                f"FUSHI_B_LIB={self.tmp / 'native/fushi_b/prebuilt/linux-x64/id_audit/libfushi_b.so'}",
                "FUSHI_B_ID_AUDIT=1",
            ],
        )
        self.assertEqual(
            self.tool("host-test-env", "linux", "--server", "--root", str(self.tmp)).stdout.decode().splitlines(),
            [f"FUSHI_A_LIB={self.tmp / 'native/fushi_a/prebuilt/linux-x64/libfushi_a.so'}"],
        )

    def test_build_env_names_come_from_the_crate(self) -> None:
        def env(*args: str) -> List[str]:
            return self.tool("build-env", *args).stdout.decode().split()

        self.assertEqual(env("fushi_a", "--with-id-audit-variant"), [])
        self.assertEqual(env("fushi_b"), ["FUSHI_B_FEATURES=raw_sql"])
        self.assertEqual(env("fushi_b", "--with-id-audit-variant"), ["FUSHI_B_FEATURES=raw_sql", "FUSHI_B_ID_AUDIT_VARIANT=1"])
        # A release build sets the variable to empty instead of leaving an inherited value in place.
        self.assertEqual(env("fushi_b", "--release"), ["FUSHI_B_FEATURES="])

    def test_fields_the_build_scripts_do_not_honour_fail_check(self) -> None:
        # The scripts read some other crate's variable names: the fields would be silently ignored while
        # `key --features` already stamps the library as carrying the feature.
        self.write("native/fushi_b/Cargo.toml", '[package]\nname = "fushi_b"\n\n[features]\nraw_sql = []\nid_audit = []\n')
        self.write("native/fushi_b/b.sh", 'cargo build --features "$FUSHI_FSRS_FEATURES" # FUSHI_FSRS_ID_AUDIT_VARIANT\n')
        self.write("native/fushi_b/b.ps1", "param()\ncargo build --features $env:FUSHI_FSRS_FEATURES\n")
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_b")
        problems = "\n".join(native_crates._check_build_contract(self.tmp, crate))
        self.assertIn("b.sh does not read FUSHI_B_FEATURES", problems)
        self.assertIn("b.ps1 does not read FUSHI_B_FEATURES", problems)
        self.assertIn("b.sh does not handle FUSHI_B_ID_AUDIT_VARIANT", problems)
        self.assertIn("b.ps1 does not handle [switch]$IdAudit", problems)

        self.write("native/fushi_b/b.sh", 'cargo build --features "$FUSHI_B_FEATURES" # FUSHI_B_ID_AUDIT_VARIANT\n')
        self.write("native/fushi_b/b.ps1", "param([switch]$IdAudit)\ncargo build --features $env:FUSHI_B_FEATURES\n")
        self.assertEqual(native_crates._check_build_contract(self.tmp, crate), [])

    def test_undeclared_cargo_feature_fails_check(self) -> None:
        self.write("native/fushi_b/Cargo.toml", '[package]\nname = "fushi_b"\n\n[features]\nid_audit = []\n')
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_b")
        problems = "\n".join(native_crates._check_build_contract(self.tmp, crate))
        self.assertIn("cargo feature raw_sql is not declared", problems)


class WiringRatchetTest(FixtureTest):
    def scan(self) -> Dict[str, Any]:
        return native_crates.scan_wiring(self.tmp, native_crates.load(self.tmp))

    def test_scan_finds_hand_written_wiring(self) -> None:
        self.write("native/fushi_a/verify_abi.sh", "nm\n")
        self.write("native/fushi_a/build_linux_so.sh", "cargo build\n")
        self.write(".github/actions/setup-fushi-a/action.yml", "runs:\n")
        self.write(".github/workflows/native-a-gate.yml", "jobs:\n")
        # One name per line, another spelling each time: still a hand-kept list of two libraries.
        self.write(".github/workflows/ci.yml", "run: |\n  bash native/fushi_a/verify_abi.sh x\n  test -f lib/libfushi_b.so\n")
        # Comments do not count, and neither does a file that names a single library.
        self.write("tool/one.sh", "# fushi_a fushi_b\necho fushi_a\n")
        # A loop over the registry is the derived form, not a hand-copied call site.
        self.write("tool/loop.sh", 'for crate in $crates; do bash "native/$crate/verify_abi.sh" x; bash "native/${crate}/verify_abi.sh" y; done\n')
        scan = self.scan()
        self.assertEqual(
            scan["per_crate_files"],
            [
                ".github/actions/setup-fushi-a/action.yml",
                ".github/workflows/native-a-gate.yml",
                "native/fushi_a/build_linux_so.sh",
                "native/fushi_a/verify_abi.sh",
            ],
        )
        self.assertEqual(scan["multi_crate_files"], {".github/workflows/ci.yml": ["fushi_a", "fushi_b"]})
        self.assertEqual(scan["verify_abi_calls"], {".github/workflows/ci.yml": 1})

    def test_growth_fails_check_and_cannot_be_recorded(self) -> None:
        native_crates.write_wiring_baseline(self.tmp, self.scan())
        crates = native_crates.load(self.tmp)
        self.assertEqual(native_crates.check_wiring(self.tmp, crates), [])

        self.write("native/fushi_b/verify_abi.sh", "nm\n")
        self.write(".github/workflows/ci.yml", "run: echo FUSHI_A_LIB fushi-b\n")
        problems = "\n".join(native_crates.check_wiring(self.tmp, crates))
        self.assertIn("native/fushi_b/verify_abi.sh: a new hand-copied per-crate file", problems)
        self.assertIn(".github/workflows/ci.yml: hand-written list now names fushi_a, fushi_b", problems)
        proc = self.tool("wiring", "--shrink", check=False)
        self.assertEqual(proc.returncode, 1)
        self.assertIn(b"hand-written wiring grew", proc.stderr)

    def test_shrinkage_must_tighten_the_baseline(self) -> None:
        self.write(".github/workflows/ci.yml", "run: echo fushi_a fushi_b\n")
        native_crates.write_wiring_baseline(self.tmp, self.scan())
        crates = native_crates.load(self.tmp)
        self.write(".github/workflows/ci.yml", "run: python tool/native_crates.py list\n")
        problems = native_crates.check_wiring(self.tmp, crates)
        self.assertEqual(len(problems), 1)
        self.assertIn("wiring --shrink", problems[0])
        self.tool("wiring", "--shrink")
        self.assertEqual(native_crates.check_wiring(self.tmp, crates), [])


if __name__ == "__main__":
    unittest.main()
