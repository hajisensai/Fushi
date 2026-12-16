"""CLI: ``python -m fushi_rwkv_train <command>`` (see README.md)."""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

from .paths import DEFAULT_ROOT, TrainPaths


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="fushi_rwkv_train")
    sub = ap.add_subparsers(dest="cmd", required=True)
    j = sub.add_parser("run-job", help="run one job file (what the scheduled task calls)")
    j.add_argument("job", type=Path)
    j.add_argument("--root", type=Path, default=DEFAULT_ROOT)
    s = sub.add_parser("smoke", help="end-to-end smoke test with a throwaway identity in a scratch dir")
    s.add_argument("scratch", type=Path)
    s.add_argument("--steps", type=int, default=50)
    d = sub.add_parser("download-benchmark", help="download anki-revlogs-10k (gated; accept its terms first)")
    d.add_argument("--dest", type=Path, default=TrainPaths(DEFAULT_ROOT).benchmark)
    d.add_argument("--token-env", default="HF_TOKEN")
    args = ap.parse_args(argv)

    if args.cmd == "run-job":
        from .jobs import run_job

        return run_job(TrainPaths(args.root), args.job)
    if args.cmd == "smoke":
        from .smoke import main as smoke_main

        return smoke_main([str(args.scratch), str(args.steps)])
    if args.cmd == "download-benchmark":
        from .benchmark import download

        print(download(args.dest, os.environ.get(args.token_env)))
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
