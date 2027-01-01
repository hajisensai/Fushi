"""Gives a finished package of this app another version name, without compiling.

A beta or a formal release is an earlier build of the same commit under another name
(docs/agent/release.md). Where a package carries its version name:

  * flutter_assets/assets/release/label.json: what the running code calls itself
    (fushi/lib/src/utils/misc/build_version.dart). Names the build it was written for, which
    stays the one that was compiled however often its package is renamed;
  * flutter_assets/version.json (Windows, Linux), the VERSIONINFO strings of fushi.exe,
    Info.plist of the macOS app, versionName / versionCode of AndroidManifest.xml.

Every function demands the exact old name where it writes the new one and raises
RelabelError otherwise: the caller then compiles instead. Signatures are the caller's job.
No GitHub and no platform tools here. Tests: tool/release_relabel_test.py.
"""
import io
import json
from pathlib import Path
import plistlib
import re
import struct
import tarfile
import zipfile
from typing import Callable, Dict, List, Optional, Tuple

LABEL = "assets/release/label.json"


class RelabelError(Exception):
    """This package is not the one expected; nothing may be published from it."""


def label_json(data: bytes, old: str, new: str) -> bytes:
    label = json.loads(data)
    # Empty as compiled: then [old] is what the code calls itself.
    built = label.get("built") if label else old
    if label and label.get("released") != old or not isinstance(built, str) or not built:
        raise RelabelError(f"the release label says {label!r}, expected {old!r}")
    return json.dumps({"built": built, "released": new}).encode("utf-8")


def version_json(data: bytes, old: str, new: str) -> bytes:
    fields = json.loads(data)
    if fields.get("version") != old:
        raise RelabelError(f"version.json says {fields.get('version')!r}, expected {old!r}")
    fields["version"] = new
    return json.dumps(fields).encode("utf-8")


def flutter_asset(name: str) -> Optional[str]:
    """Path inside flutter_assets/, None for a file outside it."""
    parts = name.replace("\\", "/").split("/flutter_assets/")
    return parts[1] if len(parts) == 2 else None


def _asset_edit(name: str, old: str, new: str) -> Optional[Callable[[bytes], bytes]]:
    asset = flutter_asset("/" + name)
    if asset == LABEL:
        return lambda data: label_json(data, old, new)
    if asset == "version.json":
        return lambda data: version_json(data, old, new)
    return None


def relabel_tree(root: Path, old: str, new: str) -> None:
    """The Flutter assets of an unpacked application."""
    labels = 0
    for path in sorted(root.rglob("*.json")):
        # macOS frameworks reach the same file through Versions/Current as well.
        if path.is_symlink() or path.resolve() != root.resolve() / path.relative_to(root):
            continue
        edit = _asset_edit(path.relative_to(root.parent).as_posix(), old, new)
        if edit is not None:
            path.write_bytes(edit(path.read_bytes()))
            labels += flutter_asset("/" + path.relative_to(root.parent).as_posix()) == LABEL
    if labels != 1:
        raise RelabelError(f"{labels} release labels in {root}, expected one")


def relabel_zip(source: Path, target: Path, old: str, new: str,
                edits: Optional[Dict[str, Callable[[bytes], bytes]]] = None,
                drop: Callable[[str], bool] = lambda name: False) -> None:
    """Copies a zip (an .ipa, an .apk) entry by entry with the changed ones replaced."""
    edits = dict(edits or {})
    labels = 0
    with zipfile.ZipFile(source) as src, zipfile.ZipFile(target, "w") as dst:
        for info in src.infolist():
            if drop(info.filename):
                continue
            data = src.read(info)
            edit = edits.pop(info.filename, None) or _asset_edit(info.filename, old, new)
            labels += flutter_asset("/" + info.filename) == LABEL
            # Name, mode bits (symlinks too), date and compression are those of the source;
            # alignment padding is not, zipalign makes its own.
            out = zipfile.ZipInfo(info.filename, info.date_time)
            out.external_attr = info.external_attr
            out.create_system = info.create_system
            out.compress_type = info.compress_type
            dst.writestr(out, edit(data) if edit else data)
    if labels != 1 or edits:
        raise RelabelError(f"{source.name}: {labels} release labels, not found: {sorted(edits)}")


def relabel_tar(source: Path, target: Path, old: str, new: str) -> None:
    """The Linux bundle: fushi-<version>-linux-x64/... in a .tar.gz."""
    was, now = f"fushi-{old}-linux-x64", f"fushi-{new}-linux-x64"
    labels = 0
    with tarfile.open(source, "r:gz") as src, tarfile.open(target, "w:gz", compresslevel=6) as dst:
        for member in src:
            if member.name != was and not member.name.startswith(was + "/"):
                raise RelabelError(f"{source.name}: unexpected entry {member.name}")
            stream = src.extractfile(member) if member.isfile() else None
            edit = _asset_edit(member.name, old, new) if stream else None
            labels += flutter_asset("/" + member.name) == LABEL
            member.name = now + member.name[len(was):]
            if member.islnk():
                member.linkname = now + member.linkname[len(was):]
            # The old path would win over the new one.
            member.pax_headers = {k: v for k, v in member.pax_headers.items() if k not in ("path", "linkpath")}
            if edit:
                data = edit(stream.read())
                member.size = len(data)
                stream = io.BytesIO(data)
            dst.addfile(member, stream)
    if labels != 1:
        raise RelabelError(f"{source.name}: {labels} release labels, expected one")


def apple_name(name: str) -> str:
    """What Flutter makes of a build name for a bundle (validatedBuildNameForPlatform):
    3.5.0-beta.40431 is 3.5.0.40431."""
    parts = [p for p in re.sub(r"[^0-9.]", "", name).split(".") if p]
    return ".".join(parts + ["0"] * (3 - len(parts)))


def relabel_plist(data: bytes, old: str, new: str) -> bytes:
    old, new = apple_name(old), apple_name(new)
    fmt = plistlib.FMT_BINARY if data.startswith(b"bplist00") else plistlib.FMT_XML
    info = plistlib.loads(data)
    if info.get("CFBundleShortVersionString") != old:
        raise RelabelError(f"Info.plist says {info.get('CFBundleShortVersionString')!r}, expected {old!r}")
    info["CFBundleShortVersionString"] = new
    return plistlib.dumps(info, fmt=fmt, sort_keys=False)


def _utf16(text: str) -> bytes:
    return text.encode("utf-16-le")


def relabel_exe(data: bytes, old: str, new: str) -> bytes:
    """FileVersion and ProductVersion of a VERSIONINFO resource.

    The value is written over the old one and the rest of its room is zeroed, so nothing in
    the file moves; only a longer name does not fit. Breaks the Authenticode signature: sign
    the file again.
    """
    if len(new) > len(old):
        raise RelabelError(f"{new!r} is longer than {old!r}")
    out = bytearray(data)
    for field in ("FileVersion", "ProductVersion"):
        key = _utf16(field + "\0")
        hits = []
        at = data.find(key)
        while at != -1:
            # String { WORD wLength, wValueLength, wType; WCHAR szKey[]; padding; WCHAR Value[] },
            # 32-bit aligned as a whole; the resource itself is aligned in the file.
            start = at - 6
            length, chars, kind = struct.unpack_from("<HHH", data, start) if start >= 0 else (0, 0, 0)
            value = start + (6 + len(key) + 3 & ~3)
            room = start + length - value
            if kind == 1 and start % 4 == 0 and 0 < chars * 2 <= room:
                hits.append((start, value, room))
            at = data.find(key, at + 2)
        if len(hits) != 1:
            raise RelabelError(f"{len(hits)} {field} strings in the executable, expected one")
        start, value, room = hits[0]
        text = data[value:value + room].decode("utf-16-le").rstrip("\0")
        if text != old:
            raise RelabelError(f"{field} is {text!r}, expected {old!r}")
        out[value:value + room] = _utf16(new).ljust(room, b"\0")
        # Terminator included.
        struct.pack_into("<H", out, start + 2, len(new) + 1)
    return bytes(out)


_XML, _STRING_POOL, _RESOURCE_MAP, _START_ELEMENT = 0x0003, 0x0001, 0x0180, 0x0102
_VERSION_CODE, _VERSION_NAME = 0x0101021B, 0x0101021C
_TYPE_STRING, _TYPE_INT_DEC = 0x03, 0x10
_NONE = 0xFFFFFFFF


def _pool_string(data: bytes, pool: int, index: int) -> Tuple[int, int, str]:
    """(offset, bytes up to the terminator, text) of a string of the pool at `pool`."""
    count, _, flags, strings = struct.unpack_from("<IIII", data, pool + 8)
    if index >= count:
        raise RelabelError(f"string {index} of {count}")
    header = struct.unpack_from("<H", data, pool + 2)[0]
    at = pool + strings + struct.unpack_from("<I", data, pool + header + 4 * index)[0]
    if flags & 0x100:
        # Two lengths (UTF-16 units, bytes), each one byte below 0x80.
        if data[at] & 0x80 or data[at + 1] & 0x80:
            raise RelabelError("a version name longer than 127 characters")
        size = 2 + data[at + 1]
        return at, size, data[at + 2:at + size].decode("utf-8")
    chars = struct.unpack_from("<H", data, at)[0]
    return at, 2 + chars * 2, data[at + 2:at + 2 + chars * 2].decode("utf-16-le")


def relabel_manifest(data: bytes, old: str, new: str, old_code: int, new_code: int) -> bytes:
    """versionName and versionCode in a compiled AndroidManifest.xml, in place."""
    if len(new) > len(old) or not new.isascii():
        raise RelabelError(f"{new!r} does not fit in the room of {old!r}")
    if struct.unpack_from("<H", data, 0)[0] != _XML:
        raise RelabelError("not a compiled AndroidManifest.xml")
    out = bytearray(data)
    pool: Optional[int] = None
    resources: List[int] = []
    uses: List[int] = []
    name_index: Optional[int] = None
    codes = 0
    at = struct.unpack_from("<H", data, 2)[0]
    while at < len(data):
        kind, header, size = struct.unpack_from("<HHI", data, at)
        if size < 8 or at + size > len(data):
            raise RelabelError("damaged AndroidManifest.xml")
        if kind == _STRING_POOL and pool is None:
            pool = at
        elif kind == _RESOURCE_MAP:
            resources = list(struct.unpack_from(f"<{(size - header) // 4}I", data, at + header))
        elif kind == _START_ELEMENT:
            body = at + header
            first, width, attributes = struct.unpack_from("<HHH", data, body + 8)
            for i in range(attributes):
                attr = body + first + width * i
                _, name, raw = struct.unpack_from("<III", data, attr)
                value_type, value = struct.unpack_from("<xxxBI", data, attr + 12)
                uses += {raw, value} - {_NONE} if value_type == _TYPE_STRING else {raw} - {_NONE}
                resource = resources[name] if name < len(resources) else None
                if resource == _VERSION_NAME and value_type == _TYPE_STRING:
                    name_index = value
                elif resource == _VERSION_CODE:
                    if value_type != _TYPE_INT_DEC or value != old_code:
                        raise RelabelError(f"versionCode is {value}, expected {old_code}")
                    struct.pack_into("<I", out, attr + 16, new_code)
                    codes += 1
        at += size
    if pool is None or name_index is None or codes != 1 or uses.count(name_index) != 1:
        raise RelabelError("versionName / versionCode not found, or the name is shared")
    offset, size, text = _pool_string(data, pool, name_index)
    if text != old:
        raise RelabelError(f"versionName is {text!r}, expected {old!r}")
    utf8 = struct.unpack_from("<I", data, pool + 16)[0] & 0x100
    short = bytes([len(new), len(new)]) + new.encode() if utf8 else struct.pack("<H", len(new)) + _utf16(new)
    out[offset:offset + size] = short.ljust(size, b"\0")
    return bytes(out)


def apk_signature_file(name: str) -> bool:
    return name.startswith("META-INF/") and name.count("/") == 1 and (
        name == "META-INF/MANIFEST.MF" or name.endswith((".SF", ".RSA", ".EC", ".DSA")))


def relabel_apk(source: Path, target: Path, old: str, new: str, old_code: int, new_code: int) -> None:
    """Leaves an unaligned, unsigned APK: run zipalign and apksigner on it."""
    relabel_zip(source, target, old, new, drop=apk_signature_file, edits={
        "AndroidManifest.xml": lambda data: relabel_manifest(data, old, new, old_code, new_code),
    })
