import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_chain.dart' show MiningChainLicense;
import 'package:fushi/src/anki/popup_mining_settings.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/srs/srs_miner.dart' show SrsMiner;

class _Store implements AnkiSettingsStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String json) async {
    value = json;
  }
}

class _Miner implements SrsMiner {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Writer implements SrsNoteWriter {
  late SrsMiner used;
  late AnkiSettings config;

  @override
  Future<MineOutcome> mine(
    SrsMiner miner, {
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    used = miner;
    config = settings;
    return const MineOutcome.success();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const AnkiSettings _settings = AnkiSettings(
  selectedDeckId: 1,
  selectedNoteTypeId: 7,
  availableDecks: <AnkiDeck>[
    AnkiDeck(id: 1, name: 'A'),
    AnkiDeck(id: 2, name: 'B'),
  ],
  availableNoteTypes: <AnkiNoteType>[
    AnkiNoteType(id: 7, name: 'Basic', fields: <String>['Word']),
  ],
  fieldMappings: <String, String>{'Word': '{expression}'},
  cardType: CardType.word,
);
const Map<String, String> _fields = <String, String>{'expression': '猫'};
const AnkiMiningContext _ctx = AnkiMiningContext(sentence: '猫です。');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('重叠的请求各读自己的牌组、字段映射和卡型，补发不继承触发它的请求', () async {
    final AnkiConnectRepository repo = AnkiConnectRepository(
      settingsStore: _Store(),
    );
    await repo.saveSettings(_settings);
    final Completer<void> ready = Completer<void>();
    final Completer<void> resume = Completer<void>();
    final Future<AnkiSettings> pending = withPopupMiningSettings(
      repo,
      () async {
        ready.complete();
        await resume.future;
        final AnkiSettings current = await AnkiMiningSettings.detached(
          repo.loadSettings,
        );
        expect(current.selectedDeckId, 2);
        final AnkiSettings nested = await withPopupMiningSettings(
          repo,
          repo.loadSettings,
          overwrite: false,
          fields: _fields,
          suppressAcceptance: () => fail('unexpected rejection'),
        );
        expect(nested.selectedDeckId, 2);
        return repo.loadSettings();
      },
      overwrite: false,
      fields: _fields,
      suppressAcceptance: () => fail('unexpected rejection'),
    );
    await ready.future;
    await repo.saveSettings(
      _settings.copyWith(
        selectedDeckId: 2,
        fieldMappings: const <String, String>{'Word': '{sentence}'},
        cardType: CardType.sentence,
      ),
    );
    final AnkiSettings second = await withPopupMiningSettings(
      repo,
      repo.loadSettings,
      overwrite: true,
      fields: _fields,
      suppressAcceptance: () => fail('unexpected rejection'),
    );
    expect(second.selectedDeckId, 2);
    expect(second.cardType, CardType.sentence);
    expect(second.fieldMappings['Word'], '{sentence}');
    resume.complete();
    final AnkiSettings first = await pending;
    expect(first.selectedDeckId, 1);
    expect(first.cardType, CardType.word);
    expect(first.fieldMappings['Word'], '{expression}');
    expect((await repo.loadSettings()).selectedDeckId, 2);
  });

  test('未配置的本机目标不提前收下，仍经原后端返回 notConfigured', () async {
    final AnkiConnectRepository repo = AnkiConnectRepository(
      settingsStore: _Store(),
    );
    bool suppressed = false;
    final MineOutcome result = await withPopupMiningSettings(
      repo,
      () {
        expect(suppressed, isTrue);
        return repo.mineEntry(
          rawPayloadJson: jsonEncode(_fields),
          context: _ctx,
        );
      },
      overwrite: false,
      fields: _fields,
      suppressAcceptance: () => suppressed = true,
    );
    expect(result.result, MineResult.notConfigured);
  });

  test('高级制卡所选牌组可替代空默认值，覆写没有已选字段时不提前收下', () async {
    final AnkiConnectRepository repo = AnkiConnectRepository(
      settingsStore: _Store(),
    );
    await repo.saveSettings(_settings.copyWith(clearSelectedDeck: true));
    await withPopupMiningSettings(
      repo,
      repo.loadSettings,
      overwrite: false,
      fields: MiningRequestOverrides.attach(
        _fields,
        const MiningRequestOverrides(deckName: 'B'),
      ),
      suppressAcceptance: () => fail('unexpected rejection'),
    );

    await repo.saveSettings(
      _settings.withOverwriteFields('Basic', const <String>[]),
    );
    bool suppressed = false;
    await withPopupMiningSettings(
      repo,
      repo.loadSettings,
      overwrite: true,
      fields: _fields,
      suppressAcceptance: () => suppressed = true,
    );
    expect(suppressed, isTrue);
  });

  test('复习制卡器在接受时固定，写卡不再解析当前作品会话', () async {
    final AnkiConnectRepository inner = AnkiConnectRepository(
      settingsStore: _Store(),
    );
    await inner.saveSettings(_settings);
    final _Writer writer = _Writer();
    final _Miner original = _Miner();
    _Miner? current = original;
    final SrsMiningAnkiRepository repo = SrsMiningAnkiRepository(
      license: MiningChainLicense.forTesting,
      inner: inner,
      miner: () async => current,
      writer: writer,
    );
    final MineOutcome result = await withPopupMiningSettings(
      repo,
      () async {
        current = null;
        await inner.saveSettings(_settings.copyWith(selectedDeckId: 2));
        bool unavailable = false;
        final MineOutcome nested = await withPopupMiningSettings(
          repo,
          () => repo.mineEntry(
            rawPayloadJson: jsonEncode(_fields),
            context: _ctx,
          ),
          overwrite: false,
          fields: _fields,
          suppressAcceptance: () => unavailable = true,
        );
        expect(unavailable, isTrue);
        expect(nested.result, MineResult.error);
        return repo.mineEntry(
          rawPayloadJson: jsonEncode(_fields),
          context: _ctx,
        );
      },
      overwrite: false,
      fields: _fields,
      suppressAcceptance: () => fail('unexpected rejection'),
    );
    expect(result.result, MineResult.success);
    expect(writer.used, same(original));
    expect(writer.config.selectedDeckId, 1);
    bool suppressed = false;
    final MineOutcome failed = await withPopupMiningSettings(
      repo,
      () => repo.mineEntry(rawPayloadJson: jsonEncode(_fields), context: _ctx),
      overwrite: false,
      fields: _fields,
      suppressAcceptance: () => suppressed = true,
    );
    expect(suppressed, isTrue);
    expect(failed.result, MineResult.error);
  });

  test('AnkiDroid 拒绝权限后不提前收下，不重复请求权限，沿用后端错误分类', () async {
    const MethodChannel channel = MethodChannel('app.fushi.reader/anki');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final List<String> calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call.method);
      return 'denied';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final AnkiRepository repo = AnkiRepository(settingsStore: _Store());
    await repo.saveSettings(_settings);
    bool suppressed = false;
    final MineOutcome failed = await withPopupMiningSettings(
      repo,
      () {
        expect(suppressed, isTrue);
        return repo.mineEntry(
          rawPayloadJson: jsonEncode(_fields),
          context: _ctx,
        );
      },
      overwrite: false,
      fields: _fields,
      suppressAcceptance: () => suppressed = true,
    );
    expect(calls, <String>['requestAnkidroidPermissions']);
    expect(failed.errorCode, AnkiErrorCode.permissionDenied);
  });
}
