"""Refusals with a fixed reason code (``jobs.py`` turns them into one ``job.rejected`` metric)."""

from __future__ import annotations


class JobRejected(ValueError):
    """A request refused before (or instead of) touching key material.

    ``reason`` is a short code safe to log as a metric; the message never contains key or share material.
    """

    def __init__(self, reason: str, index: int | None = None) -> None:
        super().__init__(reason if index is None else f"{reason} (item {index})")
        self.reason = reason
        self.index = index
