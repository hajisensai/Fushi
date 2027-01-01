import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../tool/test_flow/flutter_sdk_executables.dart';

/// A package of its own, outside the checkout, for a test that runs the real
/// `flutter test`.
///
/// Not in the app's directory: `flutter test` writes its package's `build/`
/// before it runs anything, and the run this test belongs to is reading that
/// one. It empties `build/native_assets` every time. It deletes and makes
/// `build/unit_test_assets` anew when a build hook ran again, as the app's does
/// for another TMPDIR, and a flutter_tester that is already up keeps the deleted
/// directory open: every asset it has not loaded by then is "not found"
/// (BUG-7040).
class NestedFlutterProject {
  NestedFlutterProject._(this.root);

  /// Absolute, links resolved.
  final Directory root;

  static Future<NestedFlutterProject> create() async {
    final NestedFlutterProject project = NestedFlutterProject._(
      Directory(
        Directory.systemTemp
            .createTempSync('fushi_nested_flutter_')
            .resolveSymbolicLinksSync(),
      ),
    );
    project.file('pubspec.yaml').writeAsStringSync('''
name: nested
publish_to: none
environment:
  sdk: ^3.8.0
dev_dependencies:
  flutter_test:
    sdk: flutter
''');
    Directory(p.join(project.root.path, 'test')).createSync();
    // The app's own `pub get` has put all of it in the cache.
    final ProcessResult r = await project._run(<String>[
      'pub',
      'get',
      '--offline',
    ]);
    if (r.exitCode != 0) {
      project.delete();
      throw StateError(
        'flutter pub get: ${r.exitCode}\n${r.stdout}${r.stderr}',
      );
    }
    return project;
  }

  File file(String relative) => File(p.join(root.path, relative));

  /// `flutter test --no-pub` with [args]; paths are relative to [root].
  Future<ProcessResult> test(
    List<String> args, {
    Map<String, String>? environment,
  }) => _run(<String>['test', '--no-pub', ...args], environment: environment);

  /// [test], while it runs.
  Future<Process> startTest(List<String> args) => Process.start(
    FlutterSdkExecutables.current().flutter(),
    <String>['test', '--no-pub', ...args],
    workingDirectory: root.path,
    runInShell: Platform.isWindows,
  );

  void delete() => root.deleteSync(recursive: true);

  Future<ProcessResult> _run(
    List<String> args, {
    Map<String, String>? environment,
  }) => Process.run(
    FlutterSdkExecutables.current().flutter(),
    args,
    workingDirectory: root.path,
    environment: environment,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
    runInShell: Platform.isWindows,
  );
}
