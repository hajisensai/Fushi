// A file lock that says what it waits for. `lockSync(FileLock.blocking...)`
// waits without a word for as long as the other process likes: a setup stood
// for 80 minutes and its log could not tell that from work (BUG-7125).
//
// Only dart: imports: ci/apply-patches.sh runs what imports this before
// `pub get` (pre_pub_get_tools_guard_test.dart).
import 'dart:convert';
import 'dart:io';

/// The file a setup's steps go into ([setup_steps.dart]); unset outside one.
const String kSetupStepsEnv = 'FUSHI_SETUP_STEPS';

/// Takes [lock], the open lock file at [path], waiting as long as it takes.
///
/// When someone else has it: says so on [log] (stderr when null) and in the
/// record of the setup going on, with who it is, and how long it took once it
/// is through. [what]: what the lock is for, in words.
void lockSaying(
  RandomAccessFile lock, {
  required String path,
  required String what,
  bool shared = false,
  void Function(String line)? log,
  Map<String, String>? environment,
}) {
  final void Function(String line) say = log ?? stderr.writeln;
  try {
    lock.lockSync(shared ? FileLock.shared : FileLock.exclusive);
  } on FileSystemException {
    final String? by = _holder(path);
    final String on =
        '$what ($path), held by ${by ?? 'another process that did not say who it is'}';
    say('waiting for $on');
    _record(<String, Object?>{'ev': 'wait', 'on': on}, environment);
    final Stopwatch waited = Stopwatch()..start();
    lock.lockSync(
      shared ? FileLock.blockingShared : FileLock.blockingExclusive,
    );
    say('got $what after ${waited.elapsed.inSeconds}s');
    _record(<String, Object?>{'ev': 'waited'}, environment);
  }
  // Beside the lock, not in it: on Windows nobody else can read a locked file.
  if (!shared) {
    try {
      File('$path.holder').writeAsStringSync(
        'pid $pid, ${Platform.script.pathSegments.lastOrNull ?? 'dart'} '
        'in ${Directory.current.path}, since ${DateTime.now()}',
      );
    } on FileSystemException {
      // Only the name is missing for who waits.
    }
  }
}

String? _holder(String path) {
  try {
    final String said = File('$path.holder').readAsStringSync().trim();
    return said.isEmpty ? null : said;
  } on FileSystemException {
    return null;
  }
}

void _record(Map<String, Object?> record, Map<String, String>? environment) {
  final String? file = (environment ?? Platform.environment)[kSetupStepsEnv];
  if (file == null || file.isEmpty) return;
  try {
    File(file).writeAsStringSync(
      '${jsonEncode(<String, Object?>{'at': DateTime.now().millisecondsSinceEpoch, ...record})}\n',
      mode: FileMode.append,
    );
  } on FileSystemException {
    // The setup it belongs to is gone with its checkout.
  }
}
