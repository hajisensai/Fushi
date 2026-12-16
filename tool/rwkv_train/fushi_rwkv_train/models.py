"""Pluggable per-review models.

Contract every model keeps (so the training loop, metrics and ablations stay model-agnostic):

* constructed as ``cls(cfg: ModelConfig)`` and registered with :func:`register`;
* ``forward(batch)`` takes the tensors of :data:`BATCH_KEYS` for B rows (see :mod:`features` for shapes)
  and returns **logits** ``[B]`` of P(recall);
* it must use only those tensors — ablations work by zero-filling channels and clearing the
  ``flags`` bits, so a model never needs to know which switches are on.

Sequence models (the RWKV fine-tune) plug in the same way once they consume a per-user ordered batch;
the row-wise baseline here is the reference the new signals are measured against.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

import torch
from torch import nn

from .features import CHAR_LEN, CHAR_PAD, CHAR_VOCAB, CONTENT_DIM, CORE_DIM, LOOKUP_DIM

BATCH_KEYS: tuple[str, ...] = ("core", "content", "chars", "bucket", "lookup", "flags")
Batch = dict[str, torch.Tensor]


@dataclass(frozen=True)
class ModelConfig:
    bucket_n: int = 1 << 16
    hidden: int = 256
    char_dim: int = 32
    bucket_dim: int = 16
    dropout: float = 0.1


class ReviewModel(nn.Module):
    """Base class: subclasses implement ``forward(batch) -> logits[B]``."""

    def forward(self, batch: Batch) -> torch.Tensor:  # pragma: no cover - abstract
        raise NotImplementedError


_REGISTRY: dict[str, Callable[[ModelConfig], ReviewModel]] = {}


def register(name: str) -> Callable[[type[ReviewModel]], type[ReviewModel]]:
    def deco(cls: type[ReviewModel]) -> type[ReviewModel]:
        if name in _REGISTRY:
            raise ValueError(f"model {name} registered twice")
        _REGISTRY[name] = cls
        return cls

    return deco


def model_names() -> list[str]:
    return sorted(_REGISTRY)


def build_model(name: str, cfg: ModelConfig) -> ReviewModel:
    if name not in _REGISTRY:
        raise ValueError(f"unknown model {name}; known: {', '.join(model_names())}")
    return _REGISTRY[name](cfg)


NUMERIC_DIM = CORE_DIM + CONTENT_DIM + LOOKUP_DIM + 2


def _numeric(batch: Batch) -> torch.Tensor:
    return torch.cat([batch["core"], batch["content"], batch["lookup"], batch["flags"]], dim=1)


@register("logreg")
class LogisticModel(ReviewModel):
    """Logistic regression over the numeric channels (the GBDT/logistic residual probe of spec 第 3 步)."""

    def __init__(self, cfg: ModelConfig) -> None:
        super().__init__()
        self.linear = nn.Linear(NUMERIC_DIM, 1)

    def forward(self, batch: Batch) -> torch.Tensor:
        return self.linear(_numeric(batch)).squeeze(1)


class CharEncoder(nn.Module):
    """Character-level encoder of headword + reading: embedding -> 1D conv -> masked mean+max pool."""

    def __init__(self, dim: int) -> None:
        super().__init__()
        self.emb = nn.Embedding(CHAR_VOCAB, dim, padding_idx=CHAR_PAD)
        self.conv = nn.Conv1d(dim, dim, kernel_size=3, padding=1)
        self.out_dim = 2 * dim

    def forward(self, chars: torch.Tensor) -> torch.Tensor:
        mask = (chars != CHAR_PAD).unsqueeze(2)  # [B, L, 1]
        x = self.emb(chars)  # [B, L, D]
        x = torch.relu(self.conv(x.transpose(1, 2))).transpose(1, 2) * mask
        count = mask.sum(1).clamp(min=1)
        mean = x.sum(1) / count
        maxp = x.masked_fill(~mask, float("-inf")).amax(1)
        maxp = torch.where(mask.any(1), maxp, torch.zeros_like(maxp))
        return torch.cat([mean, maxp], dim=1)


@register("mlp")
class MlpModel(ReviewModel):
    """Baseline: numeric channels + char encoder + hashed word-bucket embedding -> MLP."""

    def __init__(self, cfg: ModelConfig) -> None:
        super().__init__()
        assert CHAR_LEN > 0
        self.chars = CharEncoder(cfg.char_dim)
        self.bucket = nn.Embedding(cfg.bucket_n + 1, cfg.bucket_dim, padding_idx=0)
        d = NUMERIC_DIM + self.chars.out_dim + cfg.bucket_dim
        self.net = nn.Sequential(
            nn.LayerNorm(d),
            nn.Linear(d, cfg.hidden),
            nn.GELU(),
            nn.Dropout(cfg.dropout),
            nn.Linear(cfg.hidden, cfg.hidden),
            nn.GELU(),
            nn.Dropout(cfg.dropout),
            nn.Linear(cfg.hidden, 1),
        )

    def forward(self, batch: Batch) -> torch.Tensor:
        x = torch.cat([_numeric(batch), self.chars(batch["chars"]), self.bucket(batch["bucket"])], dim=1)
        return self.net(x).squeeze(1)
