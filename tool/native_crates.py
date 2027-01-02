#!/usr/bin/env python3
"""Native library registry (native/crates.json): the one reader and the one source-key implementation.

Every script that needs "which native libraries exist / which ones a platform needs / which source tree
an artifact was built from" calls this file instead of keeping its own list:

  tool/native_libs.ps1                 list --host-local <platform> / --android-local, key --require-clean,
                                       host-local-libs, stamp-check / stamp-write / place, host-stale (-Check)
  tool/native_libs.sh (bootstrap.sh)   the same on Linux / macOS (--release: list --host-build)
  .github/actions/host-test-libs       host-test-libs / host-test-checks / host-test-env, build-env (CI test jobs)
  .github/actions/android-native-libs  list --android-local
  fushi/tool/dist_test/worker_*.sh     list ..., key
  .github/actions/native-store-names   paths, tree-key (artifact store names)
  fushi/macos/bundle_native_libs.sh    bundle macos
  fushi/ios/check_native_libs.sh       ios-checks
  tool/linux/build_bundle.sh           artifacts linux
  packages/fushi_server/tool/build_linux_bundle.sh   list --server --language rust, artifacts linux --server

Commands (cwd anywhere inside the repo):

  list [--host-test] [--host-build P] [--host-local P] [--android-local] [--ios-umbrella] [--server]
       [--language L] [--platform P [--bundled-by B] [--required R]]
      crate names, one per line, registry order. --host-build P: the prebuilt libraries
      `flutter build P` packages and cannot do without -- all a RELEASE build prepares.
      --host-local P: those plus every `host_test_lib` (what a dev / test host must have before
      `flutter test` / `flutter build P`: bootstrap, native_libs.ps1, dist worker). A host test
      library the app build compiles from source itself (fushidicts) is in the second list only:
      its prebuilt is loaded by test hosts and never packaged. --android-local: what an Android
      build must have. All derived from `required` / `bundled_by` (see REQUIRED_MODES,
      HOST_PREBUILT_OWNER).
  artifacts <platform> [--server]
      `<name>\\t<artifact>\\t<language>` for every library that has an artifact on <platform>
      (--server: only the ones the headless fushi_server bundle ships).
  build-env <crate> [--release] [--with-id-audit-variant]
      `NAME=VALUE` lines the crate's build_* scripts read when the host test library is built:
      `<CRATE>_FEATURES=<test_features>` (empty value with --release: a shipped library never carries
      test features, and an inherited value must not leak in) and, with --with-id-audit-variant,
      `<CRATE>_ID_AUDIT_VARIANT=1` for an `id_audit` crate. Release always clears the audit switch,
      even when the caller requests both modes. Variable names are derived from the crate
      name (env_prefix), and `check` verifies every build script of the crate really reads them.
  host-test-libs <platform> [--server]
      `<name>\t<build script>\t<library>\t<library the test host loads>` (paths relative to the repo
      root) for every `host_test_lib` crate (--server: the ones fushi_server ships). The fourth column
      is the `id_audit` variant for an `id_audit` crate, the plain library otherwise.
  host-test-checks <platform> [--server]
      `<verify script>\t<library>\tabsent|present` (paths relative to the repo root): what each host
      test library must and must not carry, one line per cargo feature the registry names for it
      (`test_features`, and `id_audit` for an `id_audit` crate) and per library (the plain one and the
      audited variant). The script is the crate's own `verify_<feature>.sh <binary> absent|present`
      (`check` requires it to exist), so a build script that silently drops a feature is caught on
      the artifact itself, before any test loads it. Nothing is printed for a crate without them.
  host-test-env <platform> --root <dir> [--server]
      `NAME=VALUE` lines that point a test host at those libraries: `<CRATE>_LIB=<dir>/<loaded library>`
      and, for an `id_audit` crate, `<CRATE>_ID_AUDIT=1`; last `FUSHI_HOST_LIBS_BUILT=server|all` (see
      HOST_LIBS_BUILT_ENV: the caller built every library of that scope from this source, so `host-stale`
      answers `external`). A CI job that built the app's packaged prebuilts and runs the app sets
      `FUSHI_HOST_LIBS_BUILT=app` itself (HOST_LIBS_SCOPE_APP). Exits 1 when a library is not on disk.
  get <crate> <field[.field...]>
      one registry value (strings raw, lists one item per line, everything else JSON).
  paths <crate>
      the committed inputs the crate's artifact is built from: its directory, its external_sources,
      key_extra_inputs, and for an aggregate (the iOS umbrella) every member's paths.
  key <crate> [--require-clean] [--features]
      source key of the crate = tree-key over `paths <crate>`. --features appends `+<test_features>`
      (the host test library is built with them). --require-clean: exit 3 without output when any of
      the paths has uncommitted changes (the artifact's source cannot be named).
  host-local-libs <platform> [<crate>]
      `<name>\t<library>` (relative to the repo root) for every library `list --host-local <platform>`
      prepares: the plain one, and the `id_audit` variant for an `id_audit` crate. What native_libs.ps1
      / native_libs.sh put under prebuilt/ and stamp.
  host-stale <platform>
      whether the libraries of `host-local-libs <platform>` are what the current source builds. First
      line `status\t<word>` -- the only part callers read: fresh | prepare | dirty | external (STATUS_*
      below; see host_stale for `FUSHI_HOST_LIBS_BUILT` and `<CRATE>_LIB`). Then one
      `<state>\t<name>\t<library>` line per library that is not vouched for: `missing` (no file), `stale`
      (its stamp does not name `key <crate> --features`, or the file changed after stamping), `dirty`
      (the crate has uncommitted changes; native_libs builds it from the work tree every time),
      `override` (a `<CRATE>_LIB` the caller set: not checked, always listed), `external`. Exit 0
      whenever a status was printed. The check
      every local entry point that loads them runs first (`native_libs.ps1 -Check` / `native_libs.sh
      --check`, fushi/tool/test_flow/host_native_libs.dart).
  stamp-check <tree> <library>...
      prints each library whose stamp (`<library>.source`, see STAMP_SUFFIX) holds for <tree>; exit 0
      when all of them do, 1 otherwise. The one implementation of the stamp rule.
  place <tree> <source> <library> [--from-store | --to-store]
      copies <source> into place as <library> (share-delete read, a temp name of its own, the source's
      modification time, one atomic rename) together with the stamp that says it was built from <tree>:
      library and stamp change as one, whoever else is placing or stamping the same library. The source is
      another checkout's library, or this checkout's with --to-store: what was copied must be what its
      stamp names, otherwise nothing is placed and the exit code is 3. A file of the machine's store has its
      tree in its path and no stamp: --from-store does not ask for one, --to-store does not write one.
  lock <file> <command>...
                         runs the command holding the file's lock (one build per source key on a machine)
  stamp-write <library> [<tree>]
      stamps a library that was built in place, or deletes the stamp without <tree>.
  route-paths <windows|macos|ios|server> [<path>...]
  route-regex <windows|macos|ios|server> [<path>...]
      the committed native inputs a build-multiplatform.yml platform job reads (its PR path gate,
      fushi/test/build/multiplatform_pr_gating_guard_test.dart): `paths <crate>` plus `abi-inputs <crate>`
      for every crate the target builds -- windows / macos / ios: the platform has an
      entry or a build script (the iOS umbrella's paths carry every member's); server: `server` crates
      -- plus the extra <path>s (the caller passes `names.sh --inputs <platform>`, the persisted
      artifacts' inputs). route-regex prints them as one ERE / Dart RegExp, `^(<path>|...)(/|$)`.
      A new crate, path dependency (fushi_ffi_core) or external source reaches the gate by itself;
      nobody copies native directory names into the workflow.
  tree-key <path>...
      sha256 over `git ls-tree -r --full-tree HEAD -- <path>...` minus Markdown blobs. Fails when a
      path matches nothing (a renamed directory must not turn a key into a constant).
  bundle <platform>
      `<name>\\t<artifact>\\t<required>\\t<build script>` for every crate the app wiring bundles on <platform>.
  ios-checks
      `<name>\\t<abi_symbol>` for every iOS umbrella member that has an ABI handshake symbol.
  abi-inputs <crate>
      the committed files `abi-expected <crate>` derives the set from, besides the registry itself
      (native/crates.json, tool/native_crates.py): the binding package's lib/, the NativeCalls file the common
      export names come from, the `linked_symbols` file. Every CI job that runs the crate's verify_abi.sh /
      the umbrella's abi-verify must be triggered by them (route-paths carries them; the native-<crate>-gate
      guard asks for them). Nothing for a crate without a binding package or ABI handshake.
  abi-expected <crate> [--platform <p>]
      the C symbols a built artifact of <crate> must export, one per line (abi_expected: the binding
      package's `NativeFn('<symbol>', ...)` declarations and its spec's `abiSymbol`, the NativeCalls common
      exports of an `exportsPrefix` spec, registered `linked_symbols`). Each
      `abi-verify` compares it with an artifact; `check` compares the same set with the source. --platform:
      leave out the bindings registry `platforms.<p>.without` names (fushi_music `src/plugin` on iOS).
      Exits 1 when the set does not hold the crate's abi_symbol.
  abi-verify <crate> --artifact <label> [--platform <p>]
      reads the names an artifact exports from stdin (one per line, as nm printed them, Mach-O `_` already
      stripped) and diffs abi-expected's set against them here, as sets: exits 1 with a `::error` line naming
      every missing symbol, otherwise prints the size of the expected set. With --platform the artifact must
      also NOT export the symbols `platforms.<p>.without` binds (the App Store build ships none of that code;
      docs/agent/ios-store-split.md). Every native/<crate>/verify_abi.sh
      and the iOS umbrella build only extract the names; none sorts or `comm`s them itself (a shell
      `sort -u` collates by locale, Python's `sorted` by code point: on macOS en_US.UTF-8 `comm` then
      reported ffc_crypto_aes_cbc_* missing from an artifact that exported them).
  check
      validate the registry against the tree (exit 1 with one line per problem), including the
      hand-written wiring ratchet (native/crates_wiring_baseline.json).
  wiring [--shrink]
      print the current hand-written wiring scan as JSON; --shrink rewrites the baseline, and refuses
      when anything grew (a ratchet only tightens).

Source key: the same function for the local stamps (native_libs.ps1), the dist workers and the CI
artifact store (names.sh folds runner identity on top of it). Markdown is left out: no build reads a
.md, and a README edit used to cold-rebuild every platform. tool/native_crates_test.py pins it.
"""

from __future__ import annotations

import contextlib
import json
import os
import stat
import sys


class RegistryError(Exception):
    """The registry or a key input is unusable; the message is shown as is."""


# --- stamps --------------------------------------------------------------------------------------
# A prepared library carries a stamp: `<library>.source`, JSON {tree, length, mtimeUtcTicks} -- the
# source key it was built from (`key --features`), and its size and modification time when stamped, so
# a library rebuilt or overwritten since (by hand, by another worktree) no longer passes for that tree.
# Ticks are .NET ticks (100 ns since 0001-01-01 UTC): the format native_libs.ps1 has always written.
# Android .so live in gradle's jniLibs source directory (prebuilt/android/), where any extra file gets
# packaged; their stamps go to prebuilt/android-stamps/ instead.
STAMP_SUFFIX = ".source"
_EPOCH_TICKS = 621355968000000000

# Win32 constants for share-delete reads and NTFS POSIX-semantics rename/delete on Windows.
# Plain CPython open() uses MSVCRT _wsopen_s(..., _SH_DENYNO) = FILE_SHARE_READ | FILE_SHARE_WRITE
# (without FILE_SHARE_DELETE), which blocks a concurrent rename onto the same library or `.source` stamp
# with ERROR_SHARING_VIOLATION (32) and fails with 32 in the reverse order.
# Plain os.replace() uses MoveFileExW(MOVEFILE_REPLACE_EXISTING) (classic semantics), which fails with
# ERROR_ACCESS_DENIED (5) whenever any reader holds the target even with FILE_SHARE_DELETE.
_WIN32_GENERIC_READ = 0x80000000
_WIN32_DELETE = 0x00010000
_WIN32_SYNCHRONIZE = 0x00100000
_WIN32_FILE_READ_ATTRIBUTES = 0x00000080
_WIN32_FILE_SHARE_ALL = 0x1 | 0x2 | 0x4
_WIN32_OPEN_EXISTING = 3
_WIN32_FILE_ATTRIBUTE_READONLY = 0x1
_WIN32_FILE_ATTRIBUTE_NORMAL = 0x80
_WIN32_FILE_FLAG_SEQUENTIAL_SCAN = 0x08000000
_WIN32_FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000
_WIN32_FILE_DISPOSITION_INFO_EX = 21
_WIN32_FILE_RENAME_INFO_EX = 22
_WIN32_FILE_RENAME_POSIX = 0x1 | 0x2
_WIN32_FILE_DISPOSITION_POSIX = 0x1 | 0x2
_WIN32_LOCKFILE_EXCLUSIVE = 0x2
_WIN32_ERR_INVALID_FUNCTION = 1
_WIN32_ERR_FILE_NOT_FOUND = 2
_WIN32_ERR_PATH_NOT_FOUND = 3
_WIN32_ERR_ACCESS_DENIED = 5
_WIN32_ERR_NOT_SUPPORTED = 50
_WIN32_ERR_INVALID_PARAMETER = 87
_WIN32_POSIX_FALLBACK_ERRORS = (
    _WIN32_ERR_INVALID_FUNCTION,
    _WIN32_ERR_NOT_SUPPORTED,
    _WIN32_ERR_INVALID_PARAMETER,
)
_WIN32_K32 = None


def _win32_kernel32():
    """Lazily bind kernel32.dll functions for share-delete I/O and POSIX-semantics rename/delete."""
    global _WIN32_K32
    if _WIN32_K32 is not None:
        return _WIN32_K32
    import ctypes
    from ctypes import wintypes

    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateFileW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.LPVOID,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.HANDLE,
    ]
    k32.CreateFileW.restype = wintypes.HANDLE
    k32.CloseHandle.argtypes = [wintypes.HANDLE]
    k32.CloseHandle.restype = wintypes.BOOL
    k32.SetFileInformationByHandle.argtypes = [
        wintypes.HANDLE,
        ctypes.c_int,
        wintypes.LPVOID,
        wintypes.DWORD,
    ]
    k32.SetFileInformationByHandle.restype = wintypes.BOOL
    k32.GetFileAttributesW.argtypes = [wintypes.LPCWSTR]
    k32.GetFileAttributesW.restype = wintypes.DWORD
    k32.CreateHardLinkW.argtypes = [wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.LPVOID]
    k32.CreateHardLinkW.restype = wintypes.BOOL
    k32.DeleteFileW.argtypes = [wintypes.LPCWSTR]
    k32.DeleteFileW.restype = wintypes.BOOL
    k32.LockFileEx.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.LPVOID,
    ]
    k32.LockFileEx.restype = wintypes.BOOL
    _WIN32_K32 = (k32, ctypes.c_void_p(-1).value)
    return _WIN32_K32


def _win32_last_error() -> int:
    import ctypes

    return ctypes.get_last_error()


def _win32_error(code: int) -> OSError:
    import ctypes

    if hasattr(ctypes, "WinError"):
        return ctypes.WinError(code)
    return OSError(code, f"Win32 error {code}")


def _open_sharing_delete(path: str) -> BinaryIO:
    """`path` open for reading without standing in the way of whoever renames another file onto it: on
    Windows FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE. The reader keeps the file it opened."""
    if os.name != "nt":
        return open(path, "rb")
    import msvcrt

    k32, invalid = _win32_kernel32()
    handle = k32.CreateFileW(
        os.path.abspath(path),
        _WIN32_GENERIC_READ,
        _WIN32_FILE_SHARE_ALL,
        None,
        _WIN32_OPEN_EXISTING,
        _WIN32_FILE_ATTRIBUTE_NORMAL | _WIN32_FILE_FLAG_SEQUENTIAL_SCAN,
        None,
    )
    if handle is None or handle == invalid:
        raise _win32_error(_win32_last_error())
    return os.fdopen(msvcrt.open_osfhandle(handle, os.O_RDONLY | os.O_BINARY), "rb")


def _win32_set_posix_rename(k32, handle, dst_abs: str) -> int:
    import ctypes

    ptr_size = ctypes.sizeof(ctypes.c_void_p)
    name_bytes = dst_abs.encode("utf-16-le")
    # FILE_RENAME_INFO: DWORD Flags; HANDLE RootDirectory; DWORD FileNameLength; WCHAR FileName[].
    buf = bytearray(ptr_size * 2 + 4 + len(name_bytes) + 2)
    buf[0:4] = _WIN32_FILE_RENAME_POSIX.to_bytes(4, "little")
    buf[ptr_size * 2 : ptr_size * 2 + 4] = len(name_bytes).to_bytes(4, "little")
    buf[ptr_size * 2 + 4 : ptr_size * 2 + 4 + len(name_bytes)] = name_bytes
    raw = (ctypes.c_char * len(buf)).from_buffer(buf)
    return 0 if k32.SetFileInformationByHandle(handle, _WIN32_FILE_RENAME_INFO_EX, raw, len(buf)) else _win32_last_error()


def _win32_set_posix_delete(k32, handle) -> int:
    import ctypes

    flags = ctypes.c_uint32(_WIN32_FILE_DISPOSITION_POSIX)
    return (
        0
        if k32.SetFileInformationByHandle(handle, _WIN32_FILE_DISPOSITION_INFO_EX, ctypes.byref(flags), 4)
        else _win32_last_error()
    )


def _win32_replace_target_opened_by_id(k32, invalid, source_handle, src_abs: str, dst_abs: str) -> int:
    # BUG-6407: when an AV kernel driver holds the target via FILE_OPEN_BY_FILE_ID, NTFS refuses
    # to replace its last link with ERROR_ACCESS_DENIED (5). Adding a temporary hard link gives
    # the old file a second link so the same atomic rename succeeds, then the link is POSIX-unlinked.
    old = k32.CreateFileW(
        dst_abs,
        _WIN32_DELETE | _WIN32_FILE_READ_ATTRIBUTES,
        _WIN32_FILE_SHARE_ALL,
        None,
        _WIN32_OPEN_EXISTING,
        _WIN32_FILE_FLAG_OPEN_REPARSE_POINT,
        None,
    )
    if old is None or old == invalid:
        return _WIN32_ERR_ACCESS_DENIED
    try:
        attrs = k32.GetFileAttributesW(dst_abs)
        if attrs == 0xFFFFFFFF or (attrs & _WIN32_FILE_ATTRIBUTE_READONLY) != 0:
            return _WIN32_ERR_ACCESS_DENIED
        aside = src_abs + ".old.tmp"
        if not k32.CreateHardLinkW(aside, dst_abs, None):
            return _WIN32_ERR_ACCESS_DENIED
        aside_handle = k32.CreateFileW(
            aside,
            _WIN32_DELETE | _WIN32_SYNCHRONIZE,
            _WIN32_FILE_SHARE_ALL,
            None,
            _WIN32_OPEN_EXISTING,
            _WIN32_FILE_FLAG_OPEN_REPARSE_POINT,
            None,
        )
        try:
            replaced = _win32_set_posix_rename(k32, source_handle, dst_abs)
            if aside_handle is not None and aside_handle != invalid:
                del_code = _win32_set_posix_delete(k32, aside_handle)
                if del_code in _WIN32_POSIX_FALLBACK_ERRORS:
                    k32.CloseHandle(aside_handle)
                    aside_handle = None
                    k32.DeleteFileW(aside)
            else:
                k32.DeleteFileW(aside)
            return replaced
        finally:
            if aside_handle is not None and aside_handle != invalid:
                k32.CloseHandle(aside_handle)
    finally:
        k32.CloseHandle(old)


def _replace_file_atomic(src: str, dst: str) -> None:
    """Atomically replace `dst` with `src`, using NTFS POSIX-semantics rename on Windows."""
    if os.name != "nt":
        os.replace(src, dst)
        return
    k32, invalid = _win32_kernel32()
    src_abs = os.path.abspath(os.fsdecode(src))
    dst_abs = os.path.abspath(os.fsdecode(dst))
    handle = k32.CreateFileW(
        src_abs,
        _WIN32_DELETE | _WIN32_SYNCHRONIZE,
        _WIN32_FILE_SHARE_ALL,
        None,
        _WIN32_OPEN_EXISTING,
        _WIN32_FILE_FLAG_OPEN_REPARSE_POINT,
        None,
    )
    if handle is None or handle == invalid:
        raise _win32_error(_win32_last_error())
    try:
        code = _win32_set_posix_rename(k32, handle, dst_abs)
        if code == _WIN32_ERR_ACCESS_DENIED:
            code = _win32_replace_target_opened_by_id(k32, invalid, handle, src_abs, dst_abs)
    finally:
        k32.CloseHandle(handle)
    if code in _WIN32_POSIX_FALLBACK_ERRORS:
        os.replace(src_abs, dst_abs)
        return
    if code != 0:
        raise _win32_error(code)


def _remove_file_if_exists(path: str) -> None:
    """Remove `path` if present, using NTFS POSIX-semantics delete on Windows."""
    if os.name != "nt":
        try:
            os.remove(path)
        except FileNotFoundError:
            pass
        return
    k32, invalid = _win32_kernel32()
    full = os.path.abspath(os.fsdecode(path))
    handle = k32.CreateFileW(
        full,
        _WIN32_DELETE | _WIN32_SYNCHRONIZE,
        _WIN32_FILE_SHARE_ALL,
        None,
        _WIN32_OPEN_EXISTING,
        _WIN32_FILE_FLAG_OPEN_REPARSE_POINT,
        None,
    )
    if handle is None or handle == invalid:
        err = _win32_last_error()
        if err in (_WIN32_ERR_FILE_NOT_FOUND, _WIN32_ERR_PATH_NOT_FOUND):
            return
        raise _win32_error(err)
    try:
        code = _win32_set_posix_delete(k32, handle)
    finally:
        k32.CloseHandle(handle)
    if code in _WIN32_POSIX_FALLBACK_ERRORS:
        try:
            os.remove(full)
        except FileNotFoundError:
            pass
        return
    if code != 0:
        raise _win32_error(code)


def stamp_path(lib: str) -> str:
    norm = lib.replace("\\", "/")
    if "/prebuilt/android/" in norm:
        return norm.replace("/prebuilt/android/", "/prebuilt/android-stamps/") + STAMP_SUFFIX
    return lib + STAMP_SUFFIX


def _mtime_ticks(st: "os.stat_result") -> int:
    return st.st_mtime_ns // 100 + _EPOCH_TICKS


def _stamp_agrees(lib: str, tree: str, measured: str) -> bool:
    """The stamp of `lib` says `tree`, and the size and time of the file `measured`."""
    try:
        st = os.stat(measured)
        with _open_sharing_delete(stamp_path(lib)) as f:
            stamp = json.loads(f.read().decode("utf-8-sig"))
        return (
            stamp.get("tree") == tree
            and int(stamp.get("length", -1)) == st.st_size
            and int(stamp.get("mtimeUtcTicks", -1)) == _mtime_ticks(st)
        )
    except (OSError, ValueError, TypeError, AttributeError):
        return False


def stamp_holds(lib: str, tree: str, copied_to: Optional[str] = None) -> bool:
    """`lib` exists and its stamp says it was built from `tree` and has not changed since. With `copied_to`,
    a copy of `lib` (which has its time): the stamp describes what was copied, not what `lib` is by now."""
    if not tree:
        return False
    measured = lib if copied_to is None else copied_to
    if _stamp_agrees(lib, tree, measured):
        return True
    # Library and stamp are two files: this may have read one of them before and the other after a `place`.
    # Ask once more with nobody in between. Who never placed anything there left no lock to take.
    if not os.path.isfile(_placing_lock_path(lib)):
        return False
    with _placing(lib):
        return _stamp_agrees(lib, tree, measured)


def _placing_lock_path(lib: str) -> str:
    """One lock for all libraries of a crate in a checkout: native/<crate>/prebuilt/.placing.lock, outside the
    directories whose files get packaged. It stays there; only holding it means anything."""
    norm = os.path.abspath(lib).replace("\\", "/")
    at = norm.rfind("/prebuilt/")
    return (norm[:at] + "/prebuilt" if at >= 0 else os.path.dirname(norm)) + "/.placing.lock"


@contextlib.contextmanager
def _placing(lib: str) -> Iterator[None]:
    """Whoever changes `lib` or its stamp holds this from the first of the two files to the last. The system
    wakes the next one, and lets go for a process that is gone."""
    path = _placing_lock_path(lib)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "a+b") as f:
        if os.name == "nt":
            import ctypes
            import msvcrt

            k32, _ = _win32_kernel32()
            overlapped = ctypes.create_string_buffer(32)
            if not k32.LockFileEx(msvcrt.get_osfhandle(f.fileno()), _WIN32_LOCKFILE_EXCLUSIVE, 0, 1, 0, overlapped):
                raise _win32_error(_win32_last_error())
        else:
            import fcntl

            fcntl.flock(f, fcntl.LOCK_EX)
        yield


def _temp_path(directory: str, name: str) -> str:
    """A name of its own in `directory`, the one the file is renamed from. Two at once with one name wrote into
    each other. What a killed call left for the same name goes after an hour: no live one takes that long."""
    import time

    os.makedirs(directory, exist_ok=True)
    for left in os.listdir(directory):
        if left.startswith(name + ".") and left.endswith(".tmp"):
            path = os.path.join(directory, left)
            try:
                age = time.time() - os.stat(path).st_ctime
            except FileNotFoundError:
                continue  # A live one, renamed into place since the listing.
            if age > 3600:
                _drop_temp(path)
    return os.path.join(directory, f"{name}.{os.urandom(16).hex()}.tmp")


def _drop_temp(path: str) -> None:
    """Deletes what is left of a temp file. Failing that is said, not raised: the caller's own outcome stands."""
    try:
        _remove_file_if_exists(path)
    except OSError as e:
        print(f"warning: a temp file stays behind: {path} ({e})", file=sys.stderr)


def _stamp_text(measured: str, tree: str) -> str:
    st = os.stat(measured)
    return json.dumps({"tree": tree, "length": st.st_size, "mtimeUtcTicks": _mtime_ticks(st)}, separators=(",", ":"))


def _put_stamp(lib: str, text: str) -> None:
    """Under `_placing(lib)`."""
    path = stamp_path(lib)
    tmp = _temp_path(os.path.dirname(path) or ".", os.path.basename(path))
    try:
        with open(tmp, "x", encoding="utf-8", newline="") as f:
            f.write(text)
        _replace_file_atomic(tmp, path)
    finally:
        _drop_temp(tmp)


def stamp_write(lib: str, tree: Optional[str]) -> None:
    if not tree and not os.path.exists(stamp_path(lib)):
        return
    with _placing(lib):
        if tree:
            _put_stamp(lib, _stamp_text(lib, tree))
        else:
            _remove_file_if_exists(stamp_path(lib))


def place(tree: str, source: str, lib: str, *, source_stamped: bool = True, stamp: bool = True) -> bool:
    """Puts a copy of `source`, built from `tree`, in place as `lib`, and its stamp with it. False, and nothing
    changed, when `source` is gone, or `source_stamped` and its stamp does not describe what was copied."""
    import shutil

    # A temp file goes where the stamp goes: gradle packages every file of prebuilt/android/.
    os.makedirs(os.path.dirname(lib) or ".", exist_ok=True)
    tmp = _temp_path(os.path.dirname(stamp_path(lib) if stamp else lib) or ".", os.path.basename(lib))
    try:
        src = _open_sharing_delete(source)
    except FileNotFoundError:
        return False
    try:
        with src, open(tmp, "xb") as out:
            shutil.copyfileobj(src, out, 1 << 20)
            st = os.fstat(src.fileno())
        os.chmod(tmp, stat.S_IMODE(st.st_mode) | stat.S_IWRITE)
        # The stamp goes by it: every copy of one library has one time, whoever made it.
        os.utime(tmp, ns=(st.st_atime_ns, st.st_mtime_ns))
        if source_stamped and not stamp_holds(source, tree, copied_to=tmp):
            return False
        if not stamp:
            _replace_file_atomic(tmp, lib)
            return True
        # Of this copy: a build script that puts its own library there meanwhile leaves one that does not match.
        text = _stamp_text(tmp, tree)
        with _placing(lib):
            _replace_file_atomic(tmp, lib)
            _put_stamp(lib, text)
        return True
    finally:
        _drop_temp(tmp)


def _run_locked(args: Sequence[str]) -> int:
    """`lock <file> <command...>`: runs the command holding the file's lock (the system lets go of it when this
    process ends, however it ends), and exits with its code."""
    if len(args) < 2:
        raise RegistryError("usage: lock <file> <command>...")
    import subprocess
    import time

    with open(args[0], "a+b") as f:
        said = False
        while True:
            try:
                if os.name == "nt":
                    import msvcrt

                    f.seek(0)
                    msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
                else:
                    import fcntl

                    fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if not said:
                    print(f"another worktree is building the same source; waiting for it ({args[0]})", flush=True)
                said = True
                time.sleep(1)
        return subprocess.call(list(args[1:]))


def main(argv: Sequence[str]) -> int:
    # Plain \n on every OS: the shell callers split / compare the output (Git Bash would keep the \r).
    # UTF-8 on every OS too: library paths come back through stamp-check / host-stale, and native_libs.ps1
    # and host_native_libs.dart decode UTF-8.
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[attr-defined]
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, args = argv[0], list(argv[1:])
    # The stamp commands read no registry: they are about one file and the tree it is checked against.
    if cmd == "lock":
        return _run_locked(args)
    if cmd == "stamp-check":
        if len(args) < 2:
            raise RegistryError("usage: stamp-check <tree> <library>...")
        tree, libs = args[0], args[1:]
        holding = [lib for lib in libs if stamp_holds(lib, tree)]
        for lib in holding:
            print(lib)
        return 0 if len(holding) == len(libs) else 1
    if cmd == "stamp-write":
        if len(args) not in (1, 2):
            raise RegistryError("usage: stamp-write <library> [<tree>]")
        stamp_write(args[0], args[1] if len(args) == 2 else None)
        return 0
    if cmd == "place":
        store = args[3] if len(args) == 4 else None
        if len(args) not in (3, 4) or not args[0] or store not in (None, "--from-store", "--to-store"):
            raise RegistryError("usage: place <tree> <source> <library> [--from-store | --to-store]")
        placed = place(
            args[0], args[1], args[2], source_stamped=store != "--from-store", stamp=store != "--to-store"
        )
        return 0 if placed else 3
    return _registry_command(cmd, args)


def _cli() -> None:
    try:
        sys.exit(main(sys.argv[1:]))
    except RegistryError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)


# Native installers invoke these commands repeatedly, including during concurrent
# copies. They never need a registry, a Git process or the source scanners.
# Keep this tool self-contained: sparse checkouts and fixtures copy it alone.
if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] in ("stamp-check", "stamp-write", "place", "lock"):
    _cli()


import hashlib
import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import BinaryIO, Dict, Iterator, List, Optional, Sequence, Tuple

# platforms.<p>.required -- what a missing artifact means. THE definition; every consumer (CMake module,
# macOS / iOS Xcode phases, Android gradle, bootstrap, native_libs.ps1, dist worker, CI guard) derives
# from the registry value and none of them decides per crate:
#   always    missing = the build fails, every configuration / variant (Debug included), and the local
#             tooling prepares it up front (`list --host-local` / `--android-local`).
#   release   missing = Debug warns, Profile / Release fails.
#   optional  copy-if-present; `fallback` says what degrades at runtime.
# A Rust crate with a Dart binding package has no second implementation in Dart (CLAUDE.md: the native
# library is a hard dependency), so it can only be `always` (rejected at load time otherwise). The
# Dart loaders agree: a library that cannot be opened is an error naming the library and the paths
# tried, never an "unavailable" capability (fushi/test/build/native_always_no_fallback_guard_test.dart).
# `release` / `optional` are left for what really is optional: the C++ torrent
# engine (falls back to an external qBittorrent), the installer-only Explorer shell extension, the
# galgame helper dist.
REQUIRED_MODES = ("always", "release", "optional")
PLATFORMS = ("windows", "linux", "macos", "android", "ios")
LANGUAGES = ("rust", "cpp", "c")
# The ABIs a platform entry without its own `abis` builds (same as split-per-abi release APKs).
DEFAULT_ANDROID_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")
# platforms.android.bundled_by of a library gradle packages as a PREBUILT .so (jniLibs under
# native/<crate>/prebuilt/android, checked by checkFushiNativeLibs before the merge). Any other owner is
# the build file that compiles the library from source inside the gradle build (externalNativeBuild):
# there is nothing to prepare, and gradle verifies the result in the merged native libs instead.
ANDROID_PREBUILT_OWNER = "fushi/android/app/build.gradle"
# platforms.<desktop host>.bundled_by of a library whose PREBUILT (native/<crate>/prebuilt/<dir>/, the
# output of build.<platform>) the app build packages: native/fushi_native_libs.cmake on Windows / Linux,
# fushi/macos/bundle_native_libs.sh on macOS. Any other owner names the build file that produces the
# packaged library itself (CMake add_subdirectory, an Xcode phase compiling from source, the installer):
# the prebuilt of such a library, when it has one, exists for test hosts only (`host_test_lib`) and a
# release build has no use for it. This is what separates `list --host-build` from `list --host-local`.
HOST_PREBUILT_OWNER = "app"
# Desktop hosts a `host_test_lib` crate is built for (flutter test / flutter run load it there).
HOST_PLATFORMS = ("windows", "linux", "macos")
# native/<crate>/prebuilt/<dir>/ of a desktop host: where the build_* scripts put the library and where
# the Dart loaders, CMake and the Xcode phase look for it.
HOST_PREBUILT_DIRS = {"windows": "windows-x64", "linux": "linux-x64", "macos": "macos"}
# Sub-directory of the above that holds the `id_audit` variant (build_* scripts, tool/native_libs.ps1,
# the Dart loader's kFushiFsrsIdAuditDir).
ID_AUDIT_DIR = "id_audit"
# The cargo feature an `id_audit` crate's audited variant is built with.
ID_AUDIT_FEATURE = "id_audit"
# Every key a registry entry may carry. An unknown key is an error: a typo'd field would otherwise be
# silently ignored by every consumer.
CRATE_KEYS = frozenset(
    {
        "name", "language", "dart_package", "abi_symbol", "host_test_lib", "test_features", "id_audit",
        "aggregate", "server", "server_helper", "external_sources", "key_extra_inputs", "toolchain_file", "build", "platforms",
        "env_prefix", "linked_symbols",
    }
)
PLATFORM_KEYS = frozenset({"artifact", "required", "bundled_by", "fallback", "via", "abis", "without"})
# Rust crates with a Dart binding package but no ABI handshake symbol yet. Empty and stays empty: every
# crate exports `<prefix>_abi_version` through native/fushi_ffi_core's `ffi_exports!` (the iOS pre-compile
# check and a stale-library mismatch need it).
NO_ABI_HANDSHAKE: tuple = ()
WIRING_BASELINE = "native/crates_wiring_baseline.json"


@dataclass(frozen=True)
class PlatformEntry:
    artifact: Optional[str]
    required: str
    bundled_by: Optional[str]
    fallback: Optional[str]
    via: Optional[str]
    abis: Sequence[str]
    # Files / directories under `<dart_package>/lib` whose native half the aggregate links this member
    # without (cargo features off): the platform's artifact must not export the symbols they bind.
    without: Sequence[str] = ()


@dataclass(frozen=True)
class Crate:
    name: str
    language: str
    dart_package: Optional[str]
    abi_symbol: Optional[str]
    host_test_lib: bool
    test_features: str
    id_audit: bool
    aggregate: Optional[str]
    server: bool
    external_sources: Sequence[str]
    key_extra_inputs: Sequence[str]
    toolchain_file: Optional[str]
    build: Dict[str, str]
    platforms: Dict[str, PlatformEntry] = field(default_factory=dict)
    # Registry `server_helper`: a helper executable (not a library) the headless fushi_server bundle
    # ships next to its executable (bundle/bin), built by its own build.linux script.
    server_helper: bool = False
    # Registry `env_prefix`: only for a library whose variables predate the registry and are read
    # outside the repo (fushidicts: the documented FUSHI_DICTS_LIB of the headless server).
    env_prefix_override: Optional[str] = None
    # Registry `linked_symbols`: a Dart file under the binding package listing the C symbols an upstream
    # dependency crate links into this library (their source is not in this repo). abi_expected adds them
    # and their prefixes; `check` holds every such literal in the binding to the list.
    linked_symbols: Optional[str] = None

    @property
    def dir(self) -> str:
        return f"native/{self.name}"

    @property
    def env_prefix(self) -> str:
        """Prefix of the environment variables this crate's scripts / Dart loader read:
        `<prefix>_FEATURES`, `<prefix>_ID_AUDIT_VARIANT` (build_* scripts), `<prefix>_LIB` and
        `<prefix>_ID_AUDIT` (Dart loader / tests). The crate name in upper case unless the registry
        entry names another one (`env_prefix`)."""
        return self.env_prefix_override or self.name.upper()


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _platform_entry(crate: str, platform: str, raw: dict) -> PlatformEntry:
    unknown = sorted(set(raw) - PLATFORM_KEYS)
    if unknown:
        raise RegistryError(f"{crate}.platforms.{platform}: unknown key(s) {unknown}")
    required = raw.get("required")
    if required not in REQUIRED_MODES:
        raise RegistryError(f"{crate}.platforms.{platform}.required must be one of {REQUIRED_MODES}, got {required!r}")
    fallback = raw.get("fallback")
    if required == "optional" and not fallback:
        raise RegistryError(f"{crate}.platforms.{platform}: required=optional needs a `fallback` (what degrades)")
    if required != "optional" and fallback:
        raise RegistryError(f"{crate}.platforms.{platform}: `fallback` only makes sense for required=optional")
    if raw.get("via"):
        # Linked into an aggregate library (the iOS umbrella): there is no artifact of its own to be
        # missing and nothing degrades -- the aggregate links every member unconditionally.
        if required != "always":
            raise RegistryError(
                f"{crate}.platforms.{platform}: a member linked `via` an aggregate is always linked; required must be \"always\""
            )
        extra = sorted(k for k in ("artifact", "bundled_by", "abis") if k in raw)
        if extra:
            raise RegistryError(f"{crate}.platforms.{platform}: `via` entries carry no {extra} (the aggregate owns them)")
    without = raw.get("without", [])
    if not isinstance(without, list) or not all(isinstance(w, str) and w for w in without):
        raise RegistryError(f"{crate}.platforms.{platform}.without must be a list of paths under the binding lib/")
    if without and not raw.get("via"):
        raise RegistryError(f"{crate}.platforms.{platform}: `without` only makes sense for a member linked `via` an aggregate")
    abis = raw.get("abis", list(DEFAULT_ANDROID_ABIS) if platform == "android" else [])
    return PlatformEntry(
        artifact=raw.get("artifact"),
        required=required,
        bundled_by=raw.get("bundled_by"),
        fallback=fallback,
        via=raw.get("via"),
        abis=tuple(abis),
        without=tuple(without),
    )


def load(root: Path) -> List[Crate]:
    path = root / "native" / "crates.json"
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("schema") != 1:
        raise RegistryError(f"{path}: unsupported schema {data.get('schema')!r}")
    crates: List[Crate] = []
    seen = set()
    for raw in data["crates"]:
        name = raw["name"]
        if name in seen:
            raise RegistryError(f"duplicate crate {name}")
        seen.add(name)
        unknown = sorted(set(raw) - CRATE_KEYS)
        if unknown:
            raise RegistryError(f"{name}: unknown key(s) {unknown}")
        if raw.get("language") not in LANGUAGES:
            raise RegistryError(f"{name}.language must be one of {LANGUAGES}")
        env_prefix = raw.get("env_prefix")
        if env_prefix is not None and not (
            isinstance(env_prefix, str) and re.fullmatch(r"[A-Z][A-Z0-9_]*[A-Z0-9]", env_prefix)
        ):
            raise RegistryError(f"{name}.env_prefix must be an upper-case variable prefix, got {env_prefix!r}")
        if env_prefix == name.upper():
            raise RegistryError(f"{name}.env_prefix repeats the default (the crate name in upper case); drop it")
        platforms = {}
        for platform, entry in raw.get("platforms", {}).items():
            if platform not in PLATFORMS:
                raise RegistryError(f"{name}.platforms: unknown platform {platform!r}")
            platforms[platform] = _platform_entry(name, platform, entry)
            if raw["language"] == "rust" and raw.get("dart_package") and platforms[platform].required != "always":
                raise RegistryError(
                    f"{name}.platforms.{platform}: a Rust crate with a Dart binding package is a hard dependency "
                    f"(no Dart fallback); required must be \"always\", got {platforms[platform].required!r}"
                )
        crates.append(
            Crate(
                name=name,
                language=raw["language"],
                dart_package=raw.get("dart_package"),
                abi_symbol=raw.get("abi_symbol"),
                host_test_lib=bool(raw.get("host_test_lib", False)),
                test_features=raw.get("test_features", ""),
                id_audit=bool(raw.get("id_audit", False)),
                aggregate=raw.get("aggregate"),
                server=bool(raw.get("server", False)),
                server_helper=bool(raw.get("server_helper", False)),
                external_sources=tuple(raw.get("external_sources", [])),
                key_extra_inputs=tuple(raw.get("key_extra_inputs", [])),
                toolchain_file=raw.get("toolchain_file"),
                build=dict(raw.get("build", {})),
                platforms=platforms,
                env_prefix_override=env_prefix,
                linked_symbols=raw.get("linked_symbols"),
            )
        )
    return crates


def by_name(crates: Sequence[Crate], name: str) -> Crate:
    for crate in crates:
        if crate.name == name:
            return crate
    raise RegistryError(f"unknown crate {name!r} (native/crates.json)")


def aggregate_members(crates: Sequence[Crate], aggregate: Crate) -> List[Crate]:
    """Crates linked into an aggregate library (the iOS umbrella: platforms.ios.via == its name)."""
    return [
        c
        for c in crates
        if aggregate.aggregate in c.platforms and c.platforms[aggregate.aggregate].via == aggregate.name
    ]


_PATH_DEP = re.compile(r'path\s*=\s*"\.\./([A-Za-z0-9_]+)"')


def native_path_deps(root: Path, crate: Crate) -> List[str]:
    """`native/<x>` dirs this Rust crate links as Cargo path dependencies (e.g. fushi_ffi_core).

    They are not libraries of their own (no artifact, not registered) -- their source is part of
    every dependent crate's source key, so editing them rebuilds those libraries. Derived from
    <root>'s Cargo.toml files, never listed by hand. Transitive path deps are followed.
    """
    base = root
    seen: List[str] = []
    todo: List[str] = [crate.dir]
    while todo:
        manifest = base / todo.pop() / "Cargo.toml"
        if not manifest.is_file():
            continue
        for name in _PATH_DEP.findall(manifest.read_text(encoding="utf-8")):
            dep = f"native/{name}"
            if dep != crate.dir and dep not in seen and (base / dep / "Cargo.toml").is_file():
                seen.append(dep)
                todo.append(dep)
    return seen


def source_paths(root: Path, crates: Sequence[Crate], crate: Crate) -> List[str]:
    paths: List[str] = [crate.dir, *crate.external_sources, *crate.key_extra_inputs]
    if crate.language == "rust":
        paths.extend(native_path_deps(root, crate))
    if crate.aggregate:
        for member in aggregate_members(crates, crate):
            paths.extend(source_paths(root, crates, member))
    unique: List[str] = []
    for p in paths:
        if p not in unique:
            unique.append(p)
    return unique


ROUTE_TARGETS = ("windows", "macos", "ios", "server")


def route_paths(root: Path, crates: Sequence[Crate], target: str, extra: Sequence[str] = ()) -> List[str]:
    """Committed native inputs the build-multiplatform.yml job of <target> reads (see `route-paths`)."""
    if target not in ROUTE_TARGETS:
        raise RegistryError(f"route target must be one of {ROUTE_TARGETS}, got {target!r}")
    # Every target uses the registry and pinned Rust toolchain. Keep this
    # common routing rule here, not in each job's handwritten regex.
    out = ["native/crates.json", "tool/native_crates.py", "rust-toolchain.toml", ".github/actions/setup-fushi-rust"]
    for c in crates:
        builds = c.server if target == "server" else (target in c.platforms or target in c.build)
        if not builds:
            continue
        for path in (*source_paths(root, crates, c), *([c.dart_package] if c.dart_package else []), *abi_inputs(root, c)):
            if path not in out:
                out.append(path)
    for path in extra:
        path = path.strip().rstrip("/")
        if path and path not in out:
            out.append(path)
    # A path under another listed path adds nothing (fushi_music's native/fushi_compute/src/legacy_text.rs).
    return sorted(p for p in out if not any(p.startswith(f"{q}/") for q in out))


def route_regex(paths: Sequence[str]) -> str:
    """One ERE (also a Dart RegExp) matching every repo path at or under one of <paths>."""
    if not paths:
        raise RegistryError("route-regex: no paths (a gate that matches nothing is a silent hole)")
    escaped = [re.sub(r"([.^$*+?()\[\]{}|\\])", r"\\\1", p) for p in paths]
    return "^(" + "|".join(escaped) + ")(/|$)"


def _git(root: Path, *args: str) -> bytes:
    proc = subprocess.run(["git", "-C", str(root), *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        raise RegistryError(f"git {' '.join(args)} failed: {proc.stderr.decode('utf-8', 'replace').strip()}")
    return proc.stdout


def tree_key(root: Path, paths: Sequence[str], strict: bool) -> str:
    """sha256 over the committed, non-Markdown blobs under `paths`.

    strict: every path must contribute (crate inputs: a renamed / typo'd path fails). Otherwise only the
    whole set must (names.sh non-crate inputs such as third_party/mihon_build, whose binaries are vendored
    and enter the name through vendored_identity, so only its README is committed).
    """
    if not paths:
        raise RegistryError("tree-key needs at least one path")
    listing = _git(root, "ls-tree", "-r", "--full-tree", "HEAD", "--", *paths)
    lines = [line for line in listing.split(b"\n") if line and is_key_input(line.split(b"\t", 1)[-1].decode("utf-8", "replace"))]
    if not lines:
        raise RegistryError(f"git ls-tree HEAD matched nothing for: {' '.join(paths)}")
    if strict:
        names = [line.split(b"\t", 1)[1].decode("utf-8", "replace") for line in lines]
        for p in paths:
            prefix = p.rstrip("/")
            if not any(n == prefix or n.startswith(prefix + "/") for n in names):
                raise RegistryError(f"git ls-tree HEAD matched nothing for {p}")
    return hashlib.sha256(b"\n".join(lines) + b"\n").hexdigest()


def is_key_input(path: str) -> bool:
    """Whether a file enters the source key. Markdown does not: no build reads a .md, and a README edit
    used to cold-rebuild every platform. `tree_key` and `is_dirty` both filter through this, so an
    uncommitted README edit does not make a crate dirty either."""
    return not path.lower().endswith(".md")


def is_dirty(root: Path, paths: Sequence[str]) -> bool:
    """Uncommitted changes (untracked files included) to a file that enters the key."""
    status = _git(root, "status", "--porcelain", "-z", "--untracked-files=all", "--", *paths)
    entries = status.decode("utf-8", "replace").split("\0")
    i = 0
    while i < len(entries):
        entry = entries[i]
        i += 1
        if len(entry) < 4:
            continue
        names = [entry[3:]]
        if entry[0] in "RC":
            # -z: a rename / copy carries its source as the next entry.
            names.append(entries[i] if i < len(entries) else "")
            i += 1
        if any(is_key_input(n) for n in names if n):
            return True
    return False


def crate_key(root: Path, crates: Sequence[Crate], crate: Crate, with_features: bool) -> str:
    key = tree_key(root, source_paths(root, crates, crate), strict=True)
    if with_features and crate.test_features:
        key = f"{key}+{crate.test_features}"
    return key


def build_env(crate: Crate, release: bool, with_id_audit_variant: bool) -> List[Tuple[str, str]]:
    """Environment for the crate's build_* scripts when the host test library is built."""
    env: List[Tuple[str, str]] = []
    if crate.test_features:
        env.append((f"{crate.env_prefix}_FEATURES", "" if release else crate.test_features))
    if crate.id_audit and (release or with_id_audit_variant):
        env.append((f"{crate.env_prefix}_ID_AUDIT_VARIANT", "" if release else "1"))
    return env


def host_test_libs(crates: Sequence[Crate], platform: str, server: bool) -> List[Tuple[Crate, str, str]]:
    """(crate, library, library the test host loads) for every host test library on `platform`.

    Paths are relative to the repo root. An `id_audit` crate is built twice by its build script (the
    plain library plus the audited one under ID_AUDIT_DIR); tests load the audited one.
    """
    if platform not in HOST_PLATFORMS:
        raise RegistryError(f"host test libraries exist for {HOST_PLATFORMS}, got {platform!r}")
    out: List[Tuple[Crate, str, str]] = []
    for c in select(crates, host_test=True, server=server):
        entry = c.platforms.get(platform)
        if entry is None or not entry.artifact or platform not in c.build:
            raise RegistryError(f"{c.name}: host_test_lib needs platforms.{platform}.artifact and build.{platform}")
        base = f"{c.dir}/prebuilt/{HOST_PREBUILT_DIRS[platform]}"
        plain = f"{base}/{entry.artifact}"
        out.append((c, plain, f"{base}/{ID_AUDIT_DIR}/{entry.artifact}" if c.id_audit else plain))
    return out


def feature_verify_script(crate: Crate, feature: str) -> str:
    """The crate's artifact check for one cargo feature: `<script> <binary> absent|present`."""
    return f"{crate.dir}/verify_{feature}.sh"


def host_test_checks(crates: Sequence[Crate], platform: str, server: bool) -> List[Tuple[str, str, str]]:
    """(verify script, library, absent|present) for every feature a host test library is built around.

    The plain library carries `test_features` and not the audit (unless `test_features` names it); the
    audited variant carries both. These are the same expectations the build_* scripts are handed
    through `build_env`; checking the artifact is what tells a script that ignored them apart.
    """
    out: List[Tuple[str, str, str]] = []
    for c, plain, loaded in host_test_libs(crates, platform, server):
        features = [f for f in c.test_features.split(",") if f]
        audit = [ID_AUDIT_FEATURE] if c.id_audit and ID_AUDIT_FEATURE not in features else []
        for feature in features:
            out.append((feature_verify_script(c, feature), plain, "present"))
        for feature in audit:
            out.append((feature_verify_script(c, feature), plain, "absent"))
        if c.id_audit:
            for feature in [*features, *audit]:
                out.append((feature_verify_script(c, feature), loaded, "present"))
    return out


def host_test_env(crates: Sequence[Crate], platform: str, server: bool, root: Path) -> List[Tuple[str, str]]:
    """Environment that points a test host at the host test libraries under `root`."""
    env: List[Tuple[str, str]] = []
    for c, _plain, loaded in host_test_libs(crates, platform, server):
        lib = root / loaded
        if not lib.is_file():
            raise RegistryError(f"{c.name}: host test library {lib} does not exist (build it first)")
        env.append((f"{c.env_prefix}_LIB", str(lib)))
        if c.id_audit:
            env.append((f"{c.env_prefix}_ID_AUDIT", "1"))
    env.append((HOST_LIBS_BUILT_ENV, HOST_LIBS_SCOPE_SERVER if server else HOST_LIBS_SCOPE_ALL))
    return env


def host_local_libs(crates: Sequence[Crate], platform: str) -> List[Tuple[Crate, List[str]]]:
    """(crate, libraries) for every crate `list --host-local <platform>` prepares, paths relative to the
    repo root: the plain library, plus the `id_audit` variant the same build script call produces."""
    if platform not in HOST_PLATFORMS:
        raise RegistryError(f"host libraries exist for {HOST_PLATFORMS}, got {platform!r}")
    out: List[Tuple[Crate, List[str]]] = []
    for c in select(crates, host_local=platform):
        entry = c.platforms.get(platform)
        if entry is None or not entry.artifact or platform not in c.build:
            raise RegistryError(f"{c.name}: a host library needs platforms.{platform}.artifact and build.{platform}")
        base = f"{c.dir}/prebuilt/{HOST_PREBUILT_DIRS[platform]}"
        libs = [f"{base}/{entry.artifact}"]
        if c.id_audit:
            libs.append(f"{base}/{ID_AUDIT_DIR}/{entry.artifact}")
        out.append((c, libs))
    return out


# host-stale statuses (the `status\t<word>` line; host_native_libs.dart reads only this word).
STATUS_FRESH = "fresh"  # every library is what the current source builds
STATUS_PREPARE = "prepare"  # something is missing or stale: run native_libs
STATUS_DIRTY = "dirty"  # only crates with uncommitted changes remain: native_libs builds them from the work tree
STATUS_EXTERNAL = "external"  # the caller built what this run loads (FUSHI_HOST_LIBS_BUILT): nothing to check

# Written by `host-test-env` (CI's host-test-libs action exports it with the `<CRATE>_LIB`s): the caller
# built every host test library of the scope from this very source -- `server` (`--server`: what the
# headless server's tests load) or `all` -- and the run it sets up loads nothing else. A declaration of
# the caller, not a guess from which variables happen to be set: the server gate exports five of the
# eight libraries and must not be taken for a stale checkout.
#
# `app` is the third scope, set by hand (no `host-test-env` writes it): a CI platform job that built every
# library `flutter build <platform>` packages from this source (its own build_* steps, or the native
# artifact store keyed by this source) and then runs the app itself (ci/comprehensive-test, `flutter
# drive`), not a test host. What that run loads is exactly those packaged prebuilts, so there is no
# `<CRATE>_LIB` to require -- only the files. Without it the gate took the job's release libraries for
# stale test libraries (they carry no `test_features`, no stamp), rebuilt every crate in test form
# (~15-20 min on a runner), and the app smoke then packaged the test builds instead of what ships.
HOST_LIBS_BUILT_ENV = "FUSHI_HOST_LIBS_BUILT"
HOST_LIBS_SCOPE_SERVER = "server"
HOST_LIBS_SCOPE_ALL = "all"
HOST_LIBS_SCOPE_APP = "app"
HOST_LIBS_SCOPES = (HOST_LIBS_SCOPE_SERVER, HOST_LIBS_SCOPE_ALL, HOST_LIBS_SCOPE_APP)


def host_stale(
    root: Path, crates: Sequence[Crate], platform: str, env: Dict[str, str]
) -> Tuple[str, List[Tuple[str, str, str]]]:
    """(status, [(state, crate, library)]) for the libraries of `host_local_libs` (see `host-stale`).

    With HOST_LIBS_BUILT_ENV set (by `host-test-env`), every `<CRATE>_LIB` of its scope must be set too,
    and the answer is `external`: nothing under prebuilt/ is loaded by that run. With the `app` scope
    (see HOST_LIBS_SCOPE_APP) every prebuilt `flutter build <platform>` packages must exist instead, and
    the answer is `external` for those files.

    Otherwise a `<CRATE>_LIB` the caller set is the caller's: the test host loads that file instead of
    the one under prebuilt/, it is not checked, and it is always listed (`override`). It stands in only
    for the library the test host loads: the crate's prebuilt that `flutter build` packages is checked
    as always (for a crate whose test host loads the packaged library itself, that is the same file).
    """
    built = env.get(HOST_LIBS_BUILT_ENV, "")
    if built:
        if built not in HOST_LIBS_SCOPES:
            raise RegistryError(
                f"{HOST_LIBS_BUILT_ENV}={built!r}: expected one of {', '.join(repr(x) for x in HOST_LIBS_SCOPES)}"
            )
        if built == HOST_LIBS_SCOPE_APP:
            packaged = app_packaged_libs(crates, platform)
            absent = [rel for _c, rel in packaged if not os.path.isfile(str(root / rel))]
            if absent:
                raise RegistryError(
                    f"{HOST_LIBS_BUILT_ENV}={built} says the caller built what `flutter build {platform}` packages, "
                    f"but {', '.join(absent)} does not exist"
                )
            return STATUS_EXTERNAL, [("external", c.name, rel) for c, rel in packaged]
        scope = host_test_libs(crates, platform, built == HOST_LIBS_SCOPE_SERVER)
        unset = [f"{c.env_prefix}_LIB" for c, _plain, _lib in scope if not env.get(f"{c.env_prefix}_LIB")]
        if unset:
            raise RegistryError(
                f"{HOST_LIBS_BUILT_ENV}={built} says the caller built these libraries, but {', '.join(unset)} "
                "is not set (export all of `host-test-env`, or none of it)"
            )
        return STATUS_EXTERNAL, [("external", c.name, env[f"{c.env_prefix}_LIB"]) for c, _plain, _lib in scope]
    test_libs = {c.name: (f"{c.env_prefix}_LIB", plain, lib) for c, plain, lib in host_test_libs(crates, platform, False)}
    rows: List[Tuple[str, str, str]] = []
    for c, libs in host_local_libs(crates, platform):
        var, plain, loaded = test_libs.get(c.name, ("", "", ""))
        override = env.get(var) if var else None
        todo = list(libs)
        if override:
            rows.append(("override", c.name, override))
            if not (loaded == plain and packaged_prebuilt(c, platform)):
                todo = [rel for rel in libs if rel != loaded]
        if not todo:
            continue
        dirty = is_dirty(root, source_paths(root, crates, c))
        tree = "" if dirty else crate_key(root, crates, c, with_features=True)
        for rel in todo:
            lib = str(root / rel)
            if not os.path.isfile(lib):
                rows.append(("missing", c.name, rel))
            elif dirty:
                rows.append(("dirty", c.name, rel))
            elif not stamp_holds(lib, tree):
                rows.append(("stale", c.name, rel))
    states = {state for state, _, _ in rows}
    if states & {"missing", "stale"}:
        status = STATUS_PREPARE
    elif "dirty" in states:
        status = STATUS_DIRTY
    else:
        status = STATUS_FRESH
    return status, rows


def app_packaged_libs(crates: Sequence[Crate], platform: str) -> List[Tuple[Crate, str]]:
    """(crate, library) for every prebuilt `flutter build <platform>` packages (packaged_prebuilt), relative
    to the repo root: the plain library, never the `id_audit` variant (that one is not bundled)."""
    return [(c, plain) for c, plain, _loaded in host_test_libs(crates, platform, False) if packaged_prebuilt(c, platform)]


def required_everywhere(crate: Crate, platform: str) -> bool:
    """The build for `platform` fails without this crate's artifact, whatever the configuration."""
    entry = crate.platforms.get(platform)
    return entry is not None and entry.required == "always"


def packaged_prebuilt(c: Crate, platform: str) -> bool:
    """Whether `flutter build <platform>` packages the crate's prebuilt library and fails without it."""
    return (
        c.language == "rust"
        and required_everywhere(c, platform)
        and c.platforms[platform].bundled_by == HOST_PREBUILT_OWNER
    )


def select(
    crates: Sequence[Crate],
    host_test: bool = False,
    host_build: Optional[str] = None,
    host_local: Optional[str] = None,
    android_local: bool = False,
    ios_umbrella: bool = False,
    server: bool = False,
    language: Optional[str] = None,
    platform: Optional[str] = None,
    bundled_by: Optional[str] = None,
    required: Optional[str] = None,
) -> List[Crate]:
    out: List[Crate] = []
    for c in crates:
        if host_test and not c.host_test_lib:
            continue
        # The prebuilt libraries `flutter build <host>` packages and cannot do without -- derived from
        # `required` / `bundled_by`, so a crate that becomes `always` is prepared without touching any
        # script. This is all a release build prepares (bootstrap.sh with FUSHI_RELEASE_NATIVE=1).
        if host_build is not None and not packaged_prebuilt(c, host_build):
            continue
        # What the local tooling prepares on a dev / test host (bootstrap.sh, native_libs.ps1, dist
        # worker): the above plus the libraries `flutter test` loads. The two differ by the host test
        # libraries whose packaged copy the app build compiles from source (see HOST_PREBUILT_OWNER).
        if host_local is not None and not (c.host_test_lib or packaged_prebuilt(c, host_local)):
            continue
        # Android .so the local tooling prepares (native_libs.ps1 -Android, dist worker, the CI
        # android-native-libs action): every library gradle refuses to package without, in whichever
        # variant (`always`: checkFushiNativeLibs, `release`: checkFushiReleaseNativeLibs). `check`
        # lets a non-Rust library be required on Android only when the gradle build compiles it from
        # source (see ANDROID_PREBUILT_OWNER), so nothing gradle checks goes unprepared.
        if android_local and not (
            c.language == "rust" and "android" in c.platforms and c.platforms["android"].required != "optional"
        ):
            continue
        if ios_umbrella and not ("ios" in c.platforms and c.platforms["ios"].via == "fushi_ios_umbrella"):
            continue
        if server and not c.server:
            continue
        if language is not None and c.language != language:
            continue
        if platform is not None:
            entry = c.platforms.get(platform)
            if entry is None:
                continue
            if bundled_by is not None and entry.bundled_by != bundled_by:
                continue
            if required is not None and entry.required != required:
                continue
        out.append(c)
    return out


SERVER_BUNDLE_WORKFLOW = ".github/workflows/build-multiplatform.yml"
SERVER_BUNDLE_BIN = "build/fushi_server_linux/bundle/bin"
_SERVER_HELPER_INSTALL = re.compile(
    r"native/([A-Za-z0-9_]+)/\S+[^\n]*--install-dir\s+[\"']?" + re.escape(SERVER_BUNDLE_BIN) + r"\b"
)


def _check_server_helpers(root: Path, crates: Sequence[Crate]) -> List[str]:
    """The crates the server bundle job installs into bundle/bin must be exactly the server_helper ones.

    `server_helper` feeds the server PR path filter; the bundle step that actually builds the helpers is a
    hand-written workflow line. Reconcile the two so a new helper cannot ship without its path filter (or
    be flagged without being built).
    """
    path = root / SERVER_BUNDLE_WORKFLOW
    if not path.is_file():
        return [f"{SERVER_BUNDLE_WORKFLOW} does not exist (server_helper reconciliation reads it)"]
    installed = set(_SERVER_HELPER_INSTALL.findall(_read(path)))
    flagged = {c.dir.split("/", 1)[-1] for c in crates if c.server_helper}
    problems: List[str] = []
    for name in sorted(installed - flagged):
        problems.append(
            f"native/{name} is installed into {SERVER_BUNDLE_BIN} by {SERVER_BUNDLE_WORKFLOW} "
            "but is not server_helper=true in native/crates.json (the server path filter would miss it)"
        )
    for name in sorted(flagged - installed):
        problems.append(
            f"native/{name} is server_helper=true but {SERVER_BUNDLE_WORKFLOW} never installs it into "
            f"{SERVER_BUNDLE_BIN}"
        )
    return problems


def check(root: Path, crates: Sequence[Crate]) -> List[str]:
    problems: List[str] = []
    names = {c.name for c in crates}
    on_disk = sorted(
        p.name
        for p in (root / "native").iterdir()
        if p.is_dir() and p.name != "third_party_licenses" and not p.name.startswith(".")
    )
    linked = {
        dep.split("/", 1)[1]
        for c in crates
        if c.language == "rust" and (root / c.dir).is_dir()
        for dep in native_path_deps(root, c)
    }
    for missing in sorted(set(on_disk) - names - linked):
        problems.append(f"native/{missing} is not registered in native/crates.json")
    for c in crates:
        if not (root / c.dir).is_dir():
            problems.append(f"{c.name}: {c.dir} does not exist")
            continue
        if c.language == "rust" and not (root / c.dir / "Cargo.toml").is_file():
            problems.append(f"{c.name}: rust crate without {c.dir}/Cargo.toml")
        for platform, script in c.build.items():
            if platform not in PLATFORMS:
                problems.append(f"{c.name}.build: unknown platform {platform!r}")
            if not (root / c.dir / script).is_file():
                problems.append(f"{c.name}.build.{platform}: {c.dir}/{script} does not exist")
        for rel in (*c.external_sources, *c.key_extra_inputs):
            if not (root / rel).exists():
                problems.append(f"{c.name}: listed input {rel} does not exist")
        for rel in abi_inputs(root, c):
            if not (root / rel).exists():
                problems.append(f"{c.name}: ABI input {rel} (abi_inputs) does not exist")
        if c.dart_package and not (root / c.dart_package / "pubspec.yaml").is_file():
            problems.append(f"{c.name}.dart_package: {c.dart_package}/pubspec.yaml does not exist")
        if c.host_test_lib:
            for platform in HOST_PLATFORMS:
                if platform not in c.build:
                    problems.append(f"{c.name}: host_test_lib needs build.{platform}")
                entry = c.platforms.get(platform)
                if entry is None or not entry.artifact:
                    problems.append(f"{c.name}: host_test_lib needs platforms.{platform}.artifact")
        android = c.platforms.get("android")
        if android is not None and android.required != "optional":
            owner = (android.bundled_by or "").split(" ", 1)[0]
            if c.language == "rust":
                # Prebuilt: `list --android-local` is what prepares the libraries gradle checks.
                if "android" not in c.build:
                    problems.append(
                        f"{c.name}.platforms.android: required={android.required} needs build.android "
                        "(`list --android-local` is what prepares the libraries gradle checks)"
                    )
            elif owner == ANDROID_PREBUILT_OWNER:
                problems.append(
                    f"{c.name}.platforms.android: required={android.required} for a prebuilt non-Rust library; nothing "
                    "prepares it (`list --android-local` is Rust only). Keep it optional, or name the build file that "
                    "compiles it from source inside the gradle build as bundled_by"
                )
            elif not (root / owner).is_file() or c.dir not in (root / owner).read_text(encoding="utf-8").replace("../", "native/"):
                # Built from source inside the gradle build: the owner must really build this directory.
                problems.append(
                    f"{c.name}.platforms.android: bundled_by {owner!r} must be an existing build file that "
                    f"references {c.dir} (it compiles the library from source inside the gradle build)"
                )
        problems.extend(_check_build_contract(root, c))
        problems.extend(_check_without(root, c))
        if c.server and c.server_helper:
            problems.append(f"{c.name}: server (bundled library) and server_helper (bundled executable) are exclusive")
        if c.server_helper and "linux" not in c.build:
            problems.append(f"{c.name}: server_helper=true needs build.linux (the server bundle ships it)")
    problems.extend(_check_server_helpers(root, crates))
    for c in crates:
        if c.server:
            linux = c.platforms.get("linux")
            if linux is None or not linux.artifact or "linux" not in c.build:
                problems.append(f"{c.name}: server=true needs platforms.linux.artifact and build.linux (the server bundle ships it)")
        for platform, entry in c.platforms.items():
            if entry.bundled_by == HOST_PREBUILT_OWNER:
                if not entry.artifact:
                    problems.append(f"{c.name}.platforms.{platform}: bundled_by=app needs an artifact")
                if platform not in c.build:
                    problems.append(f"{c.name}.platforms.{platform}: bundled_by=app needs build.{platform}")
            if entry.via and entry.via not in names:
                problems.append(f"{c.name}.platforms.{platform}.via: unknown aggregate {entry.via}")
        if c.language == "rust" and c.dart_package and not c.abi_symbol and c.name not in NO_ABI_HANDSHAKE:
            problems.append(
                f"{c.name}: a Rust crate with a Dart binding package needs an abi_symbol "
                "(NO_ABI_HANDSHAKE in tool/native_crates.py only shrinks)"
            )
        if c.abi_symbol and c.name in NO_ABI_HANDSHAKE:
            problems.append(f"{c.name}: has an abi_symbol now; remove it from NO_ABI_HANDSHAKE in tool/native_crates.py")
        if c.abi_symbol and c.dart_package and (root / c.dart_package / "lib").is_dir():
            if c.abi_symbol not in native_fn_scan(root, c)[0]:
                problems.append(
                    f"{c.name}: abi_symbol {c.abi_symbol} is neither the `abiSymbol:` of a library spec nor a "
                    f"NativeFn declaration under {c.dart_package}/lib"
                )
    for stale in sorted(set(NO_ABI_HANDSHAKE) - names):
        problems.append(f"NO_ABI_HANDSHAKE names {stale}, which is not registered")
    problems.extend(_check_umbrella_abi_script(root))
    problems.extend(check_wiring(root, crates))
    return problems


def _dart_code(path: Path) -> str:
    """A Dart file without its comments (a name that survives only in a comment is not loaded)."""
    return strip_dart_comments(_read(path))


def strip_dart_comments(src: str) -> str:
    """`src` with every `//` and (nested) `/* */` comment blanked; strings and newlines are kept.

    A small lexer, not a line filter: `/* 'ffc_x' */` and `f(); // 'ffc_x'` must not count, while
    `'https://...'` and `'/*'` inside a string must stay. Handles raw strings (`r'..'`), triple quotes and
    `${...}` interpolation (whose code may hold quotes and comments of its own).
    """
    out: List[str] = []
    i, n = 0, len(src)
    # Each frame: ("str", quote, raw) inside a string literal, or ("interp", depth) inside `${...}`.
    stack: List[Tuple] = []
    while i < n:
        top = stack[-1] if stack else None
        ch = src[i]
        if top is not None and top[0] == "str":
            quote, raw = top[1], top[2]
            if not raw and ch == "\\" and i + 1 < n:
                out.append(src[i : i + 2])
                i += 2
                continue
            if not raw and src.startswith("${", i):
                stack.append(("interp", 0))
                out.append("${")
                i += 2
                continue
            if src.startswith(quote, i):
                stack.pop()
                out.append(quote)
                i += len(quote)
                continue
            if ch == "\n" and len(quote) == 1:  # unterminated single-line string: recover
                stack.pop()
            out.append(ch)
            i += 1
            continue
        if src.startswith("//", i):
            end = src.find("\n", i)
            i = n if end < 0 else end
            continue
        if src.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if src.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif src.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append("".join(c if c == "\n" else " " for c in src[i:j]))
            i = j
            continue
        if ch in "'\"":
            quote = ch * 3 if src.startswith(ch * 3, i) else ch
            raw = i > 0 and src[i - 1] == "r" and not (i > 1 and (src[i - 2].isalnum() or src[i - 2] in "_$"))
            stack.append(("str", quote, raw))
            out.append(quote)
            i += len(quote)
            continue
        if top is not None and top[0] == "interp":
            if ch == "{":
                stack[-1] = ("interp", top[1] + 1)
            elif ch == "}":
                if top[1] == 0:
                    stack.pop()
                else:
                    stack[-1] = ("interp", top[1] - 1)
        out.append(ch)
        i += 1
    return "".join(out)


def _read(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace")


def _cargo_features(root: Path, crate: Crate) -> List[str]:
    """Feature names declared in the crate's Cargo.toml `[features]` table."""
    manifest = root / crate.dir / "Cargo.toml"
    if not manifest.is_file():
        return []
    match = re.search(r"^\[features\]\s*$(.*?)(?=^\[|\Z)", _read(manifest), re.M | re.S)
    return re.findall(r"^([A-Za-z0-9_-]+)\s*=", match.group(1), re.M) if match else []


# A C export in Rust source: `#[no_mangle]` / `#[unsafe(no_mangle)]` (other attributes may follow) on an
# `extern "C" fn`. A plain `extern "C" fn` without it is a callback, not a symbol the library exports.
_RUST_NO_MANGLE_FN = re.compile(
    r'#\[\s*(?:unsafe\s*\(\s*)?no_mangle\s*\)?\s*\](?:\s*#\[[^\]]*\])*\s*'
    r'(?:pub(?:\([^)]*\))?\s+)?(?:unsafe\s+)?extern\s+"C"\s+fn\s+([A-Za-z_][A-Za-z0-9_]*)'
)
# `fushi_ffi_core::ffi_exports! { abi_version: ffc_abi_version = ...; free_bytes: ffc_free_bytes; ... }`:
# every entry whose value is a bare identifier is an exported function the macro defines (`kinds:` names a
# Rust path, `a::b`, and is not an export).
_FFI_EXPORTS_BLOCK = re.compile(r"ffi_exports!\s*\{(.*?)\}", re.S)
_FFI_EXPORTS_ENTRY = re.compile(r"\b[a-z_]+\s*:\s*([A-Za-z_][A-Za-z0-9_]*)\s*[=;]")


def rust_exports(root: Path, c: Crate) -> Dict[str, str]:
    """C symbols the crate's own source exports -> the file (repo-relative) that declares it.

    Covers the crate's `src/` and its `external_sources` (`.rs` only). Symbols a dependency crate links in
    (fushi_compute's `fcp_*` from the upstream fushi_asr_cue_post) are not here: they are not in this repo
    and do not use the crate's own prefix.
    """
    files = sorted((root / c.dir / "src").rglob("*.rs")) if (root / c.dir / "src").is_dir() else []
    files += [root / rel for rel in c.external_sources if rel.endswith(".rs") and (root / rel).is_file()]
    found: Dict[str, str] = {}
    for f in files:
        code = _read(f)
        names = _RUST_NO_MANGLE_FN.findall(code)
        for block in _FFI_EXPORTS_BLOCK.findall(code):
            names += _FFI_EXPORTS_ENTRY.findall(block)
        for name in names:
            found.setdefault(name, f.relative_to(root).as_posix())
    return found


# `NativeCalls.commonSymbolsOf` in the shared FFI view: the `<p>_free_bytes` / `_free_string` / `_last_error`
# names the loader looks up for a spec that sets `exportsPrefix: '<p>'`. They are built by interpolation
# (`'${prefix}_free_bytes'`), so no binding package spells them out; abi_expected reads the templates here.
FFI_COMMON_EXPORTS = "packages/fushi_ffi_view/lib/src/native_call.dart"
_COMMON_SYMBOLS_OF = re.compile(r"commonSymbolsOf\s*\(\s*String\s+prefix\s*\)\s*=>\s*<String>\s*\[(.*?)\]", re.S)
_COMMON_SYMBOL_TEMPLATE = re.compile(r"""['"]\$\{prefix\}(_[a-z0-9_]+)['"]""")
_EXPORTS_PREFIX = re.compile(r"""\bexportsPrefix\s*:\s*['"]([a-z][a-z0-9]*)['"]""")
# `abiSymbol: '<p>_abi_version'` of a library spec: the loader (fushi_ffi_view) looks it up by that name.
_ABI_SYMBOL_SPEC = re.compile(r"""\babiSymbol\s*:\s*'([a-z][a-z0-9]*_[a-z0-9_]+)'""")
# The pieces of a NativeFn declaration (BUG-5776): `NativeFn` / `NativeFn.optional`, optionally with type
# arguments, then `(`; its first argument the symbol as a plain single-quoted literal; the lookup closure's
# parameter; a `DynamicLibrary` lookup member (`.lookup` / `.lookupFunction`, called with or without type
# arguments, or torn off) and the receiver before it.
_NATIVE_FN = re.compile(r"\bNativeFn\b")
_NATIVE_FN_SYMBOL = re.compile(r"""\s*'([a-z][a-z0-9]*_[a-z0-9_]+)'\s*,""")
_LOOKUP_CLOSURE = re.compile(r"\(\s*(?:String\s+)?([A-Za-z_]\w*)\s*\)\s*=>")
_RAW_LOOKUP = re.compile(r"\.(?:lookupFunction|lookup)\b")
_RECEIVER = re.compile(r"([A-Za-z_$][\w$]*)\s*$")
_RECEIVER_CHAIN = re.compile(r"([A-Za-z_$][\w$]*(?:\s*\.\s*[A-Za-z_$][\w$]*)*)\s*$")
_OPTIONAL_LIBRARY = re.compile(r"\s*([A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)*)\s*,")
_LOOKUP_ARG = re.compile(r"\s*([A-Za-z_]\w*)\s*[,)]")
_C_SYMBOL_LITERAL = re.compile(r"""['"]([a-z][a-z0-9]*_[a-z0-9_]+)['"]""")


def abi_prefix(symbol: str) -> str:
    """`ffc_abi_version` -> `ffc`: the part of a C symbol before its first underscore."""
    return symbol.split("_", 1)[0]


def common_export_suffixes(root: Path) -> List[str]:
    """`_free_bytes`, `_free_string`, `_last_error`: the templates of `NativeCalls.commonSymbolsOf`."""
    path = root / FFI_COMMON_EXPORTS
    match = _COMMON_SYMBOLS_OF.search(_dart_code(path)) if path.is_file() else None
    suffixes = _COMMON_SYMBOL_TEMPLATE.findall(match.group(1)) if match else []
    if not suffixes:
        raise RegistryError(
            f"{FFI_COMMON_EXPORTS}: no `'${{prefix}}_...'` entries in NativeCalls.commonSymbolsOf "
            "(moved or reformatted; tool/native_crates.py reads the common export names from it)"
        )
    return suffixes


def linked_symbols(root: Path, c: Crate) -> List[str]:
    """The C symbols registry `linked_symbols` lists: linked into the library from an upstream crate.

    Their Rust source is not in this repo (fushi_compute links fushi_asr_cue_post's `fcp_*`), so the
    registered list is what a binding literal with one of their prefixes is checked against.
    """
    if not c.linked_symbols:
        return []
    path = root / c.linked_symbols
    return sorted(set(_C_SYMBOL_LITERAL.findall(_dart_code(path)))) if path.is_file() else []


def _skip_ws(code: str, i: int) -> int:
    while i < len(code) and code[i].isspace():
        i += 1
    return i


def _skip_type_args(code: str, i: int) -> int:
    """The index after a balanced `<...>` at `i` (or `i` when there is none)."""
    if i >= len(code) or code[i] != "<":
        return i
    depth = 0
    while i < len(code):
        if code[i] == "<":
            depth += 1
        elif code[i] == ">":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return i


def _close_paren(code: str, i: int) -> int:
    """The index of the `)` matching the `(` at `i`, skipping string literals."""
    depth = 0
    while i < len(code):
        ch = code[i]
        if ch in "'\"":
            j = i + 1
            while j < len(code) and code[j] != ch:
                j += 2 if code[j] == "\\" else 1
            i = j
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return len(code)


def _is_static_type_member(code: str, dot: int) -> bool:
    """`InternetAddress.lookup` / `io.InternetAddress.lookup`: the member at `dot` is reached from a type.

    A type name is upper case (`Foo`, `_Foo`; `non_constant_identifier_names` keeps variables lower case)
    and is reached directly or through an import prefix, never through another member (`a.B.lookup`).
    """
    def ident_before(end: int) -> Optional[Tuple[str, int]]:
        """The identifier ending (before blanks) at `end`, and where it starts."""
        start = max(0, end - 200)
        m = _RECEIVER.search(code[start:end])
        return (m.group(1), start + m.start()) if m else None

    def after_dot(at: int) -> bool:
        return code[:at].rstrip().endswith(".")

    rec = ident_before(dot)
    name = rec[0].lstrip("_$") if rec else ""
    if not rec or not name or not name[0].isupper():
        return False
    if not after_dot(rec[1]):
        return True
    prefix = ident_before(code[: rec[1]].rstrip().rfind("."))
    return prefix is not None and prefix[0][0].islower() and not after_dot(prefix[1])


def native_fn_declarations(code: str) -> Tuple[List[Tuple[str, int]], List[Tuple[int, str]]]:
    """The symbols a (comment-stripped) Dart file declares through `NativeFn`, and its binding problems.

    BUG-5776: a `NativeCalls` error label used to be any string, so a label naming no function
    ('ffc_hash_update') passed every source check and turned every artifact check red. Now a binding
    package reaches a C function only as `NativeFn('<symbol>', (String s) => lib.lookupFunction<C, D>(s))`
    (or `NativeFn.optional('<symbol>', lib, ...)`), the label is that `symbol`, and the symbol a lookup
    resolves is the same string. This reads those declarations, so the set the artifact must export is
    exactly what the code binds. Returns `([(symbol, line)], [(line, problem)])`; a problem is
      * a `NativeFn(` whose first argument is not a plain `'<p>_...'` literal (the set could not see it);
      * a `NativeFn(` whose lookup closure takes no single parameter, or a lookup inside it that does not
        resolve that parameter (it would bind another name than the declared symbol);
      * a `NativeFn.optional('<p>_...', lib, ...)` whose lookup is not on `lib`: the presence probe and the
        lookup would ask two different libraries;
      * a `.lookupFunction(` / `.lookup(` call outside any `NativeFn(...)`, with or without type arguments
        (`lib.lookup('x')` infers them from the context): a raw lookup is a function the set never sees;
      * a `.lookup` / `.lookupFunction` that is not called (`final f = lib.lookup;`): a torn-off lookup
        resolves names the scan cannot follow.
    A static member of a type (`InternetAddress.lookup`: an upper-case receiver, see _is_static_type_member)
    is not a `DynamicLibrary` lookup, which has no static one; any other `.lookup` in a binding package is
    read as one (the binding packages name no other instance `lookup`).
    """
    symbols: List[Tuple[str, int]] = []
    problems: List[Tuple[int, str]] = []
    # (open paren, close paren, closure parameter, NativeFn.optional's library argument)
    spans: List[Tuple[int, int, Optional[str], Optional[str]]] = []

    def line(at: int) -> int:
        return code.count("\n", 0, at) + 1

    for m in _NATIVE_FN.finditer(code):
        i = _skip_type_args(code, _skip_ws(code, m.end()))
        j = _skip_ws(code, i)
        optional = code.startswith(".optional", j)
        if optional:
            i = _skip_type_args(code, _skip_ws(code, j + len(".optional")))
            j = _skip_ws(code, i)
        if j >= len(code) or code[j] != "(":
            continue  # a type (`NativeFn<F> fn`, `NativeFn<F>? get x`), not a declaration
        end = _close_paren(code, j)
        body = code[j + 1 : end]
        sym = _NATIVE_FN_SYMBOL.match(body)
        if not sym:
            problems.append((line(m.start()), "NativeFn's symbol must be a plain '<prefix>_...' string literal"))
            spans.append((j, end, None, None))
            continue
        symbols.append((sym.group(1), line(m.start())))
        library = _OPTIONAL_LIBRARY.match(body, sym.end()) if optional else None
        if optional and not library:
            problems.append(
                (line(m.start()), f"NativeFn.optional('{sym.group(1)}', ...)'s library must be a plain name "
                 "(the receiver its lookup closure must use)")
            )
        param = _LOOKUP_CLOSURE.search(body, sym.end())
        if not param:
            problems.append((line(m.start()), f"NativeFn('{sym.group(1)}', ...) has no `(String s) => ...` lookup closure"))
        spans.append((j, end, param.group(1) if param else None, library.group(1) if library else None))
    for m in _RAW_LOOKUP.finditer(code):
        if _is_static_type_member(code, m.start()):
            continue
        open_paren = _skip_ws(code, _skip_type_args(code, _skip_ws(code, m.end())))
        if not code.startswith("(", open_paren):
            problems.append(
                (line(m.start()), "torn-off DynamicLibrary lookup: call it inside "
                 "NativeFn('<symbol>', (String s) => lib.lookupFunction<C, D>(s))")
            )
            continue
        owner = next((sp for sp in spans if sp[0] < m.start() < sp[1]), None)
        if owner is None:
            problems.append(
                (line(m.start()), "raw DynamicLibrary lookup outside NativeFn: declare it as "
                 "NativeFn('<symbol>', (String s) => lib.lookupFunction<C, D>(s))")
            )
            continue
        arg = _LOOKUP_ARG.match(code, open_paren + 1)
        if owner[2] is not None and (arg is None or arg.group(1) != owner[2]):
            problems.append(
                (line(m.start()), f"a lookup inside NativeFn must resolve the closure parameter `{owner[2]}` "
                 "(the declared symbol), not another name")
            )
        receiver = _RECEIVER_CHAIN.search(code[max(0, m.start() - 200) : m.start()])
        if owner[3] is not None and (receiver is None or re.sub(r"\s", "", receiver.group(1)) != owner[3]):
            problems.append(
                (line(m.start()), f"NativeFn.optional probes `{owner[3]}`, so its lookup must be "
                 f"`{owner[3]}.lookup...(s)`, not on another library")
            )
    return symbols, problems


# `NativeCalls.check / failure / handle / callBytes / callJson(fn, (f, ...) => ...)`: the call the label covers.
_NATIVE_CALL = re.compile(r"\.(?:check|failure|handle|callBytes|callJson)\b")
_CLOSURE_HEAD = re.compile(r"\s*\(([^()]*(?:\([^()]*\)[^()]*)*)\)\s*(=>|\{)")


def _top_level_args(code: str, open_paren: int, close_paren: int) -> List[Tuple[int, int]]:
    """The `(start, end)` spans of the comma-separated arguments between a `(` and its `)`."""
    spans: List[Tuple[int, int]] = []
    depth, start, i = 0, open_paren + 1, open_paren + 1
    while i < close_paren:
        ch = code[i]
        if ch in "'\"":
            j = i + 1
            while j < close_paren and code[j] != ch:
                j += 2 if code[j] == "\\" else 1
            i = j
        elif ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "," and depth == 0:
            spans.append((start, i))
            start = i + 1
        i += 1
    if code[start:close_paren].strip():
        spans.append((start, close_paren))
    return spans


def native_call_closure_problems(code: str) -> List[Tuple[int, str]]:
    """`calls.check(_a, (_) => _b.fn(x))`: a NativeCalls closure that does not use the function it is handed.

    NativeCalls labels a failure with the NativeFn it was given and hands that NativeFn's function to the
    closure (BUG-5776); a closure that ignores it (`_`, or a parameter its body never names) calls something
    else under that label. Its first parameter must be named and used. A non-literal second argument is a
    forwarding helper's `invoke` (`calls.callBytes(fn, invoke)`), whose callers write the closure.
    """
    problems: List[Tuple[int, str]] = []
    for m in _NATIVE_CALL.finditer(code):
        open_paren = _skip_ws(code, _skip_type_args(code, _skip_ws(code, m.end())))
        if not code.startswith("(", open_paren):
            continue
        args = _top_level_args(code, open_paren, _close_paren(code, open_paren))
        if len(args) < 2:
            continue
        head = _CLOSURE_HEAD.match(code, args[1][0], args[1][1])
        if not head:
            continue
        first = head.group(1).split(",")[0].strip()
        name = first.split()[-1] if first else ""
        body = code[head.end() : args[1][1]]
        if not name.strip("_") or not re.search(rf"(?<![\w$.]){re.escape(name)}(?![\w$])", body):
            problems.append(
                (code.count("\n", 0, m.start()) + 1,
                 f"the NativeCalls closure must call the function it is handed (first parameter `{name or '?'}` "
                 "is unnamed or unused), or the failure is labelled with another NativeFn's symbol")
            )
    return problems


def native_fn_scan(
    root: Path, c: Crate, without: Sequence[str] = ()
) -> Tuple[Dict[str, List[str]], List[str]]:
    """abi_expected's set (symbol -> where it comes from) and the binding problems that make it incomplete.

    The one derivation: `check` compares the set with the Rust source (_check_bound_symbols) and reports the
    problems, `abi-expected` / `abi-verify` (every verify_abi.sh, the iOS umbrella) refuse to run on a set with
    problems and compare it with a built artifact.
    """
    found: Dict[str, List[str]] = {}
    problems: List[str] = []
    if not c.dart_package or not c.abi_symbol:
        return found, problems
    lib = root / c.dart_package / "lib"
    skipped = [(lib / w).resolve() for w in without]

    def add(name: str, source: str) -> None:
        if source not in found.setdefault(name, []):
            found[name].append(source)

    for f in sorted(lib.rglob("*.dart")) if lib.is_dir() else []:
        if any(s == f.resolve() or s in f.resolve().parents for s in skipped):
            continue
        rel = f.relative_to(root).as_posix()
        code = _dart_code(f)
        declared, bad = native_fn_declarations(code)
        for name, _ in declared:
            add(name, rel)
        for at, problem in bad:
            problems.append(f"{c.name}: {rel}:{at}: {problem}")
        for name in _ABI_SYMBOL_SPEC.findall(code):
            add(name, f"{rel} (abiSymbol)")
        for prefix in _EXPORTS_PREFIX.findall(code):
            for suffix in common_export_suffixes(root):
                add(prefix + suffix, f"{rel} (exportsPrefix '{prefix}', NativeCalls.commonSymbolsOf)")
    for name in linked_symbols(root, c):
        add(name, c.linked_symbols or "")
    return found, problems


def abi_inputs(root: Path, c: Crate) -> List[str]:
    """The committed files native_fn_scan (abi_expected) reads for <c>, besides the registry itself.

    The one list of them: a CI job that runs the crate's verify_abi.sh (or the umbrella's abi-verify) checks
    the artifact against a set derived from these, so an edit to any of them changes that job's verdict
    (route_paths carries them into build-multiplatform's PR gate, the native-<crate>-gate guard asks its paths
    filter for them). Keep it in step with native_fn_scan / common_export_suffixes / linked_symbols.
    """
    if not c.dart_package or not c.abi_symbol:
        return []
    lib = root / c.dart_package / "lib"
    out = [f"{c.dart_package}/lib"]
    # common_export_suffixes is read only for a binding package with an `exportsPrefix` spec (native_fn_scan).
    if lib.is_dir() and any(_EXPORTS_PREFIX.search(_dart_code(f)) for f in lib.rglob("*.dart")):
        out.append(FFI_COMMON_EXPORTS)
    # A registered linked_symbols file sits under the binding lib/ (check enforces it), which already covers it;
    # it is listed on its own only when an entry points elsewhere (and check reports that entry).
    if c.linked_symbols and not _under_any(c.linked_symbols, out):
        out.append(c.linked_symbols)
    return out


def _under_any(rel: str, paths: Sequence[str]) -> bool:
    """<rel> is one of <paths> or inside one of them (repo-relative, `/`-separated)."""
    return any(rel == q or rel.startswith(f"{q}/") for q in paths)


def abi_expected(root: Path, c: Crate, without: Sequence[str] = ()) -> Dict[str, List[str]]:
    """The symbols a built artifact of the crate must export -> where each comes from. Derived only here.

    Each crate's verify_abi.sh hands the artifact's export table to `abi-verify <crate>`, which diffs this
    set against it (abi_missing); `check` compares the same set with the source (_check_bound_symbols). It is
    the union of
      * every `NativeFn('<symbol>', ...)` / `NativeFn.optional('<symbol>', ...)` declaration in
        `<dart_package>/lib` outside comments (native_fn_declarations): the functions the bindings look up,
        whose symbol is also every NativeCalls error label (BUG-5776; any other string is not a symbol);
      * the library spec's `abiSymbol: '<p>_abi_version'` (the loader looks it up by that name);
      * for a spec with `exportsPrefix: '<p>'`, the `NativeCalls.commonSymbolsOf` names the loader requires
        (`<p>_free_bytes` / `_free_string` / `_last_error`, built by interpolation, never a literal);
      * the registered `linked_symbols`.
    `without`: files / directories under `<dart_package>/lib` whose bindings the artifact is built without
    (registry `platforms.ios.without`; the iOS fushi_music build has no `plugin` feature: `src/plugin`).
    """
    return native_fn_scan(root, c, without)[0]


def abi_expected_set(root: Path, c: Crate, without: Sequence[str] = (), command: str = "abi-expected") -> List[str]:
    """abi_expected's names, sorted; raises when the scan collapsed.

    A binding package that no longer yields its own handshake symbol is read wrong (moved, reformatted), and
    an empty / partial set would make "everything is exported" vacuous.
    """
    expected, problems = native_fn_scan(root, c, without)
    if problems:
        raise RegistryError(
            f"{command} {c.name}: the bindings do not declare every symbol through NativeFn, so the set would be "
            "incomplete:\n  " + "\n  ".join(problems)
        )
    if c.abi_symbol not in expected:
        raise RegistryError(
            f"{command} {c.name}: '{c.abi_symbol}' not found under {c.dart_package}/lib "
            "(no binding package / abi_symbol, or the scan no longer reads it)"
        )
    return sorted(expected)


def abi_excluded(root: Path, c: Crate, without: Sequence[str]) -> List[str]:
    """The symbols only bound by `without`: an artifact built without them must not export any."""
    return sorted(set(abi_expected(root, c)) - set(abi_expected(root, c, without)))


def _check_without(root: Path, c: Crate) -> List[str]:
    """Every registry `platforms.<p>.without` path exists and binds at least one symbol of its own."""
    problems: List[str] = []
    for platform, entry in c.platforms.items():
        for path in entry.without:
            where = f"{c.name}.platforms.{platform}.without: {c.dart_package}/lib/{path}"
            if not c.dart_package or not (root / c.dart_package / "lib" / path).exists():
                problems.append(f"{where} does not exist")
            elif not abi_excluded(root, c, [path]):
                problems.append(f"{where} binds no symbol of its own (nothing would be checked absent)")
    return problems


def abi_missing(expected: Sequence[str], exported: Sequence[str]) -> List[str]:
    """The expected symbols an artifact's export table lacks: a set difference, independent of any order.

    The one place the artifact side is compared. The shell scripts used to `sort -u` the nm output and
    `comm -23` it against this tool's code-point-sorted list; `sort` collates by locale, so on macOS
    (en_US.UTF-8, where `_` sorts differently) comm saw two orders and reported present symbols missing.
    """
    have = {line.strip() for line in exported if line.strip()}
    return [name for name in expected if name not in have]


def _check_bound_symbols(root: Path, c: Crate) -> List[str]:
    """Every symbol of abi_expected is exported by the crate's source or registered as linked in.

    verify_abi.sh checks the same set (abi_expected, the one derivation) against a built artifact, but only
    in the jobs that build one (native gates, platform builds); this is the source-level half, in every PR's
    guards: a NativeFn that names a function the Rust side never exported (renamed, dropped, or made up)
    fails here first, and so does a binding the derivation cannot see (native_fn_declarations).
    """
    if not c.dart_package or not c.abi_symbol:
        return []
    problems: List[str] = []
    if c.linked_symbols:
        lib = f"{c.dart_package}/lib/"
        if not c.linked_symbols.startswith(lib) or not (root / c.linked_symbols).is_file():
            problems.append(f"{c.name}.linked_symbols: {c.linked_symbols} is not a file under {lib}")
        elif not linked_symbols(root, c):
            problems.append(f"{c.name}.linked_symbols: {c.linked_symbols} lists no C symbol")
    exported = rust_exports(root, c)
    own = abi_prefix(c.abi_symbol)
    linked = set(linked_symbols(root, c))
    expected, binding_problems = native_fn_scan(root, c)
    problems.extend(binding_problems)
    lib_dir = root / c.dart_package / "lib"
    for f in sorted(lib_dir.rglob("*.dart")) if lib_dir.is_dir() else []:
        for at, problem in native_call_closure_problems(_dart_code(f)):
            problems.append(f"{c.name}: {f.relative_to(root).as_posix()}:{at}: {problem}")
    for name, sources in sorted(expected.items()):
        if abi_prefix(name) == own and name not in exported:
            problems.append(
                f"{c.name}: {', '.join(sources)} names '{name}', which {c.dir} never exports "
                f"(no #[no_mangle] extern \"C\" fn / ffi_exports! entry); verify_abi.sh would fail every artifact. "
                "A NativeFn symbol must be the real exported name."
            )
        elif abi_prefix(name) != own and name not in linked:
            where = c.linked_symbols or f"a registry `linked_symbols` list for {c.name}"
            problems.append(
                f"{c.name}: {', '.join(sources)} names '{name}', which {c.dir} does not export and {where} "
                "does not register as linked in from an upstream crate; verify_abi.sh would fail every artifact."
            )
    return problems


def _shell_code(path: Path) -> str:
    """A shell script without its comment-only lines."""
    return "\n".join(line for line in _read(path).splitlines() if not line.lstrip().startswith("#"))


# A shell-side comparison of symbol lists. `comm` / `join` need both inputs in the collation of the locale they
# run in, and the expected list comes from Python (code point order): on macOS en_US.UTF-8 that is another
# order, and comm reported ffc_crypto_aes_cbc_* missing from an artifact that exported them (#4792).
_SHELL_LIST_COMPARE = re.compile(r"(?<![\w-])(comm|join)\s+-|\bdiff\s+<\(")


def _check_abi_compare_script(rel: str, code: str) -> List[str]:
    """A script that checks an artifact's exports hands the names to `abi-verify`; it compares nothing itself."""
    problems: List[str] = []
    if _SHELL_LIST_COMPARE.search(code):
        problems.append(
            f"{rel} compares symbol lists in the shell (comm / join / diff); pipe the exported names to "
            "`tool/native_crates.py abi-verify` instead (a shell sort collates by locale, the expected set is in "
            "code point order: macOS reported present symbols missing)"
        )
    if re.search(r"native_crates\.py\"?\s+abi-expected\b", code):
        problems.append(
            f"{rel} reads `abi-expected` to compare it itself; use `abi-verify` (the comparison lives in "
            "tool/native_crates.py, once)"
        )
    return problems


def _check_verify_abi_script(c: Crate, verify: Path) -> List[str]:
    """verify_abi.sh hands the artifact's export table to `abi-verify <crate>` and keeps no set of its own.

    Seven scripts each grepping the bindings with their own regex drifted apart (scan scope, quote style,
    comment lines, linked prefixes) and lost the interpolated `<p>_free_bytes` / `_last_error` entirely;
    the comparison then stayed in each script (`sort -u` + `comm`) and collated differently on macOS.
    """
    code = _shell_code(verify)
    rel = f"{c.dir}/verify_abi.sh"
    problems: List[str] = []
    if not re.search(r"native_crates\.py\"?\s+abi-verify\s+" + re.escape(c.name) + r"\b", code):
        problems.append(
            f"{c.name}: {rel} must check the artifact with `tool/native_crates.py abi-verify {c.name}` "
            "(the one expected set `check` also uses, compared there)"
        )
    if ".dart" in code or (c.dart_package and c.dart_package in code):
        problems.append(
            f"{c.name}: {rel} reads the Dart bindings itself; the expected set comes only from "
            f"`tool/native_crates.py abi-verify {c.name}`"
        )
    problems.extend(f"{c.name}: {p}" for p in _check_abi_compare_script(rel, code))
    return problems


IOS_UMBRELLA_BUILD = "native/fushi_ios_umbrella/build_ios_staticlib.sh"


def _check_umbrella_abi_script(root: Path) -> List[str]:
    """The iOS umbrella archive is checked against every member's set through `abi-verify` too."""
    path = root / IOS_UMBRELLA_BUILD
    if not path.is_file():
        return []
    code = _shell_code(path)
    problems = _check_abi_compare_script(IOS_UMBRELLA_BUILD, code)
    if not re.search(r"native_crates\.py\"?\s+abi-verify\b", code):
        problems.append(f"{IOS_UMBRELLA_BUILD} must check each member's exports with `tool/native_crates.py abi-verify`")
    return problems


def _check_build_contract(root: Path, c: Crate) -> List[str]:
    """The registry fields a consumer acts on must be honoured by the crate's own scripts.

    `test_features` / `id_audit` are generic fields: every consumer passes them through the variables
    `build_env` derives from the crate name. A crate that sets them while its build scripts read some
    other name would get a stamp that claims features the library was not built with.
    """
    problems: List[str] = []
    host_scripts = {p: root / c.dir / c.build[p] for p in HOST_PLATFORMS if p in c.build}
    features = [f for f in c.test_features.split(",") if f]
    if (features or c.id_audit) and not c.host_test_lib:
        problems.append(f"{c.name}: test_features / id_audit describe the host test library; set host_test_lib")
    if features or c.id_audit:
        declared = _cargo_features(root, c)
        for feature in dict.fromkeys([*features, *([ID_AUDIT_FEATURE] if c.id_audit else [])]):
            if feature not in declared:
                problems.append(f"{c.name}: cargo feature {feature} is not declared in {c.dir}/Cargo.toml [features]")
            verify = root / feature_verify_script(c, feature)
            if not verify.is_file():
                problems.append(
                    f"{c.name}: {feature_verify_script(c, feature)} does not exist (`host-test-checks` runs it "
                    f"on every host test library: <binary> absent|present for cargo feature {feature})"
                )
            elif not all(word in _read(verify) for word in ("absent", "present")):
                problems.append(f"{c.name}: {feature_verify_script(c, feature)} does not take absent|present")
    for script in host_scripts.values():
        if not script.is_file():
            continue
        text = _read(script)
        if features and f"{c.env_prefix}_FEATURES" not in text:
            problems.append(
                f"{c.name}.test_features: {c.dir}/{script.name} does not read {c.env_prefix}_FEATURES "
                "(the variable every consumer passes the features through)"
            )
        if c.id_audit:
            needle = "[switch]$IdAudit" if script.suffix == ".ps1" else f"{c.env_prefix}_ID_AUDIT_VARIANT"
            if needle not in text:
                problems.append(f"{c.name}.id_audit: {c.dir}/{script.name} does not handle {needle}")
    if c.host_test_lib and c.dart_package:
        pkg = root / c.dart_package / "lib"
        needle = f"{c.env_prefix}_LIB"
        if pkg.is_dir() and not any(needle in _read(f) for f in pkg.rglob("*.dart")):
            problems.append(f"{c.name}: {c.dart_package}/lib never reads {needle} (CI points the tests at the library with it)")
        audit = f"{c.env_prefix}_ID_AUDIT"
        if c.id_audit and pkg.is_dir() and not any(re.search(rf"\b{audit}\b", _read(f)) for f in pkg.rglob("*.dart")):
            problems.append(f"{c.name}.id_audit: {c.dart_package}/lib never reads {audit} (`host-test-env` exports it)")
    if c.dart_package:
        # The library file names are written once, here in the registry (platforms.<p>.artifact): build
        # scripts, CMake, packaging and the CI payload checks all take them from it. A Dart loader cannot
        # read the registry at run time, so it repeats the name as a literal -- and that literal must be
        # the registry's, or a rename on either side ships a package whose loader asks for a file that is
        # not there (hoshidicts_ffi.dll -> fushidicts_ffi.dll was exactly that).
        pkg = root / c.dart_package / "lib"
        if pkg.is_dir():
            code = "\n".join(_dart_code(f) for f in sorted(pkg.rglob("*.dart")))
            # A Rust crate's spec (`NativeLibrarySpec.rust(name: '<crate>', ...)`) derives the cargo cdylib
            # names (`<crate>.dll` / `lib<crate>.dylib` / `lib<crate>.so`) instead of repeating them;
            # fushi/test/build/native_library_spec_registry_guard_test.dart compares the derived names
            # with the registry entry for entry.
            rust_spec = c.language == "rust" and re.search(
                r"NativeLibrarySpec\.rust\(\s*name:\s*'" + re.escape(c.name) + "'", code
            )
            derived = {f"{c.name}.dll", f"lib{c.name}.dylib", f"lib{c.name}.so"} if rust_spec else set()
            for platform in sorted(c.platforms):
                artifact = c.platforms[platform].artifact
                if artifact in derived:
                    continue
                if artifact and f"'{artifact}'" not in code and f'"{artifact}"' not in code:
                    problems.append(
                        f"{c.name}.platforms.{platform}.artifact: {c.dart_package}/lib never names '{artifact}' "
                        "(the Dart loader must open the library under the registry's file name)"
                    )
    if c.language == "rust" and c.dart_package:
        verify = root / c.dir / "verify_abi.sh"
        if not verify.is_file():
            problems.append(f"{c.name}: {c.dir}/verify_abi.sh does not exist (exported-symbol check of a shipped library)")
        else:
            problems.extend(_check_verify_abi_script(c, verify))
        problems.extend(_check_bound_symbols(root, c))
    android = c.build.get("android")
    if android and android.endswith(".sh") and not (root / c.dir / (android[:-3] + ".ps1")).is_file():
        problems.append(f"{c.name}.build.android: {c.dir}/{android[:-3]}.ps1 (the Windows-host twin) does not exist")
    return problems


# ---------------------------------------------------------------------------------------------------
# Hand-written wiring ratchet.
#
# Not everything is derived from the registry yet (CI workflows, the per-crate build / verify scripts,
# the Android gradle file, ...). Until it is, the hand-written part may only shrink: `check` compares a
# scan of the tree with native/crates_wiring_baseline.json and fails on any difference. Growth (a new
# per-crate script, a file that starts naming another library, one more verify_abi.sh call) means
# "derive it from the registry instead"; shrinkage means "tighten the baseline" (`wiring --shrink`).
# ---------------------------------------------------------------------------------------------------

_HASH_COMMENT_SUFFIXES = (".sh", ".ps1", ".py", ".yml", ".yaml", ".cmake", ".toml")
_SLASH_COMMENT_SUFFIXES = (".gradle", ".dart", ".xcconfig", ".pbxproj", ".kts")
_WIRING_SUFFIXES = _HASH_COMMENT_SUFFIXES + _SLASH_COMMENT_SUFFIXES + (".iss",)
_WIRING_ROOTS = (
    ".github/", "tool/", "tools/", "fushi/tool/", "fushi/windows/", "fushi/linux/", "fushi/macos/", "fushi/ios/",
    "fushi/android/", "native/",
)
_WIRING_EXCLUDED = ("tool/native_crates.py", "tool/native_crates_test.py", "native/third_party_licenses/")


def _wiring_files(root: Path) -> List[str]:
    listing = _git(root, "ls-files", "--cached", "--others", "--exclude-standard", "-z").decode("utf-8", "replace")
    files: List[str] = []
    for rel in listing.split("\0"):
        if not rel or not (root / rel).is_file():
            continue
        name = rel.rsplit("/", 1)[-1]
        in_scope = rel.startswith(_WIRING_ROOTS) or re.match(r"packages/[^/]+/(tool|docker)/", rel) is not None
        is_wiring = name.endswith(_WIRING_SUFFIXES) or name == "CMakeLists.txt" or name.startswith("Dockerfile")
        if not in_scope or not is_wiring or rel.startswith(_WIRING_EXCLUDED):
            continue
        if re.search(r"_test\.[a-z0-9]+$", name) or "/test/" in rel or "/tests/" in rel:
            continue
        files.append(rel)
    return sorted(files)


def _mask_comments(rel: str, text: str) -> str:
    name = rel.rsplit("/", 1)[-1]
    if name.endswith(_SLASH_COMMENT_SUFFIXES):
        return re.sub(r"(?m)(^|\s)//.*$", r"\1", text)
    if name.endswith(".iss"):
        return re.sub(r"(?m)^\s*;.*$", "", text)
    if name.endswith(".ps1"):
        text = re.sub(r"(?s)<#.*?#>", "", text)
    return re.sub(r"(?m)(^|\s)#.*$", r"\1", text)


def _crate_tokens(crate: Crate) -> List[str]:
    """Spellings under which hand-written wiring names a library: the crate name, its dashed form
    (action names), its upper-case form (environment variables) and its artifact stems."""
    tokens = {crate.name, crate.name.replace("_", "-"), crate.name.upper(), crate.env_prefix}
    for entry in crate.platforms.values():
        if entry.artifact and " " not in entry.artifact:
            tokens.add(entry.artifact.rsplit(".", 1)[0])
    return sorted(tokens)


def scan_wiring(root: Path, crates: Sequence[Crate]) -> Dict[str, object]:
    patterns = {
        c.name: re.compile(
            r"(?<![A-Za-z0-9_])(?:lib)?(?:"
            + "|".join(re.escape(t) for t in _crate_tokens(c))
            + r")(?![A-Za-z0-9])(?!_[a-z0-9])"
        )
        for c in crates
    }
    names = {c.name for c in crates}
    dashed = {c.name.replace("_", "-") for c in crates}
    per_crate: List[str] = []
    multi: Dict[str, List[str]] = {}
    verify_calls: Dict[str, int] = {}
    for rel in _wiring_files(root):
        parts = rel.split("/")
        own = parts[1] if parts[0] == "native" and len(parts) > 2 and parts[1] in names else None
        base = parts[-1]
        if own and len(parts) == 3 and (base == "verify_abi.sh" or re.match(r"build(_[a-z0-9_]+)?\.(sh|ps1)$", base)):
            per_crate.append(rel)
        elif rel.startswith(".github/actions/") and base == "action.yml" and any(d in parts[2] for d in dashed):
            per_crate.append(rel)
        elif re.match(r"\.github/workflows/native-[a-z0-9-]+-gate\.yml$", rel):
            per_crate.append(rel)
        code = _mask_comments(rel, _read(root / rel))
        mentioned = sorted(n for n, pattern in patterns.items() if n != own and pattern.search(code))
        if len(mentioned) >= 2:
            multi[rel] = mentioned
        # A call whose crate comes from a variable (`native/$crate/verify_abi.sh` inside a loop over the
        # registry) is the derived form the ratchet asks for, not one more hand-copied call site. Only
        # that exact shape: `"$SCRIPT_DIR/verify_abi.sh"` and the like still name one crate's script.
        calls = len(re.findall(r"verify_abi\.sh", re.sub(r"native/\$\{?[A-Za-z_]+\}?/verify_abi\.sh", "", code)))
        if calls and base != "verify_abi.sh":
            verify_calls[rel] = calls
    return {"per_crate_files": sorted(per_crate), "multi_crate_files": multi, "verify_abi_calls": verify_calls}


def _wiring_growth(current: Dict[str, object], baseline: Dict[str, object]) -> List[str]:
    """What the tree has that the baseline does not allow."""
    grown: List[str] = []
    for rel in sorted(set(current["per_crate_files"]) - set(baseline.get("per_crate_files", []))):  # type: ignore[arg-type]
        grown.append(f"{rel}: a new hand-copied per-crate file; drive it from native/crates.json instead of copying one more")
    base_multi: Dict[str, List[str]] = baseline.get("multi_crate_files", {})  # type: ignore[assignment]
    for rel, mentioned in current["multi_crate_files"].items():  # type: ignore[union-attr]
        extra = sorted(set(mentioned) - set(base_multi.get(rel, [])))
        if extra:
            grown.append(
                f"{rel}: hand-written list now names {', '.join(extra)}; read tool/native_crates.py instead of listing libraries"
            )
    base_calls: Dict[str, int] = baseline.get("verify_abi_calls", {})  # type: ignore[assignment]
    for rel, count in current["verify_abi_calls"].items():  # type: ignore[union-attr]
        if count > base_calls.get(rel, 0):
            grown.append(
                f"{rel}: {count} verify_abi.sh call sites (baseline {base_calls.get(rel, 0)}); loop over the registry instead"
            )
    return grown


def check_wiring(root: Path, crates: Sequence[Crate]) -> List[str]:
    path = root / WIRING_BASELINE
    if not path.is_file():
        return [f"{WIRING_BASELINE} does not exist (it is committed; restore it from git)"]
    baseline = json.loads(_read(path))
    current = scan_wiring(root, crates)
    problems = [f"hand-written wiring grew -- {g}" for g in _wiring_growth(current, baseline)]
    if not problems and any(current[k] != baseline.get(k) for k in current):
        problems.append(
            f"hand-written wiring shrank; tighten the ratchet: python tool/native_crates.py wiring --shrink (rewrites {WIRING_BASELINE})"
        )
    return problems


def write_wiring_baseline(root: Path, current: Dict[str, object]) -> None:
    document = {
        "$comment": [
            "Hand-written native wiring that is not derived from native/crates.json yet. ONLY SHRINKS.",
            "per_crate_files: scripts / actions / workflows copied once per crate. multi_crate_files: files that",
            "name two or more registered libraries (a hand-kept list). verify_abi_calls: call sites per file.",
            "`python tool/native_crates.py check` fails on any difference; after removing hand-written wiring run",
            "`python tool/native_crates.py wiring --shrink`. Growth is refused: derive from the registry instead.",
        ],
        **current,
    }
    with open(root / WIRING_BASELINE, "w", encoding="utf-8", newline="\n") as out:
        out.write(json.dumps(document, indent=2) + "\n")


def _print_value(value: object) -> None:
    if isinstance(value, str):
        print(value)
    elif isinstance(value, (list, tuple)):
        for item in value:
            print(item if isinstance(item, str) else json.dumps(item))
    elif value is None:
        pass
    else:
        print(json.dumps(value))


def _raw_crate(root: Path, name: str) -> dict:
    data = json.loads((root / "native" / "crates.json").read_text(encoding="utf-8"))
    for raw in data["crates"]:
        if raw["name"] == name:
            return raw
    raise RegistryError(f"unknown crate {name!r} (native/crates.json)")


def _registry_command(cmd: str, args: List[str]) -> int:
    root = repo_root()
    crates = load(root)
    if cmd == "host-local-libs":
        if len(args) not in (1, 2):
            raise RegistryError("usage: host-local-libs <platform> [<crate>]")
        for c, libs in host_local_libs(crates, args[0]):
            if len(args) == 2 and c.name != args[1]:
                continue
            for lib in libs:
                print(f"{c.name}\t{lib}")
        return 0
    if cmd == "host-stale":
        if len(args) != 1:
            raise RegistryError("usage: host-stale <platform>")
        status, rows = host_stale(root, crates, args[0], dict(os.environ))
        print(f"status\t{status}")
        for state, name, lib in rows:
            print(f"{state}\t{name}\t{lib}")
        return 0
    if cmd == "list":
        opts = {"host_test": False, "android_local": False, "ios_umbrella": False, "server": False}
        platform = bundled = required = language = host_build = host_local = None
        while args:
            a = args.pop(0)
            if a == "--host-test":
                opts["host_test"] = True
            elif a in ("--host-build", "--host-local"):
                host = args.pop(0) if args else None
                if host not in HOST_PLATFORMS:
                    raise RegistryError(f"list {a} needs one of {HOST_PLATFORMS}, got {host!r}")
                if a == "--host-build":
                    host_build = host
                else:
                    host_local = host
            elif a == "--android-local":
                opts["android_local"] = True
            elif a == "--ios-umbrella":
                opts["ios_umbrella"] = True
            elif a == "--server":
                opts["server"] = True
            elif a == "--language":
                language = args.pop(0)
            elif a == "--platform":
                platform = args.pop(0)
            elif a == "--bundled-by":
                bundled = args.pop(0)
            elif a == "--required":
                required = args.pop(0)
            else:
                raise RegistryError(f"list: unknown option {a}")
        for c in select(
            crates,
            platform=platform,
            bundled_by=bundled,
            required=required,
            language=language,
            host_build=host_build,
            host_local=host_local,
            **opts,
        ):
            print(c.name)
        return 0
    if cmd == "artifacts":
        if not args or set(args[1:]) - {"--server"}:
            raise RegistryError("usage: artifacts <platform> [--server]")
        if args[0] not in PLATFORMS:
            raise RegistryError(f"artifacts: unknown platform {args[0]!r}")
        for c in select(crates, platform=args[0], server="--server" in args):
            artifact = c.platforms[args[0]].artifact
            if artifact and " " not in artifact:
                print(f"{c.name}\t{artifact}\t{c.language}")
        return 0
    if cmd == "build-env":
        if not args or set(args[1:]) - {"--release", "--with-id-audit-variant"}:
            raise RegistryError("usage: build-env <crate> [--release] [--with-id-audit-variant]")
        crate = by_name(crates, args[0])
        for key, value in build_env(crate, "--release" in args, "--with-id-audit-variant" in args):
            print(f"{key}={value}")
        return 0
    if cmd == "host-test-checks":
        if not args or set(args[1:]) - {"--server"}:
            raise RegistryError("usage: host-test-checks <platform> [--server]")
        for script, lib, want in host_test_checks(crates, args[0], "--server" in args[1:]):
            print(f"{script}\t{lib}\t{want}")
        return 0
    if cmd in ("host-test-libs", "host-test-env"):
        usage = f"usage: {cmd} <platform> [--server]" + (" --root <dir>" if cmd == "host-test-env" else "")
        if not args:
            raise RegistryError(usage)
        platform, rest = args[0], list(args[1:])
        env_root: Optional[str] = None
        if "--root" in rest:
            at = rest.index("--root")
            if at + 1 >= len(rest):
                raise RegistryError(usage)
            env_root = rest[at + 1]
            del rest[at : at + 2]
        if set(rest) - {"--server"} or (cmd == "host-test-env") != (env_root is not None):
            raise RegistryError(usage)
        if cmd == "host-test-libs":
            for c, plain, loaded in host_test_libs(crates, platform, "--server" in rest):
                print(f"{c.name}\t{c.build[platform]}\t{plain}\t{loaded}")
        else:
            for key, value in host_test_env(crates, platform, "--server" in rest, Path(env_root or "")):
                print(f"{key}={value}")
        return 0
    if cmd == "wiring":
        if set(args) - {"--shrink"}:
            raise RegistryError("usage: wiring [--shrink]")
        current = scan_wiring(root, crates)
        if "--shrink" in args:
            path = root / WIRING_BASELINE
            grown = _wiring_growth(current, json.loads(_read(path))) if path.is_file() else []
            if grown:
                for g in grown:
                    print(f"error: hand-written wiring grew -- {g}", file=sys.stderr)
                return 1
            write_wiring_baseline(root, current)
            return 0
        print(json.dumps(current, indent=2))
        return 0
    if cmd == "get":
        if len(args) != 2:
            raise RegistryError("usage: get <crate> <field[.field...]>")
        value: object = _raw_crate(root, args[0])
        for part in args[1].split("."):
            value = value.get(part) if isinstance(value, dict) else None
        _print_value(value)
        return 0
    if cmd == "paths":
        for p in source_paths(root, crates, by_name(crates, args[0])):
            print(p)
        return 0
    if cmd == "key":
        if not args:
            raise RegistryError("usage: key <crate> [--require-clean] [--features]")
        crate = by_name(crates, args[0])
        flags = set(args[1:])
        unknown = flags - {"--require-clean", "--features"}
        if unknown:
            raise RegistryError(f"key: unknown option(s) {sorted(unknown)}")
        if "--require-clean" in flags and is_dirty(root, source_paths(root, crates, crate)):
            return 3
        print(crate_key(root, crates, crate, "--features" in flags))
        return 0
    if cmd == "tree-key":
        # The crate inputs names.sh passes are the registry's own (`paths`), checked by `check`.
        print(tree_key(root, args, strict=False))
        return 0
    if cmd == "bundle":
        if len(args) != 1:
            raise RegistryError("usage: bundle <platform>")
        for c in select(crates, platform=args[0], bundled_by=HOST_PREBUILT_OWNER):
            entry = c.platforms[args[0]]
            print(f"{c.name}\t{entry.artifact}\t{entry.required}\t{c.build[args[0]]}")
        return 0
    if cmd in ("route-paths", "route-regex"):
        if not args:
            raise RegistryError(f"usage: {cmd} <{'|'.join(ROUTE_TARGETS)}> [<path>...]")
        paths = route_paths(root, crates, args[0], args[1:])
        if cmd == "route-regex":
            print(route_regex(paths))
        else:
            for path in paths:
                print(path)
        return 0
    if cmd == "ios-checks":
        for c in select(crates, ios_umbrella=True):
            if c.abi_symbol:
                print(f"{c.name}\t{c.abi_symbol}")
        return 0
    if cmd == "abi-inputs":
        if len(args) != 1:
            raise RegistryError("usage: abi-inputs <crate>")
        for path in abi_inputs(root, by_name(crates, args[0])):
            print(path)
        return 0
    if cmd in ("abi-expected", "abi-verify"):
        artifact_opt = " --artifact <label>" if cmd == "abi-verify" else ""
        usage = f"usage: {cmd} <crate>{artifact_opt} [--platform <p>]"
        if not args:
            raise RegistryError(usage)
        crate = by_name(crates, args.pop(0))
        without: Sequence[str] = ()
        artifact: Optional[str] = None
        while args:
            a = args.pop(0)
            if a == "--platform" and args:
                platform = args.pop(0)
                if platform not in crate.platforms:
                    raise RegistryError(f"{cmd}: {crate.name} has no platforms.{platform} entry")
                without = crate.platforms[platform].without
            elif a == "--artifact" and args and cmd == "abi-verify":
                artifact = args.pop(0)
            else:
                raise RegistryError(f"{cmd}: unknown option {a!r} (or an option without its value); {usage}")
        expected = abi_expected_set(root, crate, without, cmd)
        if cmd == "abi-expected":
            for name in expected:
                print(name)
            return 0
        if artifact is None:
            raise RegistryError(usage)
        exported = sys.stdin.read().splitlines()
        excluded = sorted(set(abi_excluded(root, crate, without)) & {line.strip() for line in exported})
        if excluded:
            print(
                f"::error title={crate.name} symbols this platform is built without::{artifact} exports: "
                f"{' '.join(excluded)} (native/crates.json `without`; the cargo feature is on)",
                file=sys.stderr,
            )
            return 1
        missing = abi_missing(expected, exported)
        if missing:
            print(
                f"::error title={crate.name} C ABI symbols missing::{artifact} does not export: {' '.join(missing)}",
                file=sys.stderr,
            )
            return 1
        print(len(expected))
        return 0
    if cmd == "check":
        problems = check(root, crates)
        for p in problems:
            print(f"error: {p}", file=sys.stderr)
        return 1 if problems else 0
    raise RegistryError(f"unknown command {cmd!r}")


if __name__ == "__main__":
    _cli()
