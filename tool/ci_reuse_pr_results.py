#!/usr/bin/env python3
"""Which green results of this very content does release.yml not have to produce again?

release.yml runs the whole suite (the unit shards, the package tests and the analysis: about 3.5
runner hours). The same content has often been through it already: a merge commit whose tree equals
the PR head's tree was tested by the PR's hosted main.yml run, and a release started by hand is
mostly of a commit whose push run is green. This script decides, before the test matrix is built,
what those runs have proven.

Outputs (to $GITHUB_OUTPUT, or stdout):
  full=true      every unit shard and every package group ran green there, and
                 so did the analysis
  analysis=true  the analysis ran green there (fast-gate PRs prove only this;
                 their full suite still runs on develop)

It answers true only when one of these holds; anything else, including any API
error, means "run it here":
  * the commit carries release.yml's own `release-gate` status;
  * a run of release.yml from this repository on this very commit, by a push or
    by hand, ran the steps green. `release-gate` is missing there when the run
    built no packages: every push while debug builds are paused
    (FUSHI_PAUSE_DEBUG_RELEASE), which is when betas are made;
  * HEAD is a two-parent merge, its tree is the second parent's tree, and the
    second parent contains the first (so the PR's merge ref had this tree too),
    and a pull_request run of main.yml from this repository on the second
    parent concluded success.
In every one of those runs the steps themselves ran. A shard that skipped its
tests because the local (Windows) gate had them green, or because an earlier
run had, is not a result of that run. The unit shards count only together and
from one run: another run may have cut the suites differently.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_EVENT_NAME, GH_TOKEN (gh).
Tests: tool/ci_reuse_pr_results_test.py (ci-config-gate.yml).
"""
import json
import os
import re
import subprocess
from typing import Any, Callable, Dict, List, Tuple

Api = Callable[[str], Any]

ANALYSIS_JOBS = ("build (analysis) / build", "build (combined) / build")
ANALYSIS_STEPS = (
    "Run dart analyze",
    "fushi_lints gate (plugin-loaded sentinel + allowance ratchet)",
    "Analyze the standalone packages (not workspace members)",
)
PACKAGE_JOBS = tuple(
    f"package-tests ({group})" for group in ("largest", "second", "rest")
)
PACKAGE_STEP = "Run package tests"
UNIT_JOB = re.compile(r"unit-tests \((\d+)/(\d+)\)\Z")
UNIT_STEP = "Run unit tests (main app, file shard {}/{})"
# The same parts in release.yml, all of them in the matrix of one job.
RELEASE_CHECKS = "tests (checks)"
RELEASE_PACKAGES = tuple(f"tests (packages-{group})" for group in ("largest", "second", "rest"))
RELEASE_UNITS = 9
# The lints gate compares with the commit before a push: a release by hand has nothing to compare
# with and does not run it, so a run without it proves as much as this one would.
RELEASE_ANALYSIS = tuple(s for s in ANALYSIS_STEPS if not s.startswith("fushi_lints gate"))


def gh_api(path: str) -> Any:
    out = subprocess.run(
        ["gh", "api", path], check=True, capture_output=True, timeout=60
    )
    return json.loads(out.stdout)


def tested_head(api: Api, repo: str, sha: str) -> Tuple[str, str]:
    """(PR head with exactly the content of [sha], or "", and the reason)."""
    commit = api(f"repos/{repo}/git/commits/{sha}")
    parents = [p["sha"] for p in commit["parents"]]
    if len(parents) != 2:
        return "", f"{sha} has {len(parents)} parent(s), not a PR merge"
    base, head = parents
    if api(f"repos/{repo}/git/commits/{head}")["tree"]["sha"] != commit["tree"]["sha"]:
        return "", "the merge result differs from the PR head"
    if api(f"repos/{repo}/compare/{base}...{head}")["behind_by"] != 0:
        return "", "the PR head does not contain the develop it was merged into"
    return head, f"same tree as PR head {head}"


def steps_green(job: Dict[str, Any], names: Tuple[str, ...]) -> bool:
    """The job is green and every step of [names] really ran in it."""
    ran = {s["name"] for s in job.get("steps") or [] if s["conclusion"] == "success"}
    return job["conclusion"] == "success" and all(n in ran for n in names)


def proven(jobs: List[Dict[str, Any]]) -> Dict[str, bool]:
    """What the jobs of one successful main.yml run prove."""
    by_name = {j["name"]: j for j in jobs}
    analysis = any(
        n in by_name and steps_green(by_name[n], ANALYSIS_STEPS) for n in ANALYSIS_JOBS
    )
    packages = all(
        n in by_name and steps_green(by_name[n], (PACKAGE_STEP,)) for n in PACKAGE_JOBS
    )
    green = set()
    totals = set()
    for name, job in by_name.items():
        m = UNIT_JOB.match(name)
        if not m:
            continue
        totals.add(int(m[2]))
        if steps_green(job, (UNIT_STEP.format(m[1], m[2]),)):
            green.add(int(m[1]))
    units = len(totals) == 1 and green == set(range(next(iter(totals))))
    # The unit shards run only in full mode, where the package jobs take every
    # package; without them a green package job may have run a selection.
    return {"analysis": analysis, "full": analysis and packages and units}


def release_proven(jobs: List[Dict[str, Any]], event: str) -> Dict[str, bool]:
    """What the jobs of one release.yml run prove for a run by [event]. That run need not be over,
    or green elsewhere: a job that is green has run its part."""
    by_name = {j["name"]: j for j in jobs}

    def green(job: str, steps: Tuple[str, ...]) -> bool:
        return job in by_name and steps_green(by_name[job], steps)

    analysis = green(RELEASE_CHECKS, ANALYSIS_STEPS if event == "push" else RELEASE_ANALYSIS)
    units = all(
        green(f"tests ({i})", (UNIT_STEP.format(i, RELEASE_UNITS),)) for i in range(RELEASE_UNITS)
    )
    packages = all(green(job, (PACKAGE_STEP,)) for job in RELEASE_PACKAGES)
    return {"analysis": analysis, "full": analysis and packages and units}


def jobs_of(api: Api, repo: str, run: int) -> List[Dict[str, Any]]:
    jobs: List[Dict[str, Any]] = []
    page = 1
    while True:
        got = api(f"repos/{repo}/actions/runs/{run}/jobs?per_page=100&page={page}")
        jobs += got["jobs"]
        if not got["jobs"] or len(jobs) >= got["total_count"]:
            return jobs
        page += 1


def release_runs(api: Api, repo: str, sha: str) -> List[Dict[str, Any]]:
    """The runs of release.yml on [sha] that tested it, newest first."""
    runs = api(f"repos/{repo}/actions/workflows/release.yml/runs?head_sha={sha}&per_page=100")
    return [
        run
        for run in runs["workflow_runs"]
        if run["head_sha"] == sha
        and run["event"] in ("push", "workflow_dispatch")
        and (run.get("head_repository") or {}).get("full_name") == repo
    ]


def decide(api: Api, repo: str, sha: str, event: str) -> Tuple[Dict[str, bool], str]:
    result = {"full": False, "analysis": False}
    statuses = api(f"repos/{repo}/commits/{sha}/status?per_page=100")["statuses"]
    if any(s["context"] == "release-gate" and s["state"] == "success" for s in statuses):
        return {"full": True, "analysis": True}, "the commit already passed the release gate"
    if event not in ("push", "workflow_dispatch"):
        return result, f"{event} event"
    used: List[str] = []

    def add(run: Dict[str, Any], found: Dict[str, bool]) -> None:
        if any(found[k] and not result[k] for k in result):
            used.append(str(run["id"]))
        for k in result:
            result[k] = result[k] or found[k]

    for run in release_runs(api, repo, sha):
        if not result["full"]:
            add(run, release_proven(jobs_of(api, repo, run["id"]), event))
    if result["full"]:
        return result, f"this commit was tested; release.yml runs used: {', '.join(used)}"
    head, why = tested_head(api, repo, sha)
    if head:
        runs = api(
            f"repos/{repo}/actions/workflows/main.yml/runs"
            f"?head_sha={head}&event=pull_request&status=success&per_page=100"
        )["workflow_runs"]
        for run in runs:
            if (run.get("head_repository") or {}).get("full_name") == repo:
                add(run, proven(jobs_of(api, repo, run["id"])))
    return result, f"{why}; runs used: {', '.join(used) or 'none'}"


def main() -> None:
    try:
        result, why = decide(
            gh_api,
            os.environ["GITHUB_REPOSITORY"],
            os.environ["GITHUB_SHA"],
            os.environ["GITHUB_EVENT_NAME"],
        )
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as e:
        result, why = {"full": False, "analysis": False}, f"cannot tell: {e!r}"
    lines = [f"{k}={'true' if v else 'false'}" for k, v in result.items()]
    print(f"::notice title=Reuse PR results::{' '.join(lines)} ({why})")
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
