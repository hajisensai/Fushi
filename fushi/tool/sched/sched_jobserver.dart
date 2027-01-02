// The other end of a jobserver: what a compiling tool (cargo and everything
// it starts) asks before it runs one more compiler.
//
// Each compile the scheduler lets run gets one of its own, filled and drained
// by the scheduler (sched_compile.dart SchedCompilePool). One for the whole
// machine would be simpler, but nothing says who has a token taken from it:
// one that a killed cargo never gave back would be gone for good. With one
// for each, what is out with a compile is known, and comes back whole when
// that compile is over.
//
// POSIX: a named pipe with one byte for each token (`fifo:<path>`), which
// cargo reads since jobserver 0.1.27. Windows: a named semaphore. Both are
// what GNU make 4.4 speaks. An older make takes `fifo:` for an error and ends
// (4.3: `invalid --jobserver-auth string`), also when a build script hands
// cargo's flags on to it (openssl-src, cmake). So the environment names the pipe
// for cargo alone ([SchedJobserver.environment]), and whoever starts the compile
// opens it and passes the two numbers that every make and cargo know
// ([schedHandOnJobserver]; tool/compile_slot.py hand_on).
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

/// The tokens of one compile.
abstract class SchedJobserver {
  /// What its process tree finds it by.
  Map<String, String> get environment;

  /// The tokens nobody has now.
  int count();

  void give(int n);

  /// Takes back up to [n] of those nobody has; how many it got.
  int take(int n);

  void close();
}

typedef SchedJobserverFn = SchedJobserver Function(String id);

/// A real one named after [id], its pipe in [dir].
SchedJobserver schedOpenJobserver(Directory dir, String id) =>
    Platform.isWindows ? _Semaphore(id) : _Fifo(dir, id);

/// cargo reads CARGO_MAKEFLAGS before MAKEFLAGS and hands on what it says to
/// rustc and to build scripts.
Map<String, String> _cargoFlags(String auth) => <String, String>{
  'CARGO_MAKEFLAGS': '-j --jobserver-fds=$auth --jobserver-auth=$auth',
};

const int _kRdOnly = 0;
const int _kWrOnly = 1;
const int _kRdWr = 2;

final RegExp _fifoAuth = RegExp(r'--jobserver-auth=fifo:(\S+)');

/// [environment] for a compile that this process starts itself: its jobserver
/// as two open files, which the child gets from here. They stay open as long as
/// this process runs. Unchanged where there is no pipe (Windows).
///
/// Not for what goes through a program that closes what it does not know before
/// it starts cargo (gradle's JVM): that one opens the pipe by its name.
Map<String, String> schedHandOnJobserver(Map<String, String> environment) {
  final String? path = _fifoAuth
      .firstMatch(environment['CARGO_MAKEFLAGS'] ?? '')
      ?.group(1);
  if (path == null) return environment;
  final Pointer<Utf8> p = path.toNativeUtf8();
  try {
    final int read = _Fifo._open(p, _kRdWr, 0);
    final int write = _Fifo._open(p, _kRdWr, 0);
    if (read < 0 || write < 0) {
      throw FileSystemException('open failed', path);
    }
    return <String, String>{...environment, ..._cargoFlags('$read,$write')};
  } finally {
    malloc.free(p);
  }
}

/// Deletes the pipes in [dir] that a scheduler left behind that was killed.
/// [alive]: whether the one that wrote [SchedCompilePool]'s tag still runs, one
/// that retires included.
void schedClearJobservers(Directory dir, bool Function(String tag) alive) {
  if (Platform.isWindows) return; // A semaphore goes with its last handle.
  for (final Directory d in <Directory>{dir, _pipesIn(dir)}) {
    if (!d.existsSync()) continue;
    for (final FileSystemEntity e in d.listSync(followLinks: false)) {
      final String? tag = RegExp(
        r'^jobs-(\d+x[0-9a-f]+)-.*\.fifo$',
      ).firstMatch(e.path.split('/').last)?.group(1);
      if (tag == null || alive(tag)) continue;
      try {
        e.deleteSync();
      } on FileSystemException {
        // Another scheduler that starts was first.
      }
    }
  }
}

/// The flags are split at spaces: a state directory with one in its path is no
/// place for the pipe.
Directory _pipesIn(Directory dir) =>
    dir.absolute.path.contains(RegExp(r'\s')) ? Directory.systemTemp : dir;

/// Its two ends are files of their own: of one that is open for both, macOS
/// counts (FIONREAD) what waits at the writing end, which is always nothing,
/// and every token looked taken (BUG-7115).
class _Fifo implements SchedJobserver {
  _Fifo(Directory dir, String id) {
    dir.createSync(recursive: true);
    _path = '${_pipesIn(dir).absolute.path}/jobs-$id.fifo';
    final File old = File(_path);
    if (FileSystemEntity.typeSync(_path) != FileSystemEntityType.notFound) {
      old.deleteSync();
    }
    final Pointer<Utf8> p = _path.toNativeUtf8();
    try {
      if (_mkfifo(p, 0x180) != 0) {
        throw FileSystemException('mkfifo failed', _path);
      }
      final (int nonBlock, int cloExec) = Platform.isMacOS
          ? (0x4, 0x1000000)
          : (0x800, 0x80000);
      // The reader first: a writer that does not wait for one needs it there.
      _readEnd = _open(p, _kRdOnly | nonBlock | cloExec, 0);
      _writeEnd = _open(p, _kWrOnly | nonBlock | cloExec, 0);
      if (_readEnd < 0 || _writeEnd < 0) {
        close();
        throw FileSystemException('open failed', _path);
      }
    } finally {
      malloc.free(p);
    }
  }

  static final DynamicLibrary _c = DynamicLibrary.process();
  static final int Function(Pointer<Utf8>, int) _mkfifo = _c
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Uint32),
        int Function(Pointer<Utf8>, int)
      >('mkfifo');
  static final int Function(Pointer<Utf8>, int, int) _open = _c
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>),
        int Function(Pointer<Utf8>, int, int)
      >('open');
  static final int Function(int, int, Pointer<Int32>) _ioctl = _c
      .lookupFunction<
        Int32 Function(Int32, UnsignedLong, VarArgs<(Pointer<Int32>,)>),
        int Function(int, int, Pointer<Int32>)
      >('ioctl');
  static final int Function(int, Pointer<Uint8>, int) _read = _c
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, Size),
        int Function(int, Pointer<Uint8>, int)
      >('read');
  static final int Function(int, Pointer<Uint8>, int) _write = _c
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, Size),
        int Function(int, Pointer<Uint8>, int)
      >('write');
  static final int Function(int) _close = _c
      .lookupFunction<Int32 Function(Int32), int Function(int)>('close');

  late final String _path;
  int _readEnd = -1;
  int _writeEnd = -1;

  @override
  Map<String, String> get environment => _cargoFlags('fifo:$_path');

  @override
  int count() {
    final Pointer<Int32> n = malloc<Int32>();
    try {
      n.value = 0;
      const int fionreadLinux = 0x541B;
      const int fionreadMac = 0x4004667F;
      final int rc = _ioctl(
        _readEnd,
        Platform.isMacOS ? fionreadMac : fionreadLinux,
        n,
      );
      if (rc != 0) throw FileSystemException('ioctl failed', _path);
      return n.value;
    } finally {
      malloc.free(n);
    }
  }

  @override
  void give(int n) {
    if (n <= 0) return;
    final Pointer<Uint8> b = malloc<Uint8>(n);
    try {
      b.asTypedListOutOfLine(n).fillRange(0, n, 0x2b);
      if (_write(_writeEnd, b, n) != n) {
        throw FileSystemException('write failed', _path);
      }
    } finally {
      malloc.free(b);
    }
  }

  @override
  int take(int n) {
    if (n <= 0) return 0;
    final Pointer<Uint8> b = malloc<Uint8>(n);
    try {
      final int got = _read(_readEnd, b, n);
      return got < 0 ? 0 : got; // EAGAIN: none left.
    } finally {
      malloc.free(b);
    }
  }

  @override
  void close() {
    if (_readEnd < 0 && _writeEnd < 0) return;
    if (_readEnd >= 0) _close(_readEnd);
    if (_writeEnd >= 0) _close(_writeEnd);
    _readEnd = _writeEnd = -1;
    try {
      File(_path).deleteSync();
    } on FileSystemException {
      // The next scheduler clears it (schedClearJobservers).
    }
  }
}

class _Semaphore implements SchedJobserver {
  _Semaphore(String id) : _name = 'Global\\fushi-jobs-$id' {
    // Global: a daemon started through WMI need not be in the session of the
    // compile it serves. Creating a semaphore there takes no privilege.
    final Pointer<Utf16> name = _name.toNativeUtf16();
    try {
      _handle = _create(nullptr, 0, 0x7fffffff, name);
    } finally {
      malloc.free(name);
    }
    if (_handle == 0) throw StateError('CreateSemaphore $_name failed');
  }

  static final DynamicLibrary _k = DynamicLibrary.open('kernel32.dll');
  static final int Function(Pointer<Void>, int, int, Pointer<Utf16>) _create =
      _k.lookupFunction<
        IntPtr Function(Pointer<Void>, Int32, Int32, Pointer<Utf16>),
        int Function(Pointer<Void>, int, int, Pointer<Utf16>)
      >('CreateSemaphoreW');
  static final int Function(int, int, Pointer<Int32>) _release = _k
      .lookupFunction<
        Int32 Function(IntPtr, Int32, Pointer<Int32>),
        int Function(int, int, Pointer<Int32>)
      >('ReleaseSemaphore');
  static final int Function(int, int) _wait = _k
      .lookupFunction<Uint32 Function(IntPtr, Uint32), int Function(int, int)>(
        'WaitForSingleObject',
      );
  static final int Function(int) _close = _k
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  static final int Function(int, int, Pointer<Int32>, int, Pointer<Void>)
  _query = DynamicLibrary.open('ntdll.dll')
      .lookupFunction<
        Int32 Function(IntPtr, Int32, Pointer<Int32>, Uint32, Pointer<Void>),
        int Function(int, int, Pointer<Int32>, int, Pointer<Void>)
      >('NtQuerySemaphore');

  final String _name;
  int _handle = 0;

  @override
  Map<String, String> get environment => _cargoFlags(_name);

  @override
  int count() {
    // SEMAPHORE_BASIC_INFORMATION: the count and the most.
    final Pointer<Int32> info = malloc<Int32>(2);
    try {
      final int rc = _query(_handle, 0, info, 8, nullptr);
      if (rc != 0) throw StateError('NtQuerySemaphore $_name: $rc');
      return info[0];
    } finally {
      malloc.free(info);
    }
  }

  @override
  void give(int n) {
    if (n > 0 && _release(_handle, n, nullptr) == 0) {
      throw StateError('ReleaseSemaphore $_name failed');
    }
  }

  @override
  int take(int n) {
    int got = 0;
    while (got < n && _wait(_handle, 0) == 0) {
      got++;
    }
    return got;
  }

  @override
  void close() {
    if (_handle == 0) return;
    _close(_handle);
    _handle = 0;
  }
}
