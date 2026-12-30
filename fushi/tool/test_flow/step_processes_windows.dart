// Windows half of test_flow/step_processes.dart: a step's process is created
// inside its Job Object (PROC_THREAD_ATTRIBUTE_JOB_LIST on CreateProcessW),
// so no instruction of it -- and so no child it starts -- runs outside the
// job. The Dart side gets an ordinary Process: stdin / stdout / stderr as
// streams over overlapped named pipes, the exit code, kill().
//
// Why not Process.start and then AssignProcessToJobObject (what this
// replaced): between the two calls the process already runs, and whatever it
// starts in that window (cmd.exe starting the real command, a launcher
// starting its worker) is born outside the job. When the step's process then
// exits normally, the job never held those children and closing it does not
// end them. CreateProcessW with the job in its attribute list is the one
// form without such a window; Dart's own Process.start cannot pass it.
// (Making this tool's process join the step's job first so children inherit
// it does not work for steps: a process cannot leave a job, so the tool
// would sit in every step's kill-on-close job and die with the first one.)
//
// I/O without native code of our own: the parent ends of the pipes are
// overlapped; each read / write is NtReadFile / NtWriteFile (their NTSTATUS
// is the return value: no GetLastError between FFI calls), and its completion
// reaches this isolate through the process's thread pool completion port
// (BindIoCompletionCallback) and a NativeCallable.listener; the exit code
// through RegisterWaitForSingleObject on the process -- the shape of Dart's
// own process I/O. The child ends are plain inheritable handles, and
// PROC_THREAD_ATTRIBUTE_HANDLE_LIST limits what the child inherits to exactly
// them.
//
// Why a completion port and not an event per pipe (until 2026-12-23): Windows
// cancels what a thread left pending when that thread exits, unless the
// request goes to a completion port and has no event. A Dart isolate runs on
// threads of the VM's pool, which end after a few idle seconds: a child that
// was silent for minutes (a Rust release link) lost the read waiting for it,
// the stream looked finished, our end was closed, and the child failed on its
// next write -- tool/native_libs.ps1 exited 1 with nothing said, and worked
// when run again because the build itself was done.
//
// Command line, environment and flags follow Dart's Process.start on Windows
// (sdk runtime/bin/process_win.cc, lib/_internal/vm/bin/process_patch.dart):
// the same argument quoting, `cmd.exe /c` for runInShell, CREATE_NO_WINDOW
// for a process with its own stdio, the exit code as a signed 32-bit value.
// One difference: an inherited-stdio process also gets CREATE_NO_WINDOW when
// this process has no console to share ([processHasConsole]). Windows gives a
// console program started without a console to attach to a console of its
// own, with a visible window -- a Windows Terminal tab that takes the focus
// when that is the default terminal -- so a console-less caller (a daemon,
// a GUI) would pop one window per step. With a console (an interactive
// shell, an agent's windowless one) the step shares it, output included.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

/// A test's stand-in for this thread being descheduled right after
/// CreateProcessW returned (step_processes_test.dart): called with the new
/// process's pid before anything else is done with it. Null outside tests.
void Function(int pid)? debugAfterStepProcessCreated;

/// A test's stand-in for RegisterWaitForSingleObject refusing: asked before
/// each registration (the process's exit, a pipe's completions), true
/// fails it. Null outside tests.
bool Function()? debugFailStepWait;

/// The handles (pipe ends, the process) and I/O blocks this file
/// holds right now: every path, failures included, gives back what it
/// took (step_processes_test.dart counts them around failed starts).
int get debugStepResourcesHeld => _held;
int _held = 0;

/// Counts [handle] as held; returns it.
int _hold(int handle) {
  _held++;
  return handle;
}

/// Closes [handle], counted by [_hold].
void _release(int handle) {
  _held--;
  _closeHandle(handle);
}

/// The CreateProcessW flags of a step: [ownStdio] (piped) or not
/// (inherited), and whether this process [hasConsole] for an inherited one to
/// share. Without one, CREATE_NO_WINDOW: the step gets a console with no
/// window (which what it starts in turn shares) instead of a visible one.
int stepCreationFlags({required bool ownStdio, required bool hasConsole}) =>
    _kExtendedStartupInfoPresent |
    _kCreateUnicodeEnvironment |
    (ownStdio || !hasConsole ? _kCreateNoWindow : 0);

/// True off Windows, and on Windows when this process is attached to a
/// console (visible or not) that a child with inherited stdio would share.
/// `GetConsoleWindow` cannot tell "no console" from "a console without a
/// window" (CREATE_NO_WINDOW, what agent shells use; it is null for both),
/// `GetConsoleProcessList` can: it returns 0 only without a console.
bool processHasConsole() {
  if (!Platform.isWindows) return true;
  final Pointer<Uint32> buffer = calloc<Uint32>(16);
  try {
    // The count comes back even when it exceeds the buffer.
    return _getConsoleProcessList(buffer, 16) > 0;
  } finally {
    calloc.free(buffer);
  }
}

/// Starts [executable] with [arguments] inside the Job Object [job] (a
/// handle with JOB_OBJECT_ASSIGN_PROCESS) from its creation on. [mode]:
/// [ProcessStartMode.normal] or [ProcessStartMode.inheritStdio]. Throws
/// [ProcessException] when Windows refuses to create it.
Process startProcessInJob(
  int job,
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
  bool runInShell = false,
  ProcessStartMode mode = ProcessStartMode.normal,
}) {
  if (job == 0) throw StateError('no job to start the process in');
  if (mode != ProcessStartMode.normal &&
      mode != ProcessStartMode.inheritStdio) {
    throw ArgumentError.value(mode, 'mode', 'a step process is attached');
  }
  final bool ownStdio = mode == ProcessStartMode.normal;
  // Looked up before any call whose error it reads: the lookup itself (a
  // lazy top-level) would overwrite the thread's last error.
  final int Function() lastError = _getLastError;
  final String commandLine = windowsCommandLine(
    executable,
    arguments,
    runInShell: runInShell,
  );
  // Percent expansion is active inside quotes too. The one substitution
  // made by cmd does not rescan its value.
  final bool percent =
      runInShell &&
      _batchFile.hasMatch(executable) &&
      commandLine.contains('%$_batchPercent%');
  final String? envBlock = _environmentBlock(
    percent
        ? <String, String>{...?environment, _batchPercent: '%'}
        : environment,
    includeParentEnvironment,
  );

  // Parent ends (ours, overlapped) and child ends (inheritable).
  final List<int> toClose = <int>[];
  final List<_Pipe> ours = <_Pipe>[];
  final List<int> childStd = <int>[];
  final Arena arena = Arena();
  try {
    if (ownStdio) {
      for (final bool childReads in <bool>[true, false, false]) {
        final (int, int) p = _pipe(childReads: childReads);
        ours.add(_Pipe(p.$1));
        childStd.add(p.$2);
        toClose.add(p.$2);
      }
    } else {
      for (final int which in <int>[_kStdInput, _kStdOutput, _kStdError]) {
        final int h = _inheritableCopy(_getStdHandle(which));
        childStd.add(h);
        if (h != 0) toClose.add(h);
      }
    }
    final List<int> inherit = <int>{
      for (final int h in childStd)
        if (h != 0) h,
    }.toList();
    final Pointer<IntPtr> handleList = arena<IntPtr>(
      inherit.isEmpty ? 1 : inherit.length,
    );
    for (int k = 0; k < inherit.length; k++) {
      handleList[k] = inherit[k];
    }
    final Pointer<IntPtr> jobList = arena<IntPtr>()..value = job;
    final int attributes = inherit.isEmpty ? 1 : 2;
    final Pointer<IntPtr> size = arena<IntPtr>();
    _initAttributes(nullptr, attributes, 0, size);
    final Pointer<Void> list = arena<Uint8>(size.value).cast();
    if (_initAttributes(list, attributes, 0, size) == 0) {
      throw _startFailure(executable, arguments, 'attribute list', lastError());
    }
    try {
      if (inherit.isNotEmpty &&
          _updateAttribute(
                list,
                0,
                _kAttributeHandleList,
                handleList.cast(),
                sizeOf<IntPtr>() * inherit.length,
                nullptr,
                nullptr,
              ) ==
              0) {
        throw _startFailure(executable, arguments, 'handle list', lastError());
      }
      if (_updateAttribute(
            list,
            0,
            _kAttributeJobList,
            jobList.cast(),
            sizeOf<IntPtr>(),
            nullptr,
            nullptr,
          ) ==
          0) {
        throw _startFailure(executable, arguments, 'job list', lastError());
      }
      final Pointer<_StartupInfoEx> si = arena<_StartupInfoEx>();
      si.ref
        ..cb = sizeOf<_StartupInfoEx>()
        ..dwFlags = _kStartfUseStdHandles
        ..hStdInput = childStd[0]
        ..hStdOutput = childStd[1]
        ..hStdError = childStd[2]
        ..lpAttributeList = list;
      final Pointer<_ProcessInformation> pi = arena<_ProcessInformation>();
      final int flags = stepCreationFlags(
        ownStdio: ownStdio,
        hasConsole: ownStdio || processHasConsole(),
      );
      final int ok = _createProcess(
        nullptr,
        commandLine.toNativeUtf16(allocator: arena),
        nullptr,
        nullptr,
        inherit.isEmpty ? 0 : 1,
        flags,
        envBlock == null
            ? nullptr
            : envBlock.toNativeUtf16(allocator: arena).cast(),
        workingDirectory == null
            ? nullptr
            : workingDirectory.toNativeUtf16(allocator: arena),
        si,
        pi,
      );
      if (ok == 0) {
        throw _startFailure(executable, arguments, null, lastError());
      }
      _closeHandle(pi.ref.hThread);
      final int process = _hold(pi.ref.hProcess);
      debugAfterStepProcessCreated?.call(pi.ref.dwProcessId);
      try {
        return _JobProcess(
          pi.ref.dwProcessId,
          process,
          ownStdio ? ours[0] : null,
          ownStdio ? ours[1] : null,
          ownStdio ? ours[2] : null,
        );
      } on StateError catch (e) {
        // Its exit could not be watched: a process nobody can wait for does
        // not run (its pipes go below).
        _terminateProcess(process, 0xFFFFFFFF);
        _release(process);
        throw ProcessException(executable, arguments, e.message);
      }
    } finally {
      _deleteAttributes(list);
    }
  } on Object {
    for (final _Pipe p in ours) {
      p.discard();
    }
    rethrow;
  } finally {
    // The child has its copies (or was never created).
    for (final int h in toClose) {
      _release(h);
    }
    arena.releaseAll();
  }
}

final RegExp _batchFile = RegExp(r'\.(?:bat|cmd)$', caseSensitive: false);
const String _batchPercent = '_FUSHI_STEP_LITERAL_PERCENT';

/// The command line Dart's Process.start builds on Windows for [executable]
/// and [arguments] ([runInShell]: through `cmd.exe /c`).
String windowsCommandLine(
  String executable,
  List<String> arguments, {
  required bool runInShell,
}) {
  // A real batch launcher has two parsers: cmd, then (typically via %*)
  // the launched program's CRT. Keep /c's outer quotes separate from argv.
  // Shell builtins and raw cmd programs keep their existing invocation.
  if (runInShell && _batchFile.hasMatch(executable)) {
    final List<String> words = <String>[executable, ...arguments];
    if (words.any((String w) => w.contains(RegExp(r'[\r\n]')))) {
      throw ProcessException(
        executable,
        const <String>[],
        'Windows batch files cannot safely receive multiline arguments',
      );
    }
    final String line = words
        .map((String w) => _windowsArgumentEscape(w, batch: true))
        .join(' ')
        .replaceAll('%', '%$_batchPercent%');
    return 'cmd.exe /d /v:off /s /c "$line"';
  }
  String path = executable;
  List<String> args = arguments;
  if (runInShell) {
    args = <String>['/c', executable, ...arguments];
    path = 'cmd.exe';
  }
  if (path.contains(' ') && !path.contains('"')) path = '"$path"';
  return <String>[path, ...args.map(_windowsArgumentEscape)].join(' ');
}

/// Dart's `_windowsArgumentEscape`: what the C runtime parses back as
/// [argument].
String _windowsArgumentEscape(String argument, {bool batch = false}) {
  if (argument.isEmpty) return '""';
  if (!argument.contains('\t') &&
      !argument.contains(' ') &&
      !argument.contains('"') &&
      !(batch && argument.contains(RegExp(r'[&|<>^()!%]')))) {
    return argument;
  }
  const int backslash = 0x5c;
  final StringBuffer sb = StringBuffer();
  int next = 0;
  for (
    int quote = argument.indexOf('"');
    quote != -1;
    quote = argument.indexOf('"', next)
  ) {
    int n = 0;
    for (
      int k = quote - 1;
      k >= 0 && argument.codeUnitAt(k) == backslash;
      k--
    ) {
      n++;
    }
    sb.write(argument.substring(next, quote - n));
    for (int k = 0; k < n; k++) {
      sb.write(r'\\');
    }
    // Finish the quoted section before an embedded literal quote. The
    // caret survives the first parse so %* cannot unquote the next pipe.
    sb.write(batch ? r'"\^^^""' : r'\"');
    next = quote + 1;
  }
  sb.write(argument.substring(next));
  final StringBuffer out = StringBuffer('"')..write(sb);
  for (
    int k = argument.length - 1;
    k >= 0 && argument.codeUnitAt(k) == backslash;
    k--
  ) {
    out.write(r'\');
  }
  out.write('"');
  return out.toString();
}

/// The environment block for CreateProcessW (entries NUL-separated, sorted
/// by name case-insensitively, a final NUL; [String.toNativeUtf16] adds the
/// block's last one), or null to inherit this process's environment as is.
String? _environmentBlock(
  Map<String, String>? environment,
  bool includeParentEnvironment,
) {
  if (environment == null && includeParentEnvironment) return null;
  final Map<String, MapEntry<String, String>> byName =
      <String, MapEntry<String, String>>{
        if (includeParentEnvironment)
          for (final MapEntry<String, String> e in Platform.environment.entries)
            e.key.toUpperCase(): e,
        for (final MapEntry<String, String> e
            in (environment ?? const <String, String>{}).entries)
          e.key.toUpperCase(): e,
      };
  final List<String> names = byName.keys.toList()..sort();
  if (names.isEmpty) return '\u0000';
  final StringBuffer sb = StringBuffer();
  for (final String n in names) {
    final MapEntry<String, String> e = byName[n]!;
    sb
      ..write('${e.key}=${e.value}')
      ..write('\u0000');
  }
  return sb.toString();
}

ProcessException _startFailure(
  String executable,
  List<String> arguments,
  String? what,
  int code,
) {
  final String message = _systemMessage(code);
  return ProcessException(
    executable,
    arguments,
    what == null ? message : 'could not set up the $what: $message',
    code,
  );
}

String _systemMessage(int code) {
  final Pointer<Utf16> buf = calloc<Uint16>(512).cast();
  try {
    final int n = _formatMessage(
      _kFormatMessageFromSystem | _kFormatMessageIgnoreInserts,
      nullptr,
      code,
      0,
      buf,
      512,
      nullptr,
    );
    final String text = n == 0 ? '' : buf.toDartString(length: n).trim();
    return text.isEmpty ? 'Windows error $code' : text;
  } finally {
    calloc.free(buf);
  }
}

int _pipeSerial = 0;

/// A named pipe: (our end, overlapped; the child's end, inheritable).
/// [childReads]: the child reads it (stdin), else writes it.
(int, int) _pipe({required bool childReads}) {
  final int Function() lastError = _getLastError;
  final Arena arena = Arena();
  try {
    final String name =
        r'\\.\pipe\LOCAL\fushi_step_'
        '${pid}_${_pipeSerial++}_${DateTime.now().microsecondsSinceEpoch}';
    final Pointer<Utf16> wide = name.toNativeUtf16(allocator: arena);
    final int ours = _createNamedPipe(
      wide,
      (childReads ? _kPipeAccessOutbound : _kPipeAccessInbound) |
          _kFileFlagOverlapped |
          _kFileFlagFirstPipeInstance,
      _kPipeTypeByte | _kPipeWait | _kPipeRejectRemoteClients,
      1,
      _kPipeBuffer,
      _kPipeBuffer,
      0,
      nullptr,
    );
    if (ours != _kInvalidHandle) _hold(ours);
    if (ours == _kInvalidHandle) {
      throw ProcessException(
        name,
        const <String>[],
        _systemMessage(lastError()),
      );
    }
    final Pointer<_SecurityAttributes> sa = arena<_SecurityAttributes>();
    sa.ref
      ..nLength = sizeOf<_SecurityAttributes>()
      ..bInheritHandle = 1;
    final int theirs = _createFile(
      wide,
      childReads ? _kGenericRead : _kGenericWrite,
      0,
      sa,
      _kOpenExisting,
      0,
      0,
    );
    if (theirs == _kInvalidHandle) {
      final int code = lastError();
      _release(ours);
      throw ProcessException(name, const <String>[], _systemMessage(code));
    }
    return (ours, _hold(theirs));
  } finally {
    arena.releaseAll();
  }
}

/// An inheritable duplicate of [handle] for the child (0 for none): this
/// tool's own std handle need not be inheritable itself.
int _inheritableCopy(int handle) {
  if (handle == 0 || handle == _kInvalidHandle) return 0;
  final Pointer<IntPtr> out = calloc<IntPtr>();
  try {
    final int self = _currentProcess();
    return _duplicateHandle(self, handle, self, out, 0, 1, _kDuplicateSame) == 0
        ? 0
        : _hold(out.value);
  } finally {
    calloc.free(out);
  }
}

// ------------------------------------------------------------- the waits

typedef _WaitNative = Void Function(Pointer<Void> context, Uint8 fired);

/// What each registered wait does when its object is signalled, by the
/// context id it was registered with.
final Map<int, void Function()> _onSignal = <int, void Function()>{};
int _waitIds = 0;

/// Waits and pipe operations still to complete: while there are any, the isolate
/// stays alive (as it does for Dart's own process I/O).
int _awaited = 0;

NativeCallable<_WaitNative>? _callable;

NativeCallable<_WaitNative> get _waitCallback =>
    _callable ??= NativeCallable<_WaitNative>.listener(_dispatch)
      ..keepIsolateAlive = false;

void _dispatch(Pointer<Void> context, int fired) =>
    _onSignal[context.address]?.call();

void _expect(int delta) {
  _awaited += delta;
  final bool alive = _awaited > 0;
  _waitCallback.keepIsolateAlive = alive;
  _ioCallback.keepIsolateAlive = alive;
}

/// Registers [onSignal] for [object], one signal only; returns (the wait
/// handle, the context id).
(int, int) _registerWait(int object, void Function() onSignal) {
  final int Function() lastError = _getLastError;
  final int id = ++_waitIds;
  _onSignal[id] = onSignal;
  final Pointer<IntPtr> wait = calloc<IntPtr>();
  try {
    if ((debugFailStepWait?.call() ?? false) ||
        _registerWaitFor(
              wait,
              object,
              _waitCallback.nativeFunction,
              Pointer<Void>.fromAddress(id),
              _kInfinite,
              _kWtExecuteInWaitThread | _kWtExecuteOnlyOnce,
            ) ==
            0) {
      _onSignal.remove(id);
      throw StateError(
        'RegisterWaitForSingleObject: ${_systemMessage(lastError())}',
      );
    }
    return (wait.value, id);
  } finally {
    calloc.free(wait);
  }
}

void _unregisterWait(int wait, int id) {
  _unregisterWaitEx(wait, 0);
  _onSignal.remove(id);
}

// --------------------------------------------------------------- the pipes

/// What [_Pipe.read] gives at the end of the stream.
const int _kEnd = -1;

typedef _IoNative =
    Void Function(Uint32 error, Uint32 bytes, Pointer<Void> overlapped);

/// What each armed pipe does when its operation completed, by the address of
/// its I/O block.
final Map<int, void Function()> _onIo = <int, void Function()>{};

NativeCallable<_IoNative>? _ioCallable;

NativeCallable<_IoNative> get _ioCallback =>
    _ioCallable ??= NativeCallable<_IoNative>.listener(
      (int error, int bytes, Pointer<Void> overlapped) =>
          _onIo[overlapped.address]?.call(),
    )..keepIsolateAlive = false;

/// Our end of one pipe: one read or write at a time, completed through the
/// thread pool's completion port.
class _Pipe {
  _Pipe(this._handle);

  int _handle;

  /// The I/O block, which is also what names the operation in the completion
  /// (an OVERLAPPED begins with it, and the pool hands back the pointer).
  Pointer<_IoStatusBlock> _iosb = nullptr;
  Completer<int>? _pending;
  bool _writing = false;
  bool _closing = false;

  /// Reads up to [length] bytes into [buffer]: how many came (0 for an
  /// empty write of the child's), [_kEnd] once every writer closed its end
  /// or ours was closed.
  Future<int> read(Pointer<Uint8> buffer, int length) =>
      _issue(write: false, buffer: buffer, length: length);

  /// Writes [length] bytes of [buffer]: how many went. Throws
  /// [FileSystemException] when the reader is gone or ours was closed.
  Future<int> write(Pointer<Uint8> buffer, int length) =>
      _issue(write: true, buffer: buffer, length: length);

  Future<int> _issue({
    required bool write,
    required Pointer<Uint8> buffer,
    required int length,
  }) {
    if (_handle == 0 || _closing) return _failed(write, _kStatusCancelled);
    if (_iosb == nullptr && !_arm()) {
      return Future<int>.error(_pipeError(_kStatusInsufficientResources));
    }
    _iosb.ref
      ..status = _kStatusPending
      ..information = 0;
    final int status =
        (write ? _ntWriteFile : _ntReadFile)(
          _handle,
          0,
          nullptr,
          _iosb.cast(),
          _iosb,
          buffer,
          length,
          nullptr,
          nullptr,
        ) &
        0xFFFFFFFF;
    // An error status: nothing was queued, no completion comes. Anything
    // else (pending, or done at once) completes through the port.
    if (_ntError(status)) return _failed(write, status);
    _writing = write;
    _expect(1);
    return (_pending = Completer<int>()).future;
  }

  /// Makes the I/O block and binds the pipe to the completion port; false,
  /// with nothing left behind, when Windows refuses.
  bool _arm() {
    if ((debugFailStepWait?.call() ?? false) ||
        _bindIoCompletion(_handle, _ioCallback.nativeFunction, 0) == 0) {
      return false;
    }
    // Room for a whole OVERLAPPED, which is what the pool takes it for.
    _iosb = calloc<Uint8>(_kOverlappedSize).cast();
    _held++;
    _onIo[_iosb.address] = _completed;
    return true;
  }

  Future<int> _failed(bool write, int status) =>
      !write && (_endOfStream(status) || (_closing && _cancelled(status)))
      ? Future<int>.value(_kEnd)
      : Future<int>.error(_pipeError(status));

  void _completed() {
    final Completer<int>? c = _pending;
    if (c == null) return;
    final int status = _iosb.ref.status & 0xFFFFFFFF;
    _pending = null;
    _expect(-1);
    if (!_ntError(status)) {
      c.complete(_iosb.ref.information);
    } else {
      c.complete(_failed(_writing, status));
    }
  }

  /// Stops the operation in flight and closes once it completed; closes
  /// at once when none is.
  void close() {
    if (_handle == 0 || _closing) return;
    _closing = true;
    final Completer<int>? c = _pending;
    if (c == null) {
      _closeNow();
      return;
    }
    _cancelIoEx(_handle, nullptr);
    unawaited(
      c.future
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(_closeNow),
    );
  }

  /// Closes our end of a pipe the child never got (its creation failed).
  void discard() => _closeNow();

  void _closeNow() {
    if (_handle == 0) return;
    if (_iosb != nullptr) {
      _onIo.remove(_iosb.address);
      calloc.free(_iosb);
      _held--;
      _iosb = nullptr;
    }
    _release(_handle);
    _handle = 0;
  }
}

bool _ntError(int status) => status >= 0xC0000000;

/// A read status that means the stream ended: every writer closed its end.
bool _endOfStream(int status) =>
    status == _kStatusPipeBroken ||
    status == _kStatusEof ||
    status == _kStatusPipeClosing ||
    status == _kStatusPipeDisconnected;

/// The end of the stream only when closing our end is what cancelled it.
/// Otherwise output of the child's is missing, and that is an error.
bool _cancelled(int status) => status == _kStatusCancelled;

FileSystemException _pipeError(int status) => FileSystemException(
  'pipe I/O failed',
  null,
  OSError('NTSTATUS 0x${status.toRadixString(16)}', status.toSigned(32)),
);

/// The stream of what the child writes to [pipe]: read while listened and
/// not paused; cancelling closes our end (the child's next write fails).
Stream<List<int>> _readStream(_Pipe pipe) {
  late final StreamController<List<int>> c;
  Pointer<Uint8> buffer = nullptr;
  bool paused = false;
  bool done = false;
  bool reading = false;

  void finish() {
    pipe.close();
    if (buffer != nullptr) {
      calloc.free(buffer);
      buffer = nullptr;
    }
    unawaited(c.close());
  }

  Future<void> pump() async {
    if (reading || done) return;
    reading = true;
    if (buffer == nullptr) buffer = calloc<Uint8>(_kChunk);
    try {
      while (!paused && !done) {
        final int n = await pipe.read(buffer, _kChunk);
        if (n == _kEnd) {
          done = true;
        } else if (n > 0 && !done) {
          c.add(Uint8List.fromList(buffer.asTypedListOutOfLine(n)));
        }
      }
    } on FileSystemException catch (e) {
      done = true;
      c.addError(e);
    }
    reading = false;
    if (done) finish();
  }

  c = StreamController<List<int>>(
    onListen: () => unawaited(pump()),
    onPause: () => paused = true,
    onResume: () {
      paused = false;
      unawaited(pump());
    },
    onCancel: () {
      done = true;
      if (reading) {
        // The read in flight ends as cancelled; pump() finishes then.
        pipe.close();
      } else {
        finish();
      }
    },
  );
  return c.stream;
}

/// The child's stdin: each chunk written in full before the next; closing
/// closes our end (the child reads the end of its input).
class _PipeSink implements StreamConsumer<List<int>> {
  _PipeSink(this.pipe);

  final _Pipe pipe;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final List<int> chunk in stream) {
      if (chunk.isEmpty) continue;
      final Pointer<Uint8> buf = calloc<Uint8>(chunk.length);
      try {
        buf.asTypedListOutOfLine(chunk.length).setAll(0, chunk);
        int sent = 0;
        while (sent < chunk.length) {
          sent += await pipe.write(buf + sent, chunk.length - sent);
        }
      } finally {
        calloc.free(buf);
      }
    }
  }

  @override
  Future<void> close() async => pipe.close();
}

// ------------------------------------------------------------- the process

final class _JobProcess implements Process {
  _JobProcess(
    this.pid,
    this._process,
    this._stdinPipe,
    _Pipe? stdoutPipe,
    _Pipe? stderrPipe,
  ) : _stdout = stdoutPipe == null ? null : _readStream(stdoutPipe),
      _stderr = stderrPipe == null ? null : _readStream(stderrPipe),
      _stdin = _stdinPipe == null ? null : IOSink(_PipeSink(_stdinPipe)) {
    final (int, int) w = _registerWait(_process, _exited);
    _wait = w.$1;
    _waitId = w.$2;
    _expect(1);
  }

  @override
  final int pid;

  int _process;
  late final int _wait;
  late final int _waitId;
  final _Pipe? _stdinPipe;
  final Stream<List<int>>? _stdout;
  final Stream<List<int>>? _stderr;
  final IOSink? _stdin;
  final Completer<int> _exit = Completer<int>();

  void _exited() {
    if (_exit.isCompleted) return;
    _expect(-1);
    _unregisterWait(_wait, _waitId);
    final Pointer<Uint32> code = calloc<Uint32>();
    final int got = _getExitCodeProcess(_process, code) == 0
        ? -1
        : code.value.toSigned(32);
    calloc.free(code);
    _release(_process);
    _process = 0;
    // As Dart does: the input of a process that is gone goes nowhere.
    _stdinPipe?.close();
    _exit.complete(got);
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<List<int>> get stdout =>
      _stdout ?? (throw StateError('stdio is not connected'));

  @override
  Stream<List<int>> get stderr =>
      _stderr ?? (throw StateError('stdio is not connected'));

  @override
  IOSink get stdin => _stdin ?? (throw StateError('stdio is not connected'));

  /// TerminateProcess with exit code -1, as Dart's kill on Windows ([signal]
  /// is ignored there too); false once it exited.
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_process == 0) return false;
    return _terminateProcess(_process, 0xFFFFFFFF) != 0;
  }
}

// ------------------------------------------------------------- Win32 / NT

final class _StartupInfoEx extends Struct {
  @Uint32()
  external int cb;
  external Pointer<Utf16> lpReserved;
  external Pointer<Utf16> lpDesktop;
  external Pointer<Utf16> lpTitle;
  @Uint32()
  external int dwX;
  @Uint32()
  external int dwY;
  @Uint32()
  external int dwXSize;
  @Uint32()
  external int dwYSize;
  @Uint32()
  external int dwXCountChars;
  @Uint32()
  external int dwYCountChars;
  @Uint32()
  external int dwFillAttribute;
  @Uint32()
  external int dwFlags;
  @Uint16()
  external int wShowWindow;
  @Uint16()
  external int cbReserved2;
  external Pointer<Uint8> lpReserved2;
  @IntPtr()
  external int hStdInput;
  @IntPtr()
  external int hStdOutput;
  @IntPtr()
  external int hStdError;
  external Pointer<Void> lpAttributeList;
}

final class _ProcessInformation extends Struct {
  @IntPtr()
  external int hProcess;
  @IntPtr()
  external int hThread;
  @Uint32()
  external int dwProcessId;
  @Uint32()
  external int dwThreadId;
}

final class _SecurityAttributes extends Struct {
  @Uint32()
  external int nLength;
  external Pointer<Void> lpSecurityDescriptor;
  @Int32()
  external int bInheritHandle;
}

/// IO_STATUS_BLOCK: the NTSTATUS (in a pointer-sized union) and the bytes
/// transferred.
final class _IoStatusBlock extends Struct {
  @IntPtr()
  external int status;
  @IntPtr()
  external int information;
}

const int _kInvalidHandle = -1;
const int _kInfinite = 0xFFFFFFFF;
const int _kChunk = 65536;
const int _kPipeBuffer = 65536;

const int _kStdInput = 0xFFFFFFF6; // (DWORD)-10
const int _kStdOutput = 0xFFFFFFF5; // (DWORD)-11
const int _kStdError = 0xFFFFFFF4; // (DWORD)-12

const int _kPipeAccessInbound = 0x1;
const int _kPipeAccessOutbound = 0x2;
const int _kFileFlagOverlapped = 0x40000000;
const int _kFileFlagFirstPipeInstance = 0x00080000;
const int _kPipeTypeByte = 0x0;
const int _kPipeWait = 0x0;
const int _kPipeRejectRemoteClients = 0x8;
const int _kGenericRead = 0x80000000;
const int _kGenericWrite = 0x40000000;
const int _kOpenExisting = 3;
const int _kDuplicateSame = 0x2;

const int _kStartfUseStdHandles = 0x100;
const int _kExtendedStartupInfoPresent = 0x80000;
const int _kCreateUnicodeEnvironment = 0x400;
const int _kCreateNoWindow = 0x08000000;
const int _kAttributeHandleList = 0x20002;
const int _kAttributeJobList = 0x2000D;

const int _kWtExecuteInWaitThread = 0x4;
const int _kWtExecuteOnlyOnce = 0x8;

const int _kFormatMessageFromSystem = 0x1000;
const int _kFormatMessageIgnoreInserts = 0x200;

/// sizeof(OVERLAPPED), 64-bit.
const int _kOverlappedSize = 32;

const int _kStatusPending = 0x103;
const int _kStatusEof = 0xC0000011;
const int _kStatusCancelled = 0xC0000120;
const int _kStatusPipeBroken = 0xC000014B;
const int _kStatusPipeClosing = 0xC00000B1;
const int _kStatusInsufficientResources = 0xC000009A;
const int _kStatusPipeDisconnected = 0xC00000B0;

final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
final DynamicLibrary _ntdll = DynamicLibrary.open('ntdll.dll');

final int Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  int,
  Pointer<Void>,
  Pointer<Utf16>,
  Pointer<_StartupInfoEx>,
  Pointer<_ProcessInformation>,
)
_createProcess = _kernel32
    .lookupFunction<
      Int32 Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Void>,
        Int32,
        Uint32,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<_StartupInfoEx>,
        Pointer<_ProcessInformation>,
      ),
      int Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Void>,
        int,
        int,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<_StartupInfoEx>,
        Pointer<_ProcessInformation>,
      )
    >('CreateProcessW');

final int Function(Pointer<Void>, int, int, Pointer<IntPtr>) _initAttributes =
    _kernel32.lookupFunction<
      Int32 Function(Pointer<Void>, Uint32, Uint32, Pointer<IntPtr>),
      int Function(Pointer<Void>, int, int, Pointer<IntPtr>)
    >('InitializeProcThreadAttributeList');

final int Function(
  Pointer<Void>,
  int,
  int,
  Pointer<Void>,
  int,
  Pointer<Void>,
  Pointer<IntPtr>,
)
_updateAttribute = _kernel32
    .lookupFunction<
      Int32 Function(
        Pointer<Void>,
        Uint32,
        IntPtr,
        Pointer<Void>,
        IntPtr,
        Pointer<Void>,
        Pointer<IntPtr>,
      ),
      int Function(
        Pointer<Void>,
        int,
        int,
        Pointer<Void>,
        int,
        Pointer<Void>,
        Pointer<IntPtr>,
      )
    >('UpdateProcThreadAttribute');

final void Function(Pointer<Void>) _deleteAttributes = _kernel32
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
      'DeleteProcThreadAttributeList',
    );

final int Function(Pointer<Utf16>, int, int, int, int, int, int, Pointer<Void>)
_createNamedPipe = _kernel32
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Pointer<Void>,
      ),
      int Function(Pointer<Utf16>, int, int, int, int, int, int, Pointer<Void>)
    >('CreateNamedPipeW');

final int Function(
  Pointer<Utf16>,
  int,
  int,
  Pointer<_SecurityAttributes>,
  int,
  int,
  int,
)
_createFile = _kernel32
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        Pointer<_SecurityAttributes>,
        Uint32,
        Uint32,
        IntPtr,
      ),
      int Function(
        Pointer<Utf16>,
        int,
        int,
        Pointer<_SecurityAttributes>,
        int,
        int,
        int,
      )
    >('CreateFileW');

final int Function(int, Pointer<NativeFunction<_IoNative>>, int)
_bindIoCompletion = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<NativeFunction<_IoNative>>, Uint32),
      int Function(int, Pointer<NativeFunction<_IoNative>>, int)
    >('BindIoCompletionCallback');

typedef _NtIoNative =
    Int32 Function(
      IntPtr file,
      IntPtr event,
      Pointer<Void> apcRoutine,
      Pointer<Void> apcContext,
      Pointer<_IoStatusBlock> ioStatus,
      Pointer<Uint8> buffer,
      Uint32 length,
      Pointer<Int64> byteOffset,
      Pointer<Uint32> key,
    );
typedef _NtIo =
    int Function(
      int file,
      int event,
      Pointer<Void> apcRoutine,
      Pointer<Void> apcContext,
      Pointer<_IoStatusBlock> ioStatus,
      Pointer<Uint8> buffer,
      int length,
      Pointer<Int64> byteOffset,
      Pointer<Uint32> key,
    );

final _NtIo _ntReadFile = _ntdll.lookupFunction<_NtIoNative, _NtIo>(
  'NtReadFile',
);
final _NtIo _ntWriteFile = _ntdll.lookupFunction<_NtIoNative, _NtIo>(
  'NtWriteFile',
);

final int Function(int, Pointer<Void>) _cancelIoEx = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Void>),
      int Function(int, Pointer<Void>)
    >('CancelIoEx');

final int Function(int) _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

final int Function() _getLastError = _kernel32
    .lookupFunction<Uint32 Function(), int Function()>('GetLastError');

final int Function(Pointer<Uint32>, int) _getConsoleProcessList = _kernel32
    .lookupFunction<
      Uint32 Function(Pointer<Uint32>, Uint32),
      int Function(Pointer<Uint32>, int)
    >('GetConsoleProcessList');

final int Function(int) _getStdHandle = _kernel32
    .lookupFunction<IntPtr Function(Uint32), int Function(int)>('GetStdHandle');

final int Function() _currentProcess = _kernel32
    .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');

final int Function(int, int, int, Pointer<IntPtr>, int, int, int)
_duplicateHandle = _kernel32
    .lookupFunction<
      Int32 Function(
        IntPtr,
        IntPtr,
        IntPtr,
        Pointer<IntPtr>,
        Uint32,
        Int32,
        Uint32,
      ),
      int Function(int, int, int, Pointer<IntPtr>, int, int, int)
    >('DuplicateHandle');

final int Function(
  Pointer<IntPtr>,
  int,
  Pointer<NativeFunction<_WaitNative>>,
  Pointer<Void>,
  int,
  int,
)
_registerWaitFor = _kernel32
    .lookupFunction<
      Int32 Function(
        Pointer<IntPtr>,
        IntPtr,
        Pointer<NativeFunction<_WaitNative>>,
        Pointer<Void>,
        Uint32,
        Uint32,
      ),
      int Function(
        Pointer<IntPtr>,
        int,
        Pointer<NativeFunction<_WaitNative>>,
        Pointer<Void>,
        int,
        int,
      )
    >('RegisterWaitForSingleObject');

final int Function(int, int) _unregisterWaitEx = _kernel32
    .lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>(
      'UnregisterWaitEx',
    );

final int Function(int, Pointer<Uint32>) _getExitCodeProcess = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetExitCodeProcess');

final int Function(int, int) _terminateProcess = _kernel32
    .lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
      'TerminateProcess',
    );

final int Function(
  int,
  Pointer<Void>,
  int,
  int,
  Pointer<Utf16>,
  int,
  Pointer<Void>,
)
_formatMessage = _kernel32
    .lookupFunction<
      Uint32 Function(
        Uint32,
        Pointer<Void>,
        Uint32,
        Uint32,
        Pointer<Utf16>,
        Uint32,
        Pointer<Void>,
      ),
      int Function(
        int,
        Pointer<Void>,
        int,
        int,
        Pointer<Utf16>,
        int,
        Pointer<Void>,
      )
    >('FormatMessageW');
