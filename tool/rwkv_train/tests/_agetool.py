"""The real pinned age CLI for tests: the release zip from ``age_pin.json``, cached under %TEMP%.

Downloaded once, verified against the pinned zip SHA-256, and only ``age.exe`` / ``age-keygen.exe`` are
extracted (each checked against its own pin). Tests that need it skip only when the download fails (offline);
the skip message says so.
"""

from __future__ import annotations

import hashlib
import io
import os
import shutil
import subprocess
import tempfile
import unittest
import urllib.request
import zipfile
from functools import lru_cache
from pathlib import Path

from fushi_rwkv_train.agecli import AGE_EXE, KEYGEN_EXE, AgeTool, load_pin


@lru_cache(maxsize=1)
def cached_tool() -> AgeTool:
    pin = load_pin()
    cache = Path(tempfile.gettempdir()) / "fushi-rwkv-age-cache" / pin["version"]
    tool = AgeTool(cache)
    try:
        tool.verify()
        return tool
    except Exception:
        pass
    try:
        with urllib.request.urlopen(pin["url"], timeout=120) as resp:  # noqa: S310 - fixed https URL from the pin
            blob = resp.read()
    except OSError as exc:
        raise unittest.SkipTest(f"offline: cannot download the pinned age CLI ({type(exc).__name__})") from None
    if hashlib.sha256(blob).hexdigest() != pin["zipSha256"]:
        raise AssertionError("downloaded age zip does not match age_pin.json zipSha256")
    cache.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(blob)) as z:
        for name in (AGE_EXE, KEYGEN_EXE):
            data = z.read(f"age/{name}")
            if hashlib.sha256(data).hexdigest() != pin["files"][name]:
                raise AssertionError(f"{name} in the pinned zip does not match its pin")
            tmp = cache / f".{name}.{os.getpid()}"
            tmp.write_bytes(data)
            os.replace(tmp, cache / name)
    tool.verify()
    return tool


def install(root: Path) -> AgeTool:
    """Put the pinned binaries where a job under ``root`` looks for them (``<root>\\tools\\age``)."""
    src = cached_tool()
    tool = AgeTool.for_root(root)
    tool.directory.mkdir(parents=True, exist_ok=True)
    for name in (AGE_EXE, KEYGEN_EXE):
        shutil.copyfile(src.directory / name, tool.directory / name)
    return tool


def keygen_file(path: Path, pq: bool = True) -> str:
    """A holder key file made by the real ``age-keygen`` (PQ by default, like age >= 1.4); returns its recipient."""
    src = cached_tool()
    args = [str(src.directory / KEYGEN_EXE), *([] if pq else ["-pq=false"]), "-o", str(path)]
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    out = subprocess.run([str(src.directory / KEYGEN_EXE), "-y", str(path)], check=True, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL)
    return out.stdout.decode("ascii").strip()


def decrypt_with_file(identity_file: Path, ciphertext_file: Path) -> bytes:
    src = cached_tool()
    return subprocess.run([str(src.directory / AGE_EXE), "--decrypt", "-i", str(identity_file), str(ciphertext_file)],
                          check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
