#!/usr/bin/env python3
"""Decide what the next automatic fushi_server release should be.

Called by the `plan` job of `.github/workflows/release-server.yml` when the
caller (hajisensai/fushi-server's thin `release.yml`, run on a schedule) passes
`channel: auto`. Cross-repository events need a PAT, so the server repo polls the
app repo instead and follows its three channels:

* formal: the app's `releases/latest` (`v<x.y.z>`) has no server release with the
  same tag yet;
* beta:   the app's newest `v<x.y.z>-beta.<seq>` prerelease has no server release
  with the same tag yet;
* debug:  the newest publishable `develop` commit moved past the commit the server's rolling `debug-rolling`
  release was built from (recorded as `source-sha: <sha>` in its body), and the
  change is not docs-only. Skipped while the debug channel is paused
  (`FUSHI_PAUSE_DEBUG_RELEASE` = 'true', the switch release.yml /
  release-desktop.yml use for the app's push-triggered debug builds); formal and
  beta keep flowing.

An app release whose commit does not contain SERVER_BUILD_FLOOR is never a
candidate: its source predates what this workflow builds (no server bundle
scripts, older Flutter pin), so it cannot produce a server package at all.

Nothing is published from a commit whose tests are not green (2026-12-30, merging
no longer waits for CI): see `release_gate`. It holds for explicit channels too.

One target per run, in that order, so a run is one ordinary linear release.
A target whose build already failed FAIL_LIMIT times in recent runs is skipped
with a warning (the job names carry `[target:<key>]`), so a broken source tag is
not rebuilt every half hour; dispatch it manually once fixed.

Outputs (GITHUB_OUTPUT): channel (empty = nothing to do), source_ref, tag_name,
reason. Other channels pass straight through.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from typing import Callable, Dict, List, Optional

DEBUG_TAG = "debug-rolling"
FAIL_LIMIT = 2
BETA_TAG = re.compile(r"^v\d+(\.\d+)*-beta\.(\d+)$")
FORMAL_TAG = re.compile(r"^v\d+(\.\d+)*$")
FULL_SHA = re.compile(r"^[0-9a-f]{40}$")
SOURCE_SHA_MARK = re.compile(r"source-sha: ([0-9a-f]{40})")
TARGET_MARK = re.compile(r"\[target:([^\]]+)\]")
# Paths that never reach the server bundle. fushi/ is the app; the server only
# reads fushi/.fvmrc (SDK), pubspec.yaml (version) and assets/transforms.
IRRELEVANT_PATH = re.compile(
    r"^(docs/|.*\.md$|fushi/(?!\.fvmrc$|pubspec\.yaml$|assets/transforms/))"
)
# GitHub's compare API lists at most 300 files; a full list means "maybe more".
COMPARE_FILE_CAP = 300
# Oldest develop commit release-server.yml can build: the commit that added the
# `verify` subcommand of packages/fushi_server/tool/build_windows_bundle.ps1 (#4722).
# The windows job checks the bundle against the source tree's required-file list
# (like the linux job's build_linux_bundle.sh verify); older sources have no such
# subcommand. Previous floor: #4696 (1c843530d0, build_windows_bundle.ps1 prepare:
# the patched packages became path overrides on links that must exist before pub
# get). Before that: #3400 (283a920286, Flutter 3.50.0 pin + build_linux_bundle.sh);
# app v3.3.0 (a2638e03) predates even that (fushi-server run 45491284403). Bump
# this with any change that stops the workflow from building older sources (the
# floor must be a commit that has the new contract; it cannot name itself, so it is
# set in the commit right after, merged together).
SERVER_BUILD_FLOOR = "b3381069b81c77c5c25cc12ae762a4379e7f477e"

# endpoint -> parsed JSON, or None when the API answers 404.
Fetch = Callable[[str], Optional[object]]


@dataclass(frozen=True)
class Plan:
    channel: str  # '' = nothing to release
    source_ref: str = ""
    tag_name: str = ""
    reason: str = ""


def target_key(channel: str, tag: str, sha: str) -> str:
    """The `[target:<key>]` marker the release jobs put in their names."""
    return "debug@" + sha[:12] if channel == "debug" else tag


def debug_change_is_relevant(compare: Optional[object]) -> bool:
    """True unless the compare result proves only docs / app-only files changed."""
    if not isinstance(compare, dict) or compare.get("status") != "ahead":
        return True  # unknown base (history rewrite, deleted sha): rebuild
    files = compare.get("files")
    if not isinstance(files, list) or not files or len(files) >= COMPARE_FILE_CAP:
        return True
    for f in files:
        name = f.get("filename") if isinstance(f, dict) else None
        if not isinstance(name, str) or not IRRELEVANT_PATH.match(name):
            return True
    return False


def _resolve_sha(fetch: Fetch, source_repo: str, release: dict) -> str:
    commitish = release.get("target_commitish")
    if isinstance(commitish, str) and FULL_SHA.match(commitish):
        return commitish
    commit = fetch(f"repos/{source_repo}/commits/{release['tag_name']}")
    sha = commit.get("sha") if isinstance(commit, dict) else None
    if not isinstance(sha, str) or not FULL_SHA.match(sha):
        raise RuntimeError(f"cannot resolve commit of {release['tag_name']}")
    return sha


def source_is_buildable(fetch: Fetch, source_repo: str, sha: str) -> bool:
    """True when `sha` contains SERVER_BUILD_FLOOR (unknown compare = not provable)."""
    compare = fetch(f"repos/{source_repo}/compare/{SERVER_BUILD_FLOOR}...{sha}")
    return isinstance(compare, dict) and compare.get("status") in ("ahead", "identical")


def _develop_pushes(fetch: Fetch, source_repo: str, workflow: str) -> List[dict]:
    """The newest runs of `workflow` for pushes to develop, newest first."""
    got = fetch(
        f"repos/{source_repo}/actions/workflows/{workflow}/runs"
        "?branch=develop&event=push&per_page=20"
    )
    return got.get("workflow_runs", []) if isinstance(got, dict) else []


def _server_gate_run(fetch: Fetch, source_repo: str, sha: str) -> Optional[dict]:
    """The server-gate.yml run that speaks for `sha`: its own, else that of the
    nearest develop commit before it (the gate only runs when its paths change)."""
    got = fetch(
        f"repos/{source_repo}/actions/workflows/server-gate.yml/runs?head_sha={sha}&per_page=100"
    )
    for run in got.get("workflow_runs", []) if isinstance(got, dict) else []:  # newest first
        # A pull request run tested the PR's merge, not necessarily this commit.
        if run.get("event") != "pull_request":
            return run
    for run in _develop_pushes(fetch, source_repo, "server-gate.yml"):
        compare = fetch(f"repos/{source_repo}/compare/{run['head_sha']}...{sha}")
        if isinstance(compare, dict) and compare.get("status") in ("ahead", "identical"):
            return run
    return None


def release_gate(fetch: Fetch, source_repo: str, sha: str) -> str:
    """Why `sha` may not be published, or '' when it may.

    Both must be proven, and a missing result is not a green one: release.yml
    tested the commit and marked it with the status `release-gate`, and the
    server's own gate (server-gate.yml, which release.yml does not cover) is
    green as of that commit.
    """
    status = fetch(f"repos/{source_repo}/commits/{sha}/status?per_page=100")
    statuses = status.get("statuses", []) if isinstance(status, dict) else []
    if not any(s.get("context") == "release-gate" and s.get("state") == "success" for s in statuses):
        return "it carries no release-gate mark: release.yml's tests are not (yet) green on it"
    server = _server_gate_run(fetch, source_repo, sha)
    if server is None:
        return "no server-gate.yml run covers it (dispatch server-gate.yml on it)"
    if server.get("conclusion") != "success":
        return f"server-gate.yml is {server.get('conclusion') or server.get('status')} as of it"
    return ""


def newest_publishable(fetch: Fetch, source_repo: str) -> Optional[str]:
    """The newest commit pushed to develop that passes `release_gate`."""
    seen: List[str] = []
    for run in _develop_pushes(fetch, source_repo, "release.yml"):
        sha = run["head_sha"]
        if sha in seen:
            continue
        seen.append(sha)
        if not release_gate(fetch, source_repo, sha):
            return sha
    return None


def _newest_beta(releases: object) -> Optional[dict]:
    best: Optional[dict] = None
    best_seq = -1
    for r in releases if isinstance(releases, list) else []:
        if not isinstance(r, dict) or r.get("draft") or not r.get("prerelease"):
            continue
        m = BETA_TAG.match(str(r.get("tag_name", "")))
        if m and int(m.group(2)) > best_seq:
            best, best_seq = r, int(m.group(2))
    return best


def plan_auto(
    fetch: Fetch,
    failures: Dict[str, int],
    source_repo: str,
    caller_repo: str,
    warn: Callable[[str], None],
    pause_debug: bool = False,
) -> Plan:
    def has_server_release(tag: str) -> bool:
        return fetch(f"repos/{caller_repo}/releases/tags/{tag}") is not None

    def gave_up(key: str) -> bool:
        if failures.get(key, 0) >= FAIL_LIMIT:
            warn(
                f"{key} failed {failures[key]} times in recent runs; skipped. "
                "Fix the cause, then dispatch it manually."
            )
            return True
        return False

    def candidate(channel: str, release: dict) -> Optional[Plan]:
        tag = release["tag_name"]
        if has_server_release(tag) or gave_up(tag):
            return None
        sha = _resolve_sha(fetch, source_repo, release)
        if not source_is_buildable(fetch, source_repo, sha):
            warn(
                f"app {channel} {tag} ({sha[:12]}) predates the server build floor "
                f"{SERVER_BUILD_FLOOR[:12]}; skipped (its source cannot build fushi_server)."
            )
            return None
        blocked = release_gate(fetch, source_repo, sha)
        if blocked:
            warn(f"app {channel} {tag} ({sha[:12]}) is held back: {blocked}.")
            return None
        return Plan(channel, sha, tag, f"app {channel} {tag} has no server release")

    latest = fetch(f"repos/{source_repo}/releases/latest")
    if (
        isinstance(latest, dict)
        and not latest.get("draft")
        and not latest.get("prerelease")
        and FORMAL_TAG.match(str(latest.get("tag_name", "")))
    ):
        plan = candidate("formal", latest)
        if plan is not None:
            return plan

    beta = _newest_beta(fetch(f"repos/{source_repo}/releases?per_page=50"))
    if beta is not None:
        plan = candidate("beta", beta)
        if plan is not None:
            return plan

    if pause_debug:
        return Plan("", reason="debug channel paused (FUSHI_PAUSE_DEBUG_RELEASE=true)")

    head = newest_publishable(fetch, source_repo)
    if head is None:
        return Plan("", reason="no recent develop commit passed the release gate")
    rolling = fetch(f"repos/{caller_repo}/releases/tags/{DEBUG_TAG}")
    mark = SOURCE_SHA_MARK.search(str(rolling.get("body") or "")) if isinstance(rolling, dict) else None
    last = mark.group(1) if mark else None
    if last == head:
        return Plan("", reason=f"debug is current ({head[:12]})")
    if gave_up(target_key("debug", "", head)):
        return Plan("", reason="debug head keeps failing")
    compare = fetch(f"repos/{source_repo}/compare/{last}...{head}") if last else None
    if isinstance(compare, dict) and compare.get("status") == "behind":
        return Plan("", reason=f"debug already has {last[:12]}, newer than {head[:12]}")
    if last is not None and not debug_change_is_relevant(compare):
        return Plan("", reason=f"{last[:12]}..{head[:12]} touches nothing the server ships")
    return Plan("debug", head, "", f"develop moved to {head[:12]}")


def count_failures(fetch: Fetch, caller_repo: str, workflow_file: str) -> Dict[str, int]:
    """How many recent failed runs of the calling workflow failed each target."""
    runs = fetch(
        f"repos/{caller_repo}/actions/workflows/{workflow_file}/runs?status=failure&per_page=10"
    )
    counts: Dict[str, int] = {}
    for run in (runs or {}).get("workflow_runs", []) if isinstance(runs, dict) else []:
        jobs = fetch(f"repos/{caller_repo}/actions/runs/{run['id']}/jobs?per_page=100")
        keys = set()
        for job in (jobs or {}).get("jobs", []) if isinstance(jobs, dict) else []:
            if job.get("conclusion") != "failure":
                continue
            m = TARGET_MARK.search(str(job.get("name", "")))
            if m:
                keys.add(m.group(1))
        for k in keys:
            counts[k] = counts.get(k, 0) + 1
    return counts


def workflow_file_of(workflow_ref: str) -> str:
    """`owner/repo/.github/workflows/release.yml@refs/heads/main` -> `release.yml`."""
    m = re.match(r"^[^/]+/[^/]+/\.github/workflows/([^@]+)@", workflow_ref)
    if not m:
        raise RuntimeError(f"unexpected workflow ref {workflow_ref!r}")
    return m.group(1)


def gh_fetch(endpoint: str) -> Optional[object]:
    proc = subprocess.run(
        ["gh", "api", endpoint], capture_output=True, text=True, encoding="utf-8"
    )
    if proc.returncode == 0:
        return json.loads(proc.stdout)
    if "HTTP 404" in proc.stderr:
        return None
    raise RuntimeError(f"gh api {endpoint}: {proc.stderr.strip()}")


def debug_paused(value: str) -> bool:
    """Same rule as the app workflows' job-level `vars.FUSHI_PAUSE_DEBUG_RELEASE == 'true'`.

    GitHub expression `==` compares strings case-insensitively and does not trim.
    """
    return value.lower() == "true"


def write_outputs(plan: Plan) -> None:
    lines: List[str] = [
        f"channel={plan.channel}",
        f"source_ref={plan.source_ref}",
        f"tag_name={plan.tag_name}",
        f"reason={plan.reason}",
    ]
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
    print("\n".join(lines))


def main() -> int:
    channel = os.environ.get("INPUT_CHANNEL", "").strip() or "beta"
    if channel != "auto":
        ref = os.environ.get("INPUT_SOURCE_REF", "").strip() or "develop"
        source_repo = os.environ["SOURCE_REPO"]
        commit = gh_fetch(f"repos/{source_repo}/commits/{ref}")
        if not isinstance(commit, dict):
            print(f"::error title=Unknown source::{source_repo}@{ref} does not exist")
            return 1
        blocked = release_gate(gh_fetch, source_repo, commit["sha"])
        if blocked:
            print(f"::error title=Release gate::{ref} ({commit['sha'][:12]}) may not be published: {blocked}")
            return 1
        write_outputs(Plan(
            channel,
            commit["sha"],
            os.environ.get("INPUT_TAG_NAME", "").strip(),
            "explicit channel",
        ))
        return 0
    source_repo = os.environ["SOURCE_REPO"]
    caller_repo = os.environ["CALLER_REPO"]
    failures = count_failures(gh_fetch, caller_repo, workflow_file_of(os.environ["WORKFLOW_REF"]))
    plan = plan_auto(
        gh_fetch, failures, source_repo, caller_repo,
        lambda msg: print(f"::warning title=Server auto release::{msg}"),
        pause_debug=debug_paused(os.environ.get("PAUSE_DEBUG_RELEASE", "")),
    )
    write_outputs(plan)
    if plan.channel:
        print(f"::notice title=Server auto release::{plan.channel}: {plan.reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
