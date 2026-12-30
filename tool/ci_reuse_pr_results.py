#!/usr/bin/env python3
"""Can this develop push reuse the green results of the PR it merged?

A merge commit whose tree equals the PR head's tree is the content the PR's
hosted main.yml run already tested. release.yml used to run the whole suite on
it again (the unit shards, the package tests and the analysis: about 3.5 runner
hours per merge). This script decides, before the test matrix is built, what
that run has proven.

Outputs (to $GITHUB_OUTPUT, or stdout):
  full=true      every unit shard and every package group ran green there, and
                 so did the analysis
  analysis=true  the analysis ran green there (fast-gate PRs prove only this;
                 their full suite still runs on develop)

It answers true only when all of this holds; anything else, including any API
error, means "run it here":

A commit that already carries release.yml's own `release-gate` status (a beta /
formal dispatch of a commit whose push run was green) has all of it proven.
Otherwise:
  * HEAD is a two-parent merge, its tree is the second parent's tree, and the
    second parent contains the first (so the PR's merge ref had this tree too);
  * a pull_request run of main.yml from this repository on the second parent
    concluded success;
  * in that run the steps themselves ran. A shard that skipped its tests
    because the local (Windows) gate had them green is not a hosted result.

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


def decide(api: Api, repo: str, sha: str, event: str) -> Tuple[Dict[str, bool], str]:
    result = {"full": False, "analysis": False}
    statuses = api(f"repos/{repo}/commits/{sha}/status?per_page=100")["statuses"]
    if any(s["context"] == "release-gate" and s["state"] == "success" for s in statuses):
        return {"full": True, "analysis": True}, "the commit already passed the release gate"
    if event != "push":
        return result, f"{event} event"
    head, why = tested_head(api, repo, sha)
    if not head:
        return result, why
    runs = api(
        f"repos/{repo}/actions/workflows/main.yml/runs"
        f"?head_sha={head}&event=pull_request&status=success&per_page=100"
    )["workflow_runs"]
    used = []
    for run in runs:
        if (run.get("head_repository") or {}).get("full_name") != repo:
            continue
        jobs: List[Dict[str, Any]] = []
        page = 1
        while True:
            got = api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100&page={page}")
            jobs += got["jobs"]
            if not got["jobs"] or len(jobs) >= got["total_count"]:
                break
            page += 1
        found = proven(jobs)
        if any(found[k] and not result[k] for k in result):
            used.append(str(run["id"]))
        result = {k: result[k] or found[k] for k in result}
    return result, f"{why}; main.yml runs used: {', '.join(used) or 'none'}"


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
