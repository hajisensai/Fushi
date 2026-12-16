import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart'
    show CrossAppAudioSnapshot;
import 'package:fushi/src/mining/galgame_audio_source.dart' show GalAudioSlice;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_anki/fushi_anki.dart';

import '../helpers/mining_app_model.dart';
import '../mining/fake_loopback_native.dart';
import '../helpers/real_until.dart';

/// BUG-730 — BEHAVIOURAL test (not source-scan): drives the REAL app-external
/// mine bridge (`maybeHandleOverlayDeferredBridge` → `_handleMineBridge` →
/// `_mineEntry` → `resolveMineSentence` → `repo.mineEntry`) and asserts the
/// captured sentence that reaches `AnkiMiningContext.sentence` is the surface's
/// clipboard/UIA sentence. Needs no dictionary, no overlay window, and no live
/// Anki backend: a real [AppModel] is constructed with desktop services and a
/// capturing repo, then the exact JS `mineEntry` message is fed through the
/// production handler. This is the runtime proof that the fix moves the
/// clipboard text onto the mined card's {sentence} field (the one thing that was
/// broken); the full visible-window + real-Anki gate stays manual.
class _CapturingAnkiRepo extends BaseAnkiRepository {
  AnkiMiningContext? captured;
  String? capturedPayloadJson;

  /// 制卡那一刻句子音频文件在不在（后端要从它拷媒体）。
  bool? sentenceAudioExisted;

  /// 卡型有字段要 `{sentence-audio}`：句子音频只在落点有字段接时才抽（反馈
  /// fvCxyVxE9l，[BaseAnkiRepository.wantsSentenceAudio]），跨应用语音的用例要的就是
  /// 「用户映射了句子音频」这一前提。
  @override
  Future<AnkiSettings> loadSettings() async => const AnkiSettings(
    fieldMappings: <String, String>{
      'Sentence': '{sentence}',
      'SentenceAudio': '{sentence-audio}',
    },
  );

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    captured = context;
    capturedPayloadJson = rawPayloadJson;
    final String? audio = context.sentenceAudioPath;
    sentenceAudioExisted = audio == null ? null : File(audio).existsSync();
    // result != success → `_mineEntry` skips `recordOverlayMinedStats` (no DB touch).
    return MineOutcome.failure('capture');
  }

  @override
  Future<Map<String, String>?> noteFields(AnkiNoteHandle note) async => null;
  @override
  Future<bool> openNoteInAnki(AnkiNoteHandle note) async => false;
  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('stub');
  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;
  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;
  @override
  Future<bool> createDeck(String name) async => false;
}

AppModel _desktopModel(_CapturingAnkiRepo repo) => appModelMiningTo(repo);

Map<String, Object?> _mineMessage(
  Map<String, Object?> fields, {
  int bridgeId = 7,
}) => <String, Object?>{
  '__bridgeId': bridgeId,
  'args': <Object?>[fields],
};

Future<void> _pumpUntil(bool Function() done) async {
  await untilReal(done, what: 'done()');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('clipboard sentence context reaches AnkiMiningContext.sentence', () async {
    final _CapturingAnkiRepo repo = _CapturingAnkiRepo();
    const String clipboard = '今日は真剣勝負だ、負けられない。';
    int? repliedId;

    final bool handled = maybeHandleOverlayDeferredBridge(
      model: _desktopModel(repo),
      handler: PopupBridge.mineEntry,
      message: _mineMessage(<String, Object?>{
        'expression': '勝負',
        'reading': 'しょうぶ',
        'matched': '勝負',
        'dictionaryMedia': '',
        // JS never sends `sentence` for these surfaces (the bug): omitted here.
      }),
      resolveBridge: (int id, Object? value) async => repliedId = id,
      sentenceContext: clipboard,
    );

    expect(handled, isTrue, reason: 'mineEntry 必须被共享桥接管');
    await _pumpUntil(() => repo.captured != null);

    expect(repo.captured, isNotNull, reason: '制卡桥必须真的调到 repo.mineEntry');
    expect(
      repo.captured!.sentence,
      clipboard,
      reason: 'BUG-730：剪贴板整句必须落到卡片 {sentence}（过去恒空）',
    );
    expect(repo.captured!.source, AnkiMiningSource.book);
    expect(repliedId, 7, reason: '制卡结果必须经 resolveBridge 回传（➕ 不挂）');
  });

  test('a JS-provided sentence still wins over the surface context', () async {
    final _CapturingAnkiRepo repo = _CapturingAnkiRepo();

    maybeHandleOverlayDeferredBridge(
      model: _desktopModel(repo),
      handler: PopupBridge.mineEntry,
      message: _mineMessage(<String, Object?>{
        'expression': '勝負',
        'sentence': 'JS が明示的に送った文',
        'dictionaryMedia': '',
      }),
      resolveBridge: (int id, Object? value) async {},
      sentenceContext: 'クリップボードの文（使われないはず）',
    );

    await _pumpUntil(() => repo.captured != null);
    expect(
      repo.captured!.sentence,
      'JS が明示的に送った文',
      reason: 'JS 非空 sentence 优先，context 只是兜底（future-proof）',
    );
  });

  test('empty context + no JS sentence -> empty (never crashes)', () async {
    final _CapturingAnkiRepo repo = _CapturingAnkiRepo();

    maybeHandleOverlayDeferredBridge(
      model: _desktopModel(repo),
      handler: PopupBridge.mineEntry,
      message: _mineMessage(<String, Object?>{
        'expression': '勝負',
        'dictionaryMedia': '',
      }),
      resolveBridge: (int id, Object? value) async {},
      sentenceContext: '',
    );

    await _pumpUntil(() => repo.captured != null);
    expect(repo.captured!.sentence, '');
  });

  test('Hook mining delegate receives the current lookup payload', () async {
    final _CapturingAnkiRepo repo = _CapturingAnkiRepo();
    Map<String, String>? delegatedFields;
    Object? reply;

    final bool handled = maybeHandleOverlayDeferredBridge(
      model: _desktopModel(repo),
      handler: PopupBridge.mineEntry,
      message: _mineMessage(<String, Object?>{
        'expression': '化け物',
        'reading': 'ばけもの',
        'dictionaryMedia': '',
      }),
      resolveBridge: (int id, Object? value) async => reply = value,
      sentenceContext: '浮窗中的完整台词',
      miningHandler:
          ({
            required Map<String, String> fields,
            AnkiNoteHandle? updateNote,
          }) async {
            delegatedFields = fields;
            expect(updateNote, isNull);
            return const <String, Object?>{
              'ankiConnect': false,
              'noteId': null,
            };
          },
    );

    expect(handled, isTrue);
    await _pumpUntil(() => delegatedFields != null && reply != null);
    expect(delegatedFields?['expression'], '化け物');
    expect(
      repo.captured,
      isNull,
      reason: 'the generic clipboard mining path must be bypassed',
    );
    expect(reply, isA<Map<String, Object?>>());
  });

  test('Hook mining delegate receives update note id', () async {
    final _CapturingAnkiRepo repo = _CapturingAnkiRepo();
    AnkiNoteHandle? delegatedNote;
    bool replied = false;

    maybeHandleOverlayDeferredBridge(
      model: _desktopModel(repo),
      handler: PopupBridge.updateEntry,
      message: <String, Object?>{
        '__bridgeId': 8,
        'args': <Object?>[
          <String, Object?>{
            'noteId': 731,
            'noteCollection': 'ankiconnect:localhost:8765/User 1',
            'fields': <String, Object?>{
              'expression': '怪物',
              'dictionaryMedia': '',
            },
          },
        ],
      },
      resolveBridge: (int id, Object? value) async => replied = true,
      miningHandler:
          ({
            required Map<String, String> fields,
            AnkiNoteHandle? updateNote,
          }) async {
            delegatedNote = updateNote;
            return const <String, Object?>{
              'ankiConnect': false,
              'noteId': null,
            };
          },
    );

    await _pumpUntil(() => delegatedNote != null && replied);
    // 弹窗送回的整个句柄原样交给委托（拍板台 pr5240a）。
    expect(
      delegatedNote,
      const AnkiNoteHandle(
        collection: 'ankiconnect:localhost:8765/User 1',
        noteId: 731,
      ),
    );
    expect(repo.captured, isNull);
  });

  // 拍板 design-cross-app-audio-desktop：电脑端应用外查词制卡带查词前最后一句语音。
  group('cross-app sentence audio (desktop)', () {
    const MethodChannel loopback = MethodChannel('test/overlay_loopback');
    late FakeLoopbackNative native;
    late CrossAppAudioCapture capture;

    setUp(() async {
      native = FakeLoopbackNative(loopback)..install();
      capture = CrossAppAudioCapture.forTesting(
        const MethodChannel('test/overlay_cross_app_audio'),
        desktopLoopbackChannel: loopback,
        desktopEncoder: (GalAudioSlice clip, String outputPath) async {
          await File(outputPath).writeAsBytes(<int>[1, 2, 3]);
          return true;
        },
      );
      CrossAppAudioCapture.debugInstance = capture;
      expect((await capture.start()).running, isTrue);
    });

    tearDown(() async {
      await capture.stop();
      CrossAppAudioCapture.debugInstance = null;
      native.uninstall();
    });

    Map<String, Object?> fields() => <String, Object?>{
      'expression': '勝負',
      'reading': 'しょうぶ',
      'matched': '勝負',
      'dictionaryMedia': '',
    };

    test(
      'the lookup-time snapshot reaches AnkiMiningContext.sentenceAudioPath',
      () async {
        final _CapturingAnkiRepo repo = _CapturingAnkiRepo();
        bool replied = false;
        maybeHandleOverlayDeferredBridge(
          model: _desktopModel(repo),
          handler: PopupBridge.mineEntry,
          message: _mineMessage(fields()),
          resolveBridge: (int id, Object? value) async => replied = true,
          sentenceContext: '今日は真剣勝負だ。',
          sentenceAudio: capture.snapshot(),
        );
        await _pumpUntil(() => repo.captured != null && replied);
        final String? audio = repo.captured?.sentenceAudioPath;
        expect(audio, isNotNull, reason: '应用外查词制卡必须带上跨应用语音');
        expect(repo.sentenceAudioExisted, isTrue);
        await _pumpUntil(() => !File(audio!).existsSync());
        expect(File(audio!).existsSync(), isFalse, reason: '制完删临时句子音频');
      },
    );

    test('a snapshot superseded by a later lookup is never attached', () async {
      final _CapturingAnkiRepo repo = _CapturingAnkiRepo();
      final Future<CrossAppAudioSnapshot?> stale = capture.snapshot();
      await stale;
      await capture.snapshot(); // 下一次查词顶替了它
      maybeHandleOverlayDeferredBridge(
        model: _desktopModel(repo),
        handler: PopupBridge.mineEntry,
        message: _mineMessage(fields()),
        resolveBridge: (int id, Object? value) async {},
        sentenceAudio: stale,
      );
      await _pumpUntil(() => repo.captured != null);
      expect(repo.captured, isNotNull, reason: '卡照常制');
      expect(repo.captured!.sentenceAudioPath, isNull);
    });
  });
}
