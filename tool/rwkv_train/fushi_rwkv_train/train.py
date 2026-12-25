"""Training loop: user-level holdout, log loss by review index, user-bootstrap CI, ablations.

Everything derived from donations stays in process memory (numpy arrays -> CUDA tensors). Written to disk:
``metrics.jsonl`` / ``job.log`` (validated metrics only), ``summary.json`` (same metrics), ``config.json``
(the job config) and ``model.pt`` (weights only, ``state_dict``).
"""

from __future__ import annotations

import hashlib
import json
import math
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

import numpy as np
import torch
from torch import nn

from . import benchmark, secure_log
from .features import Ablation, AttributeTables, FeatureTable, build_features
from .history import UserHistory
from .models import BATCH_KEYS, ModelConfig, build_model, model_names

# Review-index buckets for the per-index log loss (index 0 = first review of the card).
INDEX_BUCKETS: tuple[tuple[str, int, int], ...] = (
    ("r0", 0, 0), ("r1", 1, 1), ("r2", 2, 2), ("r3", 3, 3), ("r4", 4, 4),
    ("r5_9", 5, 9), ("r10_19", 10, 19), ("r20p", 20, 1 << 30),
)


@dataclass(frozen=True)
class TrainConfig:
    run: str
    model: str = "mlp"
    steps: int = 2000
    batch_size: int = 8192
    lr: float = 2e-3
    weight_decay: float = 1e-4
    eval_every: int = 200
    seed: int = 20261211
    test_frac: float = 0.2
    val_frac: float = 0.1
    bootstrap: int = 1000
    use_fushi: bool = True
    use_benchmark: bool = False
    benchmark_limit: int = 0  # 0 = all users present locally
    ablation: Ablation = field(default_factory=Ablation)
    model_cfg: ModelConfig = field(default_factory=ModelConfig)
    word_freq_table: str | None = None  # file name under <root>/data/tables
    kanji_grade_table: str | None = None
    jmdict_table: str | None = None  # built by build_jmdict_table.py

    @staticmethod
    def from_json(doc: dict[str, Any]) -> "TrainConfig":
        """Strict parse: unknown keys and wrong types are errors (job files come from another account)."""
        simple = {f for f in TrainConfig.__dataclass_fields__} - {"ablation", "model_cfg"}
        unknown = set(doc) - simple - {"ablation", "model_cfg"}
        if unknown:
            raise ValueError("unknown job keys: " + ", ".join(sorted(unknown)))
        kw: dict[str, Any] = {}
        defaults = TrainConfig(run="x")
        for k in simple & set(doc):
            v = doc[k]
            want = type(getattr(defaults, k))
            if getattr(defaults, k) is None:
                if v is not None and not isinstance(v, str):
                    raise ValueError(f"{k} must be a string")
            elif want is float and isinstance(v, int) and not isinstance(v, bool):
                v = float(v)
            elif not isinstance(v, want) or (want is int and isinstance(v, bool)):
                raise ValueError(f"{k} must be {want.__name__}")
            kw[k] = v
        if "ablation" in doc:
            a = doc["ablation"]
            if not isinstance(a, dict) or set(a) - {"content", "bucket", "lookups"} or not all(isinstance(x, bool) for x in a.values()):
                raise ValueError("ablation must be {content,bucket,lookups: bool}")
            kw["ablation"] = Ablation(**a)
        if "model_cfg" in doc:
            m = doc["model_cfg"]
            if not isinstance(m, dict) or set(m) - set(ModelConfig.__dataclass_fields__):
                raise ValueError("bad model_cfg")
            kw["model_cfg"] = ModelConfig(**m)
        cfg = TrainConfig(**kw)
        cfg.validate()
        return cfg

    def validate(self) -> None:
        if self.model not in model_names():
            raise ValueError("unknown model")
        if not (1 <= self.steps <= 10_000_000 and 1 <= self.batch_size <= 1 << 20 and self.eval_every >= 1):
            raise ValueError("steps/batch_size/eval_every out of range")
        if not (0 < self.test_frac < 1 and 0 <= self.val_frac < 1 and self.test_frac + self.val_frac < 1):
            raise ValueError("bad split fractions")
        for t in (self.word_freq_table, self.kanji_grade_table, self.jmdict_table):
            if t is not None and (("/" in t) or ("\\" in t) or t.startswith(".")):
                raise ValueError("table must be a bare file name under data/tables")


def split_of(user: str, seed: int, test_frac: float, val_frac: float) -> str:
    """Deterministic user-level split: every review of a user lands in the same split."""
    h = int.from_bytes(hashlib.blake2b(f"{seed}:{user}".encode(), digest_size=8).digest(), "little") / 2**64
    if h < test_frac:
        return "test"
    if h < test_frac + val_frac:
        return "val"
    return "train"


def _to_device(ft: FeatureTable, device: torch.device) -> dict[str, torch.Tensor]:
    return {
        "core": torch.from_numpy(ft.core).to(device),
        "content": torch.from_numpy(ft.content).to(device),
        "chars": torch.from_numpy(ft.chars.astype(np.int64)).to(device),
        "bucket": torch.from_numpy(ft.bucket).to(device),
        "lookup": torch.from_numpy(ft.lookup).to(device),
        "flags": torch.from_numpy(ft.flags).to(device),
        "label": torch.from_numpy(ft.label).to(device),
    }


@torch.no_grad()
def _row_losses(model: nn.Module, data: dict[str, torch.Tensor], idx: torch.Tensor, batch: int) -> torch.Tensor:
    model.eval()
    out = []
    for s in range(0, idx.shape[0], batch):
        b = idx[s : s + batch]
        logits = model({k: data[k][b] for k in BATCH_KEYS})
        out.append(nn.functional.binary_cross_entropy_with_logits(logits.float(), data["label"][b], reduction="none"))
    model.train()
    return torch.cat(out) if out else torch.zeros(0, device=idx.device)


def _bootstrap_ci(user_of_row: np.ndarray, loss: np.ndarray, n_boot: int, seed: int) -> tuple[float, float]:
    users, inv = np.unique(user_of_row, return_inverse=True)
    sums = np.bincount(inv, weights=loss)
    counts = np.bincount(inv).astype(np.float64)
    if users.shape[0] < 2 or n_boot <= 0:
        return math.nan, math.nan
    rng = np.random.default_rng(seed)
    pick = rng.integers(0, users.shape[0], size=(n_boot, users.shape[0]))
    stats = sums[pick].sum(1) / counts[pick].sum(1)
    lo, hi = np.percentile(stats, [2.5, 97.5])
    return float(lo), float(hi)


def evaluate(
    model: nn.Module, data: dict[str, torch.Tensor], ft: FeatureTable, rows: np.ndarray, split: str, cfg: TrainConfig
) -> dict[str, Any]:
    idx = torch.from_numpy(rows).to(data["label"].device)
    loss = _row_losses(model, data, idx, cfg.batch_size).double().cpu().numpy()
    out: dict[str, Any] = {"split": split, "rows": int(rows.shape[0])}
    if rows.shape[0] == 0:
        return out
    out["logloss"] = float(loss.mean())
    lo, hi = _bootstrap_ci(ft.user_idx[rows], loss, cfg.bootstrap, cfg.seed)
    out["logloss_ci_lo"], out["logloss_ci_hi"] = lo, hi
    out["users"] = int(np.unique(ft.user_idx[rows]).shape[0])
    ri = ft.review_index[rows]
    for name, a, b in INDEX_BUCKETS:
        m = (ri >= a) & (ri <= b)
        out[f"n_{name}"] = int(m.sum())
        out[f"logloss_{name}"] = float(loss[m].mean()) if m.any() else None
    for name, col in (("content", 0), ("lookups", 1)):
        m = ft.flags[rows, col] > 0
        out[f"n_with_{name}"] = int(m.sum())
    return out


def load_users(cfg: TrainConfig, donations_dir: Path, benchmark_dir: Path, identity: Any) -> list[UserHistory]:
    from .secure_loader import load_donations

    users: list[UserHistory] = []
    if cfg.use_fushi:
        users.extend(load_donations(donations_dir, identity))
    if cfg.use_benchmark:
        limit = cfg.benchmark_limit or None
        users.extend(benchmark.load_users(benchmark_dir, limit))
    return users


def train(
    cfg: TrainConfig,
    users: list[UserHistory],
    run_dir: Path,
    tables_dir: Path | None = None,
    device: str | None = None,
) -> dict[str, Any]:
    """Train + evaluate; returns the final metrics (also written to ``summary.json``)."""
    torch.manual_seed(cfg.seed)
    np.random.seed(cfg.seed % (2**32))
    dev = torch.device(device or ("cuda" if torch.cuda.is_available() else "cpu"))
    secure_log.metric(
        "env", device=dev.type, torch=torch.__version__.replace("+", "_"), cuda=str(torch.version.cuda or "none"),
        gpu_cc=float("{}.{}".format(*torch.cuda.get_device_capability(dev))) if dev.type == "cuda" else None,
    )
    split = {u.user: split_of(u.user, cfg.seed, cfg.test_frac, cfg.val_frac) for u in users}
    train_users = {u for u, s in split.items() if s == "train"}
    tables = AttributeTables.load(
        tables_dir / cfg.word_freq_table if (tables_dir and cfg.word_freq_table) else None,
        tables_dir / cfg.kanji_grade_table if (tables_dir and cfg.kanji_grade_table) else None,
        tables_dir / cfg.jmdict_table if (tables_dir and cfg.jmdict_table) else None,
    )
    t0 = time.time()
    ft = build_features(users, cfg.ablation, tables, cfg.model_cfg.bucket_n, prior_users=train_users)
    row_split = np.array([split[ft.users[i]] for i in range(len(ft.users))], dtype=object)[ft.user_idx]
    rows = {s: np.nonzero(row_split == s)[0] for s in ("train", "val", "test")}
    secure_log.metric(
        "features", seconds=round(time.time() - t0, 3), rows=len(ft), users=len(ft.users),
        train_rows=int(rows["train"].shape[0]), val_rows=int(rows["val"].shape[0]), test_rows=int(rows["test"].shape[0]),
        train_users=len(train_users), ablation=cfg.ablation.tag(),
    )
    if rows["train"].shape[0] == 0:
        raise ValueError("no training rows")
    data = _to_device(ft, dev)
    model = build_model(cfg.model, cfg.model_cfg).to(dev)
    opt = torch.optim.AdamW(model.parameters(), lr=cfg.lr, weight_decay=cfg.weight_decay)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=cfg.lr, total_steps=cfg.steps, pct_start=0.1)
    train_idx = torch.from_numpy(rows["train"]).to(dev)
    gen = torch.Generator(device=dev).manual_seed(cfg.seed)
    best_val, best_state, best_step = math.inf, None, 0
    secure_log.metric("train.start", model=cfg.model, params=sum(p.numel() for p in model.parameters()), steps=cfg.steps)
    t0 = time.time()
    run_loss = 0.0
    for step in range(1, cfg.steps + 1):
        pick = train_idx[torch.randint(0, train_idx.shape[0], (cfg.batch_size,), device=dev, generator=gen)]
        logits = model({k: data[k][pick] for k in BATCH_KEYS})
        loss = nn.functional.binary_cross_entropy_with_logits(logits.float(), data["label"][pick])
        opt.zero_grad(set_to_none=True)
        loss.backward()
        nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        opt.step()
        sched.step()
        run_loss += float(loss.detach())
        if step % cfg.eval_every == 0 or step == cfg.steps:
            span = cfg.eval_every if step % cfg.eval_every == 0 else step % cfg.eval_every
            fields: dict[str, Any] = {"step": step, "train_loss": run_loss / span, "lr": sched.get_last_lr()[0],
                                      "seconds": round(time.time() - t0, 3)}
            run_loss = 0.0
            if rows["val"].shape[0]:
                v = float(_row_losses(model, data, torch.from_numpy(rows["val"]).to(dev), cfg.batch_size).mean())
                fields["val_logloss"] = v
                if v < best_val:
                    best_val, best_step = v, step
                    best_state = {k: t.detach().clone() for k, t in model.state_dict().items()}
            secure_log.metric("train.step", **fields)
    if best_state is not None:
        model.load_state_dict(best_state)
    results = {s: evaluate(model, data, ft, rows[s], s, cfg) for s in ("val", "test")}
    for s, r in results.items():
        secure_log.metric("eval", **r)
    run_dir.mkdir(parents=True, exist_ok=True)
    torch.save(model.state_dict(), run_dir / "model.pt")
    summary = {"run": cfg.run, "best_step": best_step, "ablation": cfg.ablation.tag(), "results": results,
               "guard": secure_log.summary()}
    # summary.json holds only fields that already passed metric validation
    (run_dir / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=True), encoding="ascii")
    (run_dir / "config.json").write_text(json.dumps(_cfg_json(cfg), indent=2, ensure_ascii=True), encoding="ascii")
    secure_log.metric("train.done", best_step=best_step, **{"guard_" + k: v for k, v in secure_log.summary().items()})
    return summary


def _cfg_json(cfg: TrainConfig) -> dict[str, Any]:
    d = asdict(cfg)
    return d
