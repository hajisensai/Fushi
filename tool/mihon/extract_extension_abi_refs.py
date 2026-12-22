"""Extract the host ABI that Mihon / Aniyomi extensions link against.

Reads only the dex / class-file tables; no extension code is loaded or run.

Two inputs, one output format (the fixtures under
third_party/m_extension_server/overlay/server/src/test/resources/):

  apk  Every class, field and method the APK's dex files reference that the
       host has to provide. A class counts when the APK names it (as a
       superclass, an implemented interface, a cast, a descriptor, ...) without
       defining it: a missing one fails the whole class load, even when no member
       of it is ever called. A member reference to a class the APK does not define is kept as is. A
       reference through a class the APK does define (an extension calling an
       inherited member on itself, `this.client`) is kept when no class of the
       APK declares the member along that class's hierarchy: the JVM then
       resolves it on the nearest host ancestors, which become its owners.
  jar  Every public class and its public / protected fields, methods and
       constructors a host jar declares. Run against the sidecar jar Fushi shipped before a host ABI
       change, it is the set older extensions may link against, which the new
       host must keep.

Only owners whose JVM name starts with one of --prefix are kept.

Output lines (sorted, unique):
  C L<class>;
  M L<owner>;-><name><descriptor>
  F L<owner>;-><name>:<type descriptor>
A reference resolved through the APK's own classes may name several owners,
`L<a>;|L<b>;->...` (at least one a host class): the member must exist on at
least one of them.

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
from dataclasses import dataclass, field
from typing import Iterable

_NO_INDEX = 0xFFFFFFFF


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


@dataclass
class _DexClass:
    """One class an APK defines: where the JVM looks next, and what it declares itself."""

    superclass: str | None
    interfaces: list[str]
    members: set[str] = field(default_factory=set)


@dataclass
class _Ref:
    kind: str  # "M" or "F"
    owner: str  # class descriptor, `L...;`
    member: str  # `name(descriptor)` or `name:type`

    def line(self, owners: Iterable[str]) -> str:
        return f"{self.kind} {'|'.join(owners)}->{self.member}"


class _Dex:
    """The id tables of one dex file."""

    def __init__(self, data: bytes) -> None:
        self.data = data
        (
            string_ids_size,
            string_ids_off,
            type_ids_size,
            type_ids_off,
            _proto_ids_size,
            self.proto_ids_off,
            self.field_ids_size,
            self.field_ids_off,
            self.method_ids_size,
            self.method_ids_off,
            self.class_defs_size,
            self.class_defs_off,
        ) = struct.unpack_from("<12I", data, 0x38)
        self.strings = [self._u32_string(string_ids_off + 4 * i) for i in range(string_ids_size)]
        self.types = [self.strings[self._u32(type_ids_off + 4 * i)] for i in range(type_ids_size)]

    def _u32(self, offset: int) -> int:
        return struct.unpack_from("<I", self.data, offset)[0]

    def _u32_string(self, offset: int) -> str:
        return _dex_string(self.data, self._u32(offset))

    def _type_list(self, offset: int) -> list[str]:
        if not offset:
            return []
        size = self._u32(offset)
        return [self.types[struct.unpack_from("<H", self.data, offset + 4 + 2 * i)[0]] for i in range(size)]

    def _proto(self, index: int) -> str:
        _, return_idx, params_off = struct.unpack_from("<III", self.data, self.proto_ids_off + 12 * index)
        return f"({''.join(self._type_list(params_off))}){self.types[return_idx]}"

    def field_ref(self, index: int) -> _Ref:
        class_idx, type_idx, name_idx = struct.unpack_from("<HHI", self.data, self.field_ids_off + 8 * index)
        return _Ref("F", self.types[class_idx], f"{self.strings[name_idx]}:{self.types[type_idx]}")

    def method_ref(self, index: int) -> _Ref:
        class_idx, proto_idx, name_idx = struct.unpack_from("<HHI", self.data, self.method_ids_off + 8 * index)
        return _Ref("M", self.types[class_idx], f"{self.strings[name_idx]}{self._proto(proto_idx)}")

    def class_types(self) -> set[str]:
        """Every class type the dex names, array element types included."""
        return {name.lstrip("[") for name in self.types if name.lstrip("[").startswith("L")}

    def refs(self) -> list[_Ref]:
        fields = [self.field_ref(i) for i in range(self.field_ids_size)]
        return fields + [self.method_ref(i) for i in range(self.method_ids_size)]

    def classes(self) -> dict[str, _DexClass]:
        result: dict[str, _DexClass] = {}
        for i in range(self.class_defs_size):
            class_idx, _, super_idx, interfaces_off, _, _, class_data_off, _ = struct.unpack_from(
                "<8I", self.data, self.class_defs_off + 32 * i
            )
            superclass = None if super_idx == _NO_INDEX else self.types[super_idx]
            dex_class = _DexClass(superclass, self._type_list(interfaces_off))
            if class_data_off:
                dex_class.members = self._declared_members(class_data_off)
            result[self.types[class_idx]] = dex_class
        return result

    def _declared_members(self, offset: int) -> set[str]:
        """The `member` keys of the fields and methods a class_data_item declares."""
        counts = []
        for _ in range(4):
            count, offset = _uleb128(self.data, offset)
            counts.append(count)
        members: set[str] = set()
        # static fields, instance fields, direct methods, virtual methods; each list's
        # indices are deltas from the previous entry; methods also carry a code offset.
        for list_index, count in enumerate(counts):
            is_method = list_index >= 2
            index = 0
            for _ in range(count):
                delta, offset = _uleb128(self.data, offset)
                index += delta
                _, offset = _uleb128(self.data, offset)  # access flags
                if is_method:
                    _, offset = _uleb128(self.data, offset)  # code offset
                    members.add(self.method_ref(index).member)
                else:
                    members.add(self.field_ref(index).member)
        return members


def _host_owners(ref: _Ref, classes: dict[str, _DexClass]) -> list[str]:
    """Where the JVM resolves [ref]: the nearest host ancestors, or none when the APK declares it."""
    if ref.owner not in classes:
        return [ref.owner]
    owners: list[str] = []
    queue = [ref.owner]
    seen: set[str] = set()
    while queue:
        name = queue.pop(0)
        if name in seen:
            continue
        seen.add(name)
        dex_class = classes.get(name)
        if dex_class is None:
            owners.append(name)
        elif ref.member in dex_class.members:
            return []
        else:
            queue.extend(([dex_class.superclass] if dex_class.superclass else []) + dex_class.interfaces)
    return owners


def apk_refs(paths: Iterable[str], prefixes: tuple[str, ...]) -> set[str]:
    wanted = tuple("L" + prefix for prefix in prefixes)
    result: set[str] = set()
    for path in paths:
        with zipfile.ZipFile(path) as apk:
            dexes = [_Dex(apk.read(name)) for name in apk.namelist() if name.startswith("classes") and name.endswith(".dex")]
        classes: dict[str, _DexClass] = {}
        for dex in dexes:
            classes.update(dex.classes())
        for dex in dexes:
            result |= {f"C {name}" for name in dex.class_types() if name.startswith(wanted) and name not in classes}
            for ref in dex.refs():
                # Every ancestor stays an alternative (java/lang/Object may be the one that
                # declares it); the reference is the host's only when one of them is a host class.
                owners = _host_owners(ref, classes)
                if any(owner.startswith(wanted) for owner in owners):
                    result.add(ref.line(owners))
    return result


_ACC_PUBLIC = 0x0001
_ACC_PROTECTED = 0x0004
_ACC_SYNTHETIC = 0x1000

# Constant pool entry sizes after the tag byte (JVMS 4.4); long / double take two slots.
_POOL_ENTRY_SIZES = {3: 4, 4: 4, 5: 8, 6: 8, 7: 2, 8: 2, 9: 4, 10: 4, 11: 4, 12: 4, 15: 3, 16: 2, 17: 4, 18: 4, 19: 2, 20: 2}
_POOL_TWO_SLOT_TAGS = (5, 6)


def _read_constant_pool(data: bytes) -> tuple[dict[int, str], dict[int, int], int]:
    """Returns (UTF-8 entries, class entry -> name index, offset after the pool)."""
    (pool_count,) = struct.unpack_from(">H", data, 8)
    offset = 10
    utf8: dict[int, str] = {}
    class_names: dict[int, int] = {}
    index = 1
    while index < pool_count:
        tag = data[offset]
        offset += 1
        if tag == 1:
            (length,) = struct.unpack_from(">H", data, offset)
            utf8[index] = data[offset + 2 : offset + 2 + length].decode("utf-8", errors="replace")
            offset += 2 + length
        elif tag in _POOL_ENTRY_SIZES:
            if tag == 7:
                (class_names[index],) = struct.unpack_from(">H", data, offset)
            offset += _POOL_ENTRY_SIZES[tag]
        else:
            raise ValueError(f"unknown constant pool tag {tag}")
        index += 2 if tag in _POOL_TWO_SLOT_TAGS else 1
    return utf8, class_names, offset


def _read_members(data: bytes, offset: int, kind: str, owner: str, utf8: dict[int, str]) -> tuple[set[str], int]:
    """Reads one fields_info / methods_info table; returns its public / protected members."""
    (count,) = struct.unpack_from(">H", data, offset)
    offset += 2
    members: set[str] = set()
    for _ in range(count):
        flags, name_idx, descriptor_idx, attributes = struct.unpack_from(">HHHH", data, offset)
        offset += 8
        for _ in range(attributes):
            (length,) = struct.unpack_from(">I", data, offset + 2)
            offset += 6 + length
        name = utf8[name_idx]
        visible = flags & (_ACC_PUBLIC | _ACC_PROTECTED) and not flags & _ACC_SYNTHETIC
        if visible and name != "<clinit>":
            separator = ":" if kind == "F" else ""
            members.add(f"{kind} {owner}->{name}{separator}{utf8[descriptor_idx]}")
    return members, offset


def _class_members(data: bytes) -> tuple[str, set[str]]:
    """Returns (class descriptor, its line plus its public / protected member lines) of one class file."""
    utf8, class_names, offset = _read_constant_pool(data)
    access, this_idx = struct.unpack_from(">HH", data, offset)
    owner = "L" + utf8[class_names[this_idx]] + ";"
    if not access & _ACC_PUBLIC:
        return owner, set()
    (interfaces,) = struct.unpack_from(">H", data, offset + 6)
    offset += 8 + 2 * interfaces
    fields, offset = _read_members(data, offset, "F", owner, utf8)
    methods, _ = _read_members(data, offset, "M", owner, utf8)
    return owner, {f"C {owner}"} | fields | methods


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
