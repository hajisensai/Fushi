// tests-for-changes: fushi/test/**
@Timeout(Duration(minutes: 8))
library;

import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/nested_flutter_project.dart';
import '../helpers/source_mask.dart';

/// What this run's testers read while they run.
Map<String, DateTime> _ownBundle() => <String, DateTime>{
  for (final String dir in <String>[
    'build/unit_test_assets',
    'build/native_assets',
  ])
    if (Directory(dir).existsSync())
      for (final FileSystemEntity f in Directory(dir).listSync(recursive: true))
        f.path: f.statSync().modified,
};

/// Starts of a process whose program is the flutter tool.
final RegExp _startsFlutter = RegExp(
  r'''Process\.(?:start|run|runSync)\(\s*(?:[^,;]*\.flutter\(\)|'flutter'|'[^',]*/bin/flutter)''',
);

void main() {
  test('a nested flutter test leaves the assets of the run around it '
      'alone', () async {
    final Map<String, DateTime> before = _ownBundle();
    expect(before.keys.map(p.basename), contains('ink_sparkle.frag'));
    final NestedFlutterProject project = await NestedFlutterProject.create();
    addTearDown(project.delete);
    project
        .file('test/a_test.dart')
        .writeAsStringSync(
          "import 'package:flutter_test/flutter_test.dart';\n"
          "void main() => test('a', () {});\n",
        );
    // Another TMPDIR makes the build hooks run again, and then the bundle is made anew.
    final Directory temp = Directory(p.join(project.root.path, 'tmp'))
      ..createSync();
    final ProcessResult r = await project.test(
      <String>['test/a_test.dart'],
      environment: <String, String>{
        'TEMP': temp.path,
        'TMP': temp.path,
        'TMPDIR': temp.path,
      },
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    expect(_ownBundle(), before);
    await FragmentProgram.fromAsset(
      'packages/material_ui/shaders/ink_sparkle.frag',
    );
  });

  test('tests start the flutter tool only through NestedFlutterProject', () {
    const Set<String> allowed = <String>{
      'test/helpers/nested_flutter_project.dart',
      // Sources they scan, in string literals.
      'test/tools/host_native_libs_entry_guard_test.dart',
      'test/tools/step_processes_guard_test.dart',
    };
    final List<String> found = <String>[
      for (final FileSystemEntity f in Directory(
        'test',
      ).listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            _startsFlutter.hasMatch(maskComments(f.readAsStringSync())))
          p.posix.joinAll(p.split(f.path)),
    ];
    expect(found, contains('test/helpers/nested_flutter_project.dart'));
    expect(found.where((String f) => !allowed.contains(f)), isEmpty);
  });
}
