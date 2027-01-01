#!/usr/bin/env python3
"""Keeps the desktop builds of develop on the commits that release.yml tests.

release.yml (Android and the test job that writes `release-gate`) and release-desktop.yml are
queues of their own: one run at a time per branch, and a newer push replaces the one that
waits. Left alone they settle on different commits. Then a desktop build of an hour ends with
packages nobody may publish, because the release.yml run of that commit was replaced while it
waited, and the commit that passed the gate has no desktop packages.

So release.yml is the one queue and the desktop run follows it. Nothing here waits for it on a
machine; the run steps aside and is started again:

    release_admission.py admit     first job of release-desktop.yml, on a push. Asks once.
        release.yml has taken up this commit, or has no run of it -> go on and build;
        it has not (waiting, or replaced)                         -> cancel this run.
    release_admission.py follow    release-follow.yml, when release.yml starts on a commit
        ($RELEASE_SHA) and when it ended green. Runs the desktop run of the commit again if
        it was cancelled before anything was built: it stepped aside, or a newer push
        replaced it while it waited for its turn.

"Taken up" is read from the jobs: GitHub says `queued` of a run with jobs at work for as long
as another one of its jobs waits for a machine.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_EVENT_NAME, GITHUB_REF, GITHUB_RUN_ID, RELEASE_SHA,
GH_TOKEN (gh). Tests: tool/release_admission_test.py.
"""
import os
from pathlib import Path
import subprocess
import sys
import time
from typing import Any, Callable, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
from release_gate import Api, gh_api

Run = Dict[str, Any]
Sleep = Callable[[float], None]
LEADER, FOLLOWERS = "release.yml", ("release-desktop.yml",)
# The first job of a follower: what it does is not building.
ADMISSION = "admission"
# A push creates all its runs at the same moment; the API may list one later.
LOOKS, LOOK_SECONDS = 4, 15
# GitHub stops a cancelled run within a minute or so; the job ends with it.
CANCEL_SECONDS = 10 * 60
API_ERRORS = (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError)


def patient(api: Api, sleep: Sleep = time.sleep, tries: int = 6) -> Api:
    """[api], asked again after an error: one bad answer decides nothing."""
    def ask(path: str) -> Any:
        for left in range(tries - 1, -1, -1):
            try:
                return api(path)
            except API_ERRORS as error:
                if left == 0:
                    raise
                print(f"GitHub did not answer, asking again: {error!r}")
                sleep(10)
    return ask


def runs_of(api: Api, repo: str, workflow: str, sha: str) -> List[Run]:
    said = api(f"repos/{repo}/actions/workflows/{workflow}/runs?head_sha={sha}&per_page=100")
    return [r for r in said["workflow_runs"] if r["head_sha"] == sha]


def worked(job: Dict[str, Any]) -> bool:
    """A machine has taken this job. Skipped and cancelled-in-the-queue ones have times too."""
    return job["status"] == "in_progress" or (job["status"] == "completed" and bool(job.get("runner_name")))


def jobs_of(api: Api, repo: str, run: Run) -> List[Dict[str, Any]]:
    return api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]


def taken_up(api: Api, repo: str, runs: List[Run]) -> bool:
    """One of the release.yml [runs] of a commit tests it, or has."""
    for run in runs:
        if run["status"] == "completed":
            if run["conclusion"] not in ("cancelled", "skipped"):
                return True
        elif run["status"] == "in_progress" or any(worked(j) for j in jobs_of(api, repo, run)):
            return True
    return False


def admit(api: Api, repo: str, sha: str, sleep: Sleep = time.sleep) -> bool:
    try:
        # Of every event: a release started by hand tests this commit as well.
        for look in range(LOOKS):
            runs = runs_of(api, repo, LEADER, sha)
            if runs:
                return taken_up(api, repo, runs)
            if look + 1 < LOOKS:
                sleep(LOOK_SECONDS)
        # The path filters of the two differ.
        return True
    except API_ERRORS as error:
        print(f"::warning title=Release admission::cannot read GitHub, building: {error!r}")
        return True


def follow(api: Api, repo: str, sha: str, rerun: Callable[[Run], None], sleep: Sleep = time.sleep) -> None:
    for workflow in FOLLOWERS:
        runs = [r for r in runs_of(api, repo, workflow, sha) if r["event"] == "push" and r["head_branch"] == "develop"]
        if not runs:
            print(f"{workflow}: no push run of {sha}")
            continue
        run = max(runs, key=lambda r: r["id"])
        for _ in range(30):
            jobs = jobs_of(api, repo, run)
            # About to decide, perhaps on what was true a moment ago. One that has not begun
            # will see that release.yml has.
            if run["status"] == "completed" or not any(j["name"] == ADMISSION and j["status"] == "in_progress" for j in jobs):
                break
            sleep(10)
            run = api(f"repos/{repo}/actions/runs/{run['id']}")
        if run["status"] != "completed" or run["conclusion"] != "cancelled":
            print(f"{workflow}: run {run['id']} is {run['status']} {run['conclusion'] or ''}")
        elif any(worked(j) for j in jobs if j["name"] != ADMISSION):
            print(f"{workflow}: run {run['id']} was cancelled while it built; left alone")
        else:
            print(f"{workflow}: run {run['id']} starts again")
            rerun(run)


def main() -> int:
    repo, what = os.environ["GITHUB_REPOSITORY"], sys.argv[1]
    api = patient(gh_api)

    def post(run_id: Any, verb: str) -> None:
        subprocess.run(["gh", "api", "-X", "POST", f"repos/{repo}/actions/runs/{run_id}/{verb}"], check=True)

    if what == "follow":
        follow(api, repo, os.environ["RELEASE_SHA"], lambda run: post(run["id"], "rerun"))
        return 0
    if what != "admit":
        raise SystemExit("release_admission.py admit | follow")
    sha = os.environ["GITHUB_SHA"]
    # main is pushed by hand a few times a year: its two runs start together and nothing queues.
    if (os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"]) != ("push", "refs/heads/develop") or admit(api, repo, sha):
        print(f"{sha}: building")
        return 0
    print(f"::notice title=Stepping aside::release.yml has not taken up {sha}; release-follow.yml starts this run again when it does")
    try:
        post(os.environ["GITHUB_RUN_ID"], "cancel")
    except subprocess.SubprocessError as error:
        print(f"::warning title=Release admission::could not cancel this run, building: {error!r}")
        return 0
    time.sleep(CANCEL_SECONDS)
    return 1


if __name__ == "__main__":
    sys.exit(main())
