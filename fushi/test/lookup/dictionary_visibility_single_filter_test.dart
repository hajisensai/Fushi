// tests-for-changes: fushi/assets/browser_extension/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**
// tests-for-changes: tools/browser-extension/**
// 词典可见性（词典管理里的显示开关）只有一个实现，渲染方不过滤：
//
//   `LookupDocument.withoutDictionaries`（`visibleUnder(DictionarySelection)`；
//   `DictionarySearchResult.popupJsonFor` / `visibleUnder`）——关掉的词典的释义 /
//   频率 / 音高、汉字部分关掉的词典的汉字条目都摘。本机新查询另把关掉的词典交给
//   引擎当排除集（`FushiLookupRequest.hiddenDictionaries`，截断前生效），文档成形后
//   同样过这一步；不经引擎的结果（查词历史回放、对端 / 串流结果）只过这一步。
//
// popup.js（app 一份 + 浏览器扩展两份镜像）此前自己按 `window.hiddenDictionaryNames`
// 再滤一遍——第三个执行点，三处各有各的漏法（BUG-419 弹窗漏、BUG-432 制卡漏、
// BUG-1749 扩展漏、TODO-833 空壳卡）。那一层与它的注入已删；本文件守行为与结构。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

DictionaryEntry _entry(
  String dictionary,
  String word,
  String reading, {
  List<String> frequencyDictionaries = const <String>[],
  List<String> pitchDictionaries = const <String>[],
}) => DictionaryEntry(
  dictionaryName: dictionary,
  word: word,
  reading: reading,
  meaning: '$word@$dictionary',
  extra: jsonEncode(<String, Object?>{
    'matched': word,
    'deinflected': '',
    'deinflectionTrace': <Object?>[],
    'frequencies': <Map<String, Object?>>[
      for (final String d in frequencyDictionaries)
        <String, Object?>{
          'dictName': d,
          'values': <Map<String, Object?>>[
            <String, Object?>{'value': 100, 'display': '100'},
          ],
        },
    ],
    'pitches': <Map<String, Object?>>[
      for (final String d in pitchDictionaries)
        <String, Object?>{
          'dictName': d,
          'positions': <int>[0],
          'patterns': <String>[],
          'transcriptions': <String>[],
        },
    ],
  }),
);

/// 关掉 [hidden] 词典、关掉 [hiddenKanji] 词典汉字部分的选择。
DictionarySelection _hiding([
  Set<String> hidden = const <String>{},
  Set<String> hiddenKanji = const <String>{},
]) => DictionarySelection(
  hiddenDictionaryNames: hidden,
  termDictionaryOrder: const <String>[],
  hiddenKanjiDictionaryNames: hiddenKanji,
);

FushiKanjiResult _kanji(String dictionary) => FushiKanjiResult(
  character: '猫',
  onyomi: 'ビョウ',
  kunyomi: 'ねこ',
  radical: '犬',
  strokes: 11,
  meanings: <String>['cat@$dictionary'],
  dictName: dictionary,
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
        result.popupJsonFor(_hiding()),
      );
      expect(all.map((Map<String, dynamic> h) => h['expression']), <String>[
        '猫',
        '犬',
      ]);

      final List<Map<String, dynamic>> visible = _popup(
        result.popupJsonFor(_hiding(<String>{'Gone'})),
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
      final String raw = result.popupJsonFor(_hiding());
      expect(
        identical(result.popupJsonFor(_hiding(<String>{'别的词典'})), raw),
        isTrue,
      );
      expect(
        identical(result.visibleUnder(_hiding(<String>{'别的词典'})), result),
        isTrue,
      );
    });

    test('同一份结果反复渲染：投影只建一次（字节身份稳定，宿主靠它跳过重渲）', () {
      final DictionarySearchResult result = replayed();
      final String first = result.popupJsonFor(_hiding(<String>{'Gone'}));
      expect(
        identical(result.popupJsonFor(_hiding(<String>{'Gone'})), first),
        isTrue,
      );
    });

    test('原生卡片用的 visibleUnder 与弹窗 JSON 同一份文档', () {
      final DictionarySearchResult result = replayed();
      final DictionarySearchResult visible = result.visibleUnder(
        _hiding(<String>{'Gone'}),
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
          .visibleUnder(_hiding(<String>{'Gone'}))
          .document
          .headwords
          .single;
      expect(identical(after.head, after.glossaries.first.source), isTrue);
    });

    test('弹窗词条脚本（进 JS 的唯一出口）按传入的词典选择过滤', () {
      final String js = buildPopupEntriesJs(
        replayed(),
        selection: _hiding(<String>{'Gone'}),
      );
      expect(js, contains('Kept'));
      expect(js, isNot(contains('Gone')));
      expect(js, isNot(contains('犬')));
    });

    test('关掉的频率 / 音高词典：词头上与每条释义的来源行上都摘掉（回放 JSON 与词条投影）', () {
      final DictionarySearchResult result = DictionarySearchResult(
        searchTerm: '猫',
        entries: <DictionaryEntry>[
          _entry(
            'Kept',
            '猫',
            'ねこ',
            frequencyDictionaries: <String>['FreqOff', 'FreqOn'],
            pitchDictionaries: <String>['PitchOff', 'PitchOn'],
          ),
        ],
      );
      final DictionarySearchResult visible = result.visibleUnder(
        _hiding(<String>{'FreqOff', 'PitchOff'}),
      );
      final LookupHeadword h = visible.document.headwords.single;
      expect(h.frequencies.map((FushiFrequencyEntry f) => f.dictName), <String>[
        'FreqOn',
      ]);
      expect(h.pitches.map((FushiPitchEntry p) => p.dictName), <String>[
        'PitchOn',
      ]);
      expect(
        h.head.frequencies.map((FushiFrequencyEntry f) => f.dictName),
        <String>['FreqOn'],
      );
      // 回放给弹窗的 JSON 与持久化的词条投影里都没有关掉的那两本。
      final String json = result.popupJsonFor(
        _hiding(<String>{'FreqOff', 'PitchOff'}),
      );
      expect(json, contains('FreqOn'));
      expect(json, isNot(contains('FreqOff')));
      expect(json, isNot(contains('PitchOff')));
      expect(visible.entries.single.extra, isNot(contains('FreqOff')));
      expect(visible.entries.single.extra, isNot(contains('PitchOff')));
      expect(visible.entries.single.extra, contains('PitchOn'));
    });

    test('汉字部分关掉的词典：它的汉字条目摘掉；术语开关不影响汉字条目（BUG-3573）', () {
      final DictionarySearchResult result = DictionarySearchResult(
        searchTerm: '猫',
        kanjiResults: <FushiKanjiResult>[_kanji('KanjiOff'), _kanji('Mixed')],
      );
      expect(
        result
            .visibleUnder(_hiding(const <String>{}, <String>{'KanjiOff'}))
            .kanjiResults
            .map((FushiKanjiResult k) => k.dictName),
        <String>['Mixed'],
      );
      // 混合词典「术语关、汉字开」：在术语名单里不剔汉字条目。
      expect(
        identical(result.visibleUnder(_hiding(<String>{'Mixed'})), result),
        isTrue,
      );
    });
  });

  group('结构：渲染方与宿主注入都不认识隐藏名单', () {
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

    // 「app 里不许直接拿文档原样投影（`LookupDocument.toPopupJson`）」由 fushi_lints 的
    // `fushi_popup_projection_via_selection` 按解析出的方法元素守（豁免只有服务出口一处，
    // 账在 `packages/fushi_lints/lib/src/ledger/popup_projection_via_selection.dart`）；
    // `buildPopupEntriesJs` 必填 `DictionarySelection` 由类型守。

    test('词典开关的判据只有 Dictionary.isTermHidden 一处', () {
      final List<String> offenders = <String>[];
      // 产品代码：app 的 lib/ 与各包的 lib/。
      final List<Directory> roots = <Directory>[
        Directory('$root/fushi/lib'),
        for (final Directory pkg in Directory(
          '$root/packages',
        ).listSync().whereType<Directory>())
          Directory('${pkg.path}/lib'),
      ];
      for (final Directory dir in roots) {
        if (!dir.existsSync()) continue;
        for (final FileSystemEntity f in dir.listSync(recursive: true)) {
          if (f is! File || !f.path.endsWith('.dart')) continue;
          final String path = f.path.replaceAll('\\', '/');
          if (path.contains('/.dart_tool/') || path.contains('/build/')) {
            continue;
          }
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
