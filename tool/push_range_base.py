#!/usr/bin/env python3
"""Where the commit range of a push check starts.

A check that looks at every commit of a push (history-guard.yml,
feedback-link.yml) used to compare `before..after` of its own event. That holds
only while every push gets its own run, and during a burst of merges those runs
fill the queue. Their workflows now keep one waiting run per branch, a newer
push replacing it, so the run that does start has to answer for the replaced
ones too: its range starts at the head of the last run that finished.

"Finished" is success or failure: a red run has examined its range and reported
it. A cancelled or timed-out one has not, so its commits stay in the range.
A stale or incomplete run list only makes the range longer, never shorter.

Prints and writes to $GITHUB_OUTPUT: base=<sha>. Any API error fails the step:
guessing `before` there would silently skip the replaced pushes.

Environment: GITHUB_EVENT_NAME, EVENT_BASE (the event's own base: the PR base
commit, or `before` of the push), GITHUB_REPOSITORY, GITHUB_REF_NAME,
GITHUB_WORKFLOW_REF, GITHUB_RUN_ID, GH_TOKEN (actions: read, contents: read).
Tests: tool/push_range_base_test.py (ci-config-gate.yml).
"""
import json
import os
import re
import subprocess
from typing import Any, Callable, Tuple
from urllib.parse import quote

Api = Callable[[str], Any]
PAGES = 5


def gh_api(path: str) -> Any:
    out = subprocess.run(
        ["gh", "api", path], check=True, capture_output=True, timeout=60
    )
    return json.loads(out.stdout)


def push_base(
    api: Api, repo: str, workflow: str, branch: str, run_id: str, before: str
) -> Tuple[str, str]:
    """(base of this push's range, why)."""
    if not before.strip("0"):
        return before, "new branch"
    for page in range(1, PAGES + 1):
        runs = api(
            f"repos/{repo}/actions/workflows/{workflow}/runs"
            f"?branch={quote(branch, safe='')}&event=push&per_page=100&page={page}"
        )["workflow_runs"]  # newest first
        for run in runs:
            if (
                str(run["id"]) == run_id
                or run["event"] != "push"
                or run["head_branch"] != branch
                or run["conclusion"] not in ("success", "failure")
            ):
                continue
            head = run["head_sha"]
            # Of the pushes before this one only: a rerun of an old run keeps
            # the range it had.
            if head == before or api(f"repos/{repo}/compare/{head}...{before}")[
                "status"
            ] in ("ahead", "identical"):
                return head, f"head of run {run['id']}, the last one that finished"
        if len(runs) < 100:
            break
    return before, "no finished run before this push"


def main() -> None:
    base = os.environ["EVENT_BASE"]
    why = "base of the event"
    if os.environ["GITHUB_EVENT_NAME"] == "push":
        workflow = re.search(
            r"/\.github/workflows/([^/@]+)@", os.environ["GITHUB_WORKFLOW_REF"]
        )
        assert workflow, os.environ["GITHUB_WORKFLOW_REF"]
        base, why = push_base(
            gh_api,
            os.environ["GITHUB_REPOSITORY"],
            workflow[1],
            os.environ["GITHUB_REF_NAME"],
            os.environ["GITHUB_RUN_ID"],
            base,
        )
    print(f"base={base} ({why})")
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as f:
            f.write(f"base={base}\n")


if __name__ == "__main__":
    main()
