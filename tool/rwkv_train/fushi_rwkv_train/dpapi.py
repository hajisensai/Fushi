"""Windows DPAPI (CurrentUser scope) through ctypes, in-process.

The age identity is stored as a DPAPI blob that only the account which created it can unprotect. No
plaintext copy of the identity is ever written; ``unprotect`` returns it as ``bytes`` in this process.
"""

from __future__ import annotations

import ctypes
import sys
from ctypes import wintypes

# Purpose binding: a blob made by this toolkit only unprotects with the same entropy, so a DPAPI blob
# lifted from another program of the same account is not silently accepted (and vice versa).
ENTROPY: bytes = b"fushi-rwkv-train/age-identity/v1"

_CRYPTPROTECT_UI_FORBIDDEN = 0x1


class _DataBlob(ctypes.Structure):
    _fields_ = [("cbData", wintypes.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]


def _blob(data: bytes) -> tuple[_DataBlob, ctypes.Array]:
    buf = ctypes.create_string_buffer(data, len(data))
    return _DataBlob(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char))), buf


def _require_windows() -> None:
    if sys.platform != "win32":
        raise OSError("DPAPI is only available on Windows")


def _crypt32() -> ctypes.WinDLL:
    return ctypes.WinDLL("crypt32", use_last_error=True)


def _take(out: _DataBlob) -> bytes:
    try:
        return ctypes.string_at(out.pbData, out.cbData)
    finally:
        ctypes.WinDLL("kernel32").LocalFree(ctypes.cast(out.pbData, ctypes.c_void_p))


def protect(data: bytes, entropy: bytes = ENTROPY) -> bytes:
    """CryptProtectData, CurrentUser scope (no CRYPTPROTECT_LOCAL_MACHINE)."""
    _require_windows()
    src, _keep_src = _blob(data)
    ent, _keep_ent = _blob(entropy)
    out = _DataBlob()
    ok = _crypt32().CryptProtectData(
        ctypes.byref(src), None, ctypes.byref(ent), None, None, _CRYPTPROTECT_UI_FORBIDDEN, ctypes.byref(out)
    )
    if not ok:
        raise ctypes.WinError(ctypes.get_last_error())
    return _take(out)


def unprotect(blob: bytes, entropy: bytes = ENTROPY) -> bytes:
    """CryptUnprotectData. Fails for any account other than the one that protected the blob."""
    _require_windows()
    src, _keep_src = _blob(blob)
    ent, _keep_ent = _blob(entropy)
    out = _DataBlob()
    ok = _crypt32().CryptUnprotectData(
        ctypes.byref(src), None, ctypes.byref(ent), None, None, _CRYPTPROTECT_UI_FORBIDDEN, ctypes.byref(out)
    )
    if not ok:
        raise ctypes.WinError(ctypes.get_last_error())
    return _take(out)
