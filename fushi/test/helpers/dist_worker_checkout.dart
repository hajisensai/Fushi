// tests-for-changes: fushi/tool/dist_test/**

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;
import 'dist_worker_scripts.dart';

/// A checkout laid out like a dist worker's, for suites that run the worker
/// scripts for real: the scripts under `fushi/tool/dist_test`, the state
/// under `.git/fushi-dist`.
class DistWorkerCheckout {
  DistWorkerCheckout._(this.bash, this.home, this.checkout)
    : state = '$checkout/.git/fushi-dist',
      tool = '$checkout/fushi/$distWorkerScriptsDir';

  /// Lays one out with [scripts] installed. Only the scripts the suite runs
  /// or sources itself are listed; what those source or run is added by
  /// [installWorkerScript].
  factory DistWorkerCheckout.create(List<String> scripts) {
    final Directory home = Directory.systemTemp.createTempSync('dist_watch_');
    final DistWorkerCheckout c = DistWorkerCheckout._(
      resolveBash(),
      home,
      '${home.path.replaceAll(r'\', '/')}/work',
    );
    Directory(c.checkout).createSync();
    final ProcessResult init = Process.runSync('git', <String>[
      'init',
      '-q',
      c.checkout,
    ]);
    expect(init.exitCode, 0, reason: '${init.stderr}');
    Directory(c.state).createSync(recursive: true);
    for (final String script in scripts) {
      installWorkerScript(script, Directory(c.checkout));
    }
    return c;
  }

  final String bash;
  final Directory home;
  final String checkout;
  final String state;
  final String tool;
}
