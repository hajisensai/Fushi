import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';

import 'support/per_item_multi.dart';

/// 反馈 u1ikGj0ams：点已有卡时「追加语境」——把这次的例句 / 图 / 音频写进笔记类型的
/// 下一个空编号槽（`Sentence1` → `Sentence2`），原有内容与没编号的字段一个都不动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String kPayload = '{"expression":"仕業","reading":"しわざ"}';

  AnkiSettings settings() => const AnkiSettings(
    selectedDeckId: 1,
    selectedNoteTypeId: 2,
    availableDecks: <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
    availableNoteTypes: <AnkiNoteType>[
      AnkiNoteType(
        id: 2,
        name: 'Multi',
        fields: <String>[
          'Expression',
          'Sentence1',
          'Picture1',
          'Sentence2',
          'Picture2',
          'Sentence3',
        ],
      ),
    ],
    fieldMappings: <String, String>{
      'Expression': '{expression}',
      'Sentence1': '{sentence}',
      'Picture1': '{card-image}',
    },
    tags: 'mine',
    allowDupes: true,
  );

  const AnkiMiningContext context = AnkiMiningContext(
    sentence: 'これも クロウカードの仕業でしょうか？',
    source: AnkiMiningSource.book,
    bookTitleTag: 'Cardcaptor',
  );

  Map<String, String> note({
    String sentence2 = '',
    String picture2 = '',
    String sentence3 = '',
  }) => <String, String>{
    'Expression': '仕業',
    'Sentence1': '旧句',
    'Picture1': '<img src="old.jpg">',
    'Sentence2': sentence2,
    'Picture2': picture2,
    'Sentence3': sentence3,
  };

  group('槽族判定', () {
    test('带编号的映射字段：同词干、编号更大的字段是它的后续槽', () {
      final AnkiContextSlotFamily? family = contextSlotFamilyOf(
        'Sentence1',
        <String>['Sentence1', 'Sentence3', 'Sentence2', 'SentenceFurigana'],
      );
      expect(family?.fieldBySlot, <int, String>{
        1: 'Sentence1',
        2: 'Sentence2',
        3: 'Sentence3',
      });
    });

    test('不带编号的映射字段算 1 号槽，后续槽允许一个分隔符', () {
      expect(
        contextSlotFamilyOf('Sentence', <String>[
          'Sentence',
          'Sentence2',
          'Sentence_3',
          'Sentence 4',
        ])?.fieldBySlot,
        <int, String>{
          1: 'Sentence',
          2: 'Sentence2',
          3: 'Sentence_3',
          4: 'Sentence 4',
        },
      );
    });

    test('没有编号兄弟的字段不成槽族', () {
      expect(
        contextSlotFamilyOf('Expression', <String>['Expression', 'Reading']),
        isNull,
      );
      expect(
        contextSlotFamilyOf('Sentence', <String>[
          'Sentence',
          'SentenceFurigana',
        ]),
        isNull,
      );
      // 只有编号更小的兄弟：没有「下一个」槽。
      expect(
        contextSlotFamilyOf('Sentence2', <String>['Sentence1', 'Sentence2']),
        isNull,
      );
    });

    test('hasContextSlots：笔记类型有没有任何一组编号字段', () {
      expect(hasContextSlots(note().keys), isTrue);
      expect(
        hasContextSlots(<String>['Expression', 'Sentence', 'Picture']),
        isFalse,
      );
    });

    test('字段值算不算空：编辑器留下的 <br> / &nbsp; 算空，图片与音频不算', () {
      expect(isBlankAnkiFieldValue(null), isTrue);
      expect(isBlankAnkiFieldValue(' <br> <div></div>&nbsp;'), isTrue);
      expect(isBlankAnkiFieldValue('<img src="a.jpg">'), isFalse);
      expect(isBlankAnkiFieldValue('[sound:a.mp3]'), isFalse);
      expect(isBlankAnkiFieldValue('句'), isFalse);
    });
  });

  group('planAppendContext', () {
    const Map<String, String> rendered = <String, String>{
      'Expression': '仕業',
      'Sentence1': '新句',
      'Picture1': '<img src="new.jpg">',
    };

    test('1 号槽已有内容 → 写进 2 号槽，只点名槽里的字段', () {
      final AnkiAppendContextPlan plan = planAppendContext(
        existingFields: note(),
        rendered: rendered,
      );
      expect(plan, isA<AnkiAppendContextWrite>());
      final AnkiAppendContextWrite write = plan as AnkiAppendContextWrite;
      expect(write.slot, 2);
      expect(write.fields, <String, String>{
        'Sentence2': '新句',
        'Picture2': '<img src="new.jpg">',
      });
    });

    test('1 号槽本身是空的 → 写 1 号槽', () {
      final AnkiAppendContextPlan plan = planAppendContext(
        existingFields: <String, String>{
          ...note(),
          'Sentence1': '<br>',
          'Picture1': '',
        },
        rendered: rendered,
      );
      expect((plan as AnkiAppendContextWrite).slot, 1);
      expect(plan.fields.keys, <String>['Sentence1', 'Picture1']);
    });

    test('槽里只要有一个字段填过就算占用（只有图也算）', () {
      final AnkiAppendContextPlan plan = planAppendContext(
        existingFields: note(picture2: '<img src="two.jpg">'),
        rendered: rendered,
      );
      final AnkiAppendContextWrite write = plan as AnkiAppendContextWrite;
      expect(write.slot, 3);
      // 3 号槽没有 Picture3：图片这次没处放，只写句子。
      expect(write.fields, <String, String>{'Sentence3': '新句'});
    });

    test('这次没内容的槽族不点名（没截图就不写 Picture2）', () {
      final AnkiAppendContextPlan plan = planAppendContext(
        existingFields: note(),
        rendered: <String, String>{...rendered, 'Picture1': ''},
      );
      expect((plan as AnkiAppendContextWrite).fields, <String, String>{
        'Sentence2': '新句',
      });
    });

    test('槽都满了 → 拒绝（appendContextSlotsFull）', () {
      final AnkiAppendContextPlan plan = planAppendContext(
        existingFields: note(sentence2: '二', sentence3: '三'),
        rendered: rendered,
      );
      expect(
        (plan as AnkiAppendContextRejected).errorCode,
        AnkiErrorCode.appendContextSlotsFull,
      );
    });

    test('映射字段没有编号兄弟 → 拒绝（appendContextNoSlots）', () {
      final AnkiAppendContextPlan plan = planAppendContext(
        existingFields: <String, String>{'Expression': '仕業', 'Sentence': '旧'},
        rendered: <String, String>{'Expression': '仕業', 'Sentence': '新'},
      );
      expect(
        (plan as AnkiAppendContextRejected).errorCode,
        AnkiErrorCode.appendContextNoSlots,
      );
    });

    test('要进槽的字段这次全空 → 拒绝（appendContextEmpty）', () {
      final AnkiAppendContextPlan plan = planAppendContext(
        existingFields: note(),
        rendered: <String, String>{
          'Expression': '仕業',
          'Sentence1': '',
          'Picture1': '',
        },
      );
      final AnkiAppendContextRejected rejected =
          plan as AnkiAppendContextRejected;
      expect(rejected.errorCode, AnkiErrorCode.appendContextEmpty);
      expect(isFieldMappingConfigError(rejected.errorCode), isFalse);
    });
  });

  group('AnkiSettings 追加语境', () {
    test('缺省 = 每种笔记类型都是覆写；按笔记类型开关并随 JSON 往返', () {
      const AnkiSettings s = AnkiSettings();
      expect(s.appendsContextFor('Multi'), isFalse);
      expect(s.appendsContextFor(null), isFalse);

      final AnkiSettings on = s.withAppendContext('Multi', append: true);
      expect(on.appendsContextFor('Multi'), isTrue);
      expect(on.appendsContextFor('Lapis'), isFalse);
      final AnkiSettings restored = AnkiSettings.fromJson(
        jsonDecode(jsonEncode(on.toJson())) as Map<String, dynamic>,
      );
      expect(restored.appendsContextFor('Multi'), isTrue);

      expect(
        on.withAppendContext('Multi', append: false).appendContextNoteTypes,
        isEmpty,
      );
    });

    test('旧存档没有这个键 / 形状不对 → 空', () {
      expect(appendContextNoteTypesFromJson(null), isEmpty);
      expect(appendContextNoteTypesFromJson('x'), isEmpty);
      expect(
        appendContextNoteTypesFromJson(<Object?>['Multi', 3, '', 'Multi']),
        <String>['Multi'],
      );
    });
  });

  group('AnkiConnect 追加语境', () {
    test('写进下一个空槽；原槽与没编号的字段不点名；标签照加', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Multi'
        ..existingFields = note();
      final MineOutcome outcome =
          await _ConfiguredConnectRepo(
            service: service,
            settings: settings().withAppendContext('Multi', append: true),
          ).updateMinedNote(
            note: _connectNote(888),
            rawPayloadJson: kPayload,
            context: context,
          );

      expect(outcome.result, MineResult.success);
      expect(service.updateCalls.single.fields, <String, String>{
        'Sentence2': context.sentence,
      });
      expect(service.addTagsCalls, hasLength(1));
    });

    test('追加语境不看「覆写哪些字段」：空选择也不拦', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Multi'
        ..existingFields = note();
      final MineOutcome outcome =
          await _ConfiguredConnectRepo(
            service: service,
            settings: settings()
                .withOverwriteFields('Multi', const <String>[])
                .withAppendContext('Multi', append: true),
          ).updateMinedNote(
            note: _connectNote(888),
            rawPayloadJson: kPayload,
            context: context,
          );
      expect(outcome.result, MineResult.success);
      expect(service.updateCalls.single.fields.keys, <String>['Sentence2']);
    });

    test('槽满 → 拒绝，不写字段不打标签', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Multi'
        ..existingFields = note(sentence2: '二', sentence3: '三');
      final MineOutcome outcome =
          await _ConfiguredConnectRepo(
            service: service,
            settings: settings().withAppendContext('Multi', append: true),
          ).updateMinedNote(
            note: _connectNote(888),
            rawPayloadJson: kPayload,
            context: context,
          );
      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.appendContextSlotsFull);
      expect(service.updateCalls, isEmpty);
      expect(service.addTagsCalls, isEmpty);
    });

    test('没开追加语境的笔记类型照旧整卡覆写', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Multi'
        ..existingFields = note();
      await _ConfiguredConnectRepo(
        service: service,
        settings: settings().withAppendContext('Other', append: true),
      ).updateMinedNote(
        note: _connectNote(888),
        rawPayloadJson: kPayload,
        context: context,
      );
      expect(
        service.updateCalls.single.fields.keys.toSet(),
        note().keys.toSet(),
      );
    });
  });

  group('AnkiDroid 追加语境', () {
    const MethodChannel channel = FushiChannels.anki;

    Future<List<MethodCall>> run(
      Map<String, String>? existing,
      void Function(MineOutcome outcome) check,
    ) async {
      final List<MethodCall> calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method == 'requestAnkidroidPermissions') return true;
            calls.add(call);
            if (call.method == 'notesInfo') return existing;
            if (call.method == 'updateNoteFields') return null;
            fail('unexpected channel call: ${call.method}');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      check(
        await _ConfiguredDroidRepo(
          settings().withAppendContext('Multi', append: true),
        ).updateMinedNote(
          note: _droidNote(42),
          rawPayloadJson: kPayload,
          context: context,
        ),
      );
      return calls;
    }

    test('回读现有字段找空槽，只点名槽字段 + clearUnspecified:false', () async {
      final List<MethodCall> calls = await run(
        note(),
        (MineOutcome outcome) => expect(outcome.result, MineResult.success),
      );
      final Map<String, dynamic> args = Map<String, dynamic>.from(
        calls
                .singleWhere((MethodCall c) => c.method == 'updateNoteFields')
                .arguments
            as Map,
      );
      expect(args['clearUnspecified'], isFalse);
      expect(
        Map<String, String>.from(args['fieldValues'] as Map),
        <String, String>{'Sentence2': context.sentence},
      );
    });

    test('现有字段读不到 → 明确失败，不盲写', () async {
      final List<MethodCall> calls = await run(
        null,
        (MineOutcome outcome) => expect(outcome.result, MineResult.error),
      );
      expect(
        calls.where((MethodCall c) => c.method == 'updateNoteFields'),
        isEmpty,
      );
    });
  });
}

class _RecordingService extends AnkiConnectService with PerItemMulti {
  /// 拍板台 pr5240a：句柄核对问当前 profile；不覆写就打真 localhost:8765。
  @override
  Future<String> activeProfile() async => 'User 1';
  _RecordingService();

  Map<String, String>? existingFields = <String, String>{};
  String? noteModelName;
  final List<({int noteId, Map<String, String> fields})> updateCalls =
      <({int noteId, Map<String, String> fields})>[];
  final List<({int noteId, List<String> tags})> addTagsCalls =
      <({int noteId, List<String> tags})>[];

  @override
  Future<bool> mediaFileExists(String filename) async => false;

  @override
  Future<AnkiConnectNoteInfo?> noteInfo(int noteId) async {
    final Map<String, String>? fields = existingFields;
    if (fields == null) return null;
    return (modelName: noteModelName, fields: fields);
  }

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async {}

  @override
  Future<void> updateNoteFields(int noteId, Map<String, String> fields) async {
    updateCalls.add((noteId: noteId, fields: Map<String, String>.from(fields)));
  }

  @override
  Future<void> addTags(int noteId, List<String> tags) async {
    addTagsCalls.add((noteId: noteId, tags: List<String>.from(tags)));
  }
}

class _ConfiguredConnectRepo extends AnkiConnectRepository {
  _ConfiguredConnectRepo({
    required AnkiConnectService service,
    required this.settings,
  }) : super(service: service);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

class _ConfiguredDroidRepo extends AnkiRepository {
  _ConfiguredDroidRepo(this.settings);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

/// 拍板台 pr5240a：AnkiConnect 默认服务（localhost:8765）上 profile「User 1」那份收藏的句柄。
AnkiNoteHandle _connectNote(int id) => AnkiNoteHandle(
  collection: AnkiNoteHandle.ankiConnectCollection(
    host: 'localhost',
    port: 8765,
    profile: 'User 1',
  ),
  noteId: id,
);

/// 拍板台 pr5240a：AnkiDroid 默认包名那份收藏的句柄。
AnkiNoteHandle _droidNote(int id) =>
    AnkiNoteHandle(collection: 'com.ichi2.anki', noteId: id);
