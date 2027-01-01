#!/usr/bin/env python3
"""Starts the Windows, macOS, iOS and Linux builds of the commit release.yml has taken up.

A push creates a run of release-desktop.yml as well, whose jobs are all skipped the first
time. release.yml runs this once it is under way for that commit, and it runs that run again:
now the jobs do build. So only commits whose tests run get desktop packages, they queue among
themselves (the newest waits, the one that builds is left alone), and the next commit's tests
do not wait for them. A run that is run again keeps the event, the commit and the ref of its
push.

Nothing is started when no change since the last commit that was built goes into those
packages: only tests, say. A run of release.yml can stand for several pushes (a waiting one is
replaced by the next), so it is everything since then that counts, not this push alone. Any
doubt about it builds.

Whatever goes wrong is an error on the run and no reason to stop the tests: exit code 0.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_REF_NAME, GH_TOKEN (gh, actions: write).
Tests: tool/release_desktop_start_test.py; the list is held against what release-desktop.yml
uses by fushi/test/build/release_workflow_path_filter_guard_test.dart.
"""
import json
import os
import re
import subprocess
import sys
import time
from typing import Any, Callable, Dict, Iterable, List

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
    "tool/release_desktop_start.py",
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
# How long the run of the push may take to appear and to skip its jobs.
WAIT_SECONDS = 180
POLL_SECONDS = 5
# One compare answer lists this many files at most.
COMPARE_FILES = 300


def gh_api(path: str, method: str = "GET") -> Any:
    out = subprocess.run(["gh", "api", "-X", method, path], check=True, capture_output=True, timeout=60).stdout
    return json.loads(out) if out.strip() else None


def matches(path: str, patterns: Iterable[str] = DESKTOP_INPUTS) -> bool:
    hit = False
    for pattern in patterns:
        glob = pattern.lstrip("!")
        parts = [".*" if p == "**" else "[^/]*" if p == "*" else re.escape(p) for p in re.split(r"(\*\*|\*)", glob)]
        if re.fullmatch("".join(parts), path):
            hit = not pattern.startswith("!")
    return hit


def pushes(api: Api, repo: str, branch: str) -> List[Dict[str, Any]]:
    """The runs of release-desktop.yml that pushes to [branch] made, newest first."""
    # Compared here as well: with branch= the API has served stale lists.
    runs = api(f"repos/{repo}/actions/workflows/release-desktop.yml/runs?event=push&per_page=100")["workflow_runs"]
    return sorted((r for r in runs if r["event"] == "push" and r["head_branch"] == branch),
                  key=lambda r: r["id"], reverse=True)


def started(run: Dict[str, Any]) -> bool:
    """It builds, waits to build, or has built to an end."""
    if run["status"] != "completed":
        return run["run_attempt"] > 1
    return run["conclusion"] in ("success", "failure", "timed_out")


def due(api: Api, repo: str, sha: str, earlier: List[Dict[str, Any]]) -> bool:
    base = next((r["head_sha"] for r in earlier if started(r)), None)
    if base is None:
        print("no recent push built the desktop packages")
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


def start(api: Api, rerun: Callable[[str], Any], repo: str, branch: str, sha: str,
          clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep) -> bool:
    """True when this started the builds of [sha]."""
    deadline = clock() + WAIT_SECONDS
    while True:
        runs = pushes(api, repo, branch)
        mine = next((r for r in runs if r["head_sha"] == sha), None)
        if mine is not None and (started(mine) or mine["status"] == "completed"):
            break
        if clock() >= deadline:
            raise RuntimeError("the run of this push " + ("does not end" if mine else "did not appear"))
        sleep(POLL_SECONDS)
    if started(mine) and mine["conclusion"] in (None, "success"):
        print(f"run {mine['id']} is at it already: {mine['status']}")
        return False
    try:
        wanted = due(api, repo, sha, [r for r in runs if r["id"] < mine["id"]])
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"cannot tell what changed: {error!r}")
        wanted = True
    if wanted:
        rerun(f"repos/{repo}/actions/runs/{mine['id']}/rerun")
        print(f"started run {mine['id']}")
    return wanted


def main() -> int:
    env = os.environ
    try:
        start(gh_api, lambda path: gh_api(path, "POST"), env["GITHUB_REPOSITORY"], env["GITHUB_REF_NAME"], env["GITHUB_SHA"])
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError, RuntimeError) as error:
        said = (getattr(error, "stderr", None) or b"").decode("utf-8", "replace").strip()
        print(f"::error title=Desktop builds::not started for {env.get('GITHUB_SHA')}: {error!r} {said}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
