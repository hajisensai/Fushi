// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/test/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// `flutter test` / `dart test` 只收 `*_test.dart`。写了用例却叫别的名字的文件
/// 从来不会被跑，也没有任何地方会报（2026-12-22 发现
/// `mihon_manager_reorder_concurrency_repro.dart` 就这样躺了几个月）。
void main() {
  final String root = p.normalize(p.absolute('..'));

  bool declaresTests(String source) {
    final String code = maskCommentsAndStrings(source);
    return RegExp(r'\bmain\s*\(').hasMatch(code) &&
        RegExp(r'\b(test|testWidgets)\s*\(').hasMatch(code);
  }

  test('判据自校验', () {
    expect(declaresTests("void main() { test('a', () {}); }"), isTrue);
    expect(declaresTests('void main() { run(); } // test(x)'), isFalse);
    expect(declaresTests("void helper() { test('a', () {}); }"), isFalse);
  });

  test('声明了用例的文件都以 _test.dart 结尾', () {
    final List<Directory> dirs = <Directory>[
      Directory(p.join(root, 'fushi', 'test')),
      for (final Directory d in Directory(
        p.join(root, 'packages'),
      ).listSync().whereType<Directory>())
        Directory(p.join(d.path, 'test')),
    ].where((Directory d) => d.existsSync()).toList();
    int scanned = 0;
    final List<String> offenders = <String>[];
    for (final Directory dir in dirs) {
      for (final File f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart') || f.path.endsWith('_test.dart')) {
          continue;
        }
        scanned++;
        if (declaresTests(f.readAsStringSync())) {
          offenders.add(p.relative(f.path, from: root));
        }
      }
    }
    expect(scanned, greaterThan(50), reason: '一个辅助文件都没扫到，守卫在跑空');
    expect(offenders, isEmpty, reason: '改名成 *_test.dart，否则没有任何入口会跑它们');
  });
}
