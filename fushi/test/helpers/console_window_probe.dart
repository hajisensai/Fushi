// A program run by test/tools/no_console_window_test.dart (with `dart`, not
// a test): it looks at the console of a step process the way a console-less
// caller sees it, and prints one JSON line.
//
//   step-without-console: leaves its own console (FreeConsole), starts
//     `cmd /c ping` as an inherited-stdio step (StepProcesses), attaches to
//     the step's console and reports whether it has a visible window.
//   step-with-console: keeps its console, starts the same step, reports
//     whether the step shares this console (its pid among the console's).
//   attach <pid>: leaves its own console, attaches to <pid>'s and reports
//     whether that one has a visible window.
//
// Windows only.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../../tool/test_flow/step_processes.dart';
import '../../tool/test_flow/step_processes_windows.dart'
    show processHasConsole;

final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');

final int Function() _freeConsole = _kernel32
    .lookupFunction<Int32 Function(), int Function()>('FreeConsole');
final int Function(int) _attachConsole = _kernel32
    .lookupFunction<Int32 Function(Uint32), int Function(int)>('AttachConsole');
final int Function() _getConsoleWindow = _kernel32
    .lookupFunction<IntPtr Function(), int Function()>('GetConsoleWindow');
final int Function(Pointer<Uint32>, int) _getConsoleProcessList = _kernel32
    .lookupFunction<
      Uint32 Function(Pointer<Uint32>, Uint32),
      int Function(Pointer<Uint32>, int)
    >('GetConsoleProcessList');
final int Function(int) _isWindowVisible = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'IsWindowVisible',
    );

/// The pids attached to this process's console.
List<int> _consolePids() {
  final Pointer<Uint32> buffer = calloc<Uint32>(256);
  try {
    final int n = _getConsoleProcessList(buffer, 256);
    return <int>[for (int i = 0; i < n && i < 256; i++) buffer[i]];
  } finally {
    calloc.free(buffer);
  }
}

/// Attaches to [pid]'s console (this process has none) and describes it;
/// leaves it again. A process is attached to its console during its own
/// start-up, after CreateProcessW returned: until then (bounded) attaching
/// fails.
Future<Map<String, Object>> _consoleOf(int pid) async {
  await _untilState(
    () => _attachConsole(pid) != 0,
    what: 'attach to the console of $pid',
  );
  final int window = _getConsoleWindow();
  final bool visible = window != 0 && _isWindowVisible(window) != 0;
  _freeConsole();
  return <String, Object>{
    'attached': true,
    'window': window,
    'visible': visible,
  };
}

/// Waits on real time until [done] holds. The deadline is only a hang guard:
/// running out of it throws (the probe exits non-zero and the test reports
/// [what] with stderr), it never ends the wait as an ordinary outcome.
Future<void> _untilState(bool Function() done, {required String what}) async {
  final Stopwatch since = Stopwatch()..start();
  while (!done()) {
    if (since.elapsed > const Duration(seconds: 20)) {
      throw StateError('$what: not within 20 s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// The step every mode starts: a console program that waits.
Future<Process> _startStep(StepProcesses steps) => steps.start(
  'cmd.exe',
  <String>['/c', 'ping -n 60 127.0.0.1 >nul'],
  mode: ProcessStartMode.inheritStdio,
);

Future<void> main(List<String> args) async {
  final Map<String, Object> out = <String, Object>{};
  switch (args) {
    case ['step-without-console']:
      _freeConsole();
      out['callerHasConsole'] = processHasConsole();
      await inStepProcesses((StepProcesses steps) async {
        final Process p = await _startStep(steps);
        out.addAll(await _consoleOf(p.pid));
      });
    case ['step-with-console']:
      out['callerHasConsole'] = processHasConsole();
      await inStepProcesses((StepProcesses steps) async {
        final Process p = await _startStep(steps);
        // The step joins the console during its own start-up, after
        // CreateProcessW returned: until then it is not listed.
        await _untilState(
          () => _consolePids().contains(p.pid),
          what: 'step ${p.pid} listed on this console',
        );
        out['shared'] = true;
      });
    case ['attach', final String pid]:
      _freeConsole();
      out.addAll(await _consoleOf(int.parse(pid)));
    default:
      stderr.writeln(
        'usage: step-without-console | step-with-console | '
        'attach <pid>',
      );
      exitCode = 64;
      return;
  }
  stdout.writeln(jsonEncode(out));
}
