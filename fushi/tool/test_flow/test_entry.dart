// Which runner executes a package's tests: one rule for every place that
// starts them (tool/heavy.dart, tool/pre_push_check.dart,
// tool/flutter_test_failures.dart -- which is what CI's package loop and the
// app shards call -- and the dist workers, whose bash twin of the rule is in
// tool/dist_test/worker_run.sh).
//
// The rule is per package, read from its pubspec: a package that depends on
// the Flutter SDK runs under `flutter test`, a pure Dart package under
// `dart test`. Nothing else decides it -- not what the caller typed, and not
// what a test happens to import.
//
// Why (2026-11-29): the entries had drifted apart. CI ran `flutter test`
// everywhere; the dist workers ran pure Dart packages under `dart test`;
// tool/heavy.dart rewrote any `flutter test` whose import closure stayed off
// dart:ui into `dart test`, the app's own tests included. `flutter test`
// loads the directory's flutter_test_config.dart (fushi/test has one: it
// installs the suite-wide defaults) and `dart test` does not, so a suite-wide
// default was in force on CI and absent here for the same test file: reds
// that could not be reproduced on this machine (BUG-5621 took two rounds).
// Guard: fushi/test/tools/test_entry_test.dart.
import 'dart:io';

import 'heavy_budget.dart';

/// The runner of a package's tests.
enum TestRunner { flutter, dart }

/// The runner of the package whose pubspec text is [pubspec]: `flutter` when
/// it depends on the Flutter SDK, else `dart`.
TestRunner testRunnerOfPubspec(String pubspec) =>
    RegExp(r'^\s+sdk:\s*flutter\s*$', multiLine: true).hasMatch(pubspec)
    ? TestRunner.flutter
    : TestRunner.dart;

/// The runner of the package at [packageDir], or null when the directory is
/// not a package (no pubspec.yaml): the command then runs as typed.
TestRunner? testRunnerOfDir(String packageDir) {
  final File pubspec = File('$packageDir/pubspec.yaml');
  return pubspec.existsSync()
      ? testRunnerOfPubspec(pubspec.readAsStringSync())
      : null;
}

/// A test command the package's runner cannot take.
class TestEntryMismatch implements Exception {
  const TestEntryMismatch(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The runner an argv names (`flutter test ...` / `dart test ...`), or null
/// when it is neither.
TestRunner? typedTestRunnerOf(List<String> argv) {
  if (argv.isEmpty) return null;
  final String exe = argv.first.replaceAll(r'\', '/').split('/').last;
  final String name = exe.toLowerCase().replaceAll(RegExp(r'\.(bat|exe)$'), '');
  final int verb = argv.indexWhere((String a) => !a.startsWith('-'), 1);
  if (verb < 0 || argv[verb].toLowerCase() != 'test') return null;
  return switch (name) {
    'flutter' => TestRunner.flutter,
    'dart' => TestRunner.dart,
    _ => null,
  };
}

/// [argv] (a `flutter test ...` / `dart test ...` command started in
/// [packageDir]) as the command that package's runner executes.
///
/// A `flutter test` in a pure Dart package becomes the `dart test` of the
/// same files and shared flags (heavy_budget.dart dartTestCommandFor). The
/// two cases with no faithful translation throw [TestEntryMismatch] rather
/// than run under the other entry: a flutter-only flag in a pure Dart
/// package, and a `dart test` in a Flutter package (it would skip the
/// package's flutter_test_config.dart).
List<String> testCommandFor(String packageDir, List<String> argv) {
  final TestRunner? typed = typedTestRunnerOf(argv);
  final TestRunner? entry = testRunnerOfDir(packageDir);
  if (typed == null || entry == null || typed == entry) return argv;
  final String where = packageDir.replaceAll(r'\', '/');
  if (entry == TestRunner.dart) {
    final List<String>? dart = dartTestCommandFor(argv);
    if (dart != null) return dart;
    throw TestEntryMismatch(
      '$where is a pure Dart package: its tests run under `dart test` '
      '(here, on the dist workers and on CI alike), and this command uses '
      'a flag only `flutter test` takes: ${argv.join(' ')}',
    );
  }
  throw TestEntryMismatch(
    '$where depends on the Flutter SDK: its tests run under `flutter test` '
    '(here, on the dist workers and on CI alike). `dart test` would not '
    'load its flutter_test_config.dart, so suite-wide defaults would be '
    'missing. Run: flutter test ${argv.skip(2).join(' ')}',
  );
}
