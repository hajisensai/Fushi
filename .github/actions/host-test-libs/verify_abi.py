"""Check the host test libraries without changing Android or Rust build inputs."""

from pathlib import Path
import argparse
import re
import sys
from typing import List, Sequence

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tool"))

from native_crates import (
    Crate, RegistryError, _ABI_SYMBOL_SPEC, _read, host_test_libs, load,
    repo_root, strip_dart_comments, host_local_libs, packaged_prebuilt,
)


def host_binding_version(root: Path, crate: Crate) -> int:
    """Read the ABI version from the very spec the test host uses, never from the producer."""
    if not crate.dart_package or not crate.abi_symbol:
        raise RegistryError(f"{crate.name}: missing Dart binding or ABI symbol")
    versions: List[int] = []
    for path in (root / crate.dart_package / "lib").rglob("*.dart"):
        source = _read(path)
        if crate.abi_symbol not in source:
            continue
        code = strip_dart_comments(source)
        for symbol in _ABI_SYMBOL_SPEC.finditer(code):
            if symbol.group(1) != crate.abi_symbol:
                continue
            # Every host spec pairs its symbol with a local integer constant.
            # An ambiguous or unfamiliar layout must not silently disable the handshake.
            ref = re.match(r"\s*,\s*abiVersion\s*:\s*([A-Za-z_]\w*)\s*,", code[symbol.end():])
            if not ref:
                raise RegistryError(f"{crate.name}: cannot resolve abiVersion in {path}")
            values = re.findall(r"\bconst\s+int\s+" + re.escape(ref.group(1)) + r"\s*=\s*(\d+)\s*;", code)
            if len(values) != 1:
                raise RegistryError(f"{crate.name}: expected one integer for {ref.group(1)} in {path}")
            versions.append(int(values[0]))
    if len(versions) != 1:
        raise RegistryError(f"{crate.name}: expected one binding for {crate.abi_symbol}, found {len(versions)}")
    return versions[0]


def host_abi_version(path: Path, symbol: str) -> int:
    """Same zero-argument signed 32-bit handshake as the Dart runtime loader."""
    import ctypes

    try:
        library = ctypes.CDLL(str(path.resolve(strict=True)))
        handshake = getattr(library, symbol)
        handshake.argtypes = []
        handshake.restype = ctypes.c_int32
        return handshake()
    except (OSError, AttributeError) as exc:
        raise RegistryError(f"{path}: cannot load ABI symbol {symbol}: {exc}") from exc


def verify_host_test_abis(root: Path, crates: Sequence[Crate], platform: str, server: bool,
                          *, packaged: bool = False) -> None:
    # Packaged builds have only the plain library, never an audit variant.
    libraries = (
        [(c, libs[0], libs[0]) for c, libs in host_local_libs(crates, platform)
         if packaged_prebuilt(c, platform)]
        if packaged else host_test_libs(crates, platform, server)
    )
    if packaged and not libraries:
        raise RegistryError(f"{platform}: no packaged libraries")
    for crate, plain, loaded in libraries:
        if not crate.abi_symbol and crate.language != "rust":
            continue
        expected = host_binding_version(root, crate)
        for rel in dict.fromkeys((plain, loaded)):
            actual = host_abi_version(root / rel, crate.abi_symbol)
            if actual != expected:
                raise RegistryError(
                    f"{rel}: ABI version {actual}, bindings expect {expected} "
                    f"({crate.abi_symbol}). Check the producer and consumer revisions before running tests."
                )
            print(f"{rel}: {crate.abi_symbol} = {actual}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--server", action="store_true")
    mode.add_argument("--packaged", action="store_true")
    args = parser.parse_args()
    root = repo_root()
    try:
        verify_host_test_abis(root, load(root), args.platform, args.server, packaged=args.packaged)
    except RegistryError as exc:
        sys.exit(str(exc))
