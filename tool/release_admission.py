#!/usr/bin/env python3
"""Keeps the package builds of develop on the commits that release.yml tests.

release.yml (Android and the test job that writes `release-gate`), release-desktop.yml and
android-candidates.yml are queues of their own: one run at a time per branch, and a newer push
replaces the one that waits. Left alone they settle on different commits. Then a desktop build
of an hour ends with packages nobody may publish, because the release.yml run of that commit
was replaced while it waited, and the commit that passed the gate has no desktop packages.

So on a push the first job asks what became of the release.yml run of this very commit:

  * it runs or has run     -> build;
  * it still waits its turn -> wait as well. Nothing is lost: packages are published only
                              after those tests, and a newer push replaces both;
  * it was cancelled       -> cancel this run too. The push that replaced it builds;
  * there is none          -> build (--require-run: cancel). The path filters differ.

Any other event, and any doubt about GitHub's answers, builds.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_EVENT_NAME, GITHUB_RUN_ID, GH_TOKEN (gh).
Tests: tool/release_admission_test.py.
"""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import time
from typing import Any, Callable, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
from release_gate import Api, gh_api

POLL_SECONDS = 30
# A push creates all its runs at the same moment; the API may list one later.
GRACE_SECONDS = 180
# Longer than a release.yml run may take. Building then costs a run, not a release.
WAIT_SECONDS = 170 * 60
# GitHub stops a cancelled run within a minute or so; this job ends with it.
CANCEL_SECONDS = 10 * 60


def verdict(runs: List[Dict[str, Any]], waited: float, require_run: bool) -> str:
    """build | wait | cancel, from the release.yml push runs of this commit."""
    if not runs:
        if waited < GRACE_SECONDS:
            return "wait"
        return "cancel" if require_run else "build"
    if any(r["status"] == "in_progress" for r in runs):
        return "build"
    if any(r["status"] == "completed" and r["conclusion"] not in ("cancelled", "skipped") for r in runs):
        return "build"
    if any(r["status"] != "completed" for r in runs):
        return "wait"
    return "cancel"


def decide(api: Api, repo: str, sha: str, require_run: bool,
           clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep) -> str:
    start = clock()
    while True:
        waited = clock() - start
        try:
            runs = [r for r in api(f"repos/{repo}/actions/workflows/release.yml/runs?head_sha={sha}&per_page=100")["workflow_runs"]
                    if r["event"] == "push" and r["head_sha"] == sha]
            answer = verdict(runs, waited, require_run)
        except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as error:
            print(f"::warning title=Release admission::cannot read GitHub, building: {error!r}")
            return "build"
        if answer != "wait":
            return answer
        if waited >= WAIT_SECONDS:
            return "build"
        sleep(POLL_SECONDS)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--require-run", action="store_true")
    args = parser.parse_args()
    repo, sha = os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"]
    if os.environ["GITHUB_EVENT_NAME"] != "push":
        print("not a push: building")
        return 0
    answer = decide(gh_api, repo, sha, args.require_run)
    print(f"{sha}: {answer}")
    if answer != "cancel":
        return 0
    print("::notice title=Superseded::the release.yml run of this commit will not happen; a newer push builds")
    done = subprocess.run(["gh", "api", "-X", "POST", f"repos/{repo}/actions/runs/{os.environ['GITHUB_RUN_ID']}/cancel"])
    if done.returncode != 0:
        print("::warning title=Release admission::could not cancel this run; building")
        return 0
    time.sleep(CANCEL_SECONDS)
    return 0


if __name__ == "__main__":
    sys.exit(main())
