"""Job files: the only input a training run takes from outside the training account.

A job is a small JSON file dropped into ``<root>\\jobs\\pending`` by anyone; the scheduled task (running as
``fushitrain``) runs it. Because the author is untrusted, the format is strict and carries **no paths**:
inputs are fixed under ``<root>\\data``, outputs under ``<root>\\runs\\<run>``. Kinds:

* ``{"kind": "keygen"}`` — create the (post-quantum) age identity if missing, (re)write ``public\\recipient.txt``;
* ``{"kind": "retire_identity", "config": {"confirm": "<current recipient>"}}`` — move the identity to
  ``secrets\\retired\\`` and drop ``recipient.txt`` so the next ``keygen`` makes a new one (``identity.retire``);
* ``{"kind": "gpu_check"}`` — report torch / CUDA / device as metrics;
* ``{"kind": "train", "config": {...TrainConfig...}}``;
* ``{"kind": "backup_identity", "config": {"holders": [...], "threshold": k}}``,
  ``{"kind": "restore_prepare"}``, ``{"kind": "restore_identity", "config": {"manifest": ..., "shares": [...]}}``
  (``keybackup.py``).

A restore job carries key shares. The runner (``run_task.ps1``) moves every job file to ``jobs\\done`` /
``jobs\\failed`` afterwards, where the operator account can read it, so :func:`run_job` overwrites the file of
any job that is not a known share-free kind (restore jobs, and anything that does not parse) before the job
does anything else.
"""

from __future__ import annotations

import json
import os
import re
import secrets
import stat
import time
from pathlib import Path, PureWindowsPath
from typing import Any, BinaryIO

from . import identity, keybackup, secure_log
from .errors import JobRejected
from .paths import TrainPaths

MAX_JOB_BYTES = 64 * 1024
KINDS: tuple[str, ...] = (
    "keygen", "retire_identity", "gpu_check", "train", "backup_identity", "restore_prepare", "restore_identity",
)
CONFIG_KINDS: frozenset[str] = frozenset({"retire_identity", "train", "backup_identity", "restore_identity"})
# Kinds whose job file is guaranteed to carry no secret; every other file is scrubbed by run_job.
SHARE_FREE_KINDS: frozenset[str] = frozenset(
    {"keygen", "retire_identity", "gpu_check", "train", "backup_identity", "restore_prepare"}
)


def read_job(path: Path) -> dict[str, Any]:
    with path.open("rb") as f:
        return _parse_job(f.read(MAX_JOB_BYTES + 1))


def _parse_job(raw: bytes) -> dict[str, Any]:
    if len(raw) > MAX_JOB_BYTES:
        raise ValueError("job file too large")
    doc = json.loads(raw.decode("utf-8"))
    if not isinstance(doc, dict) or doc.get("kind") not in KINDS:
        raise ValueError("job kind must be one of " + " / ".join(KINDS))
    allowed = {"kind", "config"} if doc["kind"] in CONFIG_KINDS else {"kind"}
    if set(doc) - allowed:
        raise ValueError("unknown job keys")
    return doc


# The scheduler prefixes the original filename with yyyyMMdd-HHmmss-.
_JOB_NAME = re.compile(r"(?:[0-9]{8}-[0-9]{6}-)?[A-Za-z0-9][A-Za-z0-9_.-]{0,80}\.json", re.ASCII | re.I)


def _check_file(info: os.stat_result) -> None:
    if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
            or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
        raise ValueError("job must be a single-link regular file")


def _open_claimed(paths: TrainPaths, path: Path) -> BinaryIO:
    """Accept only direct children of the runner-owned jobs/running directory."""
    running = paths.jobs / "running"
    if (path.parent != running or not _JOB_NAME.fullmatch(path.name)
            or PureWindowsPath(path.name).is_reserved()):
        raise ValueError("expected a claimed job")
    # The configured root is trusted. Reject symlinks and Windows junctions below it.
    directories = {}
    for directory in (paths.jobs, running):
        info = directory.lstat()
        if (not stat.S_ISDIR(info.st_mode)
                or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
            raise ValueError("invalid job directory")
        directories[directory] = info
    target = running / path.name
    expected = target.lstat()
    _check_file(expected)
    if os.name == "nt":
        import _winapi
        import msvcrt

        # OPEN_EXISTING, no sharing (including delete), FILE_FLAG_OPEN_REPARSE_POINT.
        handle = _winapi.CreateFile(str(target), 0xC0000000, 0, 0, 3, 0x00200000, 0)
        try:
            fd = msvcrt.open_osfhandle(handle, os.O_RDWR | os.O_BINARY)
        except BaseException:
            _winapi.CloseHandle(handle)
            raise
    else:
        fd = os.open(target, os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        opened = os.fstat(fd)
        _check_file(opened)
        if any(not os.path.samestat(info, d.lstat()) for d, info in directories.items()):
            raise ValueError("job directory changed during open")
        if not os.path.samestat(expected, opened):
            raise ValueError("job changed during open")
        return os.fdopen(fd, "r+b")
    except BaseException:
        os.close(fd)
        raise


def _scrub_job(f: BinaryIO, kind: str) -> None:
    """Scrub only the already validated handle, never reopen the path after parsing."""
    info = os.fstat(f.fileno())
    _check_file(info)
    f.seek(0)
    remaining = info.st_size
    while remaining:
        remaining -= f.write(bytes(min(remaining, MAX_JOB_BYTES)))
    f.flush()
    os.fsync(f.fileno())
    f.seek(0)
    f.truncate()
    f.write(json.dumps({"kind": kind if kind in KINDS else "unknown", "scrubbed": True}).encode("ascii"))
    f.flush()
    os.fsync(f.fileno())


def _fresh_run_dir(paths: TrainPaths, name: str) -> Path:
    run_dir = paths.run_dir(name)
    run_dir.mkdir(parents=True, exist_ok=False)  # never overwrite an earlier run
    return run_dir


def run_job(paths: TrainPaths, job_path: Path) -> int:
    with _open_claimed(paths, job_path) as f:
        raw = f.read(MAX_JOB_BYTES + 1)
        doc: dict[str, Any] | None = None
        try:
            doc = _parse_job(raw)
        finally:
            if doc is None or doc["kind"] not in SHARE_FREE_KINDS:
                _scrub_job(f, doc["kind"] if doc else "unknown")
        del raw
    return _run(paths, doc)


def _run(paths: TrainPaths, doc: dict[str, Any]) -> int:
    kind = doc["kind"]
    if kind == "train":
        from .train import TrainConfig

        cfg = TrainConfig.from_json(doc.get("config") or {})
        run_dir = _fresh_run_dir(paths, cfg.run)
    else:
        # random suffix: two jobs of one kind in the same second must not collide on the run directory
        run_dir = _fresh_run_dir(paths, f"{kind}-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(3)}")
    secure_log.install(run_dir / "job.log", run_dir / "metrics.jsonl")
    secure_log.metric("job.start", kind=kind)
    try:
        if kind == "keygen":
            existed = (paths.secrets / identity.IDENTITY_FILE).exists()
            identity.keygen(paths.age_tool, paths.secrets, paths.public)
            secure_log.metric("keygen", status="existing" if existed else "created")
        elif kind == "retire_identity":
            identity.retire(paths.age_tool, paths.secrets, paths.public, doc.get("config"))
            secure_log.metric("retire_identity", status="ok")
        elif kind == "gpu_check":
            gpu_check()
        elif kind == "backup_identity":
            manifest = keybackup.backup_identity(paths, doc.get("config"))
            secure_log.metric("backup", status="ok", set_id=manifest["setId"], holders=len(manifest["holders"]),
                              threshold=manifest["threshold"])
        elif kind == "restore_prepare":
            keybackup.restore_prepare(paths)
            secure_log.metric("restore_prepare", status="ok")
        elif kind == "restore_identity":
            config = doc.pop("config", None)
            keybackup.restore_identity(paths, config)
            secure_log.metric("restore", status="ok", shares=len(config["shares"]))
            del config
        else:
            from .train import load_users, train

            ident = identity.load_identity(paths.age_tool, paths.secrets / identity.IDENTITY_FILE) if cfg.use_fushi else None
            users = load_users(cfg, paths.donations, paths.benchmark, ident)
            del ident
            train(cfg, users, run_dir, tables_dir=paths.root / "data" / "tables")
    except BaseException as exc:  # noqa: BLE001 - reported as type + frames only
        if isinstance(exc, JobRejected):
            secure_log.metric("job.rejected", reason=exc.reason, index=exc.index)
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
