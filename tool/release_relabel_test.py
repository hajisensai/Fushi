"""Relabelling finished packages, on packages made here. No GitHub, no platform tools."""
import io
import json
from pathlib import Path
import plistlib
import stat
import struct
import tarfile
import tempfile
import unittest
import zipfile

import release_relabel as r

OLD, NEW, BETA = "3.5.0-debug.34000", "3.5.0", "3.5.0-beta.34000"
LABEL = "flutter_assets/" + r.LABEL


def version_string(key, text, extra_nul=True):
    """A String structure of VERSIONINFO the way rc.exe writes it."""
    name = (key + "\0").encode("utf-16-le")
    head = 6 + len(name)
    pad = -head % 4
    value = (text + "\0" * (2 if extra_nul else 1)).encode("utf-16-le")
    chars = len(value) // 2
    return struct.pack("<HHH", head + pad + len(value), chars, 1) + name + b"\0" * pad + value


def aligned(*blocks):
    out = b""
    for block in blocks:
        out += b"\0" * (-len(out) % 4) + block
    return out


def parse_strings(data, start, end):
    found = {}
    at = start
    while at < end:
        length, chars, _ = struct.unpack_from("<HHH", data, at)
        key = data[at + 6:end].decode("utf-16-le", "replace").split("\0")[0]
        value = at + (6 + 2 * len(key) + 2 + 3 & ~3)
        found[key] = data[value:value + 2 * chars].decode("utf-16-le")
        at += length + (-length % 4)
    return found


class ExecutableTest(unittest.TestCase):
    def exe(self, file_version=OLD + "+34000", product=OLD + "+34000"):
        strings = aligned(version_string("CompanyName", "Fushi"), version_string("FileVersion", file_version),
                          version_string("InternalName", "fushi"), version_string("ProductVersion", product, False))
        # The word alone also occurs in code and in other tables of a real executable.
        return b"MZ\x90\0" * 16 + strings + b"\0" * (-len(strings) % 4) + "FileVersion\0".encode("utf-16-le"), 64, len(strings)

    def test_both_strings_change_and_every_neighbour_still_parses(self):
        for new in (NEW, BETA):
            data, start, size = self.exe()
            out = r.relabel_exe(data, OLD + "+34000", new + "+34000")
            self.assertEqual(len(out), len(data))
            found = parse_strings(out, start, start + size)
            self.assertEqual(list(found), ["CompanyName", "FileVersion", "InternalName", "ProductVersion"])
            # As GetFileVersionInfo callers read it: the length counts one terminator.
            self.assertEqual(found["FileVersion"], new + "+34000\0")
            self.assertEqual(found["ProductVersion"], new + "+34000\0")
            self.assertEqual(found["InternalName"], "fushi\0\0")
            self.assertNotIn("debug".encode("utf-16-le"), out)

    def test_refusals(self):
        data, _, _ = self.exe()
        with self.assertRaises(r.RelabelError):
            r.relabel_exe(data, OLD + "+34000", OLD + "+34000x")
        with self.assertRaises(r.RelabelError):
            r.relabel_exe(data, "3.5.0-debug.34001+34001", "3.5.0+34001")
        with self.assertRaises(r.RelabelError):
            r.relabel_exe(self.exe(product="1.0.0")[0], OLD + "+34000", NEW)
        with self.assertRaises(r.RelabelError):
            r.relabel_exe(data + data, OLD + "+34000", NEW + "+34000")


def manifest(name=OLD, code=1_003_400_000, utf8=False, shared=False):
    strings = ["versionCode", "versionName", "manifest", "package", "app.fushi.reader", name, "label"]
    if utf8:
        blobs = [bytes([len(s), len(s)]) + s.encode() + b"\0" for s in strings]
    else:
        blobs = [struct.pack("<H", len(s)) + s.encode("utf-16-le") + b"\0\0" for s in strings]
    offsets, body = [], b""
    for blob in blobs:
        offsets.append(len(body))
        body += blob
    body += b"\0" * (-len(body) % 4)
    start = 28 + 4 * len(strings)
    pool = struct.pack("<HHIIIIII", 1, 28, start + len(body), len(strings), 0, 0x100 if utf8 else 0, start, 0)
    pool += struct.pack(f"<{len(offsets)}I", *offsets) + body
    resources = struct.pack("<HHI2I", 0x0180, 8, 16, 0x0101021B, 0x0101021C)

    def attribute(index, kind, value):
        return struct.pack("<IIIHBBI", 0xFFFFFFFF, index, value if kind == 3 else 0xFFFFFFFF, 8, 0, kind, value)

    attributes = [attribute(0, 0x10, code), attribute(1, 3, 5), attribute(3, 3, 4)]
    if shared:
        attributes.append(attribute(6, 3, 5))
    element = struct.pack("<II", 1, 0xFFFFFFFF) + struct.pack("<IIHHHHHH", 0xFFFFFFFF, 2, 20, 20, len(attributes), 0, 0, 0)
    element += b"".join(attributes)
    chunks = pool + resources + struct.pack("<HHI", 0x0102, 16, 8 + len(element)) + element
    return struct.pack("<HHI", 3, 8, 8 + len(chunks)) + chunks


def manifest_version(data):
    """(name, code), read by position: nothing may have moved."""
    pool = 8
    count, _, flags, start = struct.unpack_from("<IIII", data, pool + 8)
    at = pool + start + struct.unpack_from("<I", data, pool + 28 + 4 * 5)[0]
    if flags & 0x100:
        text = data[at + 2:at + 2 + data[at + 1]]
        assert data[at + 2 + data[at + 1]] == 0
        name = text.decode()
    else:
        length = struct.unpack_from("<H", data, at)[0]
        name = data[at + 2:at + 2 + 2 * length].decode("utf-16-le")
        assert data[at + 2 + 2 * length:at + 4 + 2 * length] == b"\0\0"
    element = pool + struct.unpack_from("<I", data, pool + 4)[0] + 16
    return name, struct.unpack_from("<I", data, element + 16 + 20 + 16)[0]


class ManifestTest(unittest.TestCase):
    def test_name_and_code(self):
        for utf8 in (False, True):
            for new in (NEW, BETA):
                data = manifest(utf8=utf8)
                out = r.relabel_manifest(data, OLD, new, 1_003_400_000, 1_003_400_002)
                self.assertEqual(len(out), len(data))
                self.assertEqual(manifest_version(data), (OLD, 1_003_400_000))
                self.assertEqual(manifest_version(out), (new, 1_003_400_002))

    def test_refusals(self):
        for data in (manifest(name="3.4.9"), manifest(code=7), manifest(shared=True), b"<manifest/>"):
            with self.assertRaises(r.RelabelError):
                r.relabel_manifest(data, OLD, NEW, 1_003_400_000, 1_003_400_002)
        with self.assertRaises(r.RelabelError):
            r.relabel_manifest(manifest(), OLD, OLD + "0", 1_003_400_000, 1_003_400_002)


class PackageTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def expect_label(self, data):
        self.assertEqual(json.loads(data), {"built": OLD, "released": NEW})

    def test_apk(self):
        source, target = self.tmp / "a.apk", self.tmp / "b.apk"
        with zipfile.ZipFile(source, "w") as z:
            z.writestr("AndroidManifest.xml", manifest(), zipfile.ZIP_DEFLATED)
            z.writestr("lib/arm64-v8a/libapp.so", b"code" * 9, zipfile.ZIP_STORED)
            z.writestr("assets/" + LABEL, "{}", zipfile.ZIP_DEFLATED)
            z.writestr("META-INF/CERT.SF", "old")
            z.writestr("META-INF/CERT.RSA", "old")
            z.writestr("META-INF/MANIFEST.MF", "old")
            z.writestr("META-INF/androidx.core_core.version", "1.0")
        r.relabel_apk(source, target, OLD, NEW, 1_003_400_000, 1_003_400_002)
        with zipfile.ZipFile(target) as z:
            self.assertEqual(z.namelist(), ["AndroidManifest.xml", "lib/arm64-v8a/libapp.so", "assets/" + LABEL,
                                            "META-INF/androidx.core_core.version"])
            self.assertEqual(manifest_version(z.read("AndroidManifest.xml")), (NEW, 1_003_400_002))
            self.assertEqual(z.getinfo("lib/arm64-v8a/libapp.so").compress_type, zipfile.ZIP_STORED)
            self.assertEqual(z.read("lib/arm64-v8a/libapp.so"), b"code" * 9)
            self.expect_label(z.read("assets/" + LABEL))

    def test_ipa_keeps_modes_and_links(self):
        source, target = self.tmp / "a.ipa", self.tmp / "b.ipa"
        link = zipfile.ZipInfo("Payload/Runner.app/Frameworks/Current")
        link.create_system, link.external_attr = 3, (stat.S_IFLNK | 0o777) << 16
        program = zipfile.ZipInfo("Payload/Runner.app/Runner")
        program.create_system, program.external_attr = 3, (stat.S_IFREG | 0o755) << 16
        with zipfile.ZipFile(source, "w") as z:
            z.writestr(program, b"mach-o")
            z.writestr(link, "A")
            z.writestr("Payload/Runner.app/Frameworks/App.framework/" + LABEL, "{}")
        r.relabel_zip(source, target, OLD, NEW)
        with zipfile.ZipFile(target) as z:
            for info in (program, link):
                self.assertEqual(z.getinfo(info.filename).external_attr, info.external_attr)
                self.assertEqual(z.getinfo(info.filename).create_system, 3)
            self.expect_label(z.read("Payload/Runner.app/Frameworks/App.framework/" + LABEL))

    def test_a_label_keeps_the_name_that_was_compiled(self):
        beta = r.label_json(b"{}", OLD, BETA)
        self.assertEqual(json.loads(r.label_json(beta, BETA, NEW)), {"built": OLD, "released": NEW})
        # Of another package, or damaged.
        for label in (beta, b'{"released": "%s"}' % OLD.encode(), b'{"built": "", "released": "%s"}' % OLD.encode()):
            with self.assertRaises(r.RelabelError):
                r.label_json(label, OLD, NEW)

    def test_package_without_a_label_is_refused(self):
        source = self.tmp / "a.ipa"
        with zipfile.ZipFile(source, "w") as z:
            z.writestr("Payload/Runner.app/Runner", b"x")
        with self.assertRaises(r.RelabelError):
            r.relabel_zip(source, self.tmp / "b.ipa", OLD, NEW)

    def linux(self, top=f"fushi-{OLD}-linux-x64", version=OLD):
        path = self.tmp / "a.tar.gz"
        with tarfile.open(path, "w:gz") as t:
            def add(name, data=b"", mode=0o644, **kind):
                info = tarfile.TarInfo(f"{top}/{name}" if name else top)
                info.mode, info.size = mode, len(data)
                for key, value in kind.items():
                    setattr(info, key, value)
                t.addfile(info, io.BytesIO(data))
            add("", mode=0o755, type=tarfile.DIRTYPE)
            add("fushi", b"elf", 0o755)
            add("lib/libz.so", type=tarfile.SYMTYPE, linkname="libz.so.1")
            add("hard", type=tarfile.LNKTYPE, linkname=f"{top}/fushi")
            add("data/" + LABEL, b"{}")
            add("data/flutter_assets/version.json", json.dumps({"version": version, "build_number": "34000"}).encode())
            add("data/flutter_assets/" + "long/" * 40 + "version.json", b"not ours")
        return path

    def test_linux_bundle(self):
        r.relabel_tar(self.linux(), self.tmp / "b.tar.gz", OLD, NEW)
        top = f"fushi-{NEW}-linux-x64"
        with tarfile.open(self.tmp / "b.tar.gz") as t:
            self.assertTrue(all(n == top or n.startswith(top + "/") for n in t.getnames()))
            self.assertEqual(t.getmember(f"{top}/fushi").mode, 0o755)
            self.assertEqual(t.getmember(f"{top}/lib/libz.so").linkname, "libz.so.1")
            self.assertEqual(t.extractfile(f"{top}/hard").read(), b"elf")
            self.expect_label(t.extractfile(f"{top}/data/{LABEL}").read())
            self.assertEqual(json.load(t.extractfile(f"{top}/data/flutter_assets/version.json")),
                             {"version": NEW, "build_number": "34000"})
            self.assertEqual(t.extractfile(f"{top}/data/flutter_assets/" + "long/" * 40 + "version.json").read(), b"not ours")

    def test_linux_bundle_of_something_else_is_refused(self):
        for path in (self.linux(top="fushi-3.4.9-linux-x64"), self.linux(version="3.4.9")):
            with self.assertRaises(r.RelabelError):
                r.relabel_tar(path, self.tmp / "b.tar.gz", OLD, NEW)

    def test_tree_follows_no_link(self):
        app = self.tmp / "fushi.app"
        real = app / "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/assets/release"
        real.mkdir(parents=True)
        (real / "label.json").write_text("{}")
        (app / "Contents/Frameworks/App.framework/Versions/Current").symlink_to("A")
        r.relabel_tree(app, OLD, NEW)
        self.expect_label((real / "label.json").read_bytes())
        (real / "label.json").unlink()
        with self.assertRaises(r.RelabelError):
            r.relabel_tree(app, OLD, NEW)

    def test_windows_tree(self):
        assets = self.tmp / "Release/data/flutter_assets"
        (assets / "assets/release").mkdir(parents=True)
        (assets / r.LABEL).write_text("{}")
        (assets / "version.json").write_text(json.dumps({"version": OLD}))
        r.relabel_tree(self.tmp / "Release", OLD, NEW)
        self.expect_label((assets / r.LABEL).read_bytes())
        self.assertEqual(json.loads((assets / "version.json").read_text()), {"version": NEW})

    def test_apple_name_is_that_of_flutter(self):
        for name, apple in ((OLD, "3.5.0.34000"), (NEW, NEW), ("4", "4.0.0"), ("v4.1-rc", "4.1.0")):
            self.assertEqual(r.apple_name(name), apple)

    def test_plist_keeps_its_format(self):
        # As Flutter writes it into a bundle: no letters, no dash.
        info = {"CFBundleShortVersionString": "3.5.0.34000", "CFBundleVersion": "34000", "CFBundleName": "fushi"}
        for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            out = r.relabel_plist(plistlib.dumps(info, fmt=fmt), OLD, NEW)
            self.assertEqual(out.startswith(b"bplist00"), fmt == plistlib.FMT_BINARY)
            self.assertEqual(plistlib.loads(out), dict(info, CFBundleShortVersionString=NEW))
        out = r.relabel_plist(plistlib.dumps(info), OLD, BETA)
        self.assertEqual(plistlib.loads(out), info)
        with self.assertRaises(r.RelabelError):
            r.relabel_plist(plistlib.dumps(dict(info, CFBundleShortVersionString="1.0")), OLD, NEW)


if __name__ == "__main__":
    unittest.main()
