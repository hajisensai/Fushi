// tests-for-changes: ci/apply-patches.sh fushi/tool/**/*.dart fushi/tool/dist_test/worker_prepare.sh
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/tests_for_changes.dart' show relativeImportClosure;

/// `ci/apply-patches.sh` 在 pub get 之前跑（CI、bootstrap、分发机的 prepare 都是）：这时没有
/// package_config，它起的 Dart 脚本连同一路 import 到的文件只能用 `dart:` 库。引进一个
/// `package:` 就谁也装不起来，而装好依赖的检出照样是绿的，只有新检出会红。
void main() {
  String? source(String name) {
    final File file = File('../$name');
    return file.existsSync()
        ? file.readAsStringSync().replaceAll('\r\n', '\n')
        : null;
  }

  /// apply-patches.sh 起的每个 Dart 脚本，连同它们 import 到的文件。
  final Map<String, Set<String>> closures = <String, Set<String>>{
    for (final RegExpMatch m in RegExp(
      r'"\$ROOT_DIR/(fushi/tool/[\w/]+\.dart)"',
    ).allMatches(source('ci/apply-patches.sh')!))
      m[1]!: <String>{m[1]!, ...relativeImportClosure(m[1]!, source)},
  };

  test('ci/apply-patches.sh 起的脚本在 pub get 之前就能编', () {
    expect(
      closures.keys,
      containsAll(<String>[
        'fushi/tool/patched_pub.dart',
        'fushi/tool/flutter_sdk_store.dart',
      ]),
    );
    final RegExp directive = RegExp(
      r'''^\s*(?:import|export)\s+['"](package:[^'"]+)''',
      multiLine: true,
    );
    expect(
      <String>[
        for (final MapEntry<String, Set<String>> c in closures.entries)
          for (final String file in c.value)
            for (final RegExpMatch m in directive.allMatches(source(file)!))
              '${c.key} -> $file: ${m[1]}',
      ],
      isEmpty,
      reason: '把要用的那几行放进只 import dart: 的文件',
    );
  });

  test('worker_prepare.sh 的 pub_key 算进这些脚本的每个文件', () {
    final String key = RegExp(
      r'pub_key=\$\(git ls-files(?:(?!git hash-object).)*git hash-object',
      dotAll: true,
    ).firstMatch(source('fushi/tool/dist_test/worker_prepare.sh')!)![0]!;
    expect(<String>{
      for (final Set<String> files in closures.values)
        for (final String file in files)
          if (!key.contains(file)) file,
    }, isEmpty);
  });
}
