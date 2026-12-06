import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 走真实落卡渲染路径（各后端入口的 `settings.forRequest(overrides)` →
/// `renderMediaPayload` → `buildMinedFields`）的最小 repo。
class _RenderPathRepo extends BaseAnkiRepository {
  @override
  Future<AnkiFetchResult> fetchConfiguration() => throw UnimplementedError();

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => throw UnimplementedError();

  @override
  Future<bool> isDuplicate(String expression, String reading) =>
      throw UnimplementedError();

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) =>
      throw UnimplementedError();

  @override
  Future<bool> createDeck(String name) => throw UnimplementedError();

  Map<String, String> renderFor({
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
  }) => renderMediaPayload(
    settings: settings.forRequest(payload.overrides),
    payload: payload,
    context: const AnkiMiningContext(sentence: '猫が好きです。'),
    coverRef: null,
    sentenceAudioRef: null,
    processedAudio: '',
    dictionaryMediaTags: const <String, String>{},
    keepEmpty: true,
  ).fields;
}

/// 拍板台 b1JDe8McbS：查词弹窗的每颗制卡按钮绑一套制卡方案，方案只记它和字段映射
/// 不一样的字段模板（[MiningRequestOverrides.fieldTemplates]），随这一次请求走。
///
/// 钉：① wire 往返（空串模板保留 = 该字段留空；非字符串 / 空键丢弃）；② 真实落卡渲染
/// 路径上只替换被改的字段、其余继承映射；③ 映射里没有的字段不凭空多写；④ 手写值
/// （高级制卡）优先于方案模板；⑤ 方案换笔记类型时按目标类型的字段重建映射；⑥ 查重键
/// 按方案渲染后的第一字段算，一键「+」沿用词形。
void main() {
  group('MiningRequestOverrides.fieldTemplates wire', () {
    test('JSON 往返保留模板，空串模板也保留', () {
      const MiningRequestOverrides o = MiningRequestOverrides(
        fieldTemplates: <String, String>{'Expression': '{reading}', 'Hint': ''},
      );
      expect(o.isEmpty, isFalse);
      final Map<String, String> wire = MiningRequestOverrides.attach(
        <String, String>{'expression': '猫'},
        o,
      );
      final MiningRequestOverrides? back = MiningRequestOverrides.readFrom(
        wire,
      );
      expect(back?.fieldTemplates, <String, String>{
        'Expression': '{reading}',
        'Hint': '',
      });
    });

    test('非字符串值 / 空键丢弃，全丢光等于没有覆盖', () {
      final MiningRequestOverrides o = MiningRequestOverrides.fromJson(
        <String, Object?>{
          'fieldTemplates': <String, Object?>{'Hint': 3, '': '{reading}'},
        },
      );
      expect(o.fieldTemplates, isEmpty);
      expect(o.isEmpty, isTrue);
    });
  });

  group('forRequest 应用方案字段模板（真实落卡渲染路径）', () {
    const AnkiSettings settings = AnkiSettings(
      fieldMappings: <String, String>{
        'Expression': '{expression}',
        'Reading': '{reading}',
        'Sentence': '{sentence}',
      },
    );

    AnkiMiningPayload payload({MiningRequestOverrides? overrides}) =>
        AnkiMiningPayload(expression: '猫', reading: 'ねこ', overrides: overrides);

    test('只替换方案改过的字段，其余继承映射', () {
      final Map<String, String> fields = _RenderPathRepo().renderFor(
        settings: settings,
        payload: payload(
          overrides: const MiningRequestOverrides(
            fieldTemplates: <String, String>{'Expression': '{reading}'},
          ),
        ),
      );
      expect(fields['Expression'], 'ねこ');
      expect(fields['Reading'], 'ねこ');
      expect(fields['Sentence'], '猫が好きです。');
    });

    test('空串模板让该字段留空', () {
      final Map<String, String> fields = _RenderPathRepo().renderFor(
        settings: settings,
        payload: payload(
          overrides: const MiningRequestOverrides(
            fieldTemplates: <String, String>{'Sentence': ''},
          ),
        ),
      );
      expect(fields['Sentence'], '');
      expect(fields['Expression'], '猫');
    });

    test('映射里没有的字段名不会多写一个字段', () {
      final Map<String, String> fields = _RenderPathRepo().renderFor(
        settings: settings,
        payload: payload(
          overrides: const MiningRequestOverrides(
            fieldTemplates: <String, String>{'Notes': '{reading}'},
          ),
        ),
      );
      expect(fields.containsKey('Notes'), isFalse);
    });

    test('手写值优先于方案模板', () {
      final Map<String, String> fields = _RenderPathRepo().renderFor(
        settings: settings,
        payload: payload(
          overrides: const MiningRequestOverrides(
            fieldTemplates: <String, String>{'Expression': '{reading}'},
            fieldValues: <String, String>{'Expression': '手写'},
          ),
        ),
      );
      expect(fields['Expression'], '手写');
    });

    test('经 wire 解析出来的 payload 同样生效（宿主真实入口）', () {
      final Map<String, String> wire = MiningRequestOverrides.attach(
        <String, String>{'expression': '猫', 'reading': 'ねこ'},
        const MiningRequestOverrides(
          fieldTemplates: <String, String>{'Expression': '{reading}'},
        ),
      );
      final AnkiMiningPayload parsed = AnkiMiningPayload.fromJson(wire);
      final Map<String, String> fields = _RenderPathRepo().renderFor(
        settings: settings,
        payload: parsed,
      );
      expect(fields['Expression'], 'ねこ');
    });
  });

  group('forRequest 换笔记类型', () {
    const AnkiNoteType vocab = AnkiNoteType(
      id: 1,
      name: 'Vocab',
      fields: <String>['Expression', 'Reading', 'Sentence'],
    );
    const AnkiNoteType kana = AnkiNoteType(
      id: 2,
      name: 'Kana',
      fields: <String>['Front', 'Sentence', 'Extra'],
    );
    const AnkiSettings settings = AnkiSettings(
      selectedNoteTypeId: 1,
      availableNoteTypes: <AnkiNoteType>[vocab, kana],
      fieldMappings: <String, String>{
        'Expression': '{expression}',
        'Reading': '{reading}',
        'Sentence': '{sentence}',
      },
    );

    test('按目标类型的字段重建映射：方案模板 > 同名映射 > 空', () {
      final AnkiSettings effective = settings.forRequest(
        const MiningRequestOverrides(
          noteTypeName: 'Kana',
          fieldTemplates: <String, String>{'Front': '{reading}'},
        ),
      );
      expect(effective.selectedNoteTypeId, 2);
      expect(effective.selectedNoteTypeName, 'Kana');
      expect(effective.fieldMappings.keys, <String>[
        'Front',
        'Sentence',
        'Extra',
      ]);
      expect(effective.fieldMappings['Front'], '{reading}');
      expect(effective.fieldMappings['Sentence'], '{sentence}');
    });

    test('点名的类型不存在 / 就是当前类型时不换类型', () {
      expect(
        settings
            .forRequest(const MiningRequestOverrides(noteTypeName: 'Gone'))
            .selectedNoteTypeId,
        1,
      );
      expect(
        identical(
          settings.forRequest(const MiningRequestOverrides(omitAudio: true)),
          settings,
        ),
        isTrue,
        reason: '不动字段 / 类型的方案原样返回同一份设置',
      );
    });

    test('noteType 随 wire 往返，算作改了笔记身份', () {
      final MiningRequestOverrides? back = MiningRequestOverrides.readFrom(
        MiningRequestOverrides.attach(<String, String>{
          'expression': '猫',
        }, const MiningRequestOverrides(noteTypeName: 'Kana')),
      );
      expect(back?.noteTypeName, 'Kana');
      expect(back?.changesNoteIdentity, isTrue);
      expect(
        const MiningRequestOverrides(omitImage: true).changesNoteIdentity,
        isFalse,
      );
    });
  });

  group('duplicateKeyFor', () {
    const AnkiSettings settings = AnkiSettings(
      selectedNoteTypeId: 1,
      availableNoteTypes: <AnkiNoteType>[
        AnkiNoteType(
          id: 1,
          name: 'Vocab',
          fields: <String>['Expression', 'Reading'],
        ),
      ],
      fieldMappings: <String, String>{
        'Expression': '{expression}',
        'Reading': '{reading}',
      },
    );

    test('一键「+」与不动第一字段的方案沿用词形', () {
      expect(settings.duplicateKeyFor('猫', 'ねこ', null), '猫');
      expect(
        settings.duplicateKeyFor(
          '猫',
          'ねこ',
          const MiningRequestOverrides(
            fieldTemplates: <String, String>{'Reading': ''},
          ),
        ),
        '猫',
      );
    });

    test('方案改了第一字段模板时按渲染结果查重', () {
      expect(
        settings.duplicateKeyFor(
          '猫',
          'ねこ',
          const MiningRequestOverrides(
            fieldTemplates: <String, String>{'Expression': '{reading}'},
          ),
        ),
        'ねこ',
      );
    });
  });
}
