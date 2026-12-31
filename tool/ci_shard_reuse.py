#!/usr/bin/env python3
"""Which shards of the PR fast gate has one of our own machines run green?

The affected tests of a pull request (main.yml's affected-tests) are cut into
shards. The scheduler on the maintainer's machine may have a cloud machine run
one that is still queued here; it reads the logs itself and then writes the
commit status `affected-tests/<i>-of-<n>`, success only
(fushi/tool/local_gate.dart --assist-hosted). A shard that has one is not run
again. Anything unclear, any error included, means "run it here".

    ci_shard_reuse.py plan  --total=N --files=LIST    before the matrix is made
    ci_shard_reuse.py shard --shard=I/N --inputs=D    when a shard gets a machine

Outputs (to $GITHUB_OUTPUT, or stdout):
  plan:   shards=[0, 2, ...]   the ones to run
          inputs=<digest>      of what the tests are chosen by, see inputs_digest
  shard:  run=true|false

A status counts only when its description names the same digest, and when it is
not written by a workflow (github-actions[bot]): any pull request can make one
do that. A fast gate is information for the author, a release never asks it
(docs/agent/ci.md "哪些 job 由自己的机器代跑").

Environment: GITHUB_REPOSITORY, HEAD_SHA, FLAGS (the flags the tests are chosen
with), GH_TOKEN (gh).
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

CONTEXT = re.compile(r"affected-tests/(\d+)-of-(\d+)\Z")
INPUTS = re.compile(r"(?:^|\s)inputs=([0-9a-f]{16})(?=\s|$)")
SCHEME = "fushi-affected-v1"


def inputs_digest(flags: str, changed: Iterable[str]) -> str:
    """The commit fixes the tree; what else chooses the tests is the list of
    changed files and the flags. affected_status.dart computes the same."""
    paths = sorted({p.strip().encode() for p in changed} - {b""})
    text = b"\n".join([SCHEME.encode(), " ".join(flags.split()).encode(), *paths])
    return hashlib.sha256(text + b"\n").hexdigest()[:16]


def done(statuses: Iterable[Any], total: int, inputs: str) -> Set[int]:
    out = set()
    for s in statuses:
        context = CONTEXT.match(s["context"])
        names = INPUTS.search(s.get("description") or "")
        login = (s.get("creator") or {}).get("login") or "github-actions[bot]"
        if (
            context
            and int(context[2]) == total
            and int(context[1]) < total
            and s["state"] == "success"
            and names
            and names[1] == inputs
            and login != "github-actions[bot]"
        ):
            out.add(int(context[1]))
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


def green(total: int, inputs: str) -> Set[int]:
    try:
        return done(read_statuses(), total, inputs)
    except Exception as e:  # pylint: disable=broad-except
        print(f"cannot tell what is green already, so it runs here: {e}", file=sys.stderr)
        return set()


def main(argv: List[str]) -> None:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="mode", required=True)
    plan = sub.add_parser("plan")
    plan.add_argument("--total", type=int, required=True)
    plan.add_argument("--files", required=True)
    shard = sub.add_parser("shard")
    shard.add_argument("--shard", required=True)
    shard.add_argument("--inputs", required=True)
    args = parser.parse_args(argv)
    if args.mode == "plan":
        with open(args.files, encoding="utf-8") as f:
            inputs = inputs_digest(os.environ["FLAGS"], f.read().split("\n"))
        have = green(args.total, inputs)
        emit(shards=json.dumps([i for i in range(args.total) if i not in have]),
             inputs=inputs)
    else:
        index, total = map(int, args.shard.split("/"))
        run = not args.inputs or index not in green(total, args.inputs)
        emit(run=str(run).lower())


if __name__ == "__main__":
    main(sys.argv[1:])
