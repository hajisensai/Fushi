import 'dart:io';

/// The same command on every host, for suites that need "a process that
/// does X" and nothing of a particular system: which program does it is this
/// file's business, not the suite's.
typedef HostCommand = ({String program, List<String> args});

/// Runs for [seconds] and does nothing else (a stand-in for a long ffmpeg).
HostCommand longRunningCommand({int seconds = 600}) => Platform.isWindows
    ? (program: 'ping', args: <String>['-n', '$seconds', '127.0.0.1'])
    : (program: 'sleep', args: <String>['$seconds']);

/// Ends at once with exit code 0.
HostCommand get succeedingCommand => Platform.isWindows
    ? (program: 'cmd.exe', args: const <String>['/c', 'exit', '0'])
    : (program: 'true', args: const <String>[]);

/// A shell that waits a minute on a child process of its own.
Future<Process> startShellWithChild() => Platform.isWindows
    ? Process.start('cmd.exe', <String>['/c', 'ping -n 60 127.0.0.1 > NUL'])
    : Process.start('sh', <String>['-c', 'sleep 60; true']);

/// Deletes [dir] with everything below it, read-only files included (git
/// object files are read-only, and Windows refuses to delete those).
void deleteTreeWithReadOnlyFiles(Directory dir) {
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    if (!Platform.isWindows) rethrow;
    Process.runSync('cmd', <String>['/c', 'rd', '/s', '/q', dir.path]);
  }
}
