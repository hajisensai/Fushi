import 'dart:convert';
import 'dart:io';

import '../../tool/test_flow/dist_plan.dart' show DistUnit;
import '../../tool/test_flow/suite_inputs.dart';
import '../../tool/test_flow/suite_reads.dart';
import '../../tool/test_flow/suite_results.dart';

/// A small checkout for the tests of the per-suite result cache: an app with
/// a suite, a package it uses, and git to say which tree it is.
class SuiteCheckout {
  SuiteCheckout(this.root) {
    write('.gitignore', '.dart_tool/\nbuild/\nstrings.g.dart\nmade/\n');
    write(
      '.dart_tool/package_config.json',
      jsonEncode(<String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          for (final (String, String) p in <(String, String)>[
            ('fushi', '../fushi'),
            ('eng', '../packages/eng'),
          ])
            <String, String>{
              'name': p.$1,
              'rootUri': p.$2,
              'packageUri': 'lib/',
            },
        ],
      }),
    );
    write('pubspec.lock', 'packages:\n');
    write('fushi/pubspec.yaml', 'name: fushi\n');
    write('packages/eng/pubspec.yaml', 'name: eng\n');
    write('packages/eng/lib/eng.dart', "export 'src/deep.dart';\n");
    write('packages/eng/lib/src/deep.dart', 'const int deep = 1;\n');
    write('fushi/lib/app.dart', 'const int app = 1;\n');
    write('fushi/test/flutter_test_config.dart', "import 'helper.dart';\n");
    write('fushi/test/helper.dart', 'const int help = 1;\n');
    write('fushi/test/a_test.dart', "import 'package:eng/eng.dart';\n");
    write('fushi/test/b_test.dart', 'void main() {}\n');
    write('fushi/assets/one.txt', '1');
    write('fushi/assets/two.txt', '2');
    write('docs/note.md', 'x');
    _git(<String>['init', '-q']);
  }

  final Directory root;

  String get path => root.path.replaceAll(r'\', '/');

  void write(String rel, String text) => File('$path/$rel')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  void delete(String rel) => File('$path/$rel').deleteSync();

  String _git(List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-C',
      path,
      ...args,
    ]);
    if (r.exitCode != 0) throw StateError('git $args: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  /// The tree object of what is there now.
  String tree() {
    _git(<String>['add', '-A']);
    return _git(<String>['write-tree']);
  }

  Future<SuiteInputs> inputs() async => (await SuiteInputs.open(path, tree()))!;

  /// The memory of a run that starts now.
  Future<SuiteMemory> memory(
    Directory store, {
    String package = 'fushi',
    List<String> flutterArgs = const <String>[],
    Map<String, String> environment = const <String, String>{},
    void Function(String line)? log,
  }) async => SuiteMemory(
    inputs: await inputs(),
    store: SuiteResultStore(store),
    package: package,
    flutterArgs: flutterArgs,
    environment: environment,
    log: log,
  );
}

DistUnit suiteUnit(String path) => DistUnit(path: path, weightMs: 1);

/// A record of these looks; [suite] is the one it is of.
SuiteReads suiteLooks({
  String? suite,
  Map<SuiteLook, List<String>> looks = const <SuiteLook, List<String>>{},
  List<String> git = const <String>[],
  List<String> lost = const <String>[],
}) {
  final SuiteReads r = SuiteReads();
  if (suite != null) r.suites.add(suite);
  looks.forEach((SuiteLook l, List<String> p) => r.looks[l] = p.toSet());
  r.git.addAll(git);
  r.lost.addAll(lost);
  return r;
}

/// [text] of suite_reads.sh `collect` as the line it comes back in.
String suiteReadsLine(String text) => jsonEncode(<String, Object?>{
  'type': kSuiteReadsEvent,
  'data': base64.encode(gzip.encode(utf8.encode(text))),
});
