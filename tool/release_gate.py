#!/usr/bin/env python3
"""May packages of this commit be published?

Merging does not wait for CI (2026-12-30); publishing does. release.yml writes
the commit status `release-gate`=success once its whole test job is green, and
release-desktop.yml runs this script before it publishes anything.

  * the commit has the status                      -> passed=true
  * a release.yml run of it may still write that   -> wait for it
  * otherwise                                      -> passed=false

On a push, passed=false ends green: a red test run is already red over there,
and a run superseded by a newer push is published by that push. On every other
event someone is waiting for this release, so it ends red with the way out.
Any doubt (API errors included) never yields passed=true.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_EVENT_NAME, GH_TOKEN (gh).
Tests: tool/release_gate_test.py (ci-config-gate.yml).
"""
import json
import os
import subprocess
import sys
import time
from typing import Any, Callable, Dict

Api = Callable[[str], Any]

CONTEXT = "release-gate"
# The job of release.yml that writes it.
SEAL_JOB = "mark-publishable"
POLL_SECONDS = 60
# A little under the job's timeout-minutes (180), so the reason gets printed.
WAIT_SECONDS = 170 * 60
# A run started together with this one may be listed a little later.
GRACE_SECONDS = 120


def gh_api(path: str) -> Any:
    out = subprocess.run(
        ["gh", "api", path], check=True, capture_output=True, timeout=60
    )
    return json.loads(out.stdout)


def sealed(api: Api, repo: str, sha: str) -> bool:
    """[sha] carries release-gate=success."""
    # The combined status holds the latest state of each context.
    statuses = api(f"repos/{repo}/commits/{sha}/status?per_page=100")["statuses"]
    return any(s["context"] == CONTEXT and s["state"] == "success" for s in statuses)


def running(api: Api, repo: str, sha: str) -> bool:
    """A release.yml run can still write the status.

    Its job says so, not the run: on a push this very job is part of that run
    (release.yml calls release-desktop.yml), which is unfinished as long as it
    waits here. With red tests the job is skipped, which ends it as well.
    """
    runs = api(
        f"repos/{repo}/actions/workflows/release.yml/runs?head_sha={sha}&per_page=100"
    )["workflow_runs"]
    for run in runs:
        if run["status"] == "completed":
            continue
        jobs = api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
        if not any(j["name"] == SEAL_JOB and j["status"] == "completed" for j in jobs):
            return True
    return False


def wait(
    api: Api,
    repo: str,
    sha: str,
    clock: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
) -> bool:
    start = clock()
    while True:
        waited = clock() - start
        try:
            # Read the runs first: a run that finishes in between has already
            # written its status by the time that is read.
            active = running(api, repo, sha)
            if sealed(api, repo, sha):
                return True
            if not active and waited >= GRACE_SECONDS:
                return False
        except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as e:
            print(f"::warning title=Release gate::cannot read GitHub, retrying: {e!r}")
        if waited >= WAIT_SECONDS:
            return False
        sleep(POLL_SECONDS)


def main() -> int:
    repo, sha = os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"]
    passed = wait(gh_api, repo, sha)
    outputs: Dict[str, str] = {"passed": "true" if passed else "false"}
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        f.writelines(f"{k}={v}\n" for k, v in outputs.items())
    if passed:
        print(f"{sha} has {CONTEXT}: publishing is allowed")
        return 0
    if os.environ["GITHUB_EVENT_NAME"] == "push":
        print(
            f"::warning title=Not published::{sha} has no {CONTEXT}: its release.yml "
            "tests are red, or a newer push replaced that run and will publish instead"
        )
        return 0
    print(
        f"::error title=Release gate::{sha} has no {CONTEXT}. Get release.yml green on "
        "this commit first (gh workflow run release.yml --ref <ref> -f build_only=true), "
        "then re-run the failed jobs here"
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
