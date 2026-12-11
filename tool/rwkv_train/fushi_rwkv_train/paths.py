"""Runtime layout outside the repo (docs/specs/2026-12-11-srs-rwkv-content-lookup.md section D)."""

from __future__ import annotations

import os
import re
from dataclasses import dataclass
from pathlib import Path

DEFAULT_ROOT = Path(os.environ.get("FUSHI_TRAIN_ROOT", r"D:\fushi-train"))
RUN_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")


@dataclass(frozen=True)
class TrainPaths:
    root: Path

    @property
    def venv(self) -> Path:
        return self.root / "venv"

    @property
    def code(self) -> Path:
        return self.root / "code"

    @property
    def secrets(self) -> Path:
        return self.root / "secrets"

    @property
    def public(self) -> Path:
        return self.root / "public"

    @property
    def donations(self) -> Path:
        return self.root / "data" / "donations"

    @property
    def benchmark(self) -> Path:
        return self.root / "data" / "anki-revlogs-10k"

    @property
    def jobs(self) -> Path:
        return self.root / "jobs"

    @property
    def runs(self) -> Path:
        return self.root / "runs"

    def run_dir(self, name: str) -> Path:
        if not RUN_NAME_RE.match(name):
            raise ValueError("invalid run name")
        return self.runs / name
