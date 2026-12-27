// tests-for-changes: fushi/tool/gen_i18n.dart
// tests-for-changes: fushi/tool/import_graph.dart
// tests-for-changes: .github/workflows/_build-ios.yml

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/gen_i18n.dart' show inputsHash, reachableI18nKeys;
import '../../tool/i18n_source.dart';
import '../helpers/workflow_yaml.dart';

/// iOS 包只带 `main_ios.dart` 走得到的代码点名的文案（docs/agent/ios-store-split.md）：
/// 受限能力的界面文案不进二进制。漏留的 key 在 iOS 构建里是编译错误，不会静默缺字。
void main() {
  test('iOS 构建按 main_ios.dart 生成文案', () {
    final YamlMap step = workflowDirectSteps(
      '_build-ios.yml',
      'ios',
    ).singleWhere((YamlMap s) => s['uses'] == './.github/actions/gen-i18n');
    expect(step['with']['entry'], 'lib/main_ios.dart');
    final String action = File(
      '../.github/actions/gen-i18n/action.yml',
    ).readAsStringSync();
    expect(
      r'${ENTRY:+"--entry=$ENTRY"}'.allMatches(action).length,
      2,
      reason: '算缓存键与生成必须是同一组 key',
    );
  });

  group('reachableI18nKeys', () {
    late Directory repo;
    late Directory app;

    void write(String path, String text) => File('${repo.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);

    setUp(() {
      repo = Directory.systemTemp.createTempSync('i18n_entry_');
      app = Directory('${repo.path}/fushi');
      write('packages/fushi_x/lib/x.dart', 'final a = t.x_used;\n');
      write('fushi/lib/main_ios.dart', '''
import 'package:fushi_x/x.dart';
import 'src/page.dart';
''');
      write('fushi/lib/src/page.dart', r'''
import '../i18n/strings.g.dart';
/// 注释里的 t.only_in_comment 不算。
final b = t
    .page_wrapped;
final c = '${t.page_interpolated(n: 1)}';
''');
      write('fushi/lib/src/full.dart', 'final d = t.full_only;\n');
      write('fushi/lib/main.dart', '''
import 'main_ios.dart';
import 'src/full.dart';
''');
      write('fushi/lib/i18n/strings.g.dart', 'final z = _root.full_only;\n');
      for (final String locale in <String>['en', 'zh-CN']) {
        write(
          'fushi/i18n_src/_misc/$locale.json',
          '''
{"full_only": "f", "only_in_comment": "c", "page_interpolated": r"{n}",
 "page_wrapped": "w", "x_used": "x"}
'''
              .replaceAll('r"', '"'),
        );
      }
    });
    tearDown(() => repo.deleteSync(recursive: true));

    test('只留入口走得到的代码点名的 key', () {
      final Set<String> ios = reachableI18nKeys(app, 'lib/main_ios.dart');
      expect(ios, <String>{'x_used', 'page_wrapped', 'page_interpolated'});
      expect(reachableI18nKeys(app, 'lib/main.dart'), contains('full_only'));

      I18nSource(app.path).assemble(keep: ios);
      final String assembled = File(
        '${app.path}/$kI18nAssembledDir/${i18nAssembledFileName('zh-CN')}',
      ).readAsStringSync();
      expect(assembled, contains('page_wrapped'));
      expect(assembled, isNot(contains('full_only')));
    });

    test('留的 key 集合进戳记：换入口必重新生成', () {
      for (final String path in <String>[
        'fushi/slang.yaml',
        'pubspec.lock',
        'fushi/tool/gen_i18n.dart',
        'fushi/tool/i18n_source.dart',
        'fushi/tool/import_graph.dart',
      ]) {
        write(path, '');
      }
      expect(inputsHash(app, keep: <String>{'x_used'}), isNot(inputsHash(app)));
      expect(
        inputsHash(app, keep: <String>{'x_used'}),
        isNot(inputsHash(app, keep: <String>{'full_only'})),
      );
    });
  });
}
