"""End-to-end smoke test, runnable as any account with a throwaway identity in a scratch directory.

synthesize donations -> age-encrypt content -> DPAPI-protected throwaway identity -> job file ->
in-memory decrypt -> features -> train N steps on the GPU -> metrics. Then it checks that no headword
reached any file under the scratch root (ciphertext only on disk, metrics only in logs).
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

from . import identity
from .jobs import run_job
from .paths import TrainPaths
from .synth import write_donations


def _contains_any(root: Path, needles: list[bytes]) -> list[str]:
    hits = []
    for p in root.rglob("*"):
        if p.is_file():
            blob = p.read_bytes()
            if any(n in blob for n in needles):
                hits.append(str(p.relative_to(root)))
    return hits


def run_smoke(scratch: Path, steps: int = 50, donors: int = 40, cards: int = 150, days: int = 240) -> dict:
    root = scratch / "fushi-train-smoke"
    if root.exists():
        raise SystemExit(f"{root} exists; pass a fresh scratch dir")
    paths = TrainPaths(root)
    recipient = identity.keygen(paths.secrets, paths.public)  # throwaway identity, DPAPI of the current user
    assert identity.keygen(paths.secrets, paths.public) == recipient, "keygen must be idempotent"
    words = write_donations(paths.donations, recipient, donors, cards, days, seed=7)
    needles = sorted({w.encode("utf-8") for w in words if len(w) >= 3})
    report: dict = {"root": str(root), "plaintext_hits_after_encrypt": _contains_any(root, needles)}

    runs = []
    for name, ablation in (("smoke-full", {}), ("smoke-nocontent", {"content": False, "bucket": False, "lookups": False})):
        job = paths.jobs / f"{name}.json"
        job.parent.mkdir(parents=True, exist_ok=True)
        job.write_text(json.dumps({"kind": "train", "config": {
            "run": name, "steps": steps, "eval_every": 10, "batch_size": 4096, "ablation": ablation,
            "test_frac": 0.25, "val_frac": 0.15, "bootstrap": 200}}), encoding="utf-8")
        rc = run_job(paths, job)
        summary_path = paths.run_dir(name) / "summary.json"
        summary = json.loads(summary_path.read_text(encoding="ascii")) if summary_path.exists() else None
        runs.append({"run": name, "exit": rc, "summary": summary})
    report["runs"] = runs
    report["plaintext_hits_after_training"] = _contains_any(root, needles)
    metrics_lines = (paths.run_dir("smoke-full") / "metrics.jsonl").read_text(encoding="ascii").splitlines()
    report["metrics_lines"] = len(metrics_lines)
    return report


def main(argv: list[str]) -> int:
    scratch = Path(argv[0])
    steps = int(argv[1]) if len(argv) > 1 else 50
    report = run_smoke(scratch, steps)
    out = scratch / "smoke-report.json"
    out.write_text(json.dumps(report, indent=2, ensure_ascii=True), encoding="ascii")
    ok = (
        not report["plaintext_hits_after_encrypt"]
        and not report["plaintext_hits_after_training"]
        and all(r["exit"] == 0 and r["summary"] for r in report["runs"])
    )
    sys.__stdout__.write(json.dumps({"ok": ok, "report": str(out)}) + "\n")
    return 0 if ok else 1
