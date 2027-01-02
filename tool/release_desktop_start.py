#!/usr/bin/env python3
"""Starts the Windows, macOS, iOS and Linux builds of a commit that passed the release gate.

A push creates a run of release-desktop.yml as well, whose jobs are all skipped the first
time. Once release.yml has written `release-gate` for the commit it runs this, and this runs
that run again: now the jobs do build. So only commits whose packages may go out are built,
they queue among themselves (the newest waits, the one that builds is left alone), and the next
commit's tests do not wait for them. A run that is run again keeps the event, the commit and
the ref of its push. A release that someone asks for does not come this way: it builds at once.

Nothing is started when no change since the last commit whose packages went out belongs in
them: only tests, say. Not since the last push, nor since the last commit that was built: a
change whose own commit published nothing still has to get into some package. Any doubt builds.

While debug builds are paused (FUSHI_PAUSE_DEBUG_RELEASE) release.yml does not get here. A run
started just as the pause begins skips its jobs once more, which is green and harmless. Runs of
that time published nothing, so the first commit after the pause is compared with the last debug
packages before it.

Exit code 1 when the builds were wanted and not started. The gate is written by then, so this
only turns the job red: run it again.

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
    "tool/ios_strip_local_symbols.sh",
    "tool/ios_sign_archive.py",
    "tool/ios_store_scan.py",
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
# The run of the push is as old as the one this is part of: no more than a late answer.
WAIT_SECONDS = 60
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


def building(run: Dict[str, Any]) -> bool:
    return run["status"] != "completed" and run["run_attempt"] > 1


def shipped(api: Api, repo: str, run: Dict[str, Any]) -> bool:
    """Every platform was built and `publish` ran, which it does for a commit with the gate only.

    The run alone does not say so: on a push without the gate it ends green and publishes nothing.
    """
    if run["status"] != "completed" or run["conclusion"] != "success":
        return False
    jobs = api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
    return any(j["name"] == "publish" and j["conclusion"] == "success" for j in jobs)


def due(api: Api, repo: str, sha: str, earlier: List[Dict[str, Any]]) -> bool:
    base = next((r["head_sha"] for r in earlier if shipped(api, repo, r)), None)
    if base is None:
        print("no recent push published desktop packages")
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


def launch(repo: str, run: Dict[str, Any]) -> None:
    """The one place that knows how the builds of a push are started."""
    gh_api(f"repos/{repo}/actions/runs/{run['id']}/rerun", "POST")


def start(api: Api, go: Callable[[str, Dict[str, Any]], None], repo: str, branch: str, sha: str,
          clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep) -> bool:
    """True when this started the builds of [sha]."""
    deadline = clock() + WAIT_SECONDS
    while True:
        runs = pushes(api, repo, branch)
        mine = next((r for r in runs if r["head_sha"] == sha), None)
        if mine is not None and (mine["status"] == "completed" or building(mine)):
            break
        if clock() >= deadline:
            raise RuntimeError("the run of this push " + ("does not end" if mine else "did not appear"))
        sleep(POLL_SECONDS)
    if building(mine) or shipped(api, repo, mine):
        print(f"run {mine['id']} is at it already: {mine['status']}")
        return False
    try:
        wanted = due(api, repo, sha, [r for r in runs if r["id"] < mine["id"]])
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"cannot tell what changed: {error!r}")
        wanted = True
    if wanted:
        go(repo, mine)
        print(f"started run {mine['id']}")
    return wanted


def main() -> int:
    env = os.environ
    try:
        start(gh_api, launch, env["GITHUB_REPOSITORY"], env["GITHUB_REF_NAME"], env["GITHUB_SHA"])
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError, RuntimeError) as error:
        said = (getattr(error, "stderr", None) or b"").decode("utf-8", "replace").strip()
        print(f"::error title=Desktop builds::not started for {env.get('GITHUB_SHA')}: {error!r} {said}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
