#!/usr/bin/env python3
"""Standalone unit tests for extract_extension_abi_refs (BUG-6270).

Run:  python3 tool/mihon/extract_extension_abi_refs_test.py
Exits non-zero on the first failed assertion. No test framework required.

Covers how a reference an extension makes through one of its own classes is
attributed: to the nearest host ancestors when no class of the APK declares the
member, and not at all when one does. That is the case the host-ABI fixture
would otherwise miss (an extension calling an inherited host member on itself).
"""

from __future__ import annotations

import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from extract_extension_abi_refs import _class_members, _Dex, _DexClass, _host_owners, _Ref  # noqa: E402

_HTTP_SOURCE = "Leu/kanade/tachiyomi/source/online/HttpSource;"
_CONFIGURABLE = "Leu/kanade/tachiyomi/source/ConfigurableSource;"
_OBJECT = "Ljava/lang/Object;"


def _apk_classes() -> dict[str, _DexClass]:
    # Lext/Base; extends the host HttpSource and declares musicRequest itself;
    # Lext/Source; extends it and also implements a host interface.
    return {
        "Lext/Base;": _DexClass(_HTTP_SOURCE, [], {"musicRequest(Lp;)Ljava/lang/Object;"}),
        "Lext/Source;": _DexClass("Lext/Base;", [_CONFIGURABLE], {"getName()Ljava/lang/String;"}),
    }


def test_external_owner_is_kept_as_is() -> None:
    ref = _Ref("M", _HTTP_SOURCE, "getClient()Lokhttp3/OkHttpClient;")
    assert _host_owners(ref, _apk_classes()) == [_HTTP_SOURCE]


def test_inherited_member_goes_to_the_nearest_host_ancestors() -> None:
    ref = _Ref("M", "Lext/Source;", "getClient()Lokhttp3/OkHttpClient;")
    # Every nearest host ancestor, breadth first; the line resolves when any of them has it.
    assert _host_owners(ref, _apk_classes()) == [_CONFIGURABLE, _HTTP_SOURCE]


def test_member_an_apk_class_declares_is_not_the_hosts() -> None:
    classes = _apk_classes()
    assert _host_owners(_Ref("M", "Lext/Source;", "getName()Ljava/lang/String;"), classes) == []
    # Declared one level up, still inside the APK.
    assert _host_owners(_Ref("M", "Lext/Source;", "musicRequest(Lp;)Ljava/lang/Object;"), classes) == []


def test_non_host_ancestor_stays_an_alternative() -> None:
    classes = {"Lext/Plain;": _DexClass(_OBJECT, [_CONFIGURABLE])}
    ref = _Ref("M", "Lext/Plain;", "hashCode()I")
    # java/lang/Object may be the one that declares it: both stay, the line resolves if either has it.
    owners = _host_owners(ref, classes)
    assert owners == [_OBJECT, _CONFIGURABLE]
    assert ref.line(owners) == f"M {_OBJECT}|{_CONFIGURABLE}->hashCode()I"


def test_hierarchy_cycles_terminate() -> None:
    classes = {"La;": _DexClass("Lb;", []), "Lb;": _DexClass("La;", [])}
    assert _host_owners(_Ref("M", "La;", "x()V"), classes) == []


def test_class_types_unwrap_arrays_and_skip_primitives() -> None:
    dex = _Dex.__new__(_Dex)
    dex.types = ["I", "[I", "Lp/A;", "[[Lp/B;", "Lp/A;"]
    assert dex.class_types() == {"Lp/A;", "Lp/B;"}


def _class_file(public: bool) -> bytes:
    """A minimal class file: `p/C` with one public field, one protected method, one private method."""
    pool = [
        (1, "p/C"),
        (7, 1),
        (1, "java/lang/Object"),
        (7, 3),
        (1, "f"),
        (1, "I"),
        (1, "m"),
        (1, "()V"),
        (1, "hidden"),
        (3, 0),
    ]
    body = bytearray(b"\xca\xfe\xba\xbe\x00\x00\x00\x34")
    body += struct.pack(">H", len(pool) + 1)
    for tag, value in pool:
        body.append(tag)
        if tag == 1:
            encoded = value.encode()
            body += struct.pack(">H", len(encoded)) + encoded
        elif tag == 7:
            body += struct.pack(">H", value)
        else:
            body += struct.pack(">I", value)
    body += struct.pack(">HHHH", 0x0001 if public else 0x0000, 2, 4, 0)  # access, this, super, interfaces
    body += struct.pack(">H", 1) + struct.pack(">HHHH", 0x0001, 5, 6, 0)  # public field f:I
    body += struct.pack(">H", 2)
    body += struct.pack(">HHHH", 0x0004, 7, 8, 0)  # protected m()V
    body += struct.pack(">HHHH", 0x0002, 9, 8, 0)  # private hidden()V
    return bytes(body)


def test_jar_members_lists_public_and_protected_members() -> None:
    owner, members = _class_members(_class_file(public=True))
    assert owner == "Lp/C;"
    assert members == {"C Lp/C;", "F Lp/C;->f:I", "M Lp/C;->m()V"}


def test_jar_members_skips_non_public_classes() -> None:
    assert _class_members(_class_file(public=False)) == ("Lp/C;", set())


def main() -> int:
    tests = [value for name, value in sorted(globals().items()) if name.startswith("test_") and callable(value)]
    for test in tests:
        test()
        print(f"ok  {test.__name__}")
    print(f"{len(tests)} tests passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
