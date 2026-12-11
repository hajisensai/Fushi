"""Job files: the only input a training run takes from outside the training account.

A job is a small JSON file dropped into ``<root>\\jobs\\pending`` by anyone; the scheduled task (running as
``fushitrain``) runs it. Because the author is untrusted, the format is strict and carries **no paths**:
inputs are fixed under ``<root>\\data``, outputs under ``<root>\\runs\\<run>``. Kinds:

* ``{"kind": "keygen"}`` — create the age identity if missing, (re)write ``public\\recipient.txt``;
* ``{"kind": "gpu_check"}`` — report torch / CUDA / device as metrics;
* ``{"kind": "train", "config": {...TrainConfig...}}``.
"""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any

from . import identity, secure_log
from .paths import TrainPaths

MAX_JOB_BYTES = 64 * 1024


def read_job(path: Path) -> dict[str, Any]:
    raw = path.read_bytes()
    if len(raw) > MAX_JOB_BYTES:
        raise ValueError("job file too large")
    doc = json.loads(raw.decode("utf-8"))
    if not isinstance(doc, dict) or doc.get("kind") not in ("keygen", "gpu_check", "train"):
        raise ValueError("job kind must be keygen / gpu_check / train")
    allowed = {"kind", "config"} if doc["kind"] == "train" else {"kind"}
    if set(doc) - allowed:
        raise ValueError("unknown job keys")
    return doc


def _fresh_run_dir(paths: TrainPaths, name: str) -> Path:
    run_dir = paths.run_dir(name)
    run_dir.mkdir(parents=True, exist_ok=False)  # never overwrite an earlier run
    return run_dir


def run_job(paths: TrainPaths, job_path: Path) -> int:
    doc = read_job(job_path)
    kind = doc["kind"]
    if kind == "train":
        from .train import TrainConfig

        cfg = TrainConfig.from_json(doc.get("config") or {})
        run_dir = _fresh_run_dir(paths, cfg.run)
    else:
        run_dir = _fresh_run_dir(paths, f"{kind}-{time.strftime('%Y%m%d-%H%M%S')}")
    secure_log.install(run_dir / "job.log", run_dir / "metrics.jsonl")
    secure_log.metric("job.start", kind=kind)
    try:
        if kind == "keygen":
            existed = (paths.secrets / identity.IDENTITY_FILE).exists()
            identity.keygen(paths.secrets, paths.public)
            secure_log.metric("keygen", status="existing" if existed else "created")
        elif kind == "gpu_check":
            gpu_check()
        else:
            from .train import load_users, train

            ident = identity.load_identity(paths.secrets / identity.IDENTITY_FILE) if cfg.use_fushi else None
            users = load_users(cfg, paths.donations, paths.benchmark, ident)
            del ident
            train(cfg, users, run_dir, tables_dir=paths.root / "data" / "tables")
    except BaseException as exc:  # noqa: BLE001 - reported as type + frames only
        secure_log.report_exception(exc)
        secure_log.metric("job.end", status="failed")
        return 1
    secure_log.metric("job.end", status="ok")
    return 0


def gpu_check() -> None:
    import torch

    avail = torch.cuda.is_available()
    fields: dict[str, Any] = {"torch": torch.__version__, "cuda": str(torch.version.cuda or "none"), "available": avail}
    if avail:
        cc = torch.cuda.get_device_capability(0)
        fields["cc_major"], fields["cc_minor"] = cc
        fields["sm120_in_build"] = "sm_120" in torch.cuda.get_arch_list()
        fields["mem_gib"] = round(torch.cuda.get_device_properties(0).total_memory / 2**30, 2)
        a = torch.randn(4096, 4096, device="cuda")
        torch.cuda.synchronize()
        t = time.time()
        for _ in range(20):
            b = a @ a
        torch.cuda.synchronize()
        fields["matmul_tflops"] = round(20 * 2 * 4096**3 / (time.time() - t) / 1e12, 2)
        fields["matmul_finite"] = bool(torch.isfinite(b).all())
    secure_log.metric("gpu_check", **fields)
