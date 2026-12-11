"""Shamir secret sharing, byte-wise over GF(256) (AES field, reduction polynomial x^8+x^4+x^3+x+1 = 0x11B).

Each secret byte ``s`` gets its own random polynomial ``f(x) = s + a1*x + ... + a(k-1)*x^(k-1)`` (coefficients
from :func:`secrets.token_bytes`); share ``x`` (1..n) holds ``f(x)`` for every byte. Any ``k`` shares give the
secret by Lagrange interpolation at 0; fewer than ``k`` carry no information about it.

No dependencies on purpose: ``recover_share.py`` imports this module on a holder's machine.

Share text: ``fushi-shamir-v1:<setId>:<k>:<n>:<x>:<hex>``. ``setId`` (16 hex chars, random per split) binds the
shares of one split, so shares of two different backups can never be combined into garbage silently.
Integrity of a reconstruction is *not* checked here (Shamir has none); the backup manifest's
``identityRecipient`` is the check (see ``keybackup.py``).

Python ints/bytes cannot be wiped and table lookups are not constant time; the threat model (README
"Security boundary") already trusts the memory of the process running this.
"""

from __future__ import annotations

import re
import secrets
from dataclasses import dataclass
from typing import Iterable, Sequence

PREFIX = "fushi-shamir-v1"
_SET_ID_RE = re.compile(r"^[0-9a-f]{16}$")
_TEXT_RE = re.compile(r"^fushi-shamir-v1:([0-9a-f]{16}):([0-9]{1,3}):([0-9]{1,3}):([0-9]{1,3}):((?:[0-9a-f]{2})+)$")
MAX_SECRET_BYTES = 4096


class ShareError(ValueError):
    """Malformed share, or shares that do not belong together. Messages never contain share bytes."""


def _tables() -> tuple[list[int], list[int]]:
    exp = [0] * 510
    log = [0] * 256
    v = 1
    for i in range(255):
        exp[i] = v
        log[v] = i
        # multiply by the generator 0x03: v*2 ^ v, reduced by 0x11B
        d = v << 1
        if d & 0x100:
            d ^= 0x11B
        v = d ^ v
    for i in range(255, 510):
        exp[i] = exp[i - 255]
    return exp, log


_EXP, _LOG = _tables()


def gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _EXP[_LOG[a] + _LOG[b]]


def gf_inv(a: int) -> int:
    if a == 0:
        raise ZeroDivisionError("0 has no inverse in GF(256)")
    return _EXP[255 - _LOG[a]]


def gf_eval(coeffs: Sequence[int], x: int) -> int:
    """Horner evaluation; ``coeffs[0]`` is the constant term."""
    acc = 0
    for c in reversed(coeffs):
        acc = gf_mul(acc, x) ^ c
    return acc


@dataclass(frozen=True)
class Share:
    set_id: str
    k: int
    n: int
    x: int
    y: bytes

    def __post_init__(self) -> None:
        if not _SET_ID_RE.match(self.set_id):
            raise ShareError("bad set id")
        if not (2 <= self.k <= self.n <= 255) or not (1 <= self.x <= self.n):
            raise ShareError("bad share parameters")
        if not (1 <= len(self.y) <= MAX_SECRET_BYTES):
            raise ShareError("bad share length")

    def to_text(self) -> str:
        return f"{PREFIX}:{self.set_id}:{self.k}:{self.n}:{self.x}:{self.y.hex()}"

    @staticmethod
    def parse(text: str) -> "Share":
        if not isinstance(text, str):
            raise ShareError("share must be text")
        m = _TEXT_RE.match(text.strip())
        if not m:
            raise ShareError("not a fushi-shamir-v1 share")
        set_id, k, n, x, hexdata = m.groups()
        return Share(set_id, int(k), int(n), int(x), bytes.fromhex(hexdata))

    def __repr__(self) -> str:  # never show share bytes in a repr / traceback
        return f"Share(set_id={self.set_id!r}, k={self.k}, n={self.n}, x={self.x}, len={len(self.y)})"


def new_set_id() -> str:
    return secrets.token_hex(8)


def split(secret: bytes, n: int, k: int, set_id: str | None = None) -> list[Share]:
    """Split ``secret`` into ``n`` shares, any ``k`` of which reconstruct it."""
    if not isinstance(secret, (bytes, bytearray)) or not (1 <= len(secret) <= MAX_SECRET_BYTES):
        raise ShareError("secret must be 1..4096 bytes")
    if not (2 <= k <= n <= 255):
        raise ShareError("need 2 <= k <= n <= 255")
    sid = set_id if set_id is not None else new_set_id()
    rand = secrets.token_bytes(len(secret) * (k - 1))
    ys = [bytearray(len(secret)) for _ in range(n)]
    for i, s in enumerate(secret):
        coeffs = [s, *rand[i * (k - 1):(i + 1) * (k - 1)]]
        for xi in range(1, n + 1):
            ys[xi - 1][i] = gf_eval(coeffs, xi)
    return [Share(sid, k, n, xi, bytes(ys[xi - 1])) for xi in range(1, n + 1)]


def _interpolate(points: Sequence[tuple[int, bytes]], at: int) -> bytes:
    """Lagrange interpolation of every byte position at ``x = at`` (subtraction is XOR in GF(2^8))."""
    weights = []
    for j, (xj, _) in enumerate(points):
        num, den = 1, 1
        for m, (xm, _) in enumerate(points):
            if m != j:
                num = gf_mul(num, at ^ xm)
                den = gf_mul(den, xj ^ xm)
        weights.append(gf_mul(num, gf_inv(den)))
    length = len(points[0][1])
    out = bytearray(length)
    for w, (_, y) in zip(weights, points):
        if w:
            for i in range(length):
                out[i] ^= gf_mul(w, y[i])
    return bytes(out)


def combine(shares: Iterable[Share | str]) -> bytes:
    """Reconstruct the secret from at least ``k`` shares of one split.

    Rejects shares of different splits (set id, k, n or length differ), duplicate ``x``, and fewer than ``k``.
    Shares beyond ``k`` must lie on the same polynomial (a swapped / corrupted extra share is an error, not
    silently ignored).
    """
    parsed = [s if isinstance(s, Share) else Share.parse(s) for s in shares]
    if not parsed:
        raise ShareError("no shares")
    first = parsed[0]
    for s in parsed[1:]:
        if (s.set_id, s.k, s.n, len(s.y)) != (first.set_id, first.k, first.n, len(first.y)):
            raise ShareError("shares come from different splits")
    xs = [s.x for s in parsed]
    if len(set(xs)) != len(xs):
        raise ShareError("duplicate share")
    if len(parsed) < first.k:
        raise ShareError(f"need {first.k} shares, got {len(parsed)}")
    base = [(s.x, s.y) for s in parsed[: first.k]]
    for s in parsed[first.k:]:
        if _interpolate(base, s.x) != s.y:
            raise ShareError("extra share is inconsistent with the others")
    return _interpolate(base, 0)
