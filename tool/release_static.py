#!/usr/bin/env python3
"""What is known of the static half of the release gate of a commit, before a release of it starts?

A release takes half an hour to go red on something the analyzer or a guard test says in
minutes (2027-01-01: two betas in one evening). So fushi/tool/local_gate.dart --release-static asks
this first, and runs the analysis and the guards only when nobody has yet.

    release_static.py <commit>

prints one JSON object:
  state     passed: the commit has the status `release-gate` or `release-static`, or a run of
                    GitHub ran the whole suite green on this very content (ci_reuse_pr_results.py)
            red:    a part of release.yml's tests or its build failed on this commit and was green
                    in no run of it: the release could not go out. Of a release that was started by
                    hand only the analysis counts, which says the same every time: the rest may have
                    been the machine's doing, and such a run cannot be run again (its other half was
                    cancelled, its `ship-` tag is deleted), only started anew -- which is what asks
            open:   neither
  analysis  true: the analysis is green already, only the guards are not known
  why       for a person; names what is red

`release-static` is written by local_gate.dart --release-static. It only answers this question:
nothing that publishes takes it for `release-gate`.

Environment: GITHUB_REPOSITORY, GH_TOKEN or a logged-in gh.
Tests: tool/release_static_test.py (ci-config-gate.yml).
"""
import json
import os
import re
import sys
from typing import Any, Dict, List

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import ci_reuse_pr_results as reuse  # noqa: E402

CONTEXT = "release-static"
# What mark-publishable needs (release.yml).
PART = re.compile(r"(build|tests)( |$)")


def reds(api: reuse.Api, repo: str, sha: str) -> List[str]:
    """The parts of release.yml that failed on [sha] and were green in no run of it."""
    bad: Dict[str, str] = {}
    good = set()
    for run in reuse.release_runs(api, repo, sha):
        by_hand = run["event"] == "workflow_dispatch"
        for job in reuse.jobs_of(api, repo, run["id"]):
            name = job["name"]
            if not PART.match(name):
                continue
            if job["conclusion"] == "success":
                good.add(name)
            elif job["conclusion"] in ("failure", "timed_out") and name not in bad:
                steps = [s["name"] for s in job["steps"] if s["conclusion"] in ("failure", "timed_out")]
                if by_hand and not set(steps) & set(reuse.ANALYSIS_STEPS):
                    continue
                bad[name] = f"{name}: {', '.join(steps) or job['conclusion']} ({job['html_url']})"
    return [line for name, line in bad.items() if name not in good]


def look(api: reuse.Api, repo: str, sha: str) -> Dict[str, Any]:
    statuses = api(f"repos/{repo}/commits/{sha}/status?per_page=100")["statuses"]
    for context in ("release-gate", CONTEXT):
        if any(s["context"] == context and s["state"] == "success" for s in statuses):
            return {"state": "passed", "analysis": True, "why": f"{sha} has the status {context}"}
    red = reds(api, repo, sha)
    if red:
        return {"state": "red", "analysis": False, "why": "\n".join(red)}
    known, why = reuse.decide(api, repo, sha, "workflow_dispatch")
    if known["full"]:
        return {"state": "passed", "analysis": True, "why": why}
    return {"state": "open", "analysis": known["analysis"], "why": why}


def main() -> int:
    if len(sys.argv) != 2 or not re.fullmatch(r"[0-9a-f]{40}", sys.argv[1]):
        print("usage: release_static.py <commit>", file=sys.stderr)
        return 64
    print(json.dumps(look(reuse.gh_api, os.environ["GITHUB_REPOSITORY"], sys.argv[1])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
