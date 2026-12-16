import 'dart:io';

import 'package:fushi_engine/platform/desktop/windows_process_query.dart'
    show WindowsProcessEntry, enumerateWindowsProcesses;

import 'real_until.dart';

/// A local sleeper, independent of ICMP availability. The duration is only
/// a backstop in case the test process dies before it can close its job.
const List<String> windowsSleeperArgs = <String>[
  '-NoProfile',
  '-NonInteractive',
  '-Command',
  'Start-Sleep -Seconds 300',
];

/// A PowerShell parent starts a separate console process without sharing
/// its stdout. The caller decides whether the parent exits or waits.
const String startWindowsSleeper =
    r"$child = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') "
    r"-ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep','-Seconds','300' "
    r'-PassThru -WindowStyle Hidden -ErrorAction Stop; ';

/// Check our own PID too. Failure to enumerate is not evidence of cleanup.
bool windowsStepChildAlive(int child) {
  final List<WindowsProcessEntry> snapshot = enumerateWindowsProcesses();
  if (!snapshot.any((WindowsProcessEntry e) => e.pid == pid)) {
    throw StateError('Cannot verify step processes: current PID absent');
  }
  return snapshot.any((WindowsProcessEntry e) => e.pid == child);
}

/// cmd.exe does not return a PID for start /b. Have each child identify
/// itself in the test's own directory instead of reconstructing parentage
/// after cmd.exe exits via a WMI query.
List<String> reportingWindowsChild(String key) => <String>[
  'powershell.exe',
  '-NoProfile',
  '-NonInteractive',
  '-Command',
  '[IO.File]::WriteAllText(\$env:$key, [string]\$PID); Start-Sleep -Seconds 300',
];

Future<int> reportedWindowsPid(File file) async {
  int? child;
  await untilReal(
    () {
      if (!file.existsSync()) return false;
      child = int.tryParse(file.readAsStringSync().trim());
      return child != null && child! > 0;
    },
    what: 'child PID in ${file.path}',
    timeout: const Duration(seconds: 30),
  );
  return child!;
}
