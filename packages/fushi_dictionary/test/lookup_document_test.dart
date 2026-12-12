import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

import 'support/legacy_lookup_builders.dart';

/// [LookupDocument]：查词结果的唯一规范模型。
///
/// 守三件事：
/// 1. 两个投影（词条 / 弹窗 JSON）与重构前的两个构建器**逐字节**相同——词条是查词
///    历史与互联 `/api` 完整模式的持久化 / 线上格式，弹窗 JSON 是浏览器扩展的线上格式。
/// 2. [LookupDocument.fromEntries]（唯一的反序列化入口）读回的文档与原文档同形，
///    重新投影出的词条字节不变。
/// 3. 不经引擎的结果在 [LookupDocument.fromEntries] 这一处按排除集过滤。
void main() {
  const List<String> dictPool = <String>[
    'Jitendex',
    '大辞林',
    'MDX',
    'NHK',
    '新明解',
  ];
  const List<String> expressions = <String>['食べる', '食', '辛い', 'たべる', 'spoke'];
  const List<String> readings = <String>['たべる', 'しょく', 'つらい', 'からい', ''];

  FushiLookupResult randomRow(Random rng) {
    final String expression = expressions[rng.nextInt(expressions.length)];
    final String reading = readings[rng.nextInt(readings.length)];
    final bool inflected = rng.nextBool();
    final String matched = inflected ? '$expressionた' : expression;
    final int glossaryCount = 1 + rng.nextInt(3);
    return FushiLookupResult(
      matched: matched,
      deinflected: expression,
      trace: inflected && rng.nextBool()
          ? const <FushiTransformGroup>[
              FushiTransformGroup(name: '-た', description: 'Past "quoted" \\'),
              FushiTransformGroup(name: '-て', description: ''),
            ]
          : const <FushiTransformGroup>[],
      preprocessorSteps: 0,
      term: FushiTermResult(
        expression: expression,
        reading: reading,
        rules: '',
        glossaries: <FushiGlossaryEntry>[
          for (int i = 0; i < glossaryCount; i++)
            FushiGlossaryEntry(
              dictName: dictPool[rng.nextInt(dictPool.length)],
              glossary: rng.nextBool()
                  ? '[{"type":"structured-content","content":"${rng.nextInt(99)}"}]'
                  : 'plain "text"\n${rng.nextInt(99)}',
              definitionTags: rng.nextBool() ? 'n vt' : '',
              termTags: rng.nextBool() ? 'P ★\n"q"' : '',
            ),
        ],
        frequencies: <FushiFrequencyEntry>[
          for (int i = 0; i < rng.nextInt(3); i++)
            FushiFrequencyEntry(
              dictName: 'freq${rng.nextInt(2)}',
              frequencies: <FushiFrequency>[
                FushiFrequency(
                  value: rng.nextInt(3),
                  displayValue: '${rng.nextInt(3)}㊙',
                ),
              ],
            ),
        ],
        pitches: <FushiPitchEntry>[
          for (int i = 0; i < rng.nextInt(3); i++)
            FushiPitchEntry(
              dictName: 'pitch${rng.nextInt(2)}',
              pitchPositions: <int>[rng.nextInt(3)],
              patterns: rng.nextBool() ? const <String>['heiban'] : const [],
              transcriptions: rng.nextBool()
                  ? const <String>['təˈbe']
                  : const [],
            ),
        ],
      ),
    );
  }

  List<String> entryBytes(List<DictionaryEntry> entries) => <String>[
    for (final DictionaryEntry e in entries) e.toJson(),
  ];

  List<DictionaryEntry> groupedByHeadword(List<DictionaryEntry> entries) {
    final Map<String, List<DictionaryEntry>> groups =
        <String, List<DictionaryEntry>>{};
    for (final DictionaryEntry e in entries) {
      groups
          .putIfAbsent(
            '${e.word}/${e.reading.isEmpty ? e.word : e.reading}',
            () => <DictionaryEntry>[],
          )
          .add(e);
    }
    return <DictionaryEntry>[
      for (final List<DictionaryEntry> g in groups.values) ...g,
    ];
  }

  group('两个投影与重构前的构建器逐字节相同', () {
    for (int seed = 0; seed < 200; seed++) {
      test('seed $seed', () {
        final Random rng = Random(seed);
        final List<FushiLookupResult> rows = <FushiLookupResult>[
          for (int i = 0; i < 1 + rng.nextInt(8); i++) randomRow(rng),
        ];
        final int maximumTerms = 1 + rng.nextInt(6);
        final List<String> order = <String>[
          for (final String d in dictPool)
            if (rng.nextBool()) d,
        ]..shuffle(rng);

        final LookupDocument document = buildLookupDocument(
          results: rows,
          maximumTerms: maximumTerms,
          dictionaryOrder: order,
        );
        final LegacyResult legacy = legacyBuildResultFromLookup(
          searchTerm: 'q',
          results: rows,
          maximumTerms: maximumTerms,
          dictionaryOrder: order,
        );

        // 词典顺序为空时旧构建器不排序，同一词头被别的词头隔开的行就留在原位；
        // 文档里词条恒按词头成组（组序 = 首次出现顺序，组内顺序不变）。真实调用方
        // （app / 服务端）都带词典顺序，带顺序时两者逐字节相同。
        expect(
          entryBytes(document.entries),
          entryBytes(
            order.isEmpty ? groupedByHeadword(legacy.entries) : legacy.entries,
          ),
        );
        expect(document.bestLength, legacy.bestLength);
        expect(document.truncated, legacy.truncated);
        expect(document.headwordCount, legacy.headwordCount);
        expect(
          document.toPopupJson(),
          legacyBuildPopupJsonFromLookup(
            results: rows,
            maximumTerms: maximumTerms,
            hiddenDictionaries: const <String>{},
            dictionaryOrder: order,
          ),
        );
      });
    }

    test('没有结果行：空文档，弹窗 JSON 是 []', () {
      final LookupDocument document = buildLookupDocument(
        results: const <FushiLookupResult>[],
        maximumTerms: 10,
      );
      expect(document.isEmpty, isTrue);
      expect(document.toPopupJson(), '[]');
      expect(document.entries, isEmpty);
    });
  });

  group('fromEntries：唯一的反序列化入口', () {
    for (int seed = 0; seed < 60; seed++) {
      test('读回再投影，词条字节不变（seed $seed）', () {
        final Random rng = Random(1000 + seed);
        final List<FushiLookupResult> rows = <FushiLookupResult>[
          for (int i = 0; i < 1 + rng.nextInt(6); i++) randomRow(rng),
        ];
        final LookupDocument built = buildLookupDocument(
          results: rows,
          maximumTerms: 10,
        );
        final List<DictionaryEntry> wire = <DictionaryEntry>[
          for (final DictionaryEntry e in built.entries)
            DictionaryEntry.fromJson(e.toJson()),
        ];

        // 词条原样成为投影（同一个列表实例）。
        final LookupDocument same = LookupDocument.fromEntries(wire);
        expect(identical(same.entries, wire), isTrue);
        expect(same.headwords.length, built.headwords.length);

        // 关掉一本词典（可见性投影）：其余词条经「解析 extra → 规范编码」重新投影，字节不变。
        final String dropped = wire.first.dictionaryName;
        final LookupDocument filtered = same.withoutDictionaries(
          hidden: <String>{dropped},
        );
        // 同一份排除集再问一次：复用上次的产物（同一份结果反复渲染不重建）。
        expect(
          identical(
            same.withoutDictionaries(hidden: <String>{dropped}),
            filtered,
          ),
          isTrue,
        );
        // 没有可摘的：原样返回，不分配。
        expect(
          identical(
            same.withoutDictionaries(hidden: const <String>{'不存在'}),
            same,
          ),
          isTrue,
        );
        expect(
          identical(same.withoutDictionaries(hidden: const <String>{}), same),
          isTrue,
        );
        expect(entryBytes(filtered.entries), <String>[
          for (final DictionaryEntry e in wire)
            if (e.dictionaryName != dropped) e.toJson(),
        ]);
        expect(
          filtered.headwords.every(
            (LookupHeadword h) => h.glossaries.every(
              (LookupGlossary g) => g.dictionary != dropped,
            ),
          ),
          isTrue,
        );
        expect(filtered.headwordCount, filtered.headwords.length);
        expect(
          (jsonDecode(filtered.toPopupJson()) as List<dynamic>).every(
            (dynamic g) => ((g as Map<String, dynamic>)['glossaries'] as List)
                .every((dynamic x) => (x as Map)['dictionary'] != dropped),
          ),
          isTrue,
          reason: '被排除的词典不进弹窗投影，也就不进制卡导出',
        );
      });
    }

    test('单行词头：读回的弹窗 JSON 与引擎直出的逐字节相同', () {
      final List<FushiLookupResult> rows = <FushiLookupResult>[
        FushiLookupResult(
          matched: '食べた',
          deinflected: '食べる',
          trace: const <FushiTransformGroup>[
            FushiTransformGroup(name: '-た', description: 'past'),
          ],
          preprocessorSteps: 0,
          term: const FushiTermResult(
            expression: '食べる',
            reading: 'たべる',
            rules: '',
            glossaries: <FushiGlossaryEntry>[
              FushiGlossaryEntry(
                dictName: 'A',
                glossary: '[{"a":1}]',
                definitionTags: 'v1',
                termTags: '',
              ),
              FushiGlossaryEntry(
                dictName: 'B',
                glossary: 'to eat',
                definitionTags: '',
                termTags: 'P',
              ),
            ],
            frequencies: <FushiFrequencyEntry>[
              FushiFrequencyEntry(
                dictName: 'F',
                frequencies: <FushiFrequency>[
                  FushiFrequency(value: 12, displayValue: '12'),
                ],
              ),
            ],
            pitches: <FushiPitchEntry>[
              FushiPitchEntry(dictName: 'P', pitchPositions: <int>[2]),
            ],
          ),
        ),
      ];
      final LookupDocument built = buildLookupDocument(
        results: rows,
        maximumTerms: 10,
      );
      final LookupDocument back = LookupDocument.fromEntries(<DictionaryEntry>[
        for (final DictionaryEntry e in built.entries)
          DictionaryEntry.fromJson(e.toJson()),
      ]);
      expect(back.toPopupJson(), built.toPopupJson());
    });

    test('老 extra（没有 deinflectionTrace）靠 matched / deinflected 现算标签', () {
      final LookupDocument doc = LookupDocument.fromEntries(<DictionaryEntry>[
        DictionaryEntry(
          dictionaryName: 'A',
          word: 'color',
          reading: '',
          meaning: 'x',
          extra: '{"matched":"colour","deinflected":"color"}',
        ),
      ]);
      expect(doc.headwords.single.head.tags, <DeinflectionTag>[
        (name: 'colour → color', description: ''),
      ]);
      expect(doc.headwords.single.matched, 'colour');
    });

    test('extra 解析不了：按没有元数据处理，不抛', () {
      final List<DictionaryEntry> entries = <DictionaryEntry>[
        DictionaryEntry(
          dictionaryName: 'A',
          word: '食べる',
          reading: 'たべる',
          meaning: 'x',
          extra: '{oops',
        ),
        DictionaryEntry(
          dictionaryName: 'B',
          word: '食べる',
          reading: 'たべる',
          meaning: 'y',
          extra: '[]',
        ),
      ];
      final LookupDocument doc = LookupDocument.fromEntries(entries);
      expect(doc.headwords.single.glossaries.length, 2);
      expect(doc.headwords.single.matched, '食べる');
      expect(doc.entries.first.extra, '{oops', reason: '不过滤时词条原样');
      expect(jsonDecode(doc.toPopupJson()), isA<List<dynamic>>());
    });
  });

  test('文档连同算好的投影能过 isolate 边界', () async {
    final Random rng = Random(7);
    final LookupDocument document = buildLookupDocument(
      results: <FushiLookupResult>[for (int i = 0; i < 5; i++) randomRow(rng)],
      maximumTerms: 10,
    );
    final String popup = document.toPopupJson();
    final List<String> entries = entryBytes(document.entries);
    final (String, List<String>) echoed = await runIsolateWithRoots(
      () => (document.toPopupJson(), entryBytes(document.entries)),
    );
    expect(echoed.$1, popup);
    expect(echoed.$2, entries);
  });

  test('popupJsonIfBuilt：没算过为 null，算过就是那一份', () {
    final LookupDocument document = buildLookupDocument(
      results: <FushiLookupResult>[randomRow(Random(3))],
      maximumTerms: 10,
    );
    expect(document.popupJsonIfBuilt, isNull);
    final String json = document.toPopupJson();
    expect(identical(document.popupJsonIfBuilt, json), isTrue);
    expect(identical(document.toPopupJson(), json), isTrue);
  });
}
