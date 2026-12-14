// This probe exercises a retained libmpv handle after its owning Dart isolate
// exits. Like Flutter's hot restart driver, it kills remaining worker isolates
// through the VM service. It does not recreate a Flutter engine or video page.
//
// Mode `quiesce` (feedback H6Vou-6uYX) uses the release NativeCallable backend
// directly, the one macOS/Linux/Android release players use. The owner calls
// the process-exit quiesce entry point and its isolate is then torn down
// without disposing the player, as an engine shutdown during process
// termination does. libmpv must no longer reach the deleted callback.
//
// Mode `port` (BUG-5413, feedback Wgbo462Sfc) installs the port wakeup the app
// uses (fushi_compute's `ffc_port_wakeup`) and then lets the owner die without
// quiescing or disposing, as an Android FlutterEngine.destroy with the process
// left cached does. libmpv's wakeups must post to the closed port harmlessly.
// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:developer';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as generated;
import 'package:fushi_compute/fushi_compute.dart' show fushiComputePortWakeup;
import 'package:media_kit/native_exit.dart';
import 'package:media_kit/native_wakeup.dart';
import 'package:media_kit/src/player/native/core/initializer.dart';
import 'package:media_kit/src/player/native/core/initializer_native_callable.dart';
import 'package:media_kit/src/player/native/core/native_library.dart';
import 'package:media_kit/src/values.dart' show kDebugMode;
import 'package:vm_service/vm_service.dart' as vm;
import 'package:vm_service/vm_service_io.dart';
import 'package:fushi_core/fushi_core.dart' show spawnJobScopedIsolate;

Future<void> _checkpoint(String message) async {
  stdout.writeln(message);
  await stdout.flush();
}

// LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS.
const int _searchBesideLibrary = 0x00000100 | 0x00001000;

/// Load libmpv the way the app's layout resolves it. The app ships libmpv's
/// dependent DLLs beside it and beside fushi.exe; this probe runs under the
/// SDK's dart.exe, whose default search order never visits libmpv's folder,
/// so a dynamically linked libmpv fails with error 126. Loading the absolute
/// path with its own folder on the dependency search path keeps the module
/// resident; the later DynamicLibrary.open calls reuse it.
void _preloadLibrary(String library) {
  if (!Platform.isWindows) return;
  final int Function(Pointer<Utf16>, Pointer<Void>, int) loadLibraryEx =
      DynamicLibrary.open('kernel32.dll').lookupFunction<
        IntPtr Function(Pointer<Utf16>, Pointer<Void>, Uint32),
        int Function(Pointer<Utf16>, Pointer<Void>, int)
      >('LoadLibraryExW');
  final int Function() lastError = DynamicLibrary.open(
    'kernel32.dll',
  ).lookupFunction<Uint32 Function(), int Function()>('GetLastError');
  // LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR only derives the folder from a canonical
  // backslash path; the same file named with '/' still fails with 126.
  final Pointer<Utf16> path = File(
    library,
  ).absolute.path.replaceAll('/', r'\').toNativeUtf16();
  try {
    if (loadLibraryEx(path, nullptr, _searchBesideLibrary) == 0) {
      throw StateError('LoadLibraryExW($library) failed: ${lastError()}');
    }
  } finally {
    calloc.free(path);
  }
}

Future<void> _stopWorkers(vm.VmService service) async {
  final String? mainId = Service.getIsolateId(Isolate.current);
  if (mainId == null) {
    throw StateError('Cannot identify the probe isolate');
  }
  final Map<String, Completer<void>> exits = <String, Completer<void>>{};
  await service.streamListen(vm.EventStreams.kIsolate);
  final StreamSubscription<vm.Event> events = service.onIsolateEvent.listen((
    vm.Event event,
  ) {
    if (event.kind == vm.EventKind.kIsolateExit) {
      final Completer<void>? exited = exits[event.isolate?.id];
      if (exited != null && !exited.isCompleted) {
        exited.complete();
      }
    }
  });
  try {
    final vm.VM machine = await service.getVM();
    for (final vm.IsolateRef isolate in machine.isolates!) {
      final String id = isolate.id!;
      if (id == mainId) {
        continue;
      }
      final Completer<void> exited = Completer<void>();
      exits[id] = exited;
      try {
        await _checkpoint('WORKER KILL $id');
        await service.kill(id);
        // A successful kill request alone is not a termination barrier. Wait
        // until the worker has left FFI and emitted its IsolateExit event.
        await exited.future;
        await _checkpoint('WORKER EXITED $id');
      } on vm.SentinelException {
        // The worker already exited between getVM and kill.
      }
    }
    await _checkpoint('WORKERS EXITED');
  } finally {
    await events.cancel();
    await service.streamCancel(vm.EventStreams.kIsolate);
  }
}

Future<void> _owner(List<Object> arguments) async {
  final SendPort ready = arguments[0] as SendPort;
  final String library = arguments[1] as String;
  final String mode = arguments[2] as String;
  final ReceivePort commands = ReceivePort();
  await _checkpoint('OWNER START / LIBRARY LOAD START');
  NativeLibrary.ensureInitialized(libmpv: library);
  final generated.MPV mpv = generated.MPV(DynamicLibrary.open(library));
  await _checkpoint('LIBRARY LOADED / CREATE START');
  const Map<String, String> options = <String, String>{
    'vo': 'null',
    'ao': 'null',
    'config': 'no',
  };
  Future<void> ignoreEvent(Pointer<generated.mpv_event> event) async {}
  if (mode == 'port') {
    useNativePortWakeup(fushiComputePortWakeup());
    await _checkpoint('PORT WAKEUP INSTALLED');
  }
  final Pointer<generated.mpv_handle> handle =
      mode == 'quiesce' || mode == 'port'
      ? await InitializerNativeCallable(
          mpv,
        ).create(ignoreEvent, options: options)
      : await Initializer(mpv).create(ignoreEvent, options: options);
  await _checkpoint('CREATE RETURNED');
  if (mode == 'quiesce') {
    quiesceNativeCallbacksForProcessExit();
    await _checkpoint('QUIESCE RETURNED');
  }
  ready.send(<Object>[handle.address, commands.sendPort]);
  await commands.first;
  await _checkpoint('DISPOSE START');
  Initializer(mpv).dispose(handle);
  await _checkpoint('DISPOSE RETURNED');
}

Future<void> main(List<String> arguments) async {
  if (arguments.length != 2 ||
      !<String>{'kill', 'dispose', 'quiesce', 'port'}.contains(arguments[1])) {
    throw ArgumentError('Expected <libmpv path> <kill|dispose|quiesce|port>');
  }
  final String mode = arguments[1];
  await _checkpoint('PROBE START $mode debug=$kDebugMode');
  final ServiceProtocolInfo info = await Service.controlWebServer(enable: true);
  final Uri server = info.serverUri!;
  final vm.VmService service = await vmServiceConnectUri(
    server.replace(scheme: 'ws', path: '${server.path}ws').toString(),
  );
  await _checkpoint('VM SERVICE READY');
  _preloadLibrary(arguments[0]);
  await _checkpoint('LIBRARY PRELOADED');
  final ReceivePort ready = ReceivePort();
  final ReceivePort exited = ReceivePort();
  final ReceivePort failed = ReceivePort();
  final Future<dynamic> exitNotification = exited.first;
  final Isolate owner = await spawnJobScopedIsolate<List<Object>>(
    _owner,
    <Object>[ready.sendPort, arguments[0], mode],
    onExit: exited.sendPort,
    onError: failed.sendPort,
  );
  // An owner that throws before reporting its handle must fail this process
  // now, not leave it parked on `ready` until the test's deadline.
  final List<Object> created =
      (await Future.any<Object?>(<Future<Object?>>[
            ready.first,
            failed.first.then<Object?>(
              (dynamic error) => throw StateError('OWNER FAILED $error'),
            ),
          ]))
          as List<Object>;
  failed.close();
  await _checkpoint('OWNER READY / $mode REQUEST START');
  final Pointer<generated.mpv_handle> handle =
      Pointer<generated.mpv_handle>.fromAddress(created[0] as int);
  if (mode != 'dispose') {
    owner.kill(priority: Isolate.immediate);
  } else {
    (created[1] as SendPort).send('dispose');
  }
  await exitNotification;
  await _checkpoint('OWNER EXITED');
  await _stopWorkers(service);
  await service.dispose();

  final generated.MPV mpv = generated.MPV(DynamicLibrary.open(arguments[0]));
  // libmpv coalesces notifications while an earlier wakeup is pending. Reset
  // that state after the owner is gone so this explicitly exercises a fresh
  // wakeup, rather than accidentally passing with an already-signalled queue.
  await _checkpoint('EVENT DRAIN START');
  while (mpv.mpv_wait_event(handle, 0).ref.event_id !=
      generated.mpv_event_id.MPV_EVENT_NONE) {}
  await _checkpoint('EVENTS DRAINED / WAKEUP START');
  mpv.mpv_wakeup(handle);
  await _checkpoint('WAKEUP RETURNED / QUIT START');
  final Pointer<Utf8> quit = 'quit'.toNativeUtf8();
  try {
    final int result = mpv.mpv_command_string(handle, quit.cast());
    if (result < 0) {
      throw StateError('libmpv quit failed: $result');
    }
  } finally {
    calloc.free(quit);
  }
  await _checkpoint('QUIT RETURNED');
  await _checkpoint('PASS $mode');
  // End this disposable process after the assertions; no Flutter renderer
  // exists here, and the OS reclaims the retained native resources.
  exit(0);
}
