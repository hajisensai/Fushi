#!/usr/bin/env python3
"""The tests of a release that was started by hand are red: stop the rest of it.

Nothing of that commit may be published any more (mark-publishable needs every test green), but the
Android builds of this run and the four platforms of release-desktop.yml would compile on for up to
an hour on machines the next try needs. Names the red jobs, then cancels release-desktop.yml's run of
the same release and, last, this run. Cancelling keeps what is red red: the run can be re-run.

Never for a push: there the whole list of reds is wanted, and its desktop packages are not built
before the gate is green.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_RUN_ID, RELEASE_TITLE (the name of this run),
GH_TOKEN (actions: write).
Tests: tool/release_stop_test.py (ci-config-gate.yml).
"""
import os
import subprocess
import sys
from typing import Any, Callable, Dict, List

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import ci_reuse_pr_results as reuse  # noqa: E402


def red_jobs(jobs: List[Dict[str, Any]]) -> List[str]:
    out = []
    for job in jobs:
        if job["conclusion"] in ("failure", "timed_out"):
            steps = [s["name"] for s in job["steps"] if s["conclusion"] in ("failure", "timed_out")]
            out.append(f"{job['name']}: {', '.join(steps) or job['conclusion']} {job['html_url']}")
    return out


def other_half(runs: List[Dict[str, Any]], sha: str, title: str) -> List[int]:
    """The unfinished runs of release-desktop.yml that are this release. A build_only run of the
    same commit has no such title and goes on."""
    return [
        r["id"]
        for r in runs
        if title.startswith("Release ")
        and r["display_title"] == title
        and r["head_sha"] == sha
        and r["event"] == "workflow_dispatch"
        and r["status"] != "completed"
    ]


def stop(api: reuse.Api, cancel: Callable[[int], None], repo: str, sha: str, run: int, title: str) -> None:
    for line in red_jobs(reuse.jobs_of(api, repo, run)):
        print(f"::error title=Release stopped::{line}")
    got = api(f"repos/{repo}/actions/workflows/release-desktop.yml/runs"
              f"?head_sha={sha}&event=workflow_dispatch&per_page=100")
    for other in other_half(got["workflow_runs"], sha, title):
        print(f"cancelling release-desktop.yml run {other}")
        cancel(other)
    print(f"cancelling this run, {run}", flush=True)
    cancel(run)


def main() -> int:
    env = os.environ
    repo = env["GITHUB_REPOSITORY"]

    def cancel(run: int) -> None:
        subprocess.run(["gh", "api", "--method", "POST", f"repos/{repo}/actions/runs/{run}/cancel"],
                       check=True, timeout=60)

    stop(reuse.gh_api, cancel, repo, env["GITHUB_SHA"], int(env["GITHUB_RUN_ID"]), env["RELEASE_TITLE"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
