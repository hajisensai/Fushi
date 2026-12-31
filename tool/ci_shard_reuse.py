#!/usr/bin/env python3
"""Which parts of the PR fast gate has one of our own machines done green?

Some jobs of main.yml (fushi/tool/test_flow/shared_jobs.dart) are cut into
parts, a matrix or just the one job. The scheduler on the maintainer's machine
may do a part that is still queued here; it reads the logs itself and then
writes the commit status `<job>/<i>-of-<n>`, success only
(fushi/tool/local_gate.dart --assist-hosted). A part that has one is not run
again. Anything unclear, any error included, means "run it here": the workflow
falls back to that when this script fails or is another version.

    ci_shard_reuse.py plan  --job=J --parts=JSON --prefix=P --files=LIST
        before the matrix is made
    ci_shard_reuse.py shard --job=J --parts=JSON --part=X (--inputs=D | --files=LIST)
        when a part gets a machine

Outputs (to $GITHUB_OUTPUT, or stdout):
  plan:   P_left=[0, 2, ...]   the parts to run
          P_inputs=<digest>    see inputs_digest
  shard:  run=true|false

A status counts only when its description names the same digest, and when it is
not written by a workflow (github-actions[bot]): any pull request can make one
do that. A fast gate is information for the author, a release never asks it
(docs/agent/ci.md "哪些 job 由自己的机器代跑").

Environment: GITHUB_REPOSITORY, HEAD_SHA, FLAGS (how the tests are chosen, may be
empty), GH_TOKEN (gh).
Tests: tool/ci_shard_reuse_test.py (ci-config-gate.yml).
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from typing import Any, Iterable, List, Set

INPUTS = re.compile(r"(?:^|\s)inputs=([0-9a-f]{16})(?=\s|$)")
SCHEME = "fushi-shared-v2"


def inputs_digest(parts: List[Any], flags: str, files: Iterable[str]) -> str:
    """What the result depends on that the commit does not fix, and how the
    job is cut (a pull request runs the workflow of its merge, not of its head).
    Of tests chosen by what changed: the changed files and the flags. Of a job
    that checks out the merge and not the head: the files it checks out, with
    their contents (git ls-files -s). shared_jobs.dart computes the same."""
    paths = sorted({p.strip().encode() for p in files} - {b""})
    how = [SCHEME, ",".join(map(str, parts)), " ".join(flags.split())]
    text = b"\n".join([*(h.encode() for h in how), *paths])
    return hashlib.sha256(text + b"\n").hexdigest()[:16]


def done(statuses: Iterable[Any], job: str, total: int, inputs: str) -> Set[int]:
    contexts = {f"{job}/{i}-of-{total}": i for i in range(total)}
    out = set()
    for s in statuses:
        names = INPUTS.search(s.get("description") or "")
        login = (s.get("creator") or {}).get("login") or "github-actions[bot]"
        if (
            s["context"] in contexts
            and s["state"] == "success"
            and names
            and names[1] == inputs
            and login != "github-actions[bot]"
        ):
            out.add(contexts[s["context"]])
    return out


def read_statuses() -> List[Any]:
    repo, sha = os.environ["GITHUB_REPOSITORY"], os.environ["HEAD_SHA"]
    out = subprocess.run(
        ["gh", "api", "--paginate", "--slurp",
         f"repos/{repo}/commits/{sha}/statuses?per_page=100"],
        check=True, capture_output=True, timeout=60,
    )
    return [s for page in json.loads(out.stdout) for s in page]


def emit(**values: str) -> None:
    text = "".join(f"{k}={v}\n" for k, v in values.items())
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as f:
            f.write(text)
    sys.stdout.write(text)


def green(job: str, total: int, inputs: str) -> Set[int]:
    try:
        return done(read_statuses(), job, total, inputs)
    except Exception as e:  # pylint: disable=broad-except
        print(f"cannot tell what is green already, so it runs here: {e}", file=sys.stderr)
        return set()


def main(argv: List[str]) -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("plan", "shard"))
    parser.add_argument("--job", required=True)
    parser.add_argument("--parts", type=json.loads, required=True)
    parser.add_argument("--prefix")
    parser.add_argument("--part")
    parser.add_argument("--inputs")
    parser.add_argument("--files")
    args = parser.parse_args(argv)
    inputs = args.inputs
    if args.files:
        with open(args.files, encoding="utf-8") as f:
            inputs = inputs_digest(args.parts, os.environ["FLAGS"], f.read().split("\n"))
    have = green(args.job, len(args.parts), inputs) if inputs else set()
    if args.mode == "plan":
        left = [p for i, p in enumerate(args.parts) if i not in have]
        emit(**{f"{args.prefix}_left": json.dumps(left), f"{args.prefix}_inputs": inputs})
    else:
        index = [str(p) for p in args.parts].index(args.part)
        emit(run=str(index not in have).lower())


if __name__ == "__main__":
    main(sys.argv[1:])
