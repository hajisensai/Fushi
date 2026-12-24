import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'support/ankidroid_channel_fakes.dart';
import 'support/per_item_multi.dart';

// 制卡按钮点名的笔记类型在当前 Anki 里没有时，卡留在设置的笔记类型上——成功结果必须带回
// MineOutcome.noteTypeFallback（判定只在 AnkiSettings.noteTypeFallbackFor），界面据此提示，
// 而不是让用户以为按钮生效了。

class _RecordingAnkiConnectService extends AnkiConnectService
    with PerItemMulti {
  /// 拍板台 pr5240a：制卡 / 按句柄操作前问当前 profile；不覆写就打真 localhost:8765。
  @override
  Future<String> activeProfile() async => 'User 1';
  final List<String> models = <String>[];

  @override
  Future<bool> mediaFileExists(String filename) async => false;

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async {}

  @override
  Future<int?> addNote({
    required String deckName,
    required String modelName,
    required Map<String, String> fields,
    List<String>? tags,
    Map<String, String>? mediaFiles,
    bool allowDuplicate = false,
    AnkiDuplicateScope duplicateScope = AnkiDuplicateScope.deck,
  }) async {
    models.add(modelName);
    return 42;
  }
}

class _ConfiguredAnkiConnectRepository extends AnkiConnectRepository {
  _ConfiguredAnkiConnectRepository({
    required AnkiConnectService service,
    required this.settings,
  }) : super(service: service);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

class _ConfiguredAnkiRepository extends AnkiRepository {
  _ConfiguredAnkiRepository(this.settings);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

AnkiSettings _settings() => const AnkiSettings(
  selectedDeckId: 1,
  selectedDeckName: 'Mining',
  selectedNoteTypeId: 2,
  selectedNoteTypeName: 'Fushi',
  availableDecks: <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
  availableNoteTypes: <AnkiNoteType>[
    AnkiNoteType(id: 2, name: 'Fushi', fields: <String>['Expression']),
    AnkiNoteType(id: 3, name: 'Other', fields: <String>['Expression']),
  ],
  fieldMappings: <String, String>{'Expression': '{expression}'},
  allowDupes: true,
);

String _payload(String? noteType) => jsonEncode(<String, Object?>{
  'expression': '勉強',
  'reading': 'べんきょう',
  if (noteType != null)
    MiningRequestOverrides.wireKey: jsonEncode(
      MiningRequestOverrides(noteTypeName: noteType).toJson(),
    ),
});

void main() {
  group('AnkiConnect mineEntry', () {
    for (final (String? named, String model, String? fallback)
        in <(String?, String, String?)>[
          ('Fushi audio', 'Fushi', 'Fushi audio'),
          ('Other', 'Other', null),
          (null, 'Fushi', null),
        ]) {
      test(
        'button note type $named → model $model, fallback $fallback',
        () async {
          final _RecordingAnkiConnectService service =
              _RecordingAnkiConnectService();
          final MineOutcome outcome =
              await _ConfiguredAnkiConnectRepository(
                service: service,
                settings: _settings(),
              ).mineEntry(
                rawPayloadJson: _payload(named),
                context: const AnkiMiningContext(sentence: ''),
              );
          expect(
            outcome.result,
            MineResult.success,
            reason: outcome.errorDetail,
          );
          expect(service.models, <String>[model]);
          expect(outcome.noteTypeFallback, fallback);
        },
      );
    }
  });

  test('AnkiDroid mineEntry reports the fallback the same way', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const MethodChannel channel = FushiChannels.anki;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          switch (call.method) {
            case 'requestAnkidroidPermissions':
              return true;
            case 'addNote':
              return ankiDroidAddNoteReply(42);
            default:
              fail('Unexpected AnkiDroid channel call: ${call.method}');
          }
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    final MineOutcome outcome = await _ConfiguredAnkiRepository(_settings())
        .mineEntry(
          rawPayloadJson: _payload('Fushi audio'),
          context: const AnkiMiningContext(sentence: ''),
        );
    expect(outcome.result, MineResult.success, reason: outcome.errorDetail);
    expect(outcome.noteTypeFallback, 'Fushi audio');
  });
}
