// 词典可见性（词典管理里的显示开关）只有两个执行点，渲染方不过滤：
//
//   ① 本机新查询——引擎排除集（`DictionarySelection.hiddenDictionaryNames` →
//      `FushiLookupRequest.hiddenDictionaries`，截断前生效）；
//   ② 不经引擎的结果（查词历史回放、对端 / 串流结果）——交给渲染方之前的 Dart 投影
//      `LookupDocument.withoutDictionaries`（`DictionarySearchResult.popupJsonFor` /
//      `visibleWithout`）。
//
// popup.js（app 一份 + 浏览器扩展两份镜像）此前自己按 `window.hiddenDictionaryNames`
// 再滤一遍——第三个执行点，三处各有各的漏法（BUG-419 弹窗漏、BUG-432 制卡漏、
// BUG-1749 扩展漏、TODO-833 空壳卡）。那一层与它的注入已删；本文件守行为与结构。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import '../helpers/source_mask.dart';

DictionaryEntry _entry(String dictionary, String word, String reading) =>
    DictionaryEntry(
      dictionaryName: dictionary,
      word: word,
      reading: reading,
      meaning: '$word@$dictionary',
      extra: '[]',
    );

List<Map<String, dynamic>> _popup(String json) =>
    (jsonDecode(json) as List<dynamic>).cast<Map<String, dynamic>>();

List<String> _dictionariesOf(Map<String, dynamic> headword) => <String>[
  for (final dynamic g in headword['glossaries'] as List<dynamic>)
    (g as Map<String, dynamic>)['dictionary'] as String,
];

void main() {
  group('Dart 投影：交给渲染方的词条已按词典选择过滤', () {
    // 一份「关掉词典之前录下的」结果：猫 有两本词典的释义，犬 只有被关掉的那本。
    DictionarySearchResult replayed() => DictionarySearchResult(
      searchTerm: '猫',
      entries: <DictionaryEntry>[
        _entry('Gone', '猫', 'ねこ'),
        _entry('Kept', '猫', 'ねこ'),
        _entry('Gone', '犬', 'いぬ'),
      ],
    );

    test('关掉的词典的释义不进弹窗 JSON；只剩它的词头整个不出现', () {
      final DictionarySearchResult result = replayed();
      final List<Map<String, dynamic>> all = _popup(
        result.popupJsonFor(const <String>{}),
      );
      expect(all.map((Map<String, dynamic> h) => h['expression']), <String>[
        '猫',
        '犬',
      ]);

      final List<Map<String, dynamic>> visible = _popup(
        result.popupJsonFor(const <String>{'Gone'}),
      );
      expect(visible.map((Map<String, dynamic> h) => h['expression']), <String>[
        '猫',
      ], reason: '只有被关掉的词典给了释义的词头不渲染（不留空壳卡，TODO-833）');
      expect(_dictionariesOf(visible.single), <String>[
        'Kept',
      ], reason: '制卡导出读的也是这份 JSON：关掉的词典进不了 Anki 字段（BUG-432）');
    });

    test('没有可摘的：原样透传（本机新查询已在引擎里排除，不重建、不重编码）', () {
      final DictionarySearchResult result = replayed();
      final String raw = result.popupJsonFor(const <String>{});
      expect(
        identical(result.popupJsonFor(const <String>{'别的词典'}), raw),
        isTrue,
      );
      expect(
        identical(result.visibleWithout(const <String>{'别的词典'}), result),
        isTrue,
      );
    });

    test('同一份结果反复渲染：投影只建一次（字节身份稳定，宿主靠它跳过重渲）', () {
      final DictionarySearchResult result = replayed();
      final String first = result.popupJsonFor(<String>{'Gone'});
      expect(identical(result.popupJsonFor(<String>{'Gone'}), first), isTrue);
    });

    test('原生卡片用的 visibleWithout 与弹窗 JSON 同一份文档', () {
      final DictionarySearchResult result = replayed();
      final DictionarySearchResult visible = result.visibleWithout(
        const <String>{'Gone'},
      );
      expect(
        visible.document.headwords.map((LookupHeadword h) => h.expression),
        <String>['猫'],
      );
      expect(
        visible.document.headwords.single.glossaries.map(
          (LookupGlossary g) => g.dictionary,
        ),
        <String>['Kept'],
      );
      expect(visible.document.headwordCount, 1);
      expect(visible.searchTerm, result.searchTerm);
    });

    test('表头那一行的释义被摘掉时，表头换成剩下第一条释义的来源行', () {
      final DictionarySearchResult result = replayed();
      final LookupHeadword before = result.document.headwords.first;
      expect(before.glossaries.first.dictionary, 'Gone');
      final LookupHeadword after = result
          .visibleWithout(const <String>{'Gone'})
          .document
          .headwords
          .single;
      expect(identical(after.head, after.glossaries.first.source), isTrue);
    });

    test('弹窗词条脚本（进 JS 的唯一出口）按传入的隐藏集过滤', () {
      final String js = buildPopupEntriesJs(
        replayed(),
        hiddenDictionaries: const <String>{'Gone'},
      );
      expect(js, contains('Kept'));
      expect(js, isNot(contains('Gone')));
      expect(js, isNot(contains('犬')));
    });
  });

  group('结构：过滤只在引擎排除集与 Dart 投影两处', () {
    final String root = _repoRoot();
    String read(String relative) =>
        File('$root/$relative').readAsStringSync().replaceAll('\r\n', '\n');

    test('popup.js 三份都不认识隐藏名单', () {
      const List<String> copies = <String>[
        'fushi/assets/popup/popup.js',
        'fushi/assets/browser_extension/vendor/popup.js',
        'tools/browser-extension/vendor/popup.js',
      ];
      final String canonical = read(copies.first);
      expect(canonical.length, greaterThan(100000), reason: '路径没写错');
      for (final String copy in copies) {
        final String source = read(copy);
        expect(source, isNot(contains('hiddenDictionaryNames')), reason: copy);
        expect(source == canonical, isTrue, reason: '$copy 必须与 app 那份逐字节相同');
      }
    });

    test('宿主不再往 JS 注入隐藏名单；浏览器扩展的壳也不设', () {
      final List<String> offenders = <String>[];
      for (final String dir in <String>[
        'fushi/lib',
        'fushi/assets/browser_extension',
        'tools/browser-extension',
      ]) {
        for (final FileSystemEntity f in Directory(
          '$root/$dir',
        ).listSync(recursive: true)) {
          if (f is! File) continue;
          final String path = f.path.replaceAll('\\', '/');
          if (path.contains('/node_modules/')) continue;
          if (!(path.endsWith('.dart') ||
              path.endsWith('.js') ||
              path.endsWith('.mjs') ||
              path.endsWith('.html'))) {
            continue;
          }
          if (path.endsWith('.g.dart')) continue;
          if (f.readAsStringSync().contains('window.hiddenDictionaryNames')) {
            offenders.add(path.substring(root.length + 1));
          }
        }
      }
      expect(offenders, isEmpty);
    });

    test('进 JS 的词条只经 popupJsonFor（必须说明按哪份词典选择）', () {
      final String result = read(
        'packages/fushi_dictionary/lib/src/models/dictionary_search_result.dart',
      );
      expect(
        result,
        isNot(contains('String get popupJson')),
        reason: '不带可见性的投影 getter 不得复活',
      );
      final String inject = read(
        'fushi/lib/src/pages/implementations/popup_settings_injection.dart',
      );
      expect(inject, contains('required Set<String> hiddenDictionaries,'));
      expect(inject, contains('result.popupJsonFor(hiddenDictionaries)'));

      // app 里直接拿文档原样投影（`.toPopupJson()`）的只有「引擎刚按请求方选择查
      // 出来、发给对端」的出口；渲染路径一处都不许有。
      const Set<String> wireOnly = <String>{
        // 替浏览器扩展 / 对端查词的 service：结果按请求方的选择在引擎里排除过。
        'fushi/lib/src/models/app_model.dart',
        // 串流主机把自己的查词结果发给伴屏；伴屏渲染前按它自己的选择再过投影。
        'fushi/lib/src/pages/implementations/game_stream_page.dart',
      };
      final List<String> offenders = <String>[];
      for (final FileSystemEntity f in Directory(
        '$root/fushi/lib',
      ).listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final String path = f.path
            .replaceAll('\\', '/')
            .substring(root.length + 1);
        final String code = maskComments(f.readAsStringSync());
        if (code.contains('.toPopupJson()') && !wireOnly.contains(path)) {
          offenders.add(path);
        }
      }
      expect(offenders, isEmpty, reason: '渲染路径用 popupJsonFor / visibleWithout');
    });

    test('词典开关的判据只有 Dictionary.isTermHidden 一处', () {
      final List<String> offenders = <String>[];
      for (final String dir in <String>['fushi/lib', 'packages']) {
        for (final FileSystemEntity f in Directory(
          '$root/$dir',
        ).listSync(recursive: true)) {
          if (f is! File || !f.path.endsWith('.dart')) continue;
          final String path = f.path.replaceAll('\\', '/');
          if (path.contains('/.dart_tool/') || path.contains('/build/')) {
            continue;
          }
          if (!path.contains('/lib/')) continue;
          final String source = f.readAsStringSync();
          if (RegExp(r'\.isHidden\(\s*JapaneseLanguage').hasMatch(source) ||
              RegExp(r'bool isHidden\(Language').hasMatch(source)) {
            offenders.add(path.substring(root.length + 1));
          }
        }
      }
      expect(offenders, isEmpty);
    });
  });
}

String _repoRoot() {
  Directory dir = Directory.current;
  while (!File('${dir.path}/native/fushidicts/CMakeLists.txt').existsSync()) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      fail('could not locate repo root from ${Directory.current.path}');
    }
    dir = parent;
  }
  return dir.path.replaceAll('\\', '/');
}
