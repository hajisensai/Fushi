import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';

import 'support/per_item_multi.dart';

/// 反馈 nWWjBp3Clo：覆写已有卡时只改用户勾选的字段（按笔记类型记住）。
///
/// 预制卡组（JLPT 标注、释义等）只想让 Fushi 补句子 / 图片 / 音频：勾了的字段按
/// 渲染值写（没映射到的写空），**没勾的字段一个都不点名**——两后端都按「未给出的
/// 字段保留旧值」原样留着。没有选择时仍是 BUG-2606 的整卡替换（[overwrite_whole_card_test]）。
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
        name: 'Lapis',
        fields: <String>[
          'Expression',
          'ExpressionReading',
          'Sentence',
          'SentenceFurigana',
          'Hint',
        ],
      ),
    ],
    fieldMappings: <String, String>{
      'Expression': '{expression}',
      'ExpressionReading': '{reading}',
      'Sentence': '{sentence}',
    },
    tags: 'mine',
    allowDupes: true,
  );

  const AnkiMiningContext context = AnkiMiningContext(
    sentence: 'ひょっとして これも クロウカードの仕業でしょうか？',
    source: AnkiMiningSource.book,
    bookTitleTag: 'Cardcaptor',
  );

  Map<String, String> lapisNote() => <String, String>{
    'Expression': '仕業',
    'ExpressionReading': 'しわざ',
    'Sentence': '旧句',
    'SentenceFurigana': '妖怪[ようかい]のしわざのようです。',
    'Hint': 'JLPT N1',
  };

  group('AnkiSettings 覆写字段选择', () {
    test('缺省 = 每种笔记类型都覆写全部字段', () {
      const AnkiSettings s = AnkiSettings();
      expect(s.overwriteFieldsFor('Lapis'), isNull);
      expect(s.overwriteFieldsFor(null), isNull);
    });

    test('按笔记类型记住；null 选择 = 删掉条目回到全部字段；空选择 = 一个都不写', () {
      final AnkiSettings s = const AnkiSettings()
          .withOverwriteFields('Lapis', <String>['Sentence', 'Picture'])
          .withOverwriteFields('Basic', <String>['Back']);
      expect(s.overwriteFieldsFor('Lapis'), <String>{'Sentence', 'Picture'});
      expect(s.overwriteFieldsFor('Basic'), <String>{'Back'});
      expect(s.overwriteFieldsFor('Other'), isNull);

      final AnkiSettings cleared = s
          .withOverwriteFields('Lapis', null)
          .withOverwriteFields('Basic', const <String>[]);
      expect(cleared.overwriteFieldsFor('Lapis'), isNull);
      // 拍板 lt2wobUYfE：「全部字段」取消全选 = 空选择，要记住，不能退回整卡替换。
      expect(cleared.overwriteFieldsFor('Basic'), isEmpty);
      expect(cleared.overwriteFieldsByNoteType, <String, List<String>>{
        'Basic': <String>[],
      });
    });

    test('toJson / fromJson 往返（含空选择）；坏形状容错成「全部字段」', () {
      final AnkiSettings s = const AnkiSettings().withOverwriteFields(
        'Lapis',
        <String>['Sentence', 'Picture'],
      );
      final AnkiSettings back = AnkiSettings.fromJson(
        jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>,
      );
      expect(back.overwriteFieldsFor('Lapis'), <String>{'Sentence', 'Picture'});

      final AnkiSettings none = AnkiSettings.fromJson(
        jsonDecode(
              jsonEncode(
                const AnkiSettings()
                    .withOverwriteFields('Lapis', const <String>[])
                    .toJson(),
              ),
            )
            as Map<String, dynamic>,
      );
      expect(none.overwriteFieldsFor('Lapis'), isEmpty);
      expect(none.overwriteFieldsFor('Basic'), isNull);

      expect(overwriteFieldsByNoteTypeFromJson(null), isEmpty);
      expect(overwriteFieldsByNoteTypeFromJson('x'), isEmpty);
      expect(
        overwriteFieldsByNoteTypeFromJson(<String, Object?>{
          'Lapis': <Object?>['Sentence', 3, ''],
          'Empty': <Object?>[],
          'Bad': 'Sentence',
        }),
        <String, List<String>>{
          'Lapis': <String>['Sentence'],
          'Empty': <String>[],
        },
      );
    });

    test('rejectNoOverwriteFieldsSelectedOutcome：只拦空选择', () {
      expect(rejectNoOverwriteFieldsSelectedOutcome(null), isNull);
      expect(rejectNoOverwriteFieldsSelectedOutcome(<String>{'Hint'}), isNull);
      final MineOutcome? none = rejectNoOverwriteFieldsSelectedOutcome(
        <String>{},
      );
      expect(none?.result, MineResult.error);
      expect(none?.errorCode, AnkiErrorCode.overwriteNoFieldsSelected);
      expect(isFieldMappingConfigError(none?.errorCode), isFalse);
    });
  });

  group('AnkiConnect 只覆写勾选的字段', () {
    test('只点名勾选的字段：映射的写渲染值，没映射的写空；没勾的不送', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Lapis'
        ..existingFields = lapisNote();
      final MineOutcome outcome =
          await _ConfiguredConnectRepo(
            service: service,
            settings: settings().withOverwriteFields('Lapis', <String>[
              'Sentence',
              'SentenceFurigana',
            ]),
          ).updateMinedNote(
            note: _connectNote(888),
            rawPayloadJson: kPayload,
            context: context,
          );

      expect(outcome.result, MineResult.success);
      final Map<String, String> sent = service.updateCalls.single.fields;
      expect(sent, <String, String>{
        'Sentence': context.sentence,
        'SentenceFurigana': '',
      });
      expect(
        sent.containsKey('Hint'),
        isFalse,
        reason: '没勾的字段（JLPT 标注）不点名，Anki 保留旧值',
      );
      // 标签照旧只增不减（用户原有标签由 addTags 语义保留）。
      expect(service.addTagsCalls, hasLength(1));
    });

    test('别的笔记类型的选择不影响这张卡：仍整卡替换', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Lapis'
        ..existingFields = lapisNote();
      await _ConfiguredConnectRepo(
        service: service,
        settings: settings().withOverwriteFields('Basic', <String>['Back']),
      ).updateMinedNote(
        note: _connectNote(888),
        rawPayloadJson: kPayload,
        context: context,
      );

      expect(
        service.updateCalls.single.fields.keys.toSet(),
        lapisNote().keys.toSet(),
      );
    });

    test('勾的字段这次全空 → 拒绝（overwriteFieldsEmpty），不写字段不打标签', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Lapis'
        ..existingFields = lapisNote();
      final MineOutcome outcome =
          await _ConfiguredConnectRepo(
            service: service,
            settings: settings().withOverwriteFields('Lapis', <String>[
              'SentenceFurigana',
              'Hint',
            ]),
          ).updateMinedNote(
            note: _connectNote(888),
            rawPayloadJson: kPayload,
            context: context,
          );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.overwriteFieldsEmpty);
      expect(isFieldMappingConfigError(outcome.errorCode), isFalse);
      expect(service.updateCalls, isEmpty);
      expect(service.addTagsCalls, isEmpty);
    });

    test('勾的字段一个都不在这张卡上（字段改过名）→ 拒绝，不退回整卡替换', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Lapis'
        ..existingFields = lapisNote();
      final MineOutcome outcome =
          await _ConfiguredConnectRepo(
            service: service,
            settings: settings().withOverwriteFields('Lapis', <String>[
              'OldSentenceName',
            ]),
          ).updateMinedNote(
            note: _connectNote(888),
            rawPayloadJson: kPayload,
            context: context,
          );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.overwriteFieldsEmpty);
      expect(service.updateCalls, isEmpty);
    });

    test('一个字段都没勾 → 拒绝（overwriteNoFieldsSelected），不写字段不打标签', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Lapis'
        ..existingFields = lapisNote();
      final MineOutcome outcome =
          await _ConfiguredConnectRepo(
            service: service,
            settings: settings().withOverwriteFields('Lapis', const <String>[]),
          ).updateMinedNote(
            note: _connectNote(888),
            rawPayloadJson: kPayload,
            context: context,
          );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.overwriteNoFieldsSelected);
      expect(service.updateCalls, isEmpty);
      expect(service.addTagsCalls, isEmpty);
    });

    test('选择器取键 = 覆写取键：按这张卡自己的 modelName，不是当前选中的笔记类型', () async {
      final _RecordingService service = _RecordingService()
        ..noteModelName = 'Basic'
        ..existingFields = <String, String>{'Front': '仕業', 'Back': 'x'};
      final _ConfiguredConnectRepo repo = _ConfiguredConnectRepo(
        service: service,
        settings: settings(),
      );
      expect(await repo.overwriteNoteTypeName(_connectNote(888)), 'Basic');

      // 卡读不到 → 退回当前选中的笔记类型。
      service.existingFields = null;
      expect(await repo.overwriteNoteTypeName(_connectNote(888)), 'Lapis');
    });
  });

  group('AnkiDroid 只覆写勾选的字段', () {
    const MethodChannel channel = FushiChannels.anki;

    test('只点名勾选的字段 + clearUnspecified:false，native 保留其余字段', () async {
      final List<MethodCall> calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method == 'requestAnkidroidPermissions') return true;
            calls.add(call);
            if (call.method == 'updateNoteFields') return null;
            fail('unexpected channel call: ${call.method}');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final MineOutcome outcome =
          await _ConfiguredDroidRepo(
            settings().withOverwriteFields('Lapis', <String>[
              'Sentence',
              'SentenceFurigana',
            ]),
          ).updateMinedNote(
            note: _droidNote(42),
            rawPayloadJson: kPayload,
            context: context,
          );

      expect(outcome.result, MineResult.success);
      final Map<String, dynamic> args = Map<String, dynamic>.from(
        calls.single.arguments as Map,
      );
      expect(args['clearUnspecified'], isFalse);
      expect(
        Map<String, String>.from(args['fieldValues'] as Map),
        <String, String>{'Sentence': context.sentence, 'SentenceFurigana': ''},
      );
    });

    test('一个字段都没勾 → 拒绝（overwriteNoFieldsSelected），不调 native 写卡', () async {
      final List<MethodCall> calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method == 'requestAnkidroidPermissions') return true;
            calls.add(call);
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final MineOutcome outcome =
          await _ConfiguredDroidRepo(
            settings().withOverwriteFields('Lapis', const <String>[]),
          ).updateMinedNote(
            note: _droidNote(42),
            rawPayloadJson: kPayload,
            context: context,
          );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.overwriteNoFieldsSelected);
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
