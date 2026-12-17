"""Metrics-only output for jobs that hold decrypted donation content.

``install()`` replaces every output channel of the process:

* the root logger gets a single handler whose filter refuses every record that is not a validated metric
  (records from torch / numpy / anything else are counted and dropped);
* ``sys.stdout`` / ``sys.stderr`` become sinks that drop text and only count it, so a stray ``print(tensor)``
  or a library dumping an array cannot reach a log file;
* ``warnings`` are reduced to category + file:line;
* uncaught exceptions are reduced to the exception type + ``file:line:function`` frames (messages can embed
  data, e.g. ``ValueError(f"bad row {row}")``, so they are never written).

A metric is ``event`` + flat fields. Field values must be numbers / bools / None; strings are only allowed for
a fixed set of descriptive keys and must match a short ASCII pattern, so no headword (always non-ASCII for
Japanese, but also e.g. romaji) can be smuggled through a string field.

This is a guard against *accidents* in code that is reviewed. A deliberately modified job can still leak;
see README.md "Security boundary".
"""

from __future__ import annotations

import io
import json
import logging
import math
import os
import re
import sys
import threading
import time
import traceback
import warnings
from pathlib import Path
from typing import Any

_NAME_RE = re.compile(r"^[a-z][a-z0-9_.]{0,63}$")
_STR_RE = re.compile(r"^[A-Za-z0-9_.:+\-/=]{0,64}$")
# Keys whose value may be a (pattern-checked) string. Everything else must be numeric.
STRING_KEYS: frozenset[str] = frozenset(
    {
        "run", "model", "phase", "split", "bucket", "status", "device", "torch", "cuda", "category",
        "file", "func", "exc_type", "ablation", "source", "job", "kind", "version", "reason", "set_id",
    }
)

_METRIC_ATTR = "fushi_metric"
_lock = threading.Lock()
_state: dict[str, Any] = {"metrics_path": None, "refused": 0, "dropped_chars": 0, "installed": False}


class MetricError(ValueError):
    pass


def validate(event: str, fields: dict[str, Any]) -> dict[str, Any]:
    """Return the metric as a JSON-ready dict or raise ``MetricError`` (the message never echoes values)."""
    if not isinstance(event, str) or not _NAME_RE.match(event):
        raise MetricError("metric event name rejected")
    out: dict[str, Any] = {"event": event}
    for key, value in fields.items():
        if not isinstance(key, str) or not _NAME_RE.match(key) or key == "event":
            raise MetricError("metric field name rejected")
        if value is None or isinstance(value, bool):
            out[key] = value
        elif isinstance(value, int):
            out[key] = int(value)
        elif isinstance(value, float):
            out[key] = value if math.isfinite(value) else None
        elif hasattr(value, "item") and getattr(value, "ndim", 1) == 0:  # numpy / torch scalar
            item = value.item()
            if isinstance(item, (bool, int)) or item is None:
                out[key] = item
            elif isinstance(item, float):
                out[key] = item if math.isfinite(item) else None
            else:
                raise MetricError(f"metric field {key} has a non-numeric scalar")
        elif isinstance(value, str):
            if key not in STRING_KEYS or not _STR_RE.match(value):
                raise MetricError(f"metric field {key}: string value not allowed")
            out[key] = value
        else:
            raise MetricError(f"metric field {key}: type not allowed")
    return out


class MetricOnlyFilter(logging.Filter):
    """Pass only records created by :func:`metric`; count the rest."""

    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(getattr(record, _METRIC_ATTR, None), dict):
            return True
        with _lock:
            _state["refused"] += 1
        return False


class _JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        payload = dict(getattr(record, _METRIC_ATTR))
        payload["ts"] = round(record.created, 3)
        return json.dumps(payload, ensure_ascii=True, separators=(",", ":"))


class _DroppingStream(io.TextIOBase):
    """A text stream that swallows everything and only counts characters."""

    def writable(self) -> bool:
        return True

    def write(self, s: str) -> int:
        with _lock:
            _state["dropped_chars"] += len(s)
        return len(s)

    def flush(self) -> None:
        return None


def metric(event: str, **fields: Any) -> dict[str, Any]:
    """Validate and emit one metric to the job log and (when configured) ``metrics.jsonl``."""
    payload = validate(event, fields)
    logging.getLogger("fushi.metrics").info("", extra={_METRIC_ATTR: payload})
    path = _state["metrics_path"]
    if path is not None:
        line = json.dumps({**payload, "ts": round(time.time(), 3)}, ensure_ascii=True, separators=(",", ":"))
        with _lock, open(path, "a", encoding="ascii") as f:
            f.write(line + "\n")
    return payload


def _sanitized_frames(tb: Any) -> list[str]:
    return [
        f"{os.path.basename(fs.filename)}:{fs.lineno}:{fs.name}" for fs in traceback.extract_tb(tb, limit=32)
    ]


def report_exception(exc: BaseException) -> None:
    """Emit an exception as type + frames only (never its message or locals)."""
    frames = _sanitized_frames(exc.__traceback__)
    fields: dict[str, Any] = {"exc_type": type(exc).__name__[:64], "frames": len(frames)}
    try:
        metric("job.exception", **fields)
        for i, fr in enumerate(frames):
            file, line, func = fr.rsplit(":", 2)
            metric("job.exception.frame", index=i, file=_ascii_or_hash(file), line=int(line), func=_ascii_or_hash(func))
    except MetricError:
        metric("job.exception", exc_type="unprintable")


def _ascii_or_hash(text: str) -> str:
    text = text[:64]
    return text if _STR_RE.match(text) else "nonascii"


def install(log_path: Path | None, metrics_path: Path | None) -> None:
    """Lock down every output channel of the current process; a second call only retargets the run files."""
    root = logging.getLogger()
    for h in list(root.handlers):
        root.removeHandler(h)
        h.close()
    handler: logging.Handler
    if log_path is not None:
        handler = logging.FileHandler(log_path, encoding="ascii")
    else:
        handler = logging.StreamHandler(sys.__stdout__)
    handler.addFilter(MetricOnlyFilter())
    handler.setFormatter(_JsonFormatter())
    root.addHandler(handler)
    root.setLevel(logging.INFO)
    logging.captureWarnings(False)
    with _lock:
        _state["metrics_path"] = metrics_path
        _state["refused"] = 0
        _state["dropped_chars"] = 0
        if _state["installed"]:
            return  # stdio / hooks already locked down; only the per-run files changed
        _state["installed"] = True

    sys.stdout = _DroppingStream()
    sys.stderr = _DroppingStream()

    def _showwarning(message, category, filename, lineno, file=None, line=None):  # noqa: ANN001
        metric("warning", category=_ascii_or_hash(category.__name__), file=_ascii_or_hash(os.path.basename(filename)), line=int(lineno))

    warnings.showwarning = _showwarning

    def _excepthook(exc_type, exc, tb):  # noqa: ANN001
        if exc is None:
            exc = exc_type()
        exc.__traceback__ = tb
        report_exception(exc)

    sys.excepthook = _excepthook
    threading.excepthook = lambda args: _excepthook(args.exc_type, args.exc_value, args.exc_traceback)


def summary() -> dict[str, int]:
    """Counters of what the guard refused / dropped (themselves safe to emit as metrics)."""
    with _lock:
        return {"refused_log_records": int(_state["refused"]), "dropped_stdio_chars": int(_state["dropped_chars"])}
