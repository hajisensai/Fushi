"""Extract the host ABI that Mihon / Aniyomi extensions link against.

Reads only the dex / class-file tables; no extension code is loaded or run.

Two inputs, one output format (the fixtures under
third_party/m_extension_server/overlay/server/src/test/resources/):

  apk  Every field / method reference in the APK's dex files whose owner class
       the APK does not define itself, i.e. a member the host has to provide.
  jar  Every public / protected field, method and constructor a host jar
       declares. Run against the sidecar jar Fushi shipped before a host ABI
       change, it is the set older extensions may link against, which the new
       host must keep.

Only owners whose JVM name starts with one of --prefix are kept.

Output lines (sorted, unique):
  M L<owner>;-><name><descriptor>
  F L<owner>;-><name>:<type descriptor>

Usage:
  python -I tool/mihon/extract_extension_abi_refs.py apk --prefix eu/kanade/tachiyomi/ <apk or folder of apks>...
  python -I tool/mihon/extract_extension_abi_refs.py jar --prefix eu/kanade/tachiyomi/source/ m-extension-server.jar
"""

from __future__ import annotations

import argparse
import os
import struct
import sys
import zipfile
from typing import Iterable


def _uleb128(data: bytes, offset: int) -> tuple[int, int]:
    result = 0
    shift = 0
    while True:
        byte = data[offset]
        offset += 1
        result |= (byte & 0x7F) << shift
        if byte & 0x80 == 0:
            return result, offset
        shift += 7


def _dex_string(data: bytes, offset: int) -> str:
    _, offset = _uleb128(data, offset)
    end = data.index(0, offset)
    # MUTF-8; the descriptors and member names involved are plain ASCII in practice.
    return data[offset:end].decode("utf-8", errors="replace")


def _dex_refs(data: bytes, prefixes: tuple[str, ...]) -> tuple[set[str], set[str]]:
    """Returns (references to host-prefixed owners, class descriptors the dex defines)."""
    (
        string_ids_size,
        string_ids_off,
        type_ids_size,
        type_ids_off,
        proto_ids_size,
        proto_ids_off,
        field_ids_size,
        field_ids_off,
        method_ids_size,
        method_ids_off,
        class_defs_size,
        class_defs_off,
    ) = struct.unpack_from("<12I", data, 0x38)
    strings = [
        _dex_string(data, struct.unpack_from("<I", data, string_ids_off + 4 * i)[0]) for i in range(string_ids_size)
    ]
    types = [strings[struct.unpack_from("<I", data, type_ids_off + 4 * i)[0]] for i in range(type_ids_size)]

    def proto(index: int) -> str:
        _, return_idx, params_off = struct.unpack_from("<III", data, proto_ids_off + 12 * index)
        params = ""
        if params_off:
            (size,) = struct.unpack_from("<I", data, params_off)
            params = "".join(types[struct.unpack_from("<H", data, params_off + 4 + 2 * i)[0]] for i in range(size))
        return f"({params}){types[return_idx]}"

    wanted = tuple("L" + prefix for prefix in prefixes)
    refs: set[str] = set()
    for i in range(field_ids_size):
        class_idx, type_idx, name_idx = struct.unpack_from("<HHI", data, field_ids_off + 8 * i)
        owner = types[class_idx]
        if owner.startswith(wanted):
            refs.add(f"F {owner}->{strings[name_idx]}:{types[type_idx]}")
    for i in range(method_ids_size):
        class_idx, proto_idx, name_idx = struct.unpack_from("<HHI", data, method_ids_off + 8 * i)
        owner = types[class_idx]
        if owner.startswith(wanted):
            refs.add(f"M {owner}->{strings[name_idx]}{proto(proto_idx)}")
    defined = {types[struct.unpack_from("<I", data, class_defs_off + 32 * i)[0]] for i in range(class_defs_size)}
    return refs, defined


def apk_refs(paths: Iterable[str], prefixes: tuple[str, ...]) -> set[str]:
    result: set[str] = set()
    for path in paths:
        refs: set[str] = set()
        defined: set[str] = set()
        with zipfile.ZipFile(path) as apk:
            for name in apk.namelist():
                if name.startswith("classes") and name.endswith(".dex"):
                    dex_refs, dex_defined = _dex_refs(apk.read(name), prefixes)
                    refs |= dex_refs
                    defined |= dex_defined
        result |= {ref for ref in refs if ref[2:].split("->", 1)[0] not in defined}
    return result


_ACC_PUBLIC = 0x0001
_ACC_PROTECTED = 0x0004
_ACC_SYNTHETIC = 0x1000


def _class_members(data: bytes) -> tuple[str, set[str]]:
    """Returns (class descriptor, public / protected member lines) of one class file."""
    offset = 8
    (pool_count,) = struct.unpack_from(">H", data, offset)
    offset += 2
    utf8: dict[int, str] = {}
    class_name_idx: dict[int, int] = {}
    index = 1
    while index < pool_count:
        tag = data[offset]
        offset += 1
        if tag == 1:
            (length,) = struct.unpack_from(">H", data, offset)
            utf8[index] = data[offset + 2 : offset + 2 + length].decode("utf-8", errors="replace")
            offset += 2 + length
        elif tag == 7:
            (class_name_idx[index],) = struct.unpack_from(">H", data, offset)
            offset += 2
        elif tag in (8, 16, 19, 20):
            offset += 2
        elif tag == 15:
            offset += 3
        elif tag in (3, 4, 9, 10, 11, 12, 17, 18):
            offset += 4
        elif tag in (5, 6):
            offset += 8
            index += 1
        else:
            raise ValueError(f"unknown constant pool tag {tag}")
        index += 1
    access, this_idx = struct.unpack_from(">HH", data, offset)
    offset += 6
    owner = "L" + utf8[class_name_idx[this_idx]] + ";"
    (interfaces,) = struct.unpack_from(">H", data, offset)
    offset += 2 + 2 * interfaces
    members: set[str] = set()
    if not access & _ACC_PUBLIC:
        return owner, members

    def read_members(kind: str) -> None:
        nonlocal offset
        (count,) = struct.unpack_from(">H", data, offset)
        offset += 2
        for _ in range(count):
            flags, name_idx, descriptor_idx, attributes = struct.unpack_from(">HHHH", data, offset)
            offset += 8
            for _ in range(attributes):
                (length,) = struct.unpack_from(">I", data, offset + 2)
                offset += 6 + length
            if flags & (_ACC_PUBLIC | _ACC_PROTECTED) and not flags & _ACC_SYNTHETIC:
                name = utf8[name_idx]
                descriptor = utf8[descriptor_idx]
                if name == "<clinit>":
                    continue
                members.add(f"F {owner}->{name}:{descriptor}" if kind == "F" else f"M {owner}->{name}{descriptor}")

    read_members("F")
    read_members("M")
    return owner, members


def jar_members(paths: Iterable[str], prefixes: tuple[str, ...]) -> set[str]:
    result: set[str] = set()
    for path in paths:
        with zipfile.ZipFile(path) as jar:
            for name in jar.namelist():
                if name.endswith(".class") and name.startswith(prefixes):
                    _, members = _class_members(jar.read(name))
                    result |= members
    return result


def _expand(paths: Iterable[str], suffix: str) -> list[str]:
    """Files as given; a directory stands for every *suffix file directly in it."""
    files: list[str] = []
    for path in paths:
        if os.path.isdir(path):
            files.extend(sorted(os.path.join(path, name) for name in os.listdir(path) if name.endswith(suffix)))
        else:
            files.append(path)
    return files


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("mode", choices=("apk", "jar"))
    parser.add_argument("--prefix", action="append", required=True, help="owner JVM name prefix, e.g. eu/kanade/tachiyomi/source/")
    parser.add_argument("files", nargs="+")
    args = parser.parse_args(argv)
    prefixes = tuple(args.prefix)
    files = _expand(args.files, f".{args.mode}")
    lines = apk_refs(files, prefixes) if args.mode == "apk" else jar_members(files, prefixes)
    # Bytes, not text: a text stdout on Windows turns "\n" into CRLF in the fixture.
    sys.stdout.buffer.write("".join(line + "\n" for line in sorted(lines)).encode("utf-8"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
