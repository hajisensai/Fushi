#!/usr/bin/env python3
"""Does this push need the Windows, macOS, iOS and Linux packages built?

release.yml builds them for the same commit (its `desktop` job calls release-desktop.yml).
It also runs for pushes that only its tests care about; those build no desktop packages, as
before, when release-desktop.yml had a path filter of its own. A run of release.yml can stand
for several pushes (a waiting one is replaced by the next), so what counts is everything
since the last run of this branch that built them, not this push alone.

Writes due=true / due=false to $GITHUB_OUTPUT. Any doubt is true.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_REF_NAME, GITHUB_RUN_ID, GH_TOKEN (gh).
Tests: tool/release_desktop_due_test.py; the list is held against what release-desktop.yml
uses by fushi/test/build/release_workflow_path_filter_guard_test.dart.
"""
import json
import os
import re
import subprocess
import sys
from typing import Any, Callable, Iterable, Optional

Api = Callable[[str], Any]

# In the order and with the meaning of an `on.push.paths` list: the last match decides.
DESKTOP_INPUTS = [
    "fushi/**",
    "packages/**",
    "native/**",
    "ci/**",
    "tool/check_release_policy.ps1",
    "tool/release_sequence.sh",
    "tool/release_gate.py",
    "tool/release_desktop_due.py",
    "tool/release_promote.py",
    "tool/release_relabel.py",
    "tool/publish_update_manifest.sh",
    "tool/publish_debug_pulse.sh",
    "tool/merge_update_manifest.py",
    "tool/sign_update_manifest.py",
    "tool/gen_debug_pulse.py",
    "tool/feedback_mark_released.sh",
    "tool/bump_rolling_release_tag.sh",
    "tool/notarize_submit.sh",
    "tool/mihon/**",
    "tool/ffmpeg-unified/**",
    "tool/linux/**",
    "tool/sign_windows_release.ps1",
    "tool/simplysign_connect.ps1",
    "third_party/**",
    "tool/vendored_binaries.json",
    "tool/vendored_binaries.py",
    ".github/actions/fetch-vendored-binaries/**",
    "tools/build_magpie_slim.ps1",
    "tools/bundle_7za.ps1",
    ".github/workflows/release-desktop.yml",
    ".github/workflows/_build-windows.yml",
    ".github/workflows/_build-macos.yml",
    ".github/workflows/_build-ios.yml",
    ".github/workflows/_build-linux.yml",
    ".github/actions/resolve-desktop-channel/**",
    ".github/actions/build-libtorrent-windows/**",
    ".github/actions/build-mihon-windows/**",
    ".github/actions/build-galgame-helper/**",
    ".github/actions/build-libtorrent-macos/**",
    ".github/actions/build-mihon-macos/**",
    ".github/actions/setup-fushi-flutter/**",
    ".github/actions/setup-fushi-rust/**",
    ".github/actions/setup-fushi-native/**",
    "rust-toolchain.toml",
    ".github/workflows/release.yml",
    ".github/actions/provide-baked-secrets/**",
    ".github/actions/gen-i18n/**",
    ".github/actions/setup-fushi-anki-sync/**",
    ".github/actions/native-artifact-store/**",
    ".github/actions/native-store-names/**",
    ".github/actions/pdfium-hook-cache/**",
    ".github/actions/ensure-linux-swap/**",
    ".github/actions/ensure-unzip/**",
    "pubspec.yaml",
    "pubspec.lock",
    "tool/native_crates.py",
    "tool/native_release_store.py",
    # The headless server is not in these packages.
    "!packages/fushi_server/**",
    # Nothing here ships in an app or runs while the packages are published.
    "!fushi/test/**",
    "!fushi/tool/sched/**",
    "!fushi/tool/sched.dart",
    "!fushi/tool/local_gate.dart",
    "!fushi/tool/dist_test.dart",
    "!fushi/tool/test_flow/hosted_queue.dart",
]
# One compare answer lists this many files at most.
COMPARE_FILES = 300


def gh_api(path: str) -> Any:
    return json.loads(subprocess.run(["gh", "api", path], check=True, capture_output=True, timeout=60).stdout)


def matches(path: str, patterns: Iterable[str] = DESKTOP_INPUTS) -> bool:
    hit = False
    for pattern in patterns:
        glob = pattern.lstrip("!")
        parts = [".*" if p == "**" else "[^/]*" if p == "*" else re.escape(p) for p in re.split(r"(\*\*|\*)", glob)]
        if re.fullmatch("".join(parts), path):
            hit = not pattern.startswith("!")
    return hit


def last_built(api: Api, repo: str, branch: str, run_id: int) -> Optional[str]:
    """The commit of the newest earlier run whose desktop builds ran to an end."""
    runs = api(f"repos/{repo}/actions/workflows/release.yml/runs?event=push&branch={branch}&per_page=30")["workflow_runs"]
    for run in sorted(runs, key=lambda r: r["id"], reverse=True):
        if run["id"] >= run_id or run["event"] != "push" or run["head_branch"] != branch or run["conclusion"] == "cancelled":
            continue
        jobs = api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
        if any(j["name"].startswith("desktop / ") and j["conclusion"] in ("success", "failure") for j in jobs):
            return run["head_sha"]
    return None


def due(api: Api, repo: str, branch: str, sha: str, run_id: int) -> bool:
    base = last_built(api, repo, branch, run_id)
    if base is None:
        print("no recent run built the desktop packages")
        return True
    change = api(f"repos/{repo}/compare/{base}...{sha}?per_page=1")
    files = change["files"]
    if change["status"] not in ("ahead", "identical") or len(files) >= COMPARE_FILES:
        print(f"cannot tell what changed since {base}: {change['status']}, {len(files)} files")
        return True
    paths = [p for f in files for p in (f["filename"], f.get("previous_filename")) if p]
    hit = next((p for p in paths if matches(p)), None)
    print(f"since {base}: {len(files)} files, " + (f"among them {hit}" if hit else "none of them in a desktop package"))
    return hit is not None


def main() -> int:
    env = os.environ
    try:
        answer = due(gh_api, env["GITHUB_REPOSITORY"], env["GITHUB_REF_NAME"], env["GITHUB_SHA"], int(env["GITHUB_RUN_ID"]))
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"::warning title=Desktop packages::cannot read GitHub, building them: {error!r}")
        answer = True
    with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"due={'true' if answer else 'false'}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
