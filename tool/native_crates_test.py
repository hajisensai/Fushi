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
  * uncommitted input changes make `key --require-clean` refuse (exit 3, no output);
  * every cargo feature a host test library is built around is checked on the artifact
    (`host-test-checks`), and a crate that names a feature without a `verify_<feature>.sh` fails `check`;
  * `host-stale` (the check every local entry point runs before loading the host libraries) tells
    missing / stale / dirty apart, and the stamp commands keep the format native_libs.ps1 has always
    written; tool/native_libs.sh builds, skips, and copies from a sibling by those stamps (fake build);
  * tool/native_libs.ps1 seeds a library and its stamp through a per-call temp name and one atomic
    rename (replayed with concurrent processes through the sibling-worktree copy), library and stamp as one
    (`place`, replayed from sources of different times while readers watch), and works the same
    whether it is called with `&` from another script (tool/bootstrap.ps1) or run with -File (gradle,
    the dist worker): the real script is run both ways in a throwaway repo with a sibling worktree.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path
from typing import Any, Dict, List, Optional

ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tool" / "native_crates.py"

_spec = importlib.util.spec_from_file_location("native_crates", TOOL)
assert _spec is not None and _spec.loader is not None
native_crates = importlib.util.module_from_spec(_spec)
sys.modules["native_crates"] = native_crates
_spec.loader.exec_module(native_crates)

_host_spec = importlib.util.spec_from_file_location(
    "host_abi", ROOT / ".github/actions/host-test-libs/verify_abi.py"
)
assert _host_spec is not None and _host_spec.loader is not None
host_abi = importlib.util.module_from_spec(_host_spec)
_host_spec.loader.exec_module(host_abi)


def clean_env(**extra: str) -> Dict[str, str]:
    """This process's environment without what `host-test-env` exports (CI does: `host-stale` would answer
    `external` for every fixture) and without the scheduler's compile slot (tool/compile_slot.py): the builds of a
    fixture are shell stubs, and it has no scheduler to ask for threads. Plus `extra`."""
    env = {
        k: v
        for k, v in os.environ.items()
        if not (k.startswith("FUSHI_") and k.endswith("_LIB"))
        and not k.startswith("FUSHI_COMPILE_")
        and k != "FUSHI_HOST_LIBS_BUILT"
    }
    # Python launches Windows PowerShell directly, bypassing pwsh's removal
    # of its own (incompatible) modules. Let powershell.exe find its defaults.
    if sys.platform == "win32":
        env.pop("PSMODULEPATH", None)
    env.update(extra)
    return env


def run(
    args: List[str],
    cwd: Path,
    check: bool = True,
    env: Optional[Dict[str, str]] = None,
    stdin_text: Optional[str] = None,
) -> subprocess.CompletedProcess:
    return subprocess.run(
        args,
        cwd=str(cwd),
        input=None if stdin_text is None else stdin_text.encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=check,
        env=clean_env() if env is None else env,
    )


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

    def test_route_paths_carry_every_input_of_every_built_crate(self) -> None:
        # build-multiplatform.yml's PR gate is `route-regex`: a crate input missing here is a PR that
        # edits it and never builds the platform (native/fushi_ffi_core, a Cargo path dependency of
        # five crates, was missing from the hand-copied iOS route).
        crates = native_crates.load(ROOT)
        for target in native_crates.ROUTE_TARGETS:
            listed = native_crates.route_paths(ROOT, crates, target)
            regex = re.compile(native_crates.route_regex(listed))
            for shared in ("native/crates.json", "tool/native_crates.py", "rust-toolchain.toml",
                           ".github/actions/setup-fushi-rust/pins.sh"):
                self.assertRegex(shared, regex, target)
            built = [
                c
                for c in crates
                if (c.server if target == "server" else target in c.platforms or target in c.build)
            ]
            self.assertTrue(built, target)
            for c in built:
                for path in (
                    *native_crates.source_paths(ROOT, crates, c),
                    *([c.dart_package] if c.dart_package else []),
                    *native_crates.abi_inputs(ROOT, c),
                ):
                    self.assertRegex(path, regex, f"{target}: {c.name} input {path}")
                    self.assertRegex(f"{path}/x", regex, f"{target}: {c.name} input {path}")
        ios = native_crates.route_paths(ROOT, crates, "ios")
        # Every verify_abi.sh / the umbrella's abi-verify reads the NativeCalls common export names from the
        # shared FFI view: editing them changes every bound crate's verdict.
        for target in native_crates.ROUTE_TARGETS:
            self.assertIn(native_crates.FFI_COMMON_EXPORTS, native_crates.route_paths(ROOT, crates, target), target)
        self.assertIn("native/fushi_ffi_core", ios)
        self.assertIn("native/fushi_ios_umbrella", ios)
        self.assertNotIn("native/fushi_torrent", ios)
        self.assertNotIn("native/fushi_web_core", native_crates.route_paths(ROOT, crates, "server"))

    def test_host_abi_handshake_covers_real_registry_and_audit_copies(self) -> None:
        crates = native_crates.load(ROOT)
        for server in (False, True):
            expected = {}
            for crate, plain, loaded in native_crates.host_test_libs(crates, "linux", server):
                if not crate.abi_symbol:
                    self.assertNotEqual(crate.language, "rust")
                    continue
                version = host_abi.host_binding_version(ROOT, crate)
                for path in (plain, loaded):
                    expected[(ROOT / path, crate.abi_symbol)] = version
            self.assertTrue(expected)
            with mock.patch.object(host_abi, "host_abi_version",
                                   side_effect=lambda path, symbol: expected[(path, symbol)]) as probe:
                host_abi.verify_host_test_abis(ROOT, crates, "linux", server)
                self.assertEqual(probe.call_count, len(expected))
                self.assertEqual({c.args for c in probe.call_args_list}, set(expected))

    def test_host_abi_rejects_mismatch_before_the_suite(self) -> None:
        crate = next(c for c in native_crates.load(ROOT) if c.host_test_lib and c.id_audit)
        version = host_abi.host_binding_version(ROOT, crate)
        with mock.patch.object(host_abi, "host_abi_version", side_effect=[version, version + 1]):
            with self.assertRaisesRegex(native_crates.RegistryError, f"ABI version {version + 1}, bindings expect {version}"):
                host_abi.verify_host_test_abis(ROOT, [crate], "linux", False)
        with self.assertRaises(native_crates.RegistryError):
            host_abi.host_abi_version(ROOT / "missing-test-library", crate.abi_symbol)

    def test_host_abi_fails_closed_on_unresolved_or_ambiguous_specs(self) -> None:
        crate = next(c for c in native_crates.load(ROOT) if c.host_test_lib and c.abi_symbol)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            spec = root / crate.dart_package / "lib" / "sample.dart"
            spec.parent.mkdir(parents=True)
            body = f"const int kVersion = 5;\nconst spec = Spec(abiSymbol: '{crate.abi_symbol}', abiVersion: kVersion,);"
            spec.write_text("// const int kVersion = 6;\n" + body, encoding="utf-8")
            self.assertEqual(host_abi.host_binding_version(root, crate), 5)
            for bad in ("", "/* " + body + " */", body + body, body.replace("kVersion,", "unknown,")):
                spec.write_text(bad, encoding="utf-8")
                with self.assertRaises(native_crates.RegistryError):
                    host_abi.host_binding_version(root, crate)

    def test_abi_inputs_are_what_abi_expected_reads(self) -> None:
        # abi_inputs is the list CI path gates are held to; it must name every file the expected set is read
        # from. Mutating the binding package / NativeCalls file / linked_symbols file moves the set, so each one
        # listed is a real input, and a crate with a set but no inputs would be a gate that never fires.
        crates = native_crates.load(ROOT)
        bound = [c for c in crates if c.dart_package and c.abi_symbol]
        self.assertGreaterEqual(len(bound), 7)
        for c in bound:
            inputs = native_crates.abi_inputs(ROOT, c)
            self.assertIn(f"{c.dart_package}/lib", inputs, c.name)
            # The common export names enter the set exactly when a spec in the package sets exportsPrefix.
            uses_common = any(
                "NativeCalls.commonSymbolsOf" in where
                for sources in native_crates.abi_expected(ROOT, c).values()
                for where in sources
            )
            self.assertEqual(native_crates.FFI_COMMON_EXPORTS in inputs, uses_common, c.name)
            # Every input the set is read from is covered by exactly one listed path: linked_symbols lives under
            # the binding lib/, so listing it again would be a second entry for the same file (review nit #4722).
            if c.linked_symbols:
                self.assertTrue(native_crates._under_any(c.linked_symbols, inputs), f"{c.name}: {c.linked_symbols}")
            for rel in inputs:
                nested = [q for q in inputs if q != rel and rel.startswith(f"{q}/")]
                self.assertEqual(nested, [], f"{c.name}: {rel} is already covered by {nested}")
            for rel in inputs:
                self.assertTrue((ROOT / rel).exists(), f"{c.name}: {rel}")
            listed = run([sys.executable, str(TOOL), "abi-inputs", c.name], ROOT).stdout.decode().split()
            self.assertEqual(listed, inputs, c.name)
        for c in crates:
            if not (c.dart_package and c.abi_symbol):
                self.assertEqual(native_crates.abi_inputs(ROOT, c), [], c.name)

    def test_route_regex_matches_only_at_path_boundaries(self) -> None:
        regex = re.compile(native_crates.route_regex(["native/a.b", "tool/x.py"]))
        self.assertRegex("native/a.b/src/lib.rs", regex)
        self.assertRegex("tool/x.py", regex)
        self.assertNotRegex("native/a.bc/lib.rs", regex)
        self.assertNotRegex("native/aXb/lib.rs", regex)
        self.assertNotRegex("tool/x.pyc", regex)
        self.assertNotRegex("sub/native/a.b/x", regex)
        with self.assertRaises(native_crates.RegistryError):
            native_crates.route_regex([])

    def test_wiring_scan_is_not_empty(self) -> None:
        scan = native_crates.scan_wiring(ROOT, native_crates.load(ROOT))
        self.assertGreaterEqual(len(scan["per_crate_files"]), 40)
        self.assertIn(".github/workflows/build-multiplatform.yml", scan["multi_crate_files"])
        for platform in ("ios", "macos"):
            self.assertIn(f".github/workflows/_build-{platform}.yml", scan["verify_abi_calls"])
        # Android now checks the registry's libraries in a single loop, including restored ones.
        for file in (".github/workflows/_build-android.yml", ".github/actions/android-native-libs/action.yml"):
            self.assertNotIn(file, scan["verify_abi_calls"])
        # The registry-driven consumers name no library at all.
        for derived in ("tool/bootstrap.sh", "tool/native_libs.ps1", "native/fushi_native_libs.cmake"):
            self.assertNotIn(derived, scan["multi_crate_files"])


class FixtureTest(unittest.TestCase):
    """A throwaway git repo with the real tool files and a two-crate registry."""

    @classmethod
    def setUpClass(cls) -> None:
        # Pay for git init/config/add/commit once per class. The seed is never
        # used as a worktree by a test, even by the first test in the class.
        tmp = tempfile.TemporaryDirectory(prefix="native-crates-seed-")
        cls.addClassCleanup(tmp.cleanup)
        cls.seed = Path(tmp.name)
        fixture = FixtureTest()
        fixture.tmp = cls.seed
        fixture.init_repo()

    def setUp(self) -> None:
        # Copy .git too: tests mutate HEAD, attach worktrees and even remove
        # .git. A linked checkout or a shared registry object would leak state.
        tmp = tempfile.TemporaryDirectory(prefix="native-crates-test-")
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        shutil.copytree(self.seed, self.tmp, dirs_exist_ok=True)
        self.registry = json.loads((self.tmp / "native" / "crates.json").read_text(encoding="utf-8"))
        # A machine's store of its own: the real one must never hold a fixture's libraries, and no test finds
        # another's.
        store = tempfile.TemporaryDirectory(prefix="native-crates-store-")
        self.addCleanup(store.cleanup)
        self.store = Path(store.name)
        patched = mock.patch.dict(os.environ, {"FUSHI_NATIVE_CACHE": str(self.store)})
        patched.start()
        self.addCleanup(patched.stop)

    def init_repo(self) -> None:
        repo = self.tmp
        (repo / "tool").mkdir()
        for name in ("native_crates.py", "native_libs.ps1", "native_atomic.ps1", "python3.ps1", "heavy_enter.ps1"):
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
        # A commit would otherwise leave a detached `git maintenance run --auto` behind, and setUp's copytree of
        # the seed could trip over its .git/objects/maintenance.lock coming and going.
        self.git("config", "maintenance.auto", "false")
        self.git("config", "gc.auto", "0")
        self.commit("init")

    def write_registry(self) -> None:
        (self.tmp / "native" / "crates.json").write_text(json.dumps(self.registry), encoding="utf-8")

    def write(self, rel: str, text: str) -> None:
        path = self.tmp / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def git(self, *args: str) -> str:
        # 参数表直接写在起进程的调用里：全仓 git 登记面守卫
        # （fushi/test/tools/git_entry_env_test.dart）只认这种写法，交给通用的
        # run() 之类别的调用一律当成值留了下来、之后可能被改写。
        return subprocess.run(
            ["git", *args],
            cwd=str(self.tmp),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=True,
            env=clean_env(),
        ).stdout.decode()

    def commit(self, message: str) -> None:
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)

    def tool(self, *args: str, check: bool = True, env: Optional[Dict[str, str]] = None) -> subprocess.CompletedProcess:
        return run([sys.executable, str(self.tmp / "tool" / "native_crates.py"), *args], self.tmp, check=check, env=env)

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
        # A release build prepares only what the app build packages from prebuilt/: fushi_a / fushi_b
        # are host test libraries with no platform entry here, so nothing but fushi_c is listed.
        self.assertEqual(listed("--host-build", "linux"), ["fushi_c"])
        self.assertEqual(listed("--host-build", "macos"), [])
        self.assertEqual(self.tool("list", "--host-build", "android", check=False).returncode, 1)

    def test_host_build_leaves_out_test_only_prebuilts(self) -> None:
        # fushi_a: a host test library the app build compiles from source itself (the fushidicts shape:
        # bundled_by names the build file). Its prebuilt is loaded by test hosts and never packaged.
        # fushi_b: a host test library whose prebuilt IS what the app packages.
        self.registry["crates"][0]["platforms"] = {
            "linux": {"artifact": "libfushi_a.so", "required": "always", "bundled_by": "fushi/linux/CMakeLists.txt"}
        }
        self.registry["crates"][1]["platforms"] = {
            "linux": {"artifact": "libfushi_b.so", "required": "always", "bundled_by": "app"}
        }
        self.write_registry()

        def listed(*flags: str) -> list:
            return self.tool("list", *flags).stdout.decode().split()

        self.assertEqual(listed("--host-local", "linux"), ["fushi_a", "fushi_b"])
        self.assertEqual(listed("--host-build", "linux"), ["fushi_b"])

    def test_real_host_build_is_host_local_minus_test_only_prebuilts(self) -> None:
        crates = native_crates.load(ROOT)
        for platform in native_crates.HOST_PLATFORMS:
            local = run([sys.executable, str(TOOL), "list", "--host-local", platform], ROOT).stdout.decode().split()
            build = run([sys.executable, str(TOOL), "list", "--host-build", platform], ROOT).stdout.decode().split()
            self.assertTrue(build, platform)
            self.assertLessEqual(set(build), set(local), platform)
            for name in set(local) - set(build):
                entry = native_crates.by_name(crates, name).platforms.get(platform)
                self.assertTrue(
                    entry is None or entry.bundled_by != native_crates.HOST_PREBUILT_OWNER,
                    f"{name}: {platform} packages its prebuilt, a release build must prepare it",
                )
            # The dictionary engine is the one test-only prebuilt today: packaged from source by the
            # app's CMake / Xcode phase, so a release bootstrap must not compile it a second time.
            self.assertIn("fushidicts", local, platform)
            self.assertNotIn("fushidicts", build, platform)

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
                "FUSHI_HOST_LIBS_BUILT=all",
            ],
        )
        self.assertEqual(
            self.tool("host-test-env", "linux", "--server", "--root", str(self.tmp)).stdout.decode().splitlines(),
            [f"FUSHI_A_LIB={self.tmp / 'native/fushi_a/prebuilt/linux-x64/libfushi_a.so'}", "FUSHI_HOST_LIBS_BUILT=server"],
        )

    def test_host_test_checks_cover_every_feature_of_every_library(self) -> None:
        for crate in self.registry["crates"]:
            name = crate["name"]
            crate["platforms"] = {"linux": {"artifact": f"lib{name}.so", "required": "always", "bundled_by": "app"}}
        self.registry["crates"][0]["server"] = True
        self.write_registry()

        def rows(*args: str) -> List[List[str]]:
            return [line.split("\t") for line in self.tool("host-test-checks", *args).stdout.decode().splitlines()]

        plain = "native/fushi_b/prebuilt/linux-x64/libfushi_b.so"
        audited = "native/fushi_b/prebuilt/linux-x64/id_audit/libfushi_b.so"
        # fushi_a has no test build settings: nothing to check. fushi_b: the plain library carries the
        # test feature and not the audit, the audited variant carries both.
        self.assertEqual(
            rows("linux"),
            [
                ["native/fushi_b/verify_raw_sql.sh", plain, "present"],
                ["native/fushi_b/verify_id_audit.sh", plain, "absent"],
                ["native/fushi_b/verify_raw_sql.sh", audited, "present"],
                ["native/fushi_b/verify_id_audit.sh", audited, "present"],
            ],
        )
        self.assertEqual(rows("linux", "--server"), [])
        self.assertEqual(self.tool("host-test-checks", "android", check=False).returncode, 1)

        # No audited variant: only the plain library, only the test features.
        self.registry["crates"][1]["id_audit"] = False
        self.write_registry()
        self.assertEqual(rows("linux"), [["native/fushi_b/verify_raw_sql.sh", plain, "present"]])

    def test_real_host_test_checks_are_not_empty(self) -> None:
        # The real registry: every platform checks the test feature on both libraries of the crate that has one.
        for platform in native_crates.HOST_PLATFORMS:
            out = run([sys.executable, str(TOOL), "host-test-checks", platform], ROOT).stdout.decode().splitlines()
            rows = [line.split("\t") for line in out]
            self.assertTrue(rows, platform)
            for script, lib, want in rows:
                self.assertTrue((ROOT / script).is_file(), script)
                self.assertIn(want, ("absent", "present"))
            declared = [
                (c, f)
                for c in native_crates.load(ROOT)
                if c.host_test_lib
                for f in c.test_features.split(",")
                if f
            ]
            self.assertTrue(declared)
            for c, feature in declared:
                hits = [r for r in rows if r[0] == f"{c.dir}/verify_{feature}.sh" and r[2] == "present"]
                self.assertEqual(len(hits), 2 if c.id_audit else 1, f"{platform} {c.name} {feature}")

    def test_dart_loader_must_name_the_registry_artifact(self) -> None:
        self.registry["crates"][0]["dart_package"] = "packages/fushi_a"
        self.registry["crates"][0]["platforms"] = {
            "windows": {"artifact": "fushi_a.dll", "required": "always", "bundled_by": "app"},
            "linux": {"artifact": "libfushi_a.so", "required": "always", "bundled_by": "app"},
        }
        self.write_registry()
        self.write("packages/fushi_a/pubspec.yaml", "name: fushi_a\n")

        def problems() -> str:
            crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
            return "\n".join(native_crates._check_build_contract(self.tmp, crate))

        # Renamed in the loader only (or in the registry only): the Windows name is gone, and a name
        # that survives in a comment does not count.
        self.write(
            "packages/fushi_a/lib/a.dart",
            "// was 'fushi_a.dll'\nString n(bool w) => w ? 'fushi_a_ffi.dll' : 'libfushi_a.so';\n",
        )
        self.assertIn("fushi_a.platforms.windows.artifact: packages/fushi_a/lib never names 'fushi_a.dll'", problems())
        self.assertNotIn("platforms.linux.artifact", problems())
        self.write("packages/fushi_a/lib/a.dart", "String n(bool w) => w ? 'fushi_a.dll' : 'libfushi_a.so';\n")
        self.assertNotIn("never names", problems())

    @staticmethod
    def _fn(symbol: str) -> str:
        """A NativeFn declaration of `symbol` (how every binding reaches a C function, BUG-5776)."""
        return f"NativeFn('{symbol}', (String s) => l.lookupFunction<A, B>(s))"

    def test_every_symbol_the_binding_names_is_exported_by_the_source(self) -> None:
        # The artifact must export every NativeFn symbol under <dart_package>/lib; a name the Rust side does
        # not export ('ffc_hash_update' as a call label, 2026-12-02) turned every artifact check red. check
        # catches it from source, before anything is built.
        self.registry["crates"][0]["dart_package"] = "packages/fushi_a"
        self.registry["crates"][0]["abi_symbol"] = "fa_abi_version"
        self.write_registry()
        self.write("packages/fushi_a/pubspec.yaml", "name: fushi_a\n")
        self.write(
            "native/fushi_a/src/lib.rs",
            "fushi_ffi_core::ffi_exports! {\n    abi_version: fa_abi_version = 1;\n    free_bytes: fa_free_bytes;\n"
            "    free_string: fa_free_string;\n    last_error: fa_last_error;\n    kinds: status::kind_of;\n}\n"
            "#[no_mangle]\npub unsafe extern \"C\" fn fa_hash_update(x: i32) -> i32 { x }\n"
            "#[unsafe(no_mangle)]\n#[allow(clippy::x)]\npub extern \"C\" fn fa_hash_new() -> i32 { 0 }\n"
            "extern \"C\" fn fa_callback(x: i32) -> i32 { x }\n",
        )

        def problems() -> str:
            crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
            return "\n".join(native_crates._check_build_contract(self.tmp, crate))

        self.write(
            "packages/fushi_a/lib/a.dart",
            f"// {self._fn('fa_only_in_a_comment')}\nconst spec = Spec(abiSymbol: 'fa_abi_version');\n"
            + "".join(
                f"final f{i} = {self._fn(n)};\n"
                for i, n in enumerate(("fa_free_bytes", "fa_last_error", "fa_hash_update", "fa_hash_new", "fa_status_kind"))
            ),
        )
        self.assertNotIn("fa_hash_update", problems())
        self.assertNotIn("fa_hash_new", problems())
        self.assertNotIn("fa_abi_version", problems())
        self.assertNotIn("fa_only_in_a_comment", problems())
        # A made-up name, and a callback that is not #[no_mangle], are not exports.
        self.assertIn(
            "fushi_a: packages/fushi_a/lib/a.dart names 'fa_status_kind', which native/fushi_a never exports", problems()
        )
        self.write("packages/fushi_a/lib/b.dart", f"final c = {self._fn('fa_callback')};\n")
        self.assertIn("names 'fa_callback', which native/fushi_a never exports", problems())

    def test_bindings_declare_every_lookup_through_native_fn(self) -> None:
        # BUG-5776: the expected set comes only from NativeFn declarations, so a lookup it cannot see (raw, a
        # symbol that is not a literal, a closure that resolves another name) is red at the source, and
        # abi-expected / abi-verify refuse the incomplete set instead of passing it.
        self._abi_fixture()
        self.assertNotIn("NativeFn", self._problems())
        self.assertNotIn("never exports", self._problems())
        bad = {
            "raw.dart": ("int r(l) => l.lookup<NativeFunction<F>>('fa_run');\n", "raw DynamicLibrary lookup outside NativeFn"),
            "raw2.dart": ("final r = l.lookupFunction<A, B>(name);\n", "raw DynamicLibrary lookup outside NativeFn"),
            # `lookup`'s type argument is inferred from the context: no `<` after the member.
            "inferred.dart": (
                "Pointer<NativeFunction<F>> m(DynamicLibrary l) => l.lookup('fa_bogus');\n",
                "raw DynamicLibrary lookup outside NativeFn",
            ),
            "tearoff.dart": ("final t = l.lookup;\nfinal r = t('fa_bogus');\n", "torn-off DynamicLibrary lookup"),
            "tearoff2.dart": (
                "final r = NativeFn('fa_run', (String s) => resolve(l.lookupFunction, s));\n",
                "torn-off DynamicLibrary lookup",
            ),
            "member.dart": ("final r = a.b.Foo.lookup('fa_bogus');\n", "raw DynamicLibrary lookup outside NativeFn"),
            "optother.dart": (
                "final r = NativeFn.optional('fa_run', l, (String s) => other.lookupFunction<A, B>(s));\n",
                "NativeFn.optional probes `l`",
            ),
            "nonlit.dart": (
                "const n = 'fa_run';\nfinal r = NativeFn(n, (String s) => l.lookupFunction<A, B>(s));\n",
                "NativeFn's symbol must be a plain '<prefix>_...' string literal",
            ),
            "other.dart": (
                "final r = NativeFn<D>('fa_run', (String s) => l.lookupFunction<A, B>('fa_other'));\n",
                "must resolve the closure parameter `s`",
            ),
            "noclosure.dart": ("final r = NativeFn('fa_run', lookupIt);\n", "has no `(String s) => ...` lookup closure"),
        }
        for name, (code, message) in bad.items():
            with self.subTest(name):
                self._abi_fixture()
                self.write(f"packages/fushi_a/lib/src/{name}", code)
                self.assertIn(f"packages/fushi_a/lib/src/{name}:", self._problems())
                self.assertIn(message, self._problems())
                result = self.tool("abi-expected", "fushi_a", check=False)
                self.assertEqual(result.returncode, 1)
                self.assertIn(message, result.stderr.decode())
                self.write(f"packages/fushi_a/lib/src/{name}", "")
        # Types, optional declarations, finalizer lookups and multi-line closures are all fine.
        self._abi_fixture()
        self.write(
            "packages/fushi_a/lib/src/ok.dart",
            "final NativeFn<Pointer<NativeFunction<F>>> free = NativeFn<Pointer<NativeFunction<F>>>(\n"
            "  'fa_run',\n  (String symbol) =>\n      l.lookup<NativeFunction<F>>(symbol),\n);\n"
            "final NativeFn<D>? opt = NativeFn.optional<D>('fa_run', l, (String s) => l.lookupFunction<A, B>(s, isLeaf: true));\n"
            "NativeFn<D> get x => free as NativeFn<D>;\n"
            # A static member of a type is not a DynamicLibrary lookup (fushi_music resolves hosts this way).
            "final h = InternetAddress.lookup(host);\nfinal g = r ?? io.InternetAddress.lookup;\n",
        )
        self.assertNotIn("NativeFn", self._problems())
        self.assertNotIn("DynamicLibrary lookup", self._problems())
        self.assertNotIn("never exports", self._problems())

    def test_native_calls_closure_calls_the_function_it_is_handed(self) -> None:
        # BUG-5776: NativeCalls labels a failure with the NativeFn it is given and hands that function to the
        # closure; a closure that ignores it calls another function under that label. The set is complete
        # either way, so `check` reports it and abi-expected does not.
        for code in (
            "final r = calls.check(a, (_) => b.fn(1));\n",
            "final r = calls.failure<D>(a, (D f) => b.fn(1));\n",
            "final r = calls.callBytes(a, (f, out, len) {\n  return b.fn(out, len);\n});\n",
        ):
            with self.subTest(code):
                self._abi_fixture()
                self.write("packages/fushi_a/lib/src/label.dart", code)
                self.assertIn("packages/fushi_a/lib/src/label.dart:1:", self._problems())
                self.assertIn("must call the function it is handed", self._problems())
                self.assertEqual(self.tool("abi-expected", "fushi_a", check=False).returncode, 0)
        self._abi_fixture()
        self.write(
            "packages/fushi_a/lib/src/label.dart",
            "final r = calls.check(a, (f) => f(1, g(2, 3)));\n"
            "final s = calls.callJson(a, (F f, Pointer<Pointer<Uint8>> out, Pointer<Size> len) => call(f, out, len));\n"
            "Uint8List t(NativeFn<F> fn, Invoke invoke) => calls.callBytes(fn, invoke);\n"
            "void u(int code) => b.check(code);\n",
        )
        self.assertNotIn("must call the function", self._problems())

    def _abi_fixture(self) -> None:
        """fushi_a: binding package with an `exportsPrefix` spec, one linked-in upstream symbol list."""
        self.registry["crates"][0]["dart_package"] = "packages/fushi_a"
        self.registry["crates"][0]["abi_symbol"] = "fa_abi_version"
        self.registry["crates"][0]["linked_symbols"] = "packages/fushi_a/lib/src/linked.dart"
        self.write_registry()
        self.write(
            "packages/fushi_ffi_view/lib/src/native_call.dart",
            "final class NativeCalls {\n  static List<String> commonSymbolsOf(String prefix) => <String>[\n"
            "    '${prefix}_free_bytes',\n    '${prefix}_free_string',\n    '${prefix}_last_error',\n  ];\n}\n",
        )
        self.write("packages/fushi_a/pubspec.yaml", "name: fushi_a\n")
        self.write(
            "native/fushi_a/src/lib.rs",
            "fushi_ffi_core::ffi_exports! {\n    abi_version: fa_abi_version = 1;\n    free_bytes: fa_free_bytes;\n"
            "    free_string: fa_free_string;\n    last_error: fa_last_error;\n    kinds: status::kind_of;\n}\n"
            "#[no_mangle]\npub extern \"C\" fn fa_run() -> i32 { 0 }\n",
        )
        self.write(
            "packages/fushi_a/lib/src/spec.dart",
            "const s = NativeLibrarySpec.rust(name: 'fushi_a', abiSymbol: 'fa_abi_version', exportsPrefix: 'fa');\n",
        )
        self.write("packages/fushi_a/lib/src/run.dart", f"final run = {self._fn('fa_run')};\n")
        self.write("packages/fushi_a/lib/src/linked.dart", "const k = <String>['up_abi_version', 'up_process'];\n")
        self.write("packages/fushi_a/lib/src/plugin/p.dart", f"final p = {self._fn('fa_run')};\n")

    def test_route_paths_and_source_paths_read_the_given_root(self) -> None:
        # Review nit #4722: route_paths took abi_inputs from repo_root(), and source_paths took Cargo path deps from
        # it too (so crate_key / host_stale with another root hashed the real repo's dependency list). Every
        # input here exists only in the fixture root; reading the real checkout loses them.
        self._abi_fixture()
        self.write("native/fushi_a/Cargo.toml", '[dependencies]\nfushi_dep = { path = "../fushi_dep" }\n')
        self.write("native/fushi_dep/Cargo.toml", '[package]\nname = "fushi_dep"\n')
        self.write("native/fushi_dep/src/lib.rs", "pub fn d() {}\n")
        crates = native_crates.load(self.tmp)
        a = native_crates.by_name(crates, "fushi_a")
        self.assertIn("native/fushi_dep", native_crates.source_paths(self.tmp, crates, a))
        self.assertEqual(native_crates.native_path_deps(self.tmp, a), ["native/fushi_dep"])
        self.assertEqual(
            native_crates.abi_inputs(self.tmp, a), ["packages/fushi_a/lib", native_crates.FFI_COMMON_EXPORTS]
        )
        route = native_crates.route_paths(self.tmp, crates, "windows")
        for rel in ("native/fushi_dep", "packages/fushi_a", native_crates.FFI_COMMON_EXPORTS):
            self.assertIn(rel, route)
        self.assertEqual(self.tool("route-paths", "windows").stdout.decode().split(), route)

    def _problems(self) -> str:
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
        return "\n".join(native_crates._check_build_contract(self.tmp, crate))

    def test_abi_expected_is_native_fns_common_exports_and_linked_symbols(self) -> None:
        # The common exports are looked up by interpolation ('${prefix}_last_error' in fushi_ffi_view), so no
        # binding spells them out; the per-script greps lost them and passed an artifact without fa_last_error.
        self._abi_fixture()
        expected = self.tool("abi-expected", "fushi_a").stdout.decode().split()
        self.assertEqual(
            expected,
            ["fa_abi_version", "fa_free_bytes", "fa_free_string", "fa_last_error", "fa_run", "up_abi_version", "up_process"],
        )
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
        self.assertEqual(sorted(native_crates.abi_expected(self.tmp, crate)), expected)
        # --platform drops what `platforms.<p>.without` names (fushi_music's plugin bindings on iOS), nothing else.
        self.write("packages/fushi_a/lib/src/plugin/p.dart", f"final p = {self._fn('fa_plugin_only')};\n")
        self.assertIn("fa_plugin_only", self.tool("abi-expected", "fushi_a").stdout.decode().split())
        self._link_into_umbrella(["src/plugin"])
        without = self.tool("abi-expected", "fushi_a", "--platform", "ios").stdout.decode().split()
        self.assertEqual(without, expected)

    def _link_into_umbrella(self, without: list) -> None:
        self.registry["crates"][0]["platforms"]["ios"] = {"via": "fushi_a", "required": "always", "without": without}
        self.write_registry()

    def test_platform_without_symbols_must_be_absent_from_the_artifact(self) -> None:
        # App Store split: a cargo feature left on would ship the restricted code with every expected symbol present.
        self._abi_fixture()
        self.write("packages/fushi_a/lib/plugin.dart", f"final p = {self._fn('fa_plugin_only')};\n")
        self._link_into_umbrella(["plugin.dart"])
        clean = "\n".join(self.tool("abi-expected", "fushi_a", "--platform", "ios").stdout.decode().split())
        verify = [sys.executable, str(self.tmp / "tool/native_crates.py"), "abi-verify", "fushi_a", "--artifact", "x"]
        ok = subprocess.run([*verify, "--platform", "ios"], input=clean, capture_output=True, text=True)
        self.assertEqual(ok.returncode, 0, ok.stderr)
        dirty = subprocess.run(
            [*verify, "--platform", "ios"], input=clean + "\nfa_plugin_only\n", capture_output=True, text=True
        )
        self.assertEqual(dirty.returncode, 1)
        self.assertIn("exports: fa_plugin_only", dirty.stderr)
        # Every other platform must carry it.
        self.assertEqual(subprocess.run(verify, input=clean, capture_output=True, text=True).returncode, 1)
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
        self.assertEqual(native_crates._check_without(self.tmp, crate), [])
        self._link_into_umbrella(["gone.dart", "src/spec.dart"])
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
        problems = "\n".join(native_crates._check_without(self.tmp, crate))
        self.assertIn("lib/gone.dart does not exist", problems)

    def test_abi_expected_refuses_a_collapsed_scan(self) -> None:
        self._abi_fixture()
        self.write(
            "packages/fushi_a/lib/src/spec.dart",
            "const s = NativeLibrarySpec.rust(name: 'fushi_a', abiSymbol: kAbi, exportsPrefix: 'fa');\n",
        )
        result = self.tool("abi-expected", "fushi_a", check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("'fa_abi_version' not found", result.stderr.decode())
        # The common-export templates moved out of NativeCalls.commonSymbolsOf: refuse rather than drop them.
        self._abi_fixture()
        self.write("packages/fushi_ffi_view/lib/src/native_call.dart", "final class NativeCalls {}\n")
        result = self.tool("abi-expected", "fushi_a", check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("NativeCalls.commonSymbolsOf", result.stderr.decode())

    def test_check_and_verify_abi_hold_the_same_set(self) -> None:
        # Review of #4792: a comment line counted for verify_abi.sh's grep but not for check (M2), and a
        # linked prefix label ('fcp_bogus_label', M3) was invisible to check. Now both read abi_expected, and
        # a string that is not a NativeFn symbol is no symbol at all (BUG-5776: labels come only from NativeFn).
        self._abi_fixture()
        self.assertNotIn("never exports", self._problems())
        self.assertNotIn("does not register", self._problems())
        self.write("packages/fushi_a/lib/src/doc.dart", "/// Calls 'fa_bogus_label' internally.\nvoid f() {}\n")
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
        self.assertNotIn("fa_bogus_label", native_crates.abi_expected(self.tmp, crate))
        self.assertNotIn("fa_bogus_label", self._problems())
        self.write("packages/fushi_a/lib/src/doc.dart", "void f(c) => c.check('fa_any_string', 0);\n")
        self.assertNotIn("fa_any_string", native_crates.abi_expected(self.tmp, crate))
        self.write("packages/fushi_a/lib/src/doc.dart", f"final b = {self._fn('up_bogus_label')};\n")
        self.assertIn(
            "packages/fushi_a/lib/src/doc.dart names 'up_bogus_label', which native/fushi_a does not export and "
            "packages/fushi_a/lib/src/linked.dart does not register",
            self._problems(),
        )
        # An exportsPrefix whose common exports the crate does not define (no ffi_exports!) is caught too.
        self.write("native/fushi_a/src/lib.rs", "#[no_mangle]\npub extern \"C\" fn fa_abi_version() -> i32 { 1 }\n")
        self.assertIn("names 'fa_last_error', which native/fushi_a never exports", self._problems())

    def test_comments_do_not_count_wherever_they_are(self) -> None:
        # Review nit of #4792: only whole-line // comments were dropped; a block comment or a trailing comment
        # still put its literal into the expected set (check and verify agreed, but on a name nothing loads).
        self._abi_fixture()
        self.write(
            "packages/fushi_a/lib/src/doc.dart",
            "/* 'fa_in_block' /* nested 'fa_in_nested' */ still 'fa_in_outer' */\n"
            f"final r = {self._fn('fa_run')}; // {self._fn('fa_trailing')}\n"
            f"final u = 'https://x/y'; final v = {self._fn('fa_after_url')};\n"
            f"final w = r'/* raw */'; final x = 'a${{\"/*\"}}b'; final y = {self._fn('fa_after_tricky')};\n"
            "final z = '''multi\n// 'fa_in_multiline' is string text, not a declaration\n''';\n",
        )
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_a")
        expected = native_crates.abi_expected(self.tmp, crate)
        for gone in ("fa_in_block", "fa_in_nested", "fa_in_outer", "fa_trailing"):
            self.assertNotIn(gone, expected)
        self.assertNotIn("fa_in_multiline", expected)
        for kept in ("fa_run", "fa_after_url", "fa_after_tricky"):
            self.assertIn(kept, expected)

    def test_abi_verify_diffs_as_sets_not_by_collation(self) -> None:
        # Review of #4792: the expected set came from Python (code point order) and the export table from the
        # shell's `sort -u` (locale order); on macOS en_US.UTF-8 `comm -23` reported ffc_crypto_aes_cbc_*
        # missing from a dylib that exported them. abi-verify compares sets, so no order is involved.
        self._abi_fixture()
        self.write(
            "packages/fushi_a/lib/src/crypto.dart",
            f"final a = {self._fn('fa_crypto_aes128_ctr')};\nfinal b = {self._fn('fa_crypto_aes_cbc_encrypt')};\n",
        )
        expected = self.tool("abi-expected", "fushi_a").stdout.decode().split()
        self.assertLess(expected.index("fa_crypto_aes128_ctr"), expected.index("fa_crypto_aes_cbc_encrypt"))
        # The artifact's table in a collation where '_' sorts before digits (what macOS en_US.UTF-8 does
        # to this pair), unsorted noise and a Mach-O-style blank line included.
        exported = ["zz_other", "fa_crypto_aes_cbc_encrypt", "fa_crypto_aes128_ctr", ""] + [
            n for n in expected if not n.startswith("fa_crypto_")
        ]
        result = run(
            [sys.executable, str(self.tmp / "tool" / "native_crates.py"), "abi-verify", "fushi_a", "--artifact", "x.dylib"],
            self.tmp,
            check=False,
            stdin_text="\n".join(exported) + "\n",
        )
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual(result.stdout.decode().strip(), str(len(expected)))
        result = run(
            [sys.executable, str(self.tmp / "tool" / "native_crates.py"), "abi-verify", "fushi_a", "--artifact", "x.dylib"],
            self.tmp,
            check=False,
            stdin_text="\n".join(n for n in exported if n != "fa_crypto_aes_cbc_encrypt") + "\n",
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn(
            "::error title=fushi_a C ABI symbols missing::x.dylib does not export: fa_crypto_aes_cbc_encrypt",
            result.stderr.decode(),
        )
        self.assertEqual(native_crates.abi_missing(["b_1", "b__"], ["b__", "b_1"]), [])
        # --artifact is required: the error line must name what was checked.
        self.assertEqual(self.tool("abi-verify", "fushi_a", check=False).returncode, 1)

    def test_verify_abi_hands_the_export_table_to_abi_verify(self) -> None:
        self._abi_fixture()
        verify = "native/fushi_a/verify_abi.sh"
        good = 'n="$(python3 tool/native_crates.py abi-verify fushi_a --artifact "$BIN" < raw)"\n'
        self.write(verify, "# reads packages/fushi_a/lib, sort | comm -23 in a comment only\n" + good)
        self.assertNotIn("verify_abi.sh", self._problems())
        self.write(verify, "grep -rhoE --include='*.dart' \"'fa_[a-z_]+'\" packages/fushi_a/lib > e\n")
        self.assertIn("verify_abi.sh must check the artifact with `tool/native_crates.py abi-verify fushi_a`", self._problems())
        self.assertIn("verify_abi.sh reads the Dart bindings itself", self._problems())
        self.write(verify, good + "grep -oE x packages/fushi_a/lib/x >> e\n")
        self.assertIn("verify_abi.sh reads the Dart bindings itself", self._problems())
        # Comparing in the shell again (the locale-collation bug), even next to abi-verify, is red.
        for compare in (
            'missing="$(comm -23 e x)"\n',
            "join -v1 e x\n",
            "diff <(sort e) <(sort x)\n",
            "python3 tool/native_crates.py abi-expected fushi_a > e\n",
        ):
            self.write(verify, good + compare)
            self.assertIn("native/fushi_a/verify_abi.sh", self._problems(), compare)
            self.assertRegex(self._problems(), r"compares symbol lists in the shell|reads `abi-expected`")

    def test_umbrella_build_hands_each_member_to_abi_verify(self) -> None:
        rel = native_crates.IOS_UMBRELLA_BUILD
        good = 'count="$("$py" "$SCRIPT_DIR/../../tool/native_crates.py" abi-verify "$crate" --artifact "$archive" <<< "$exported")"\n'
        self.write(rel, good)
        self.assertEqual(native_crates._check_umbrella_abi_script(self.tmp), [])
        self.write(rel, good + 'missing="$(comm -23 <(echo "$expected") <(echo "$exported"))"\n')
        self.assertIn("compares symbol lists in the shell", "\n".join(native_crates._check_umbrella_abi_script(self.tmp)))
        self.write(rel, 'expected="$("$py" tool/native_crates.py abi-expected "$crate")"\n')
        problems = "\n".join(native_crates._check_umbrella_abi_script(self.tmp))
        self.assertIn("must check each member's exports with `tool/native_crates.py abi-verify`", problems)
        self.assertIn("reads `abi-expected`", problems)

    def test_linked_symbols_must_be_a_list_under_the_binding(self) -> None:
        self._abi_fixture()
        self.registry["crates"][0]["linked_symbols"] = "native/fushi_a/linked.dart"
        self.write_registry()
        self.write("native/fushi_a/linked.dart", "const k = <String>['up_process'];\n")
        self.assertIn("fushi_a.linked_symbols: native/fushi_a/linked.dart is not a file under packages/fushi_a/lib/", self._problems())
        self.registry["crates"][0]["linked_symbols"] = "packages/fushi_a/lib/src/linked.dart"
        self.write_registry()
        self.write("packages/fushi_a/lib/src/linked.dart", "const k = <String>[];\n")
        self.assertIn("lists no C symbol", self._problems())

    def test_feature_without_an_artifact_check_fails_check(self) -> None:
        self.write("native/fushi_b/Cargo.toml", '[package]\nname = "fushi_b"\n\n[features]\nraw_sql = []\nid_audit = []\n')
        crate = native_crates.by_name(native_crates.load(self.tmp), "fushi_b")
        problems = "\n".join(native_crates._check_build_contract(self.tmp, crate))
        self.assertIn("native/fushi_b/verify_raw_sql.sh does not exist", problems)
        self.assertIn("native/fushi_b/verify_id_audit.sh does not exist", problems)
        self.write("native/fushi_b/verify_raw_sql.sh", "# usage: <binary> absent|present\n")
        self.write("native/fushi_b/verify_id_audit.sh", "# usage: <binary> yes|no\n")
        problems = "\n".join(native_crates._check_build_contract(self.tmp, crate))
        self.assertNotIn("verify_raw_sql.sh", problems)
        self.assertIn("native/fushi_b/verify_id_audit.sh does not take absent|present", problems)

    def test_build_env_names_come_from_the_crate(self) -> None:
        def env(*args: str) -> List[str]:
            return self.tool("build-env", *args).stdout.decode().split()

        self.assertEqual(env("fushi_a", "--with-id-audit-variant"), [])
        self.assertEqual(env("fushi_b"), ["FUSHI_B_FEATURES=raw_sql"])
        self.assertEqual(env("fushi_b", "--with-id-audit-variant"), ["FUSHI_B_FEATURES=raw_sql", "FUSHI_B_ID_AUDIT_VARIANT=1"])
        # A release build sets the variable to empty instead of leaving an inherited value in place.
        release = ["FUSHI_B_FEATURES=", "FUSHI_B_ID_AUDIT_VARIANT="]
        self.assertEqual(env("fushi_b", "--release"), release)
        self.assertEqual(env("fushi_b", "--with-id-audit-variant", "--release"), release)
        self.assertEqual(env("fushi_a", "--release"), [])

    def test_env_prefix_replaces_the_crate_name_in_every_variable(self) -> None:
        # A library whose variables predate the registry (fushidicts: FUSHI_DICTS_LIB) names its prefix.
        self.registry["crates"][1]["env_prefix"] = "FUSHI_BEE"
        self.write_registry()
        self.assertEqual(
            self.tool("build-env", "fushi_b", "--with-id-audit-variant").stdout.decode().split(),
            ["FUSHI_BEE_FEATURES=raw_sql", "FUSHI_BEE_ID_AUDIT_VARIANT=1"],
        )
        for crate in self.registry["crates"]:
            crate["platforms"] = {"linux": {"artifact": f"lib{crate['name']}.so", "required": "always", "bundled_by": "app"}}
        self.write_registry()
        for row in self.tool("host-test-libs", "linux").stdout.decode().splitlines():
            for rel in row.split("\t")[2:]:
                self.write(rel, "")
        names = [
            line.split("=", 1)[0]
            for line in self.tool("host-test-env", "linux", "--root", str(self.tmp)).stdout.decode().splitlines()
        ]
        self.assertEqual(names, ["FUSHI_A_LIB", "FUSHI_BEE_LIB", "FUSHI_BEE_ID_AUDIT", "FUSHI_HOST_LIBS_BUILT"])
        for bad, message in (("fushi_bee", "must be an upper-case variable prefix"), ("FUSHI_B", "repeats the default")):
            self.registry["crates"][1]["env_prefix"] = bad
            self.write_registry()
            done = self.tool("list", check=False)
            self.assertEqual(done.returncode, 1)
            self.assertIn(message, done.stderr.decode())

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
        for feature in ("raw_sql", "id_audit"):
            self.write(f"native/fushi_b/verify_{feature}.sh", "# usage: <binary> absent|present\n")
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


# Calls a script the way tool/bootstrap.ps1 calls tool/native_libs.ps1: with `&` from another script, so
# the callee's functions live in its script scope and not in the global one (`powershell -File <script>`
# puts them in the global scope). A script block rebound with GetNewClosure() looks commands up in
# "its module, then global" and finds none of them in the first form.
CALL_PS1 = r"""
param([string]$Target, [string]$Script, [string]$Work, [switch]$Worker, [switch]$Reader)
$ErrorActionPreference = 'Stop'
if ($Work) {
    & $Target -Script $Script -Work $Work -Worker:$Worker -Reader:$Reader -Caller $PSCommandPath
}
else {
    & $Target
}
# A failure is a terminating error (exit 1). $LASTEXITCODE is whatever native command ran last in there.
exit 0
"""

# Seeds the libraries of one worktree from its sibling, from several processes at once, with the functions
# of tool/native_libs.ps1 (dot-sourced from its AST: the script's main part must not run). Every copy goes
# through Copy-NativeFromSibling, and in turn from the machine's store, whose copy of the same library has
# another time: whose stamp ends up beside whose library is what this is about. Concurrent -Reader processes
# simultaneously hammer stamp-check and Copy-NativeFile on the destination library + `.source` stamp
# (reproducing the exact Windows ERROR_SHARING_VIOLATION / BUG-6898 collision if any reader lacks
# FILE_SHARE_DELETE or if Copy-NativeFromSibling fails to skip itself across a path alias like 8.3 short
# paths / junctions); once a library is there, no reader may see it without its stamp.
# With -Caller the workers are started through CALL_PS1 too.
SEED_RACE_PS1 = r"""
param([string]$Script, [string]$Work, [switch]$Worker, [switch]$Reader, [string]$Caller, [int]$Count = 6, [int]$Rounds = 15)
$ErrorActionPreference = 'Stop'
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw "parse errors: $($errors | Out-String)" }
$wanted = 'Invoke-NativeCrates', 'Select-NativeStamped', 'Test-NativeStamp', 'Write-NativeStamp',
    'Copy-NativeLibrary', 'Copy-NativeFromSibling'
$defs = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) |
        Where-Object { $wanted -contains $_.Name })
if ($defs.Count -ne $wanted.Count) { throw "tool/native_libs.ps1 no longer defines: $($wanted -join ', ')" }
. ([scriptblock]::Create((($defs | ForEach-Object { $_.Extent.Text }) -join "`n")))
# The temp name + share-delete copy + atomic rename + path identity are tool/native_atomic.ps1's,
# shared with every build_windows_dll.ps1; the script dot-sources it the same way.
. (Join-Path (Split-Path -Parent $Script) 'native_atomic.ps1')
# The stamp rule is tool/native_crates.py's (stamp-check / stamp-write / place); the functions reach it as the script does.
. (Join-Path (Split-Path -Parent $Script) 'python3.ps1')
$NativePython = Resolve-Python3
$NativeCratesPy = Join-Path (Split-Path -Parent $Script) 'native_crates.py'

$tree = 'a-source-tree'
$self = Join-Path $Work 'wt'
$sibling = Join-Path $Work 'sibling'
$doneFlag = Join-Path $Work 'done.flag'
$rels = 'native\x\prebuilt\android\arm64-v8a\lib.so', 'native\x\prebuilt\windows-x64\lib.dll'
$stored = Join-Path $Work 'store.lib'
if ($Reader) {
    trap { Add-Content -LiteralPath (Join-Path $Work 'errors.log') -Value "$PID reader: $($_.Exception.Message)"; exit 1 }
    $probe = Join-Path $Work "reader-$PID.tmp"
    try {
        while (-not (Test-Path -LiteralPath $doneFlag)) {
            foreach ($rel in $rels) {
                $lib = Join-Path $self $rel
                $there = Test-Path -LiteralPath $lib
                $holds = Test-NativeStamp -Lib $lib -Tree $tree
                if ($there -and -not $holds) { throw "the stamp of $rel does not fit it" }
                if ($there) {
                    Copy-NativeFile -Source $lib -Destination $probe
                }
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $probe) {
            try { Remove-Item -LiteralPath $probe -Force -ErrorAction Stop } catch { }
        }
    }
    exit 0
}
if ($Worker) {
    trap { Add-Content -LiteralPath (Join-Path $Work 'errors.log') -Value "$PID $($_.Exception.Message)"; exit 1 }
    for ($i = 0; $i -lt $Rounds; $i++) {
        foreach ($rel in $rels) {
            $lib = Join-Path $self $rel
            $from = Copy-NativeFromSibling -RepoRoot $self -Crate 'x' -RelLib $rel -Lib $lib -Tree $tree
            if (-not $from) { throw "not copied: $rel" }
            if (-not (Test-SameNativePath -PathA $from -PathB $sibling)) {
                throw "copied from wrong worktree: $from (expected $sibling)"
            }
            if (-not (Copy-NativeLibrary -Source $stored -Lib $lib -Tree $tree -Store From)) {
                throw "not taken from the store: $rel"
            }
        }
    }
    exit 0
}
function Invoke-Git {
    param([string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    & git @Arguments 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed (exit $LASTEXITCODE)" }
}
New-Item -ItemType Directory -Force -Path $self | Out-Null
Invoke-Git @('-C', $self, 'init', '-q')
Invoke-Git @('-C', $self, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', 'commit', '-q', '--allow-empty', '-m', 'init')
Invoke-Git @('-C', $self, 'worktree', 'add', '-q', '--detach', $sibling)
$bytes = New-Object byte[] (2MB)
(New-Object Random 7).NextBytes($bytes)
foreach ($rel in $rels) {
    $src = Join-Path $sibling $rel
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $src) | Out-Null
    [IO.File]::WriteAllBytes($src, $bytes)
    Write-NativeStamp -Lib $src -Tree $tree
}
[IO.File]::WriteAllBytes($stored, $bytes)
[IO.File]::SetLastWriteTimeUtc($stored, [DateTime]::UtcNow.AddDays(-3))
$jni = Join-Path $self $rels[0]
$desktop = Join-Path $self $rels[1]
# A sibling whose stamp is for another source tree is not copied, and a copy whose source stopped
# matching while it was being copied is dropped: neither leaves anything behind.
if (Copy-NativeFromSibling -RepoRoot $self -Crate 'x' -RelLib $rels[0] -Lib $jni -Tree 'another-tree') {
    throw 'copied a library built from another source tree'
}
if (Copy-NativeLibrary -Source (Join-Path $sibling $rels[0]) -Lib $jni -Tree 'another-tree') {
    throw 'a copy whose source no longer matches was installed'
}
if (Test-Path -LiteralPath $jni) { throw 'destination exists after a rejected copy' }
# Path alias regression (BUG-6898: 8.3 short paths like RUNNER~1 vs git's runneradmin, or junctions):
# Copy-NativeFromSibling must exclude $self by filesystem identity, never picking itself as a sibling.
$alias = Join-Path $Work 'wt-junction'
New-Item -ItemType Junction -Path $alias -Target $self | Out-Null
try {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $jni) | Out-Null
    [IO.File]::WriteAllBytes($jni, $bytes)
    Write-NativeStamp -Lib $jni -Tree 'self-only-tree'
    if (Copy-NativeFromSibling -RepoRoot $alias -Crate 'x' -RelLib $rels[0] -Lib (Join-Path $alias $rels[0]) -Tree 'self-only-tree') {
        throw 'Copy-NativeFromSibling copied from itself through a path alias'
    }
    $aliasFrom = Copy-NativeFromSibling -RepoRoot $alias -Crate 'x' -RelLib $rels[0] -Lib (Join-Path $alias $rels[0]) -Tree $tree
    if (-not $aliasFrom -or -not (Test-SameNativePath -PathA $aliasFrom -PathB $sibling)) {
        throw "Copy-NativeFromSibling via alias returned unexpected source: $aliasFrom"
    }
}
finally {
    if (Test-Path -LiteralPath $alias) { [IO.Directory]::Delete($alias, $false) }
    Remove-Item -LiteralPath $jni
    Write-NativeStamp -Lib $jni
}
$readers = 1..2 | ForEach-Object {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File')
    if ($Caller) { $arguments += @($Caller, '-Target', $PSCommandPath) } else { $arguments += @($PSCommandPath) }
    $arguments += @('-Script', $Script, '-Work', $Work, '-Reader')
    Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList $arguments
}
$procs = 1..$Count | ForEach-Object {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File')
    if ($Caller) { $arguments += @($Caller, '-Target', $PSCommandPath) } else { $arguments += @($PSCommandPath) }
    $arguments += @('-Script', $Script, '-Work', $Work, '-Worker')
    Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList $arguments
}
$procs | Wait-Process
[IO.File]::WriteAllText($doneFlag, 'done')
$readers | Wait-Process
$want = (Get-FileHash -LiteralPath (Join-Path $sibling $rels[0])).Hash
"failed=$(@(@($procs) + @($readers) | Where-Object { $_.ExitCode -ne 0 }).Count)"
"jni=$((Get-FileHash -LiteralPath $jni).Hash -eq $want)"
"desktop=$((Get-FileHash -LiteralPath $desktop).Hash -eq $want)"
"jni_stamp=$(Test-NativeStamp -Lib $jni -Tree $tree)"
"desktop_stamp=$(Test-NativeStamp -Lib $desktop -Tree $tree)"
"jni_dir=$((Get-ChildItem -LiteralPath (Split-Path -Parent $jni) | ForEach-Object Name) -join ',')"
"desktop_dir=$((Get-ChildItem -LiteralPath (Split-Path -Parent $desktop) | ForEach-Object Name) -join ',')"
"stamps_dir=$((Get-ChildItem -LiteralPath (Join-Path $self 'native\x\prebuilt\android-stamps\arm64-v8a') | ForEach-Object Name) -join ',')"
"""

# Windows contract probe for tool/native_atomic.ps1: verifies share-delete POSIX rename,
# ERROR_SHARING_VIOLATION diagnostics (step + holder PID), read-only protection, OpenFileById
# (BUG-6407) hard-link replacement, junction path identity, and that a copy has the source's time.
ATOMIC_CONTRACT_PS1 = r"""
param([string]$AtomicScript, [string]$Work)
$ErrorActionPreference = 'Stop'
. $AtomicScript

# 1. Target held with FileShare.ReadWrite | FileShare.Delete: Move-NativeFileIntoPlace succeeds
#    and the open reader keeps reading the old complete content.
$t1 = Join-Path $Work 'share-delete.source'
$s1 = Join-Path $Work 'share-delete.source.new.tmp'
[IO.File]::WriteAllText($t1, 'old-stamp')
[IO.File]::WriteAllText($s1, 'new-stamp')
$h1 = [IO.File]::Open($t1, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
try {
    Move-NativeFileIntoPlace -Temp $s1 -Destination $t1
    $reader = New-Object IO.StreamReader($h1)
    $oldRead = $reader.ReadToEnd()
    if ($oldRead -ne 'old-stamp') { throw "open reader saw unexpected text: $oldRead" }
}
finally {
    $h1.Dispose()
}
if ([IO.File]::ReadAllText($t1) -ne 'new-stamp') { throw 'target did not receive new content' }

# 2. Target held WITHOUT FileShare.Delete: Move-NativeFileIntoPlace fails with Win32 error 32
#    and reports both the failing step and the holding PID via FileProcessIdsUsingFileInformation.
$t2 = Join-Path $Work 'no-share-delete.source'
$s2 = Join-Path $Work 'no-share-delete.source.new.tmp'
[IO.File]::WriteAllText($t2, 'locked-stamp')
[IO.File]::WriteAllText($s2, 'replacement')
$h2 = [IO.File]::Open($t2, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
$err2 = ''
try {
    try {
        Move-NativeFileIntoPlace -Temp $s2 -Destination $t2
        throw 'expected ERROR_SHARING_VIOLATION'
    }
    catch {
        $err2 = $_.Exception.Message
    }
}
finally {
    $h2.Dispose()
}
if ($err2 -notmatch 'Win32 错误 32') { throw "expected Win32 32, got: $err2" }
if ($err2 -notmatch 'SetFileInformationByHandle\(FileRenameInfoEx\)') { throw "missing step in diagnostic: $err2" }
if ($err2 -notmatch "target:.*open by pids \[.*\b$PID\b") { throw "missing holder PID $PID in diagnostic: $err2" }
if (Test-Path -LiteralPath $s2) { throw 'temp file leaked after failed rename' }

# 3. Read-only target: must fail with Win32 error 5 and leave no .old.tmp behind.
$t3 = Join-Path $Work 'readonly.source'
$s3 = Join-Path $Work 'readonly.source.new.tmp'
[IO.File]::WriteAllText($t3, 'ro')
[IO.File]::SetAttributes($t3, [IO.FileAttributes]::ReadOnly)
[IO.File]::WriteAllText($s3, 'new')
$err3 = ''
try {
    try {
        Move-NativeFileIntoPlace -Temp $s3 -Destination $t3
        throw 'expected ERROR_ACCESS_DENIED on read-only target'
    }
    catch {
        $err3 = $_.Exception.Message
    }
}
finally {
    [IO.File]::SetAttributes($t3, [IO.FileAttributes]::Normal)
}
if ($err3 -notmatch 'Win32 错误 5') { throw "expected Win32 5 on read-only target, got: $err3" }
if (Test-Path -LiteralPath ($s3 + '.old.tmp')) { throw '.old.tmp leaked after read-only rejection' }

# 4. Target held via OpenFileById (BUG-6407 AV kernel driver handle): hard-link swap succeeds
#    and leaves no .old.tmp behind.
if (-not ('Fushi.NativeLibs.TestOpenById' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Fushi.NativeLibs
{
    public static class TestOpenById
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct BY_HANDLE_FILE_INFORMATION
        {
            public uint FileAttributes;
            public uint CreationTimeLow;
            public uint CreationTimeHigh;
            public uint LastAccessTimeLow;
            public uint LastAccessTimeHigh;
            public uint LastWriteTimeLow;
            public uint LastWriteTimeHigh;
            public uint VolumeSerialNumber;
            public uint FileSizeHigh;
            public uint FileSizeLow;
            public uint NumberOfLinks;
            public uint FileIndexHigh;
            public uint FileIndexLow;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct FILE_ID_DESCRIPTOR
        {
            public uint Size;
            public int Type;
            public uint FileIdLow;
            public uint FileIdHigh;
            public long Pad;
        }

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFileW(
            string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle file, out BY_HANDLE_FILE_INFORMATION info);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern SafeFileHandle OpenFileById(
            SafeFileHandle volumeHint, ref FILE_ID_DESCRIPTOR fileId, uint access, uint share, IntPtr security, uint flags);

        public static SafeFileHandle Open(string path)
        {
            using (SafeFileHandle hint = CreateFileW(path, 0x80000000u, 7u, IntPtr.Zero, 3u, 0u, IntPtr.Zero))
            {
                if (hint.IsInvalid) throw new InvalidOperationException("CreateFileW Win32 " + Marshal.GetLastWin32Error().ToString());
                BY_HANDLE_FILE_INFORMATION info;
                if (!GetFileInformationByHandle(hint, out info)) throw new InvalidOperationException("GetFileInformationByHandle Win32 " + Marshal.GetLastWin32Error().ToString());
                FILE_ID_DESCRIPTOR desc = new FILE_ID_DESCRIPTOR();
                desc.Size = 24;
                desc.Type = 0;
                desc.FileIdLow = info.FileIndexLow;
                desc.FileIdHigh = info.FileIndexHigh;
                SafeFileHandle byId = OpenFileById(hint, ref desc, 0x80000000u, 7u, IntPtr.Zero, 0u);
                if (byId.IsInvalid) throw new InvalidOperationException("OpenFileById Win32 " + Marshal.GetLastWin32Error().ToString());
                return byId;
            }
        }
    }
}
'@
}
$t4 = Join-Path $Work 'by-id.source'
$s4 = Join-Path $Work 'by-id.source.new.tmp'
[IO.File]::WriteAllText($t4, 'before-by-id')
[IO.File]::WriteAllText($s4, 'after-by-id')
$h4 = [Fushi.NativeLibs.TestOpenById]::Open($t4)
try {
    Move-NativeFileIntoPlace -Temp $s4 -Destination $t4
}
finally {
    $h4.Dispose()
}
if ([IO.File]::ReadAllText($t4) -ne 'after-by-id') { throw 'OpenFileById replacement content mismatch' }
if (Test-Path -LiteralPath ($s4 + '.old.tmp')) { throw '.old.tmp leaked after OpenFileById replacement' }

# 5. Test-SameNativePath matches across a directory junction and rejects distinct dirs.
$d1 = Join-Path $Work 'dir-a'
$d2 = Join-Path $Work 'dir-b'
$j1 = Join-Path $Work 'dir-a-junction'
New-Item -ItemType Directory -Force -Path $d1, $d2 | Out-Null
New-Item -ItemType Junction -Path $j1 -Target $d1 | Out-Null
try {
    if (-not (Test-SameNativePath -PathA $d1 -PathB $j1)) { throw 'Test-SameNativePath failed on junction' }
    if (Test-SameNativePath -PathA $d1 -PathB $d2) { throw 'Test-SameNativePath matched distinct directories' }
}
finally {
    if (Test-Path -LiteralPath $j1) { [IO.Directory]::Delete($j1, $false) }
}

# 6. A copy has the source's modification time (a stamp goes by it), and the installed artifact too.
$s6 = Join-Path $Work 'old.dll'
[IO.File]::WriteAllText($s6, 'built long ago')
$long = [DateTime]::new(2026, 1, 1, 3, 4, 5, [DateTimeKind]::Utc).AddTicks(1234567)
[IO.File]::SetLastWriteTimeUtc($s6, $long)
Copy-NativeFile -Source $s6 -Destination (Join-Path $Work 'copied.dll')
Install-NativeArtifact -Source $s6 -Destination (Join-Path $Work 'installed.dll')
foreach ($copy in 'copied.dll', 'installed.dll') {
    $at = [IO.File]::GetLastWriteTimeUtc((Join-Path $Work $copy))
    if ($at -ne $long) { throw "$copy has the time $($at.ToString('o')), its source $($long.ToString('o'))" }
}

# 7. A temp file that cannot be deleted is reported with its path, and the outcome stands.
$t7 = Join-Path $Work 'stuck.tmp'
[IO.File]::WriteAllText($t7, 'x')
$h7 = [IO.File]::Open($t7, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
try { $said = @(Remove-NativeTemp -Path $t7 3>&1) }
finally { $h7.Dispose() }
if ($said.Count -ne 1 -or "$($said[0])" -notmatch [regex]::Escape($t7)) { throw "a stuck temp file was not reported: $said" }
Remove-NativeTemp -Path $t7
if (Test-Path -LiteralPath $t7) { throw 'Remove-NativeTemp left the file' }
'ok'
"""

# How a script is started: `-File <script>` (gradle's ensureFushiAndroidNative, the dist worker) or `&`
# from another script (tool/bootstrap.ps1, which tool/setup_worktree.ps1 runs in every new worktree).
INVOCATIONS = ("file", "call_operator")


def powershell_command(powershell: str, tmp: Path, invocation: str, script: Path) -> List[str]:
    """The command line that runs `script` in the given invocation form (CALL_PS1 written under tmp)."""
    head = [powershell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File"]
    if invocation == "file":
        return head + [str(script)]
    caller = tmp / "call.ps1"
    caller.write_text(CALL_PS1, encoding="utf-8-sig")
    return head + [str(caller), "-Target", str(script)]


class NativeLibsSeedingTest(unittest.TestCase):
    """tool/native_libs.ps1 puts a library in place under a per-call temp name and one atomic rename.

    Two prepares of the same worktree at once (two heavy runs, two dist prepares) used to write the
    same `<library>.seeding` file: the later Copy-Item died with an IOException and the worker was
    dropped. The harness replays exactly that, with real processes, through the sibling-worktree copy,
    in both forms the script is started in.
    """

    def test_no_fixed_temp_name_is_left(self) -> None:
        # tool/native_atomic.ps1 holds the temp name + rename both native_libs.ps1 and the build scripts use.
        text = "\n".join(
            (ROOT / "tool" / name).read_text(encoding="utf-8-sig") for name in ("native_libs.ps1", "native_atomic.ps1")
        )
        code = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
        # Every temp path comes from New-NativeTempPath, every move into place from Move-NativeFileIntoPlace.
        self.assertNotIn(".seeding", code)
        self.assertNotIn("Move-Item", code)
        self.assertEqual(code.count("$PID"), 0)
        self.assertEqual(code.count("[Guid]::NewGuid()"), 1)
        # The stamp is never written here: library and stamp are changed by tool/native_crates.py, as one.
        self.assertNotIn("WriteAllText(", code)

    def test_no_script_block_crosses_a_function(self) -> None:
        # A script block handed to another function needs GetNewClosure() to keep the caller's locals,
        # and a closure cannot see the functions of a script called with `&`. Conditions are passed as
        # data instead; no script under tool/ rebinds a block.
        text = (ROOT / "tool" / "native_libs.ps1").read_text(encoding="utf-8-sig")
        code = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#")).lower()
        self.assertNotIn("[scriptblock]", code)
        scripts = sorted((ROOT / "tool").rglob("*.ps1"))
        self.assertGreaterEqual(len(scripts), 10)
        for script in scripts:
            body = script.read_text(encoding="utf-8-sig", errors="replace")
            lines = [line for line in body.splitlines() if not line.lstrip().startswith("#")]
            self.assertNotIn("getnewclosure", "\n".join(lines).lower(), str(script.relative_to(ROOT)))

    def replay(self, invocation: str) -> None:
        if sys.platform != "win32":
            self.skipTest("tool/native_libs.ps1 only runs on Windows hosts (atomic replace is a Win32 call)")
        powershell = shutil.which("powershell")
        assert powershell is not None
        tmp = Path(tempfile.mkdtemp(prefix="native-libs-seed-"))
        try:
            harness = tmp / "seed_race.ps1"
            harness.write_text(SEED_RACE_PS1, encoding="utf-8-sig")
            work = tmp / "work"
            work.mkdir()
            done = run(
                powershell_command(powershell, tmp, invocation, harness)
                + ["-Script", str(ROOT / "tool" / "native_libs.ps1"), "-Work", str(work)],
                tmp,
                check=False,
            )
            errors = (work / "errors.log").read_bytes().decode("mbcs", "replace") if (work / "errors.log").exists() else ""
            self.assertEqual(done.returncode, 0, done.stderr.decode("mbcs", "replace") + errors)
            out = dict(line.split("=", 1) for line in done.stdout.decode("mbcs", "replace").splitlines() if "=" in line)
            self.assertEqual(out.get("failed"), "0", errors)
            self.assertEqual((out.get("jni"), out.get("desktop")), ("True", "True"))
            self.assertEqual((out.get("jni_stamp"), out.get("desktop_stamp")), ("True", "True"))
            # Nothing but the library: prebuilt/android/ is a gradle jniLibs source directory, a stray
            # temp file there would be packaged. Its stamp is next door; a host library's is beside it.
            self.assertEqual(out.get("jni_dir"), "lib.so")
            self.assertEqual(out.get("desktop_dir"), "lib.dll,lib.dll.source")
            self.assertEqual(out.get("stamps_dir"), "lib.so.source")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_windows_file_ops_share_delete_and_canonicalize_self(self) -> None:
        # Cross-platform contract guard (BUG-6898): every native library copy on Windows shares
        # FILE_SHARE_DELETE (no bare Copy-Item in native_atomic.ps1 / native_libs.ps1),
        # Copy-NativeFromSibling excludes itself by filesystem identity (Test-SameNativePath), and
        # Move-NativeFileIntoPlace includes POSIX semantics, BUG-6407 hard-link handling, and
        # FileProcessIdsUsingFileInformation diagnostics.
        def ps_code(name: str) -> str:
            text = (ROOT / "tool" / name).read_text(encoding="utf-8-sig")
            text = re.sub(r"<#.*?#>", "", text, flags=re.S)
            return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))

        atomic = ps_code("native_atomic.ps1")
        libs = ps_code("native_libs.ps1")
        self.assertNotIn("Copy-Item", atomic)
        self.assertNotIn("Copy-Item", libs)
        self.assertIn("FileShare.ReadWrite | FileShare.Delete", atomic)
        self.assertIn("FileRenameInfoEx", atomic)
        self.assertIn("CreateHardLinkW", atomic)
        self.assertIn("FileProcessIdsUsingFileInformation", atomic)
        self.assertIn("GetFileInformationByHandle", atomic)
        self.assertIn("Test-SameNativePath", libs)
        # No copy and no rename of its own: whoever places a library places its stamp with it.
        for own in ("Copy-NativeFile", "Move-NativeFileIntoPlace"):
            self.assertNotIn(own, libs)
        self.assertIn("'place'", libs)
        self.assertNotIn("catch { }", atomic)
        sh = (ROOT / "tool" / "native_libs.sh").read_text(encoding="utf-8")
        self.assertEqual(re.findall(r"^\s*(?:cp|mv)\s.*$", sh, flags=re.M), [])

    def test_atomic_rename_diagnostics_and_share_delete_contract(self) -> None:
        if sys.platform != "win32":
            self.skipTest("tool/native_atomic.ps1 only runs on Windows hosts (Win32 NTFS semantics)")
        powershell = shutil.which("powershell")
        assert powershell is not None
        tmp = Path(tempfile.mkdtemp(prefix="native-atomic-contract-"))
        try:
            probe = tmp / "probe.ps1"
            probe.write_text(ATOMIC_CONTRACT_PS1, encoding="utf-8-sig")
            work = tmp / "work"
            work.mkdir()
            done = run(
                [
                    powershell,
                    "-NoProfile",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-File",
                    str(probe),
                    "-AtomicScript",
                    str(ROOT / "tool" / "native_atomic.ps1"),
                    "-Work",
                    str(work),
                ],
                tmp,
                check=False,
            )
            log = done.stdout.decode("mbcs", "replace") + done.stderr.decode("mbcs", "replace")
            self.assertEqual(done.returncode, 0, log)
            self.assertEqual(done.stdout.decode("mbcs", "replace").strip(), "ok")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_concurrent_sibling_copies_run_with_file(self) -> None:
        self.replay("file")

    def test_concurrent_sibling_copies_called_from_another_script(self) -> None:
        self.replay("call_operator")


# .NET ticks (100 ns since 0001-01-01) of the Unix epoch.
_EPOCH_TICKS = 621355968000000000


class NativeLibsSiblingCopyTest(FixtureTest):
    """The real tool/native_libs.ps1, run in a new worktree whose sibling has the libraries.

    That is what tool/setup_worktree.ps1 -> tool/bootstrap.ps1 does in every new worktree, and for host
    libraries the sibling copy is the only way not to compile. The fixture has no build script and the
    libraries are not compilable, so the run passes only by copying.
    """

    def setUp(self) -> None:
        super().setUp()
        self.sibling = Path(tempfile.mkdtemp(prefix="native-crates-sibling-")) / "wt"
        # The artifact name is the registry's, not `<crate>.dll`: fushi_a ships as fushi_a_ffi.dll (the
        # shape of the C++ dictionary engine, native/fushidicts -> fushidicts_ffi.dll).
        for crate, artifact in zip(self.registry["crates"], ("fushi_a_ffi.dll", "fushi_b.dll")):
            crate["platforms"] = {"windows": {"artifact": artifact, "required": "always", "bundled_by": "app"}}
        self.write_registry()
        self.write(".gitignore", "prebuilt/\n")
        self.commit("ignore")
        self.git("worktree", "add", "-q", "--detach", str(self.sibling))

    def tearDown(self) -> None:
        shutil.rmtree(self.sibling.parent, ignore_errors=True)
        super().tearDown()

    def libraries(self) -> Dict[str, str]:
        """Repo-relative library -> the tree its stamp names (the key with the test features)."""
        libs = {
            "native/fushi_a/prebuilt/windows-x64/fushi_a_ffi.dll": self.key("fushi_a", "--features"),
            "native/fushi_b/prebuilt/windows-x64/fushi_b.dll": self.key("fushi_b", "--features"),
            "native/fushi_b/prebuilt/windows-x64/id_audit/fushi_b.dll": self.key("fushi_b", "--features"),
        }
        return libs

    def seed_sibling(self) -> None:
        for rel, tree in self.libraries().items():
            lib = self.sibling / rel
            lib.parent.mkdir(parents=True, exist_ok=True)
            lib.write_bytes(("built from " + rel).encode("utf-8") * 64)
            stat = lib.stat()
            stamp = {"tree": tree, "length": stat.st_size, "mtimeUtcTicks": stat.st_mtime_ns // 100 + _EPOCH_TICKS}
            Path(str(lib) + ".source").write_text(json.dumps(stamp), encoding="utf-8")

    def prepare(self, invocation: str) -> None:
        if sys.platform != "win32":
            self.skipTest("tool/native_libs.ps1 only runs on Windows hosts (atomic replace is a Win32 call)")
        powershell = shutil.which("powershell")
        assert powershell is not None
        self.seed_sibling()
        scratch = Path(tempfile.mkdtemp(prefix="native-libs-call-"))
        try:
            command = powershell_command(powershell, scratch, invocation, self.tmp / "tool" / "native_libs.ps1")
            # Twice: the second run finds its own stamps and has nothing to do.
            for attempt in ("copy", "skip"):
                done = run(command, self.tmp, check=False)
                log = done.stdout.decode("utf-8", "replace") + done.stderr.decode("utf-8", "replace")
                self.assertEqual(done.returncode, 0, f"{attempt}: {log}")
                for rel, tree in self.libraries().items():
                    lib = self.tmp / rel
                    self.assertEqual(lib.read_bytes(), (self.sibling / rel).read_bytes(), f"{attempt}: {rel}")
                    stamp = json.loads(Path(str(lib) + ".source").read_text(encoding="utf-8"))
                    self.assertEqual(stamp["tree"], tree, rel)
                    self.assertEqual(stamp["length"], lib.stat().st_size, rel)
                    left = sorted(p.name for p in lib.parent.iterdir() if p.is_file())
                    self.assertEqual(left, [lib.name, lib.name + ".source"], rel)
        finally:
            shutil.rmtree(scratch, ignore_errors=True)

    def test_run_with_file(self) -> None:
        self.prepare("file")

    def test_the_store_has_them_when_no_worktree_does(self) -> None:
        # What one worktree had, copied or built, outlives it: every host library, the audited one too.
        self.prepare("file")
        self.git("worktree", "remove", "--force", str(self.sibling))
        for rel in self.libraries():
            shutil.rmtree((self.tmp / rel).parent, ignore_errors=True)
        powershell = shutil.which("powershell")
        assert powershell is not None
        done = run([powershell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                    str(self.tmp / "tool" / "native_libs.ps1")], self.tmp, check=False)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        for rel in self.libraries():
            self.assertEqual((self.tmp / rel).read_bytes(), ("built from " + rel).encode("utf-8") * 64)

    def test_called_from_another_script_like_bootstrap(self) -> None:
        self.prepare("call_operator")


class NativeLibsBuildTest(FixtureTest):
    """The real tool/native_libs.ps1 compiling (a fake build script): a source key is compiled once on a machine,
    and crates that have to be compiled are compiled at the same time."""

    BUILD_PS1 = """[CmdletBinding()] param([switch]$IdAudit)
$crate = Split-Path -Leaf $PSScriptRoot
$from = [DateTime]::UtcNow.Ticks
Start-Sleep -Seconds 3
$out = Join-Path $PSScriptRoot 'prebuilt/windows-x64'
New-Item -ItemType Directory -Force -Path $out, (Join-Path $out 'id_audit') | Out-Null
[IO.File]::WriteAllText((Join-Path $out "$crate.dll"), "lib $crate")
if ($IdAudit) { [IO.File]::WriteAllText((Join-Path $out "id_audit/$crate.dll"), "audited $crate") }
"noise on the output stream"
[IO.File]::WriteAllText((Join-Path $env:BUILDS "$crate-$PID.txt"), "$from $([DateTime]::UtcNow.Ticks)")
if ($env:FAIL -eq $crate) { throw "no such luck" }
if ($env:EDIT -eq $crate) { [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'src/lib.rs'), 'edited meanwhile') }
"""

    def setUp(self) -> None:
        super().setUp()
        if sys.platform != "win32":
            self.skipTest("tool/native_libs.ps1 only runs on Windows hosts (atomic replace is a Win32 call)")
        for crate in self.registry["crates"]:
            crate["language"] = "c"
            crate["platforms"] = {
                "windows": {"artifact": crate["name"] + ".dll", "required": "always", "bundled_by": "app"}
            }
            self.write(f"native/{crate['name']}/b.ps1", self.BUILD_PS1)
        self.write_registry()
        self.write(".gitignore", "prebuilt/\n")
        self.commit("fake builds")
        builds = tempfile.TemporaryDirectory(prefix="native-crates-builds-")
        self.addCleanup(builds.cleanup)
        self.builds = Path(builds.name)

    def start(self, repo: Path, **env: str) -> subprocess.Popen:
        powershell = shutil.which("powershell")
        assert powershell is not None
        return subprocess.Popen(
            [powershell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(repo / "tool" / "native_libs.ps1")],
            cwd=str(repo), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            env={**clean_env(), "BUILDS": str(self.builds), **env},
        )

    def spans(self) -> List[List[int]]:
        return sorted([int(t) for t in f.read_text().split()] for f in self.builds.iterdir())

    def test_what_has_to_be_compiled_is_compiled_at_the_same_time(self) -> None:
        out = (one := self.start(self.tmp)).communicate(timeout=120)[0].decode("utf-8", "replace")
        self.assertEqual(one.returncode, 0, out)
        spans = self.spans()
        self.assertEqual(len(spans), 2, out)
        self.assertLess(spans[1][0], spans[0][1], f"one after the other: {out}")
        self.assertEqual(self.tool("host-stale", "windows").stdout.decode().split()[1], "fresh")

    def test_two_worktrees_that_need_the_same_key_compile_it_once(self) -> None:
        other = Path(tempfile.mkdtemp(prefix="native-crates-other-")) / "wt"
        self.addCleanup(shutil.rmtree, other.parent, ignore_errors=True)
        self.git("worktree", "add", "-q", "--detach", str(other))
        runs = [self.start(repo) for repo in (self.tmp, other)]
        outs = [r.communicate(timeout=120)[0].decode("utf-8", "replace") for r in runs]
        self.assertEqual([r.returncode for r in runs], [0, 0], outs)
        self.assertEqual(len(self.spans()), 2, outs)
        for repo in (self.tmp, other):
            self.assertEqual((repo / "native/fushi_b/prebuilt/windows-x64/id_audit/fushi_b.dll").read_text(),
                             "audited fushi_b")
        self.assertEqual(list((self.store / "building").iterdir()), [])

    def test_one_failure_fails_and_leaves_nothing_in_the_store(self) -> None:
        out = (one := self.start(self.tmp, FAIL="fushi_a")).communicate(timeout=120)[0].decode("utf-8", "replace")
        self.assertNotEqual(one.returncode, 0, out)
        self.assertIn("no such luck", out)
        self.assertFalse((self.store / "native/fushi_a").exists())
        self.assertTrue((self.store / "native/fushi_b").exists())

    def test_source_that_changes_while_it_is_built_is_nobodys(self) -> None:
        out = (one := self.start(self.tmp, EDIT="fushi_b")).communicate(timeout=120)[0].decode("utf-8", "replace")
        self.assertEqual(one.returncode, 0, out)
        self.assertTrue((self.store / "native/fushi_a").exists())
        self.assertFalse((self.store / "native/fushi_b").exists(), out)
        self.assertFalse((self.tmp / "native/fushi_b/prebuilt/windows-x64/fushi_b.dll.source").exists())
        self.git("checkout", "--", "native/fushi_b/src/lib.rs")
        self.assertEqual(self.tool("host-stale", "windows").stdout.decode().split()[1], "prepare")


class FsrsVariantsTest(unittest.TestCase):
    """fushi_fsrs is compiled twice (plain and with the id audit), nearly all of it one thread of fat LTO: both
    cargo runs go at the same time."""

    # Says it started, waits for the other to have, and stops the script there.
    CARGO = """#!/usr/bin/env bash
case "$*" in *id_audit*) me=audit; other=plain ;; *) me=plain; other=audit ;; esac
touch "$SEEN/$me"
for _ in $(seq 1 100); do
  [ -e "$SEEN/$other" ] && { touch "$SEEN/$me-saw-$other"; exit 3; }
  sleep 0.1
done
exit 3
"""

    def test_both_are_compiled_at_the_same_time(self) -> None:
        bash = shutil.which("bash")
        if bash is None:
            self.skipTest("no bash on this host")
        with tempfile.TemporaryDirectory(prefix="native-fsrs-") as tmp:
            crate = Path(tmp) / "native" / "fushi_fsrs"
            crate.mkdir(parents=True)
            for script in (ROOT / "native" / "fushi_fsrs").glob("*.sh"):
                shutil.copy2(script, crate / script.name)
            (Path(tmp) / "bin").mkdir()
            (Path(tmp) / "bin" / "cargo").write_text(self.CARGO, encoding="utf-8", newline="\n")
            (Path(tmp) / "bin" / "cargo").chmod(0o755)
            (Path(tmp) / "seen").mkdir()
            done = run(
                [bash, "-c", 'export PATH="$PWD/bin:$PATH" SEEN="$PWD/seen"; bash native/fushi_fsrs/build_linux_so.sh'],
                Path(tmp), check=False, env=clean_env(FUSHI_FSRS_ID_AUDIT_VARIANT="1"),
            )
            self.assertNotEqual(done.returncode, 0)
            seen = {f.name for f in (Path(tmp) / "seen").iterdir()}
            self.assertIn("plain-saw-audit", seen, (done.stdout + done.stderr).decode("utf-8", "replace"))


class HostStaleTest(FixtureTest):
    """`host-stale`: the one check every local entry point runs before loading the host libraries.

    2026-11-30: an SRS kernel change met a days-old prebuilt fushi_fsrs.dll and the package tests failed
    by the dozen against the old kernel (a false red; the same staleness can hide a regression as green).
    """

    PLATFORM = "linux"

    def setUp(self) -> None:
        super().setUp()
        for crate, artifact in zip(self.registry["crates"], ("libfushi_a.so", "libfushi_b.so")):
            crate["platforms"] = {"linux": {"artifact": artifact, "required": "always", "bundled_by": "app"}}
        self.write_registry()
        self.write(".gitignore", "prebuilt/\n")
        self.commit("linux artifacts")
        self.libs = {
            "native/fushi_a/prebuilt/linux-x64/libfushi_a.so": "fushi_a",
            "native/fushi_b/prebuilt/linux-x64/libfushi_b.so": "fushi_b",
            "native/fushi_b/prebuilt/linux-x64/id_audit/libfushi_b.so": "fushi_b",
        }

    def build_all(self) -> None:
        for rel, crate in self.libs.items():
            lib = self.tmp / rel
            lib.parent.mkdir(parents=True, exist_ok=True)
            lib.write_bytes(b"built " + rel.encode())
            self.tool("stamp-write", str(lib), self.key(crate, "--features"))

    def stale(self, **env: str) -> subprocess.CompletedProcess:
        proc = self.tool("host-stale", self.PLATFORM, check=False, env=clean_env(**env))
        # The verdict is the status word, never the exit code (callers read only the word).
        self.assertEqual(proc.returncode, 0, proc.stderr.decode())
        return proc

    def status(self, proc: subprocess.CompletedProcess) -> str:
        first = proc.stdout.decode().splitlines()[0].split("\t")
        self.assertEqual(first[0], "status")
        return first[1]

    def states(self, proc: subprocess.CompletedProcess) -> Dict[str, str]:
        return {line.split("\t")[2]: line.split("\t")[0] for line in proc.stdout.decode().splitlines()[1:]}

    def test_host_local_libs_include_the_id_audit_variant(self) -> None:
        out = self.tool("host-local-libs", self.PLATFORM).stdout.decode().splitlines()
        self.assertEqual({line.split("\t")[1]: line.split("\t")[0] for line in out}, self.libs)
        only_a = self.tool("host-local-libs", self.PLATFORM, "fushi_a").stdout.decode().split()
        self.assertEqual(only_a, ["fushi_a", "native/fushi_a/prebuilt/linux-x64/libfushi_a.so"])

    def test_missing_then_fresh(self) -> None:
        proc = self.stale()
        self.assertEqual(self.status(proc), "prepare")
        self.assertEqual(set(self.states(proc).values()), {"missing"})
        self.build_all()
        proc = self.stale()
        self.assertEqual(proc.stdout.decode().splitlines(), ["status\tfresh"])

    def test_source_change_makes_the_stamp_stale(self) -> None:
        self.build_all()
        # fushi_b reads native/fushi_a/src/shared.rs (external_sources): both go stale.
        self.write("native/fushi_a/src/shared.rs", "pub fn g() {}\n")
        self.commit("kernel change")
        proc = self.stale()
        self.assertEqual(self.status(proc), "prepare")
        self.assertEqual(self.states(proc), {rel: "stale" for rel in self.libs})

    def test_rebuilt_library_no_longer_matches_its_stamp(self) -> None:
        self.build_all()
        lib = self.tmp / "native/fushi_a/prebuilt/linux-x64/libfushi_a.so"
        lib.write_bytes(b"rebuilt by hand, different size")
        proc = self.stale()
        self.assertEqual(self.status(proc), "prepare")
        self.assertEqual(self.states(proc), {"native/fushi_a/prebuilt/linux-x64/libfushi_a.so": "stale"})

    def test_uncommitted_change_is_dirty_not_fresh(self) -> None:
        self.build_all()
        self.write("native/fushi_b/src/lib.rs", "// edited\n")
        proc = self.stale()
        self.assertEqual(self.status(proc), "dirty")
        self.assertEqual(set(self.states(proc).values()), {"dirty"})
        # A missing library of a dirty crate still has to be prepared.
        (self.tmp / "native/fushi_b/prebuilt/linux-x64/libfushi_b.so").unlink()
        self.assertEqual(self.status(self.stale()), "prepare")

    def test_markdown_edit_is_not_dirty(self) -> None:
        # tree_key leaves .md out of the key; is_dirty uses the same filter, so an uncommitted README edit
        # neither changes the key nor makes the crate dirty (it used to force a rebuild every run).
        self.build_all()
        self.write("native/fushi_b/README.md", "edited, not committed\n")
        self.write("native/fushi_b/NOTES.md", "new, untracked\n")
        self.assertEqual(self.status(self.stale()), "fresh")
        self.assertFalse(native_crates.is_dirty(self.tmp, ["native/fushi_b"]))
        self.write("native/fushi_b/src/new.rs", "// untracked source\n")
        self.assertTrue(native_crates.is_dirty(self.tmp, ["native/fushi_b"]))

    def test_libraries_the_caller_built_are_external(self) -> None:
        # CI's host-test-libs builds the host test libraries of its scope from the job's source and exports
        # host-test-env: every `<CRATE>_LIB` of the scope and FUSHI_HOST_LIBS_BUILT=<scope>.
        built = {"FUSHI_A_LIB": "/ci/libfushi_a.so", "FUSHI_B_LIB": "/ci/libfushi_b.so"}
        proc = self.stale(FUSHI_HOST_LIBS_BUILT="all", **built)
        self.assertEqual(self.status(proc), "external")
        self.assertEqual(self.states(proc), {"/ci/libfushi_a.so": "external", "/ci/libfushi_b.so": "external"})
        # The variables alone are no declaration: nothing is guessed from which happen to be set.
        self.assertEqual(self.status(self.stale(**built)), "prepare")
        # A declaration without every library of its scope is a broken caller, not a check result.
        broken = self.tool(
            "host-stale", self.PLATFORM, check=False, env=clean_env(FUSHI_HOST_LIBS_BUILT="all", FUSHI_A_LIB="/ci/a.so")
        )
        self.assertEqual(broken.returncode, 1)
        self.assertNotIn(b"status\t", broken.stdout)
        self.assertIn(b"FUSHI_B_LIB", broken.stderr)
        bogus = self.tool("host-stale", self.PLATFORM, check=False, env=clean_env(FUSHI_HOST_LIBS_BUILT="yes", **built))
        self.assertEqual(bogus.returncode, 1)

    def test_server_gate_scope(self) -> None:
        # The server gate (server-gate.yml: host-test-libs with server: 'true') builds and exports only the
        # libraries the headless server loads -- not all of them. It is still `external`: it said so.
        self.registry["crates"][0]["server"] = True
        self.write_registry()
        self.commit("fushi_a goes into the server")
        env_lines = self.tool("host-test-env", self.PLATFORM, "--server", "--root", "/ci", check=False)
        # (host-test-env refuses missing files; the variables it would export are these.)
        self.assertEqual(env_lines.returncode, 1)
        server_env = {"FUSHI_A_LIB": "/ci/native/fushi_a/prebuilt/linux-x64/libfushi_a.so", "FUSHI_HOST_LIBS_BUILT": "server"}
        proc = self.stale(**server_env)
        self.assertEqual(self.status(proc), "external", proc.stdout.decode())
        self.assertEqual(self.states(proc), {server_env["FUSHI_A_LIB"]: "external"})
        # Without the declaration the same single variable is an override of one library: the rest is checked.
        proc = self.stale(FUSHI_A_LIB=server_env["FUSHI_A_LIB"])
        self.assertEqual(self.status(proc), "prepare")

    def test_app_scope_is_the_packaged_prebuilts(self) -> None:
        # A CI platform job builds the release form of every library `flutter build` packages (no
        # test_features, no stamp, no id_audit variant) and then runs the app (ci/comprehensive-test). It
        # declares FUSHI_HOST_LIBS_BUILT=app: those packaged prebuilts are what the run loads.
        packaged = {
            "native/fushi_a/prebuilt/linux-x64/libfushi_a.so": "fushi_a",
            "native/fushi_b/prebuilt/linux-x64/libfushi_b.so": "fushi_b",
        }
        for rel in packaged:
            lib = self.tmp / rel
            lib.parent.mkdir(parents=True, exist_ok=True)
            lib.write_bytes(b"release build, no stamp")
        # Undeclared, the same files are stale test libraries (and the id_audit variant is missing).
        self.assertEqual(self.status(self.stale()), "prepare")
        proc = self.stale(FUSHI_HOST_LIBS_BUILT="app")
        self.assertEqual(self.status(proc), "external", proc.stdout.decode())
        # Only the packaged libraries, never the id_audit variant (it is not bundled).
        self.assertEqual(self.states(proc), {rel: "external" for rel in packaged})
        # A declaration whose files are not there is a broken caller, not a check result.
        (self.tmp / "native/fushi_b/prebuilt/linux-x64/libfushi_b.so").unlink()
        broken = self.tool("host-stale", self.PLATFORM, check=False, env=clean_env(FUSHI_HOST_LIBS_BUILT="app"))
        self.assertEqual(broken.returncode, 1)
        self.assertNotIn(b"status\t", broken.stdout)
        self.assertIn(b"libfushi_b.so", broken.stderr)

    def test_override_is_the_callers_and_always_listed(self) -> None:
        self.build_all()
        other = self.tmp / "elsewhere" / "libfushi_b.so"
        other.parent.mkdir()
        other.write_bytes(b"a hand build, no stamp")
        # Not checked, whatever its stamp -- and listed even though everything else is fresh.
        proc = self.stale(FUSHI_B_LIB=str(other))
        self.assertEqual(self.status(proc), "fresh")
        self.assertEqual(self.states(proc), {str(other): "override"})
        # It stands in for what the test host loads (fushi_b's id_audit variant) and nothing more: the plain
        # library under prebuilt/ -- what `flutter build` packages -- is checked as always.
        (self.tmp / "native/fushi_b/prebuilt/linux-x64/id_audit/libfushi_b.so").unlink()
        self.assertEqual(self.status(self.stale(FUSHI_B_LIB=str(other))), "fresh")
        (self.tmp / "native/fushi_b/prebuilt/linux-x64/libfushi_b.so").unlink()
        proc = self.stale(FUSHI_B_LIB=str(other))
        self.assertEqual(self.status(proc), "prepare")
        self.assertEqual(
            self.states(proc), {str(other): "override", "native/fushi_b/prebuilt/linux-x64/libfushi_b.so": "missing"}
        )
        # fushi_a's test host loads the packaged library itself: overriding it still checks prebuilt/.
        (self.tmp / "native/fushi_a/prebuilt/linux-x64/libfushi_a.so").write_bytes(b"changed after stamping")
        proc = self.stale(FUSHI_A_LIB=str(other))
        self.assertEqual(self.states(proc)["native/fushi_a/prebuilt/linux-x64/libfushi_a.so"], "stale")
        self.assertEqual(self.states(proc)[str(other)], "override")

    def test_stamp_written_by_powershell_is_read_back(self) -> None:
        # The stamps native_libs.ps1 wrote before the rule moved here (and every one already on disk) carry
        # PowerShell's LastWriteTimeUtc.Ticks; native_crates.py must read them as matching, and its own
        # stamps must equal what PowerShell reads off the file.
        if sys.platform != "win32":
            self.skipTest("PowerShell's FileInfo ticks are compared on Windows hosts")
        powershell = shutil.which("powershell")
        assert powershell is not None
        lib = self.tmp / "ps.dll"
        lib.write_bytes(b"p" * 37)
        script = (
            "$f = Get-Item -LiteralPath $args[0]; "
            "$s = [ordered]@{ tree = 'tree+raw_sql'; length = $f.Length; mtimeUtcTicks = $f.LastWriteTimeUtc.Ticks }; "
            "[IO.File]::WriteAllText($args[0] + '.source', ($s | ConvertTo-Json -Compress))"
        )
        run([powershell, "-NoProfile", "-Command", "& { " + script + " }", str(lib)], self.tmp)
        self.assertEqual(self.tool("stamp-check", "tree+raw_sql", str(lib)).stdout.decode().split(), [str(lib)])
        self.tool("stamp-write", str(lib), "tree+raw_sql")
        written = json.loads(Path(str(lib) + ".source").read_text(encoding="utf-8"))
        ticks = run(
            [powershell, "-NoProfile", "-Command", "& { (Get-Item -LiteralPath $args[0]).LastWriteTimeUtc.Ticks }", str(lib)],
            self.tmp,
        )
        self.assertEqual(written["mtimeUtcTicks"], int(ticks.stdout.decode().strip()))

    def test_stamp_cli_is_standalone_and_preserves_utf8_and_failures(self) -> None:
        # The installer uses -S. No registry, Git checkout or other project module is needed.
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            script = root / "native_crates.py"
            shutil.copyfile(TOOL, script)
            lib = root / "音 声.dll"
            lib.write_bytes(b"library")

            def stamp(*args: str) -> subprocess.CompletedProcess:
                return run([sys.executable, "-S", str(script), *args], root, check=False)

            self.assertEqual(stamp("stamp-write", str(lib), "tree").returncode, 0)
            self.assertEqual(stamp("stamp-check", "tree", str(lib)).stdout, (str(lib) + "\n").encode())
            lib.write_bytes(b"changed size")
            self.assertEqual(stamp("stamp-check", "tree", str(lib)).returncode, 1)
            # What was copied is not what the stamp names: nothing placed, and not the exit code of an error.
            other = root / "其 他.dll"
            self.assertEqual(stamp("place", "tree", str(lib), str(other)).returncode, 3)
            self.assertEqual(stamp("place", "tree", str(root / "gone.dll"), str(other), "--from-store").returncode, 3)
            self.assertFalse(other.exists())
            self.assertEqual(stamp("place", "tree", str(lib), str(other), "--from-store").returncode, 0)
            self.assertEqual(stamp("stamp-check", "tree", str(other)).returncode, 0)
            for command in ("place", "stamp-write", "stamp-check"):
                bad = stamp(command)
                self.assertEqual(bad.returncode, 1)
                self.assertTrue(bad.stderr.startswith(f"error: usage: {command} ".encode()), bad.stderr)

    def test_stamp_format_is_the_one_native_libs_ps1_has_always_written(self) -> None:
        lib = self.tmp / "x.dll"
        lib.write_bytes(b"x" * 10)
        self.tool("stamp-write", str(lib), "tree+raw_sql")
        stamp = json.loads(Path(str(lib) + ".source").read_text(encoding="utf-8"))
        st = lib.stat()
        self.assertEqual(stamp, {"tree": "tree+raw_sql", "length": 10, "mtimeUtcTicks": st.st_mtime_ns // 100 + _EPOCH_TICKS})
        self.assertEqual(self.tool("stamp-check", "tree+raw_sql", str(lib)).stdout.decode().split(), [str(lib)])
        self.assertEqual(self.tool("stamp-check", "other", str(lib), check=False).returncode, 1)
        # Android .so: the stamp lives outside gradle's jniLibs directory.
        jni = "native/x/prebuilt/android/arm64-v8a/libx.so"
        self.assertEqual(native_crates.stamp_path(jni), "native/x/prebuilt/android-stamps/arm64-v8a/libx.so.source")
        self.tool("place", "tree", str(lib), jni, "--from-store")
        self.assertEqual(
            sorted(p.relative_to(self.tmp / "native/x").as_posix() for p in (self.tmp / "native/x").rglob("*") if p.is_file()),
            ["prebuilt/.placing.lock", "prebuilt/android-stamps/arm64-v8a/libx.so.source", "prebuilt/android/arm64-v8a/libx.so"],
        )
        self.tool("stamp-write", str(lib))
        self.assertFalse(Path(str(lib) + ".source").exists())

    def test_stamp_writes_use_win32_posix_rename(self) -> None:
        # Cross-platform unit test for the Windows kernel32 path in tool/native_crates.py (BUG-6898):
        # plain os.replace() uses classic MoveFileEx. The real calls: test_an_open_reader_blocks_no_rename.
        import ctypes

        opened = []
        closed = []

        class FakeK32:
            def __init__(self) -> None:
                self.rename_calls: List[Any] = []
                self.disp_calls: List[Any] = []
                self.hardlinks: List[Any] = []
                self.deleted: List[str] = []
                self.attrs = 0x80
                self.rename_results: List[int] = [0]
                self.disp_result = 0
                self.last_error = 0

            def CreateFileW(self, path, access, share, sec, disp, flags, template):
                opened.append((path, access, share, disp, flags))
                return 100 + len(opened)

            def CloseHandle(self, handle):
                closed.append(handle)
                return 1

            def SetFileInformationByHandle(self, handle, info_class, buf, size):
                raw = ctypes.string_at(buf, size)
                if info_class == native_crates._WIN32_FILE_RENAME_INFO_EX:
                    self.rename_calls.append((handle, raw))
                    err = self.rename_results.pop(0) if self.rename_results else 0
                    self.last_error = err
                    return 1 if err == 0 else 0
                if info_class == native_crates._WIN32_FILE_DISPOSITION_INFO_EX:
                    self.disp_calls.append((handle, raw))
                    self.last_error = self.disp_result
                    return 1 if self.disp_result == 0 else 0
                raise AssertionError(f"unexpected info_class {info_class}")

            def GetFileAttributesW(self, path):
                return self.attrs

            def CreateHardLinkW(self, new_name, existing_name, sec):
                self.hardlinks.append((new_name, existing_name))
                return 1

            def DeleteFileW(self, path):
                self.deleted.append(path)
                return 1

        k32 = FakeK32()
        with (
            mock.patch.object(native_crates.os, "name", "nt"),
            mock.patch.object(native_crates, "_win32_kernel32", return_value=(k32, -1)),
            mock.patch.object(native_crates, "_win32_last_error", side_effect=lambda: k32.last_error),
        ):
            # 1. _replace_file_atomic encodes FILE_RENAME_INFO with REPLACE_IF_EXISTS | POSIX_SEMANTICS.
            k32.rename_results = [0]
            native_crates._replace_file_atomic("tmp.source", "dst.source")
            self.assertEqual(opened[-1][1], native_crates._WIN32_DELETE | native_crates._WIN32_SYNCHRONIZE)
            self.assertEqual(opened[-1][2], 0x7)
            self.assertEqual(opened[-1][4], native_crates._WIN32_FILE_FLAG_OPEN_REPARSE_POINT)
            _, rename_buf = k32.rename_calls[-1]
            ptr_size = ctypes.sizeof(ctypes.c_void_p)
            self.assertEqual(int.from_bytes(rename_buf[0:4], "little"), 0x3)
            name_len = int.from_bytes(rename_buf[ptr_size * 2 : ptr_size * 2 + 4], "little")
            dst_utf16 = rename_buf[ptr_size * 2 + 4 : ptr_size * 2 + 4 + name_len].decode("utf-16-le")
            self.assertEqual(dst_utf16, os.path.abspath("dst.source"))

            # Non-NTFS errors (1, 50, 87) fall back to os.replace; ERROR_SHARING_VIOLATION (32) raises.
            for err in (1, 50, 87):
                k32.rename_results = [err]
                with mock.patch.object(native_crates.os, "replace") as fallback:
                    native_crates._replace_file_atomic("tmp.source", "dst.source")
                    fallback.assert_called_once()
            k32.rename_results = [32]
            with mock.patch.object(native_crates.os, "replace") as fallback:
                with self.assertRaises(OSError):
                    native_crates._replace_file_atomic("tmp.source", "dst.source")
                fallback.assert_not_called()

            # BUG-6407: ERROR_ACCESS_DENIED (5) runs temporary hard-link swap on writable target and
            # unlinks the temporary link, but refuses read-only targets without creating a hard link.
            k32.hardlinks.clear()
            k32.disp_calls.clear()
            k32.attrs = 0x80
            k32.rename_results = [5, 0]
            native_crates._replace_file_atomic("tmp.source", "dst.source")
            self.assertEqual(len(k32.hardlinks), 1)
            self.assertTrue(k32.hardlinks[0][0].endswith(".old.tmp"))
            self.assertEqual(int.from_bytes(k32.disp_calls[-1][1], "little"), 0x3)

            k32.hardlinks.clear()
            k32.attrs = native_crates._WIN32_FILE_ATTRIBUTE_READONLY
            k32.rename_results = [5]
            with self.assertRaises(OSError):
                native_crates._replace_file_atomic("tmp.source", "dst.source")
            self.assertEqual(k32.hardlinks, [])

            # 2. _remove_file_if_exists uses FileDispositionInfoEx and falls back on non-NTFS.
            k32.disp_calls.clear()
            k32.disp_result = 0
            native_crates._remove_file_if_exists("dst.source")
            self.assertEqual(int.from_bytes(k32.disp_calls[-1][1], "little"), 0x3)
            k32.disp_result = 50
            with mock.patch.object(native_crates.os, "remove") as rm_fallback:
                native_crates._remove_file_if_exists("dst.source")
                rm_fallback.assert_called_once()
            self.assertEqual(len(closed), len(opened))

    def test_an_open_reader_blocks_no_rename(self) -> None:
        # Plain CPython open() lacks FILE_SHARE_DELETE: a reader of the library or the stamp made the rename fail.
        target, new = self.tmp / "a.dll.source", self.tmp / "new.tmp"
        target.write_bytes(b"old")
        new.write_bytes(b"new")
        with native_crates._open_sharing_delete(str(target)) as reader:
            native_crates._replace_file_atomic(str(new), str(target))
            self.assertEqual(target.read_bytes(), b"new")
            native_crates._remove_file_if_exists(str(target))
            self.assertFalse(target.exists())
            self.assertEqual(reader.read(), b"old")
        with self.assertRaises(FileNotFoundError):
            native_crates._open_sharing_delete(str(target))

    def test_library_and_stamp_are_placed_as_one(self) -> None:
        # Sources of one tree, and of two, with different times and sizes, placed from threads (each open of the lock
        # is its own, as from processes), another one stamping what it finds, and readers that must never
        # see a library beside another one's stamp.
        import threading

        lib = str(self.tmp / "native/x/prebuilt/windows-x64/x.dll")
        sources = {}
        for i, tree in enumerate(("one", "one", "two")):
            source = self.tmp / f"source{i}.dll"
            source.write_bytes(str(i).encode() * (64 if tree == "one" else 65))
            os.utime(source, ns=(0, (1_700_000_000 + i * 1000) * 10**9 + 123_456_700))
            sources[str(source)] = tree
        self.assertTrue(native_crates.place("one", next(iter(sources)), lib, source_stamped=False))
        self.assertEqual(os.stat(lib).st_mtime_ns, 1_700_000_000 * 10**9 + 123_456_700)
        stop = threading.Event()
        errors: List[BaseException] = []

        def each(body) -> threading.Thread:
            def run_it() -> None:
                try:
                    body()
                except BaseException as exc:
                    errors.append(exc)

            return threading.Thread(target=run_it)

        def placer(source: str, tree: str) -> None:
            for _ in range(60):
                self.assertTrue(native_crates.place(tree, source, lib, source_stamped=False))

        def reader() -> None:
            seen = self.tmp / f"seen-{threading.get_ident()}.dll"
            while not stop.is_set():
                # A copy taken only when its stamp describes it: the bytes are that tree's.
                for tree, size in (("one", 64), ("two", 65)):
                    if native_crates.place(tree, lib, str(seen), stamp=False):
                        self.assertEqual(seen.stat().st_size, size)

        readers = [each(reader) for _ in range(3)]
        writers = [each(lambda s=s, t=t: placer(s, t)) for s, t in sources.items()]
        for t in readers + writers:
            t.start()
        for t in writers:
            t.join()
        stop.set()
        for t in readers:
            t.join()
        self.assertEqual(errors, [])
        self.assertTrue(native_crates.stamp_holds(lib, {64: "one", 65: "two"}[os.stat(lib).st_size]))

    def test_a_reader_waits_for_the_stamp_of_a_library_that_is_being_placed(self) -> None:
        # Between the two renames the new library is beside the old stamp. Asked then, the answer is the one after.
        import threading

        lib = str(self.tmp / "native/x/prebuilt/windows-x64/x.dll")
        for i, name in enumerate(("a", "b")):
            (self.tmp / name).write_bytes(b"same size")
            os.utime(self.tmp / name, ns=(0, (i + 1) * 10**18))
        self.assertTrue(native_crates.place("tree", str(self.tmp / "a"), lib, source_stamped=False))
        between, go_on = threading.Event(), threading.Event()
        put_stamp = native_crates._put_stamp

        def slowly(*args: str) -> None:
            between.set()
            go_on.wait(30)
            put_stamp(*args)

        answers: List[bool] = []
        with mock.patch.object(native_crates, "_put_stamp", slowly):
            placer = threading.Thread(
                target=native_crates.place, args=("tree", str(self.tmp / "b"), lib), kwargs={"source_stamped": False}
            )
            placer.start()
            self.assertTrue(between.wait(30))
            self.assertFalse(native_crates._stamp_agrees(lib, "tree", lib))
            reader = threading.Thread(target=lambda: answers.append(native_crates.stamp_holds(lib, "tree")))
            reader.start()
            reader.join(0.5)
            self.assertEqual(answers, [])
            go_on.set()
            placer.join()
            reader.join()
        self.assertEqual(answers, [True])

    def test_two_placers_do_not_interleave(self) -> None:
        # The first one stops between its two renames; the second comes along with another library. Interleaved,
        # the second's library ended up beside the first's stamp.
        import threading

        lib = str(self.tmp / "native/x/prebuilt/windows-x64/x.dll")
        for i, name in enumerate(("a", "b")):
            (self.tmp / name).write_bytes(name.encode())
            os.utime(self.tmp / name, ns=(0, (i + 1) * 10**18))
        between, go_on = threading.Event(), threading.Event()
        put_stamp = native_crates._put_stamp

        def first_slowly(*args: str) -> None:
            if not between.is_set():
                between.set()
                go_on.wait(30)
            put_stamp(*args)

        def placer(name: str) -> threading.Thread:
            return threading.Thread(
                target=native_crates.place, args=(name, str(self.tmp / name), lib), kwargs={"source_stamped": False}
            )

        with mock.patch.object(native_crates, "_put_stamp", first_slowly):
            first, second = placer("a"), placer("b")
            first.start()
            self.assertTrue(between.wait(30))
            second.start()
            second.join(0.5)
            self.assertEqual(Path(lib).read_bytes(), b"a")
            go_on.set()
            first.join()
            second.join()
        self.assertEqual(Path(lib).read_bytes(), b"b")
        self.assertTrue(native_crates.stamp_holds(lib, "b"))

    def test_a_copy_of_something_else_than_the_stamp_names_is_not_placed(self) -> None:
        # The source is replaced after it was copied: its stamp is right again by then, about another library.
        source, lib = self.tmp / "s.dll", self.tmp / "d.dll"
        source.write_bytes(b"of another tree")
        real = native_crates.stamp_holds

        def replaced_meanwhile(*args: str, **kwargs: str) -> bool:
            source.write_bytes(b"of the tree")
            native_crates.stamp_write(str(source), "tree")
            return real(*args, **kwargs)

        with mock.patch.object(native_crates, "stamp_holds", replaced_meanwhile):
            self.assertFalse(native_crates.place("tree", str(source), str(lib)))
        self.assertFalse(lib.exists())
        self.assertEqual(list(self.tmp.glob("*.tmp")), [])
        self.assertTrue(native_crates.place("tree", str(source), str(lib)))

    def test_stamp_write_and_check_concurrent_workers(self) -> None:
        # Concurrent stamp-write and stamp-check against the exact same `.source` file must never
        # collide (on Windows this exercises live Win32 FILE_SHARE_DELETE reads + POSIX rename).
        import threading

        lib = self.tmp / "concurrent.dll"
        lib.write_bytes(b"z" * 64)
        tree = "concurrent-tree+raw_sql"
        native_crates.stamp_write(str(lib), tree)
        stop = threading.Event()
        errors: List[BaseException] = []

        def reader() -> None:
            try:
                while not stop.is_set():
                    if not native_crates.stamp_holds(str(lib), tree):
                        raise AssertionError("stamp_holds returned False during concurrent atomic replace")
            except BaseException as exc:
                errors.append(exc)

        def writer() -> None:
            try:
                for _ in range(80):
                    native_crates.stamp_write(str(lib), tree)
            except BaseException as exc:
                errors.append(exc)

        readers = [threading.Thread(target=reader) for _ in range(3)]
        writers = [threading.Thread(target=writer) for _ in range(3)]
        for t in readers + writers:
            t.start()
        for t in writers:
            t.join()
        stop.set()
        for t in readers:
            t.join()
        self.assertEqual(errors, [])
        self.assertTrue(native_crates.stamp_holds(str(lib), tree))


class NativeLibsShTest(FixtureTest):
    """The real tool/native_libs.sh in a throwaway repo: build when the stamps do not match, skip when they
    do, copy from a sibling worktree instead of building, and `--check` is `host-stale`. The build script
    is a fake that only writes the files (and counts its runs): no Rust is compiled."""

    BUILD_SH = """#!/usr/bin/env bash
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
crate="$(basename "$here")"
echo x >> "$here/../../builds.log"
mkdir -p "$here/prebuilt/linux-x64/id_audit"
printf 'lib %s %s\\n' "$crate" "$(cat "$here/src/lib.rs")" > "$here/prebuilt/linux-x64/lib$crate.so"
if [ "${FUSHI_B_ID_AUDIT_VARIANT:-}" = 1 ] && [ "$crate" = fushi_b ]; then
  cp "$here/prebuilt/linux-x64/lib$crate.so" "$here/prebuilt/linux-x64/id_audit/lib$crate.so"
fi
"""

    def setUp(self) -> None:
        super().setUp()
        self.bash = shutil.which("bash")
        if self.bash is None:
            self.skipTest("no bash on this host")
        for name in ("native_libs.sh", "heavy_enter.sh"):
            shutil.copy2(ROOT / "tool" / name, self.tmp / "tool" / name)
        for crate in self.registry["crates"]:
            # C, not Rust: the fake build needs no cargo.
            crate["language"] = "c"
            crate["build"] = {"windows": "b.ps1", "linux": "b.sh", "macos": "b.sh"}
            crate["platforms"] = {
                "linux": {"artifact": f"lib{crate['name']}.so", "required": "always", "bundled_by": "app"},
                "macos": {"artifact": f"lib{crate['name']}.so", "required": "always", "bundled_by": "app"},
            }
            self.write(f"native/{crate['name']}/b.sh", self.BUILD_SH)
            self.write(f"native/{crate['name']}/b.ps1", "throw 'unused'\n")
        self.write_registry()
        self.write(".gitignore", "prebuilt/\nbuilds.log\n")
        self.commit("fake builds")
        self.sibling = Path(tempfile.mkdtemp(prefix="native-libs-sh-sibling-")) / "wt"

    def tearDown(self) -> None:
        shutil.rmtree(self.sibling.parent, ignore_errors=True)
        super().tearDown()

    def sh(self, repo: Path, *args: str, env: Optional[Dict[str, str]] = None) -> subprocess.CompletedProcess:
        assert self.bash is not None
        return run([self.bash, "tool/native_libs.sh", *args], repo, check=False, env=env)

    def check(self, repo: Path) -> str:
        proc = self.sh(repo, "--check")
        self.assertEqual(proc.returncode, 0, proc.stdout.decode() + proc.stderr.decode())
        return proc.stdout.decode().splitlines()[0].split("\t")[1]

    def builds(self, repo: Path) -> int:
        log = repo / "builds.log"
        return len(log.read_text().split()) if log.exists() else 0

    def test_build_skip_rebuild_and_sibling_copy(self) -> None:
        if sys.platform == "darwin":
            prebuilt = "macos"
        else:
            prebuilt = "linux-x64"
        if prebuilt != "linux-x64":
            self.skipTest("the fake build writes linux-x64")
        if sys.platform == "win32":
            # CreateProcess looks in System32 (where WSL puts a bash.exe) and the working directory before PATH.
            # A machine without WSL finds this one instead: the script must start the bash it runs in, by its path.
            shutil.copy2(Path(os.environ["SYSTEMROOT"]) / "System32" / "where.exe", self.tmp / "bash.exe")
        self.assertEqual(self.check(self.tmp), "prepare")
        env = clean_env()
        env.pop("NODEFAULTCURRENTDIRECTORYINEXEPATH", None)  # set, it leaves the working directory out
        done = self.sh(self.tmp, env=env)
        self.assertEqual(done.returncode, 0, done.stdout.decode() + done.stderr.decode())
        self.assertEqual(self.builds(self.tmp), 2)
        self.assertEqual(self.check(self.tmp), "fresh")
        # Stamps match: nothing is built.
        self.assertEqual(self.sh(self.tmp).returncode, 0)
        self.assertEqual(self.builds(self.tmp), 2)
        # A sibling worktree on the same source copies instead of building.
        self.git("worktree", "add", "-q", "--detach", str(self.sibling))
        copied = self.sh(self.sibling)
        self.assertEqual(copied.returncode, 0, copied.stdout.decode() + copied.stderr.decode())
        self.assertEqual(self.builds(self.sibling), 0)
        self.assertIn("copied from", copied.stdout.decode())
        self.assertEqual(self.check(self.sibling), "fresh")
        # So does one on a machine where no worktree has them any more: they are in its store.
        self.git("worktree", "remove", "--force", str(self.sibling))
        shutil.rmtree(self.tmp / "native/fushi_a/prebuilt")
        shutil.rmtree(self.tmp / "native/fushi_b/prebuilt")
        self.assertEqual(self.sh(self.tmp).returncode, 0)
        self.assertEqual(self.builds(self.tmp), 2)
        self.assertEqual(self.check(self.tmp), "fresh")
        # The source moves on: the check says stale, preparing rebuilds only what changed.
        self.write("native/fushi_b/src/lib.rs", "// kernel change\n")
        self.commit("kernel change")
        self.assertEqual(self.check(self.tmp), "prepare")
        self.assertEqual(self.sh(self.tmp).returncode, 0)
        self.assertEqual(self.builds(self.tmp), 3)
        self.assertEqual(self.check(self.tmp), "fresh")
        self.assertIn(b"kernel change", (self.tmp / "native/fushi_b/prebuilt/linux-x64/id_audit/libfushi_b.so").read_bytes())

    def test_release_omits_audit_and_clears_both_test_stamps(self) -> None:
        # A release consumes the plain library only. A following test run
        # must not trust a previous test stamp for either output.
        self.registry["crates"][1]["language"] = "rust"
        self.write_registry()
        self.write("fakebin/cargo", "#!/bin/sh\nexit 99\n")
        (self.tmp / "fakebin/cargo").chmod(0o755)
        self.write("native/fushi_b/b.sh", self.BUILD_SH + """
test -z "$FUSHI_B_FEATURES" && test -z "$FUSHI_B_ID_AUDIT_VARIANT" || exit 9
""")
        self.commit("release fixture")
        platform = "macos" if sys.platform == "darwin" else "linux"
        paths = self.tool("host-local-libs", platform, "fushi_b").stdout.decode().splitlines()
        self.assertEqual(len(paths), 2)
        stamps = [self.tmp / (row.split("\t")[1] + ".source") for row in paths]
        for stamp in stamps:
            stamp.parent.mkdir(parents=True, exist_ok=True)
            stamp.write_text("old", encoding="utf-8")
        env = clean_env()
        env.update(FUSHI_B_FEATURES="raw_sql", FUSHI_B_ID_AUDIT_VARIANT="1")
        result = run([self.bash, "-c", 'export PATH="$PWD/fakebin:$PATH"; bash tool/native_libs.sh --release'],
                     self.tmp, check=False, env=env)
        self.assertEqual(result.returncode, 0, result.stdout.decode() + result.stderr.decode())
        self.assertEqual(self.builds(self.tmp), 1)
        outputs = self.tmp / "native/fushi_b/prebuilt/linux-x64"
        self.assertTrue((outputs / "libfushi_b.so").exists())
        self.assertFalse((outputs / "id_audit/libfushi_b.so").exists())
        self.assertFalse(any(stamp.exists() for stamp in stamps))

    def test_source_that_changes_while_it_is_built_is_nobodys(self) -> None:
        self.write("native/fushi_b/b.sh", self.BUILD_SH + 'echo "// edited meanwhile" > "$here/src/lib.rs"\n')
        self.commit("edits its source")
        done = self.sh(self.tmp)
        self.assertEqual(done.returncode, 0, done.stdout.decode() + done.stderr.decode())
        self.assertIn(b"changed while it was being built", done.stdout)
        self.assertTrue((self.store / "native/fushi_a").exists())
        self.assertFalse((self.store / "native/fushi_b").exists())
        self.git("checkout", "--", "native/fushi_b/src/lib.rs")
        self.assertEqual(self.check(self.tmp), "prepare")

    def test_build_failure_fails(self) -> None:
        self.write("native/fushi_a/b.sh", "#!/usr/bin/env bash\nexit 7\n")
        self.commit("broken build")
        self.assertNotEqual(self.sh(self.tmp).returncode, 0)
        self.assertEqual(self.check(self.tmp), "prepare")

    def test_outside_a_git_work_tree_everything_is_built_unstamped(self) -> None:
        # A source copy (the Docker volume of tool/linux/*_in_docker.sh) has no .git and so no source key:
        # nothing can be skipped or stamped, everything is built.
        if not (self.tmp / ".git").is_dir():
            self.skipTest("fixture is not a plain git repo")
        shutil.rmtree(self.tmp / ".git", onerror=lambda f, path, _: (os.chmod(path, 0o700), f(path)))
        done = self.sh(self.tmp)
        self.assertEqual(done.returncode, 0, done.stdout.decode() + done.stderr.decode())
        self.assertIn(b"not a git work tree", done.stdout)
        self.assertEqual(self.builds(self.tmp), 2)
        self.assertFalse((self.tmp / "native/fushi_a/prebuilt/linux-x64/libfushi_a.so.source").exists())

    def test_key_failure_other_than_dirty_fails(self) -> None:
        # `key --require-clean` exits 3 only for uncommitted changes (build from the work tree, unstamped);
        # any other failure -- here a registry input that no longer exists -- must stop, not build unstamped.
        self.registry["crates"][1]["external_sources"] = ["native/fushi_a/src/gone.rs"]
        self.write_registry()
        self.commit("dangling external source")
        done = self.sh(self.tmp)
        self.assertNotEqual(done.returncode, 0)
        self.assertIn(b"key fushi_b failed", done.stderr)
        self.assertNotIn(b"uncommitted", done.stdout + done.stderr)

    def test_sibling_copy_skips_self_through_symlink(self) -> None:
        # Path alias regression (same class as BUG-6898): copy_from_sibling must exclude $ROOT_DIR
        # even when invoked through a symlink pointing at the same worktree.
        platform = "macos" if sys.platform == "darwin" else "linux"
        prebuilt = "macos" if platform == "macos" else "linux-x64"
        self.write(
            "native/fushi_a/b.sh",
            f"#!/usr/bin/env bash\nset -eu\nmkdir -p \"$(dirname \"$0\")/prebuilt/{prebuilt}\"\n"
            f"printf 'fresh' > \"$(dirname \"$0\")/prebuilt/{prebuilt}/libfushi_a.so\"\n",
        )
        self.commit("portable fake build")
        alias = Path(tempfile.mkdtemp(prefix="native-libs-sh-alias-")) / "wt-link"
        self.addCleanup(shutil.rmtree, alias.parent, ignore_errors=True)
        try:
            os.symlink(self.tmp, alias, target_is_directory=True)
        except OSError:
            self.skipTest("symlinks unavailable on this host")
        rel = f"native/fushi_a/prebuilt/{prebuilt}/libfushi_a.so"
        lib = self.tmp / rel
        lib.parent.mkdir(parents=True, exist_ok=True)
        lib.write_bytes(b"self-lib")
        # Stamp self for an unrelated tree: copy_from_sibling invoked with $alias must skip self
        # (not return self as a sibling!).
        self.tool("stamp-write", str(lib), "other-tree")
        assert self.bash is not None
        probe = (
            f'ROOT_DIR="{alias}"; py="{sys.executable}"; '
            'nc() { "$py" "$ROOT_DIR/tool/native_crates.py" "$@"; }; '
            'eval "$(sed -n -e \'/^placed()/,/^}/p\' -e \'/^copy_from_sibling()/,/^}/p\' "$ROOT_DIR/tool/native_libs.sh")"; '
            f'if copy_from_sibling "{rel}" "other-tree"; then echo SELF_COPIED; exit 1; fi'
        )
        done = run([self.bash, "-c", probe], alias, check=False)
        self.assertEqual(done.returncode, 0, done.stdout.decode() + done.stderr.decode())


if __name__ == "__main__":
    unittest.main()
