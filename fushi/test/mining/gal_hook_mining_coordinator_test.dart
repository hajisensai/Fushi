import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:fushi/src/lookup/gal_ingame_mining_binding.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/gal_hook_mining_coordinator.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/galgame_window_gif.dart'
    show GalWindowAnimatedCapture;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show
        ImmersionMiningRequest,
        ImmersionMiningResult,
        MiningAnimatedFormat,
        MiningStillFormat,
        VideoMiningImageMode;
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';
import 'package:fushi_anki/fushi_anki.dart';

class _OccurrenceSession extends GalHookSessionController {
  _OccurrenceSession(this.service)
    : super(textService: service, isWindows: false);

  final TexthookerService service;
  bool selected = true;
  @override
  List<TexthookerLineEntry> get selectedSessionLines =>
      selected ? service.entries : <TexthookerLineEntry>[];

  final List<GalIngameMiningBinding> captured = <GalIngameMiningBinding>[];

  @override
  Future<Uint8List?> captureAudioForOccurrence({
    required GalIngameMiningBinding occurrence,
    required String outputExtension,
    GalMiningAudioLimit limit = GalMiningAudioLimit.unlimited,
  }) async {
    captured.add(occurrence);
    return Uint8List.fromList(<int>[7, 8, 9]);
  }
}

class _RecordingRepo extends BaseAnkiRepository {
  _RecordingRepo({
    this.settings = const AnkiSettings(),
    this.delay = Duration.zero,
  });

  final AnkiSettings settings;
  final Duration delay;
  final List<Map<String, Object?>> payloads = <Map<String, Object?>>[];
  final List<AnkiMiningContext> contexts = <AnkiMiningContext>[];
  final List<int> updatedNoteIds = <int>[];
  int activeCalls = 0;
  int maxActiveCalls = 0;

  Future<MineOutcome> _record(
    String rawPayloadJson,
    AnkiMiningContext context,
  ) async {
    activeCalls++;
    if (activeCalls > maxActiveCalls) maxActiveCalls = activeCalls;
    try {
      if (delay != Duration.zero) await Future<void>.delayed(delay);
      payloads.add(
        (jsonDecode(rawPayloadJson) as Map<Object?, Object?>)
            .cast<String, Object?>(),
      );
      contexts.add(context);
      return MineOutcome.success(noteId: 100 + contexts.length);
    } finally {
      activeCalls--;
    }
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => _record(rawPayloadJson, context);

  @override
  Future<MineOutcome> updateMinedNote({
    required int noteId,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) {
    updatedNoteIds.add(noteId);
    return _record(rawPayloadJson, context);
  }

  @override
  Future<AnkiSettings> loadSettings() async => settings;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 落卡那一刻把封面字节读走（job 临时目录在制卡结束后就删了）。
class _CoverBytesRepo extends _RecordingRepo {
  final List<Uint8List> covers = <Uint8List>[];

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) {
    final String? path = context.coverPath;
    if (path != null) covers.add(File(path).readAsBytesSync());
    return super.mineEntry(rawPayloadJson: rawPayloadJson, context: context);
  }
}

/// 写卡阶段被制卡引擎中止（缺必需音频 / 封面与音频都没产出）的替身。
class _AbortingEngine extends ImmersionMiningEngine {
  int calls = 0;

  @override
  Future<ImmersionMiningResult> mine(
    ImmersionMiningRequest req, {
    required MiningMediaCompression compression,
    required FutureOr<String> tempDir,
    required BaseAnkiRepository repo,
    FfmpegFailureReporter? onFailure,
    FfmpegFailureReporter? onCoverFailure,
    FfmpegFailureReporter? onAudioFailure,
    AudioSourceFallbackReporter? onAudioSourceFallback,
  }) async {
    calls++;
    return const ImmersionMiningResult(
      aborted: true,
      abortReason: 'required audio missing',
    );
  }
}

/// 反馈 y90oiVojic：按脚本依次回写卡结果；[gate] 非空时每次写卡先等它（模拟慢编码 /
/// 慢后端）。
class _ScriptedRepo extends _RecordingRepo {
  _ScriptedRepo(this.script);

  final List<MineOutcome> script;
  Completer<void>? gate;
  int writes = 0;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final Completer<void>? waitFor = gate;
    if (waitFor != null) await waitFor.future;
    final MineOutcome outcome = script[writes];
    writes++;
    return outcome;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TexthookerService service;
  late Directory testRoot;
  late GalHookSessionState activeState;

  setUp(() async {
    service = TexthookerService.test();
    testRoot = await Directory.systemTemp.createTemp('gal_hook_coordinator_');
    activeState = GalHookSessionState(
      phase: GalHookSessionPhase.running,
      externalWindowMode: true,
      boundWindow: const ExternalWindowInfo(
        hwnd: 901,
        pid: 88,
        title: 'Test game',
      ),
      sessionStartedAt: DateTime(2026, 7, 20, 12),
    );
  });

  tearDown(() async {
    if (testRoot.existsSync()) await testRoot.delete(recursive: true);
  });

  GalHookMiningCoordinator coordinator({
    required bool Function(TexthookerLineEntry entry) validator,
    GalHookSessionController? session,
    Future<Uint8List?> Function({
      required String lineId,
      required String sentence,
      required String outputExtension,
      required GalMiningAudioLimit limit,
    })?
    audio,
    Future<GalWindowAnimatedCapture?> Function({
      required int hwnd,
      MiningAnimatedFormat format,
    })?
    gif,
    Future<WindowCaptureResult> Function(int hwnd)? still,
    Future<Directory> Function()? tempFactory,
    ImmersionMiningEngine? engine,
  }) => GalHookMiningCoordinator(
    session: session,
    engine: engine,
    textService: service,
    lineLookup: service.entryById,
    lineValidator: validator,
    stateLoader: () => activeState,
    captureAudio:
        audio ??
        ({
          required String lineId,
          required String sentence,
          required String outputExtension,
          required GalMiningAudioLimit limit,
        }) async => Uint8List.fromList(<int>[7, 8, 9]),
    captureGif:
        gif ??
        ({
          required int hwnd,
          MiningAnimatedFormat format = MiningAnimatedFormat.gif,
        }) async =>
            (bytes: Uint8List.fromList(<int>[71, 73, 70]), format: format),
    captureStill:
        still ??
        (int hwnd) async => WindowCaptureResult(
          pngBytes: Uint8List.fromList(<int>[80, 78, 71]),
        ),
    createTempDirectory: tempFactory,
  );

  test(
    'remote historical screenshot bypasses current-frame and GIF capture',
    () async {
      service.foldProgressiveLinesReader = () => false;
      final TexthookerLineEntry old = service.appendLine('old scene')!;
      service.appendLine('new scene');
      final _RecordingRepo repo = _RecordingRepo();
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            still: (_) => throw StateError('must not capture current window'),
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) => throw StateError('must not capture current GIF'),
          ).mineLine(
            lineId: old.id,
            fields: <String, String>{'expression': 'scene'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
            providedLineScreenshot: GalHookLineScreenshot(
              lineId: old.id,
              pngBytes: Uint8List.fromList(
                img.encodePng(img.Image(width: 2, height: 2)),
              ),
            ),
          );
      expect(result.success, isTrue);
      expect(result.staleScene, isFalse);
      expect(repo.contexts.single.sentence, old.text);
      expect(repo.contexts.single.coverPath, isNotNull);
    },
  );

  test('动图连续失败后只降级一次静图；静图失败返回捕获原因', () async {
    const MethodChannel channel = MethodChannel(
      'app.fushi.reader/window_capture',
    );
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    int captureCalls = 0;
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      captureCalls++;
      return <Object?, Object?>{
        'error': 'capture timed out',
        'captureReason': 'capture_timeout',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final TexthookerLineEntry entry = service.appendLine('timeout line')!;
    final GalHookMiningCoordinator subject = GalHookMiningCoordinator(
      session: GalHookSessionController(textService: service, isWindows: false),
      textService: service,
      lineLookup: service.entryById,
      lineValidator: (_) => true,
      stateLoader: () => activeState,
      captureAudio:
          ({
            required String lineId,
            required String sentence,
            required String outputExtension,
            required GalMiningAudioLimit limit,
          }) async => Uint8List.fromList(<int>[7, 8, 9]),
      captureStill: (_) async => const WindowCaptureResult(
        error: 'window capture timeout',
        captureReason: 'capture_timeout',
      ),
      createTempDirectory: () async => testRoot.createTemp('mine_'),
    );

    final GalHookMiningResult result = await subject.mineLine(
      lineId: entry.id,
      fields: const <String, String>{'expression': 'timeout'},
      compression: MiningMediaCompression.compressed,
      repo: _RecordingRepo(),
    );

    expect(captureCalls, 2, reason: '两帧连续失败后停止动图采样');
    expect(result.aborted, isTrue);
    expect(result.failureStage, GalHookMiningFailureStage.capture);
    expect(result.failureReason, contains('timeout'));
  });

  // 这道门是「别把另一条台词的画面贴到这张卡上」的唯一判据，而串流车道正是把
  // 截图从手机那头带进来的路径（game_stream_mining 只接受主机自己缓存的那张）。
  // 合并 #1611 前它零测试覆盖。
  test('提供的截图与目标台词对不上时必须拒绝，且不退回抓当前画面', () async {
    service.foldProgressiveLinesReader = () => false;
    final TexthookerLineEntry old = service.appendLine('old scene')!;
    final TexthookerLineEntry other = service.appendLine('other scene')!;
    final _RecordingRepo repo = _RecordingRepo();

    Future<GalHookMiningResult> mineWith(GalHookLineScreenshot shot) =>
        coordinator(
          validator: (_) => true,
          still: (_) => throw StateError('拒绝路径不得回退去抓当前窗口'),
          gif:
              ({
                required int hwnd,
                MiningAnimatedFormat format = MiningAnimatedFormat.gif,
              }) => throw StateError('拒绝路径不得回退去抓 GIF'),
        ).mineLine(
          lineId: old.id,
          fields: <String, String>{'expression': 'scene'},
          compression: MiningMediaCompression.compressed,
          repo: repo,
          providedLineScreenshot: shot,
        );

    // ① 截图挂在另一条台词上：不能张冠李戴。
    final GalHookMiningResult mismatched = await mineWith(
      GalHookLineScreenshot(
        lineId: other.id,
        pngBytes: Uint8List.fromList(
          img.encodePng(img.Image(width: 2, height: 2)),
        ),
      ),
    );
    expect(mismatched.success, isFalse);
    expect(mismatched.failureReason, 'screenshot does not match captured line');

    // ② 空字节同样拒绝：空 PNG 会变成一张没有画面的卡。
    final GalHookMiningResult empty = await mineWith(
      GalHookLineScreenshot(lineId: old.id, pngBytes: Uint8List(0)),
    );
    expect(empty.success, isFalse);
    expect(empty.failureReason, 'screenshot does not match captured line');

    // 两次都不许落库。
    expect(repo.contexts, isEmpty);
  });

  test(
    'Windows popup keeps host occurrence through real whitespace fold and mining',
    () async {
      final TexthookerLineEntry original = service.appendLine(
        'ABC DEF',
        source: TexthookerLineSource.engineHook,
        sourceLabel: 'Siglus',
        textThreadKey: 'body',
        sourceSequence: 1,
      )!;
      final GalIngameMiningBinding popup = GalIngameMiningBinding(
        textEventId: 1,
        sessionStartedAt: activeState.sessionStartedAt,
        targetHwnd: activeState.boundWindow!.hwnd,
        selectedLines: service.entries,
      );
      final TexthookerLineEntry folded = service.appendLine(
        'ABC\nDEF',
        source: TexthookerLineSource.engineHook,
        sourceLabel: 'Siglus',
        textThreadKey: 'body',
        sourceSequence: 2,
      )!;
      expect(folded.id, original.id);
      expect(folded.sourceSequence, 2);
      expect(service.entries.where((e) => e.sourceSequence == 1), isEmpty);
      final String? lineId = popup.resolve(
        currentSessionStartedAt: activeState.sessionStartedAt,
        currentTargetHwnd: activeState.boundWindow!.hwnd,
        selectedLines: service.entries,
      );
      expect(lineId, original.id);
      final List<String> audioLineIds = <String>[];
      final _OccurrenceSession occurrenceSession = _OccurrenceSession(service);
      addTearDown(occurrenceSession.close);
      final List<int> capturedWindows = <int>[];
      final _RecordingRepo repo = _RecordingRepo();
      final GalHookMiningResult result =
          await coordinator(
            session: occurrenceSession,
            validator: (entry) => entry.id == original.id,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async {
                  audioLineIds.add(lineId);
                  return Uint8List.fromList(<int>[7, 8, 9]);
                },
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) async {
                  capturedWindows.add(hwnd);
                  return (
                    bytes: Uint8List.fromList(<int>[71, 73, 70]),
                    format: format,
                  );
                },
            tempFactory: () async => testRoot,
          ).mineLine(
            lineId: lineId!,
            occurrence: popup,
            fields: const <String, String>{'expression': 'ABC'},
            sentenceOverride: original.text,
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );
      expect(result.success, isTrue);
      expect(
        audioLineIds,
        isEmpty,
        reason: 'Popup audio must not resolve the mutable folded row',
      );
      expect(occurrenceSession.captured.single, same(popup));
      expect(
        occurrenceSession.captured.single.boundOccurrence!.sourceSequence,
        1,
      );
      expect(capturedWindows, <int>[901]);
      expect(repo.contexts.single.sentence, original.text);
      expect(service.entryById(original.id)!.mined, isTrue);
      await testRoot.create(recursive: true);
      final Completer<void> capturing = Completer<void>();
      final Completer<GalWindowAnimatedCapture?> capture =
          Completer<GalWindowAnimatedCapture?>();
      final Future<GalHookMiningResult> obsolete =
          coordinator(
            session: occurrenceSession,
            validator: (_) => true,
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) {
                  capturing.complete();
                  return capture.future;
                },
            tempFactory: () async => testRoot,
          ).mineLine(
            lineId: original.id,
            occurrence: popup,
            fields: const <String, String>{'expression': 'ABC'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );
      await capturing.future;
      occurrenceSession.selected = false;
      capture.complete((
        bytes: Uint8List.fromList(<int>[71, 73, 70]),
        format: MiningAnimatedFormat.gif,
      ));
      final GalHookMiningResult obsoleteResult = await obsolete;
      expect(
        obsoleteResult.failureReason,
        contains('occurrence'),
        reason: 'Selection changed during capture must abort before card write',
      );
      expect(repo.contexts, hasLength(1));
    },
  );

  test(
    'filtered sentence reaches Anki while audio keeps raw Hook identity',
    () async {
      const String raw = '浜田「第一行。\n第二行」尾注';
      const String filtered = '「第一行。\n第二行」';
      final TexthookerLineEntry entry = service.appendLine(raw)!;
      final List<String> audioSentences = <String>[];
      final _RecordingRepo repo = _RecordingRepo();
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async {
                  audioSentences.add(sentence);
                  return Uint8List.fromList(<int>[7, 8, 9]);
                },
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '第一行'},
            sentenceOverride: filtered,
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );
      expect(result.success, isTrue);
      expect(repo.contexts.single.sentence, filtered);
      expect(audioSentences, <String>[raw]);
      expect(service.entryById(entry.id)!.text, raw);
    },
  );

  test(
    'HTML break reaches Anki as newline with the same Hook occurrence',
    () async {
      final TexthookerLineEntry entry = service.appendLine(
        '前<br>後',
        source: TexthookerLineSource.engineHook,
        sourceSequence: 501,
      )!;
      final List<String> audioLineIds = <String>[];
      final _RecordingRepo repo = _RecordingRepo();
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async {
                  audioLineIds.add(lineId);
                  expect(sentence, '前\n後');
                  return Uint8List.fromList(<int>[7, 8, 9]);
                },
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '後'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );

      expect(result.success, isTrue);
      expect(entry.sourceSequence, 501);
      expect(audioLineIds, <String>[entry.id]);
      expect(repo.contexts.single.sentence, '前\n後');
    },
  );

  test('exact duplicate lines keep distinct scene and audio context', () async {
    final DateTime now = DateTime(2026, 7, 20, 12, 0, 1);
    final TexthookerLineEntry first = service.appendLine(
      '同じ台詞',
      receivedAt: now,
    )!;
    final TexthookerLineEntry second = service.appendLine(
      '同じ台詞',
      receivedAt: now.add(const Duration(milliseconds: 1)),
    )!;
    final List<String> audioLineIds = <String>[];
    final _RecordingRepo repo = _RecordingRepo(
      settings: const AnkiSettings(
        fieldMappings: <String, String>{
          'Sentence': '{sentence}',
          'Image': '{card-image}',
          'SentenceAudio': '{sentence-audio}',
          'Audio': '{audio}',
        },
      ),
    );
    final GalHookMiningCoordinator subject = coordinator(
      validator: (_) => true,
      audio:
          ({
            required String lineId,
            required String sentence,
            required String outputExtension,
            required GalMiningAudioLimit limit,
          }) async {
            audioLineIds.add(lineId);
            return Uint8List.fromList(<int>[audioLineIds.length]);
          },
    );

    final GalHookMiningResult firstResult = await subject.mineLine(
      lineId: first.id,
      fields: const <String, String>{
        'expression': '同じ',
        'audio': '[sound:word.mp3]',
        'image': '<img src="dictionary.jpg">',
      },
      compression: MiningMediaCompression.compressed,
      repo: repo,
    );
    final GalHookMiningResult secondResult = await subject.mineLine(
      lineId: second.id,
      fields: const <String, String>{'expression': '台詞'},
      compression: MiningMediaCompression.highFidelity,
      repo: repo,
      updateNoteId: 731,
    );

    expect(firstResult.success, isTrue);
    expect(secondResult.success, isTrue);
    expect(audioLineIds, <String>[first.id, second.id]);
    expect(repo.contexts.map((AnkiMiningContext c) => c.sentence), <String>[
      '同じ台詞',
      '同じ台詞',
    ]);
    expect(repo.updatedNoteIds, <int>[731]);
    expect(repo.payloads.first['audio'], '[sound:word.mp3]');
    expect(repo.payloads.first['image'], '<img src="dictionary.jpg">');
    expect(firstResult.unmappedTokens, isEmpty);
  });

  test('GIF failure falls back to PNG and both failures abort', () async {
    final TexthookerLineEntry entry = service.appendLine('画面付き台詞')!;
    final _RecordingRepo pngRepo = _RecordingRepo();
    final GalHookMiningResult pngResult =
        await coordinator(
          validator: (_) => true,
          gif:
              ({
                required int hwnd,
                MiningAnimatedFormat format = MiningAnimatedFormat.gif,
              }) async => null,
        ).mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '画面'},
          compression: MiningMediaCompression.compressed,
          repo: pngRepo,
        );

    expect(pngResult.success, isTrue);
    expect(pngResult.degradedToStill, isTrue);
    expect(pngRepo.contexts.single.coverPath, endsWith('.png'));

    final _RecordingRepo failedRepo = _RecordingRepo();
    final GalHookMiningResult failed =
        await coordinator(
          validator: (_) => true,
          gif:
              ({
                required int hwnd,
                MiningAnimatedFormat format = MiningAnimatedFormat.gif,
              }) async => null,
          still: (int hwnd) async =>
              const WindowCaptureResult(error: 'window disappeared'),
        ).mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '画面'},
          compression: MiningMediaCompression.compressed,
          repo: failedRepo,
        );

    expect(failed.aborted, isTrue);
    expect(failed.failureStage, GalHookMiningFailureStage.capture);
    expect(failed.failureReason, 'window disappeared');
    expect(failedRepo.contexts, isEmpty);
  });

  /// 降级判据是 `coverBytes == null || coverBytes.isEmpty`（gal_hook_mining_coordinator
  /// .dart），上面那条只走 `== null` 那半边。`.isEmpty` 这半边**必须单独测**，因为它和
  /// null 的内部状态不同：捕获返回了非 null 对象，`coverName` 已经按 `animated.format`
  /// 被写成 `.avif`/`.gif` 了，只有 `.isEmpty` 命中后才会被改回 `.png`。
  ///
  /// 判据若退化成只判 null，这里就会写出**名字 .avif、内容零字节**的封面——Anki 按扩展名
  /// 判 MIME，图直接不显示，而制卡本身还报成功。这正是同文件注释在防的那类
  /// 「扩展名与实际内容不符」。
  ///
  /// 本用例是补回 PR#630 丢掉的覆盖（TODO-2505）：那次把两处 `Uint8List(0)` 改成
  /// `null`，`.isEmpty` 分支从此无人经过。
  test(
    'animated capture returns empty bytes -> degrades to PNG (not a .avif of 0 bytes)',
    () async {
      final TexthookerLineEntry entry = service.appendLine('空バイトの台詞')!;
      final _RecordingRepo repo = _RecordingRepo();

      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            // 非 null 对象 + 空字节：coverName 先被写成 .avif，随后应被 .isEmpty 改回 .png。
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) async =>
                    (bytes: Uint8List(0), format: MiningAnimatedFormat.avif),
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '空'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );

      expect(result.success, isTrue);
      expect(
        result.degradedToStill,
        isTrue,
        reason: '空字节与 null 一样应算捕获失败并降级，不能当成"拿到动图了"',
      );
      final String coverPath = repo.contexts.single.coverPath!;
      expect(
        coverPath,
        endsWith('.png'),
        reason:
            '降级后扩展名必须跟着实际内容走；留着 .avif = 名字与字节不符，'
            'Anki 按扩展名判 MIME 会不显示图，而制卡还报成功',
      );
      expect(coverPath, isNot(contains('.avif')));
    },
  );

  test('screenshot mode skips GIF entirely and is not a degradation', () async {
    final TexthookerLineEntry entry = service.appendLine('静止画の台詞')!;
    final _RecordingRepo repo = _RecordingRepo();
    int gifCalls = 0;

    final GalHookMiningResult result =
        await coordinator(
          validator: (_) => true,
          gif:
              ({
                required int hwnd,
                MiningAnimatedFormat format = MiningAnimatedFormat.gif,
              }) async {
                gifCalls++;
                return (
                  bytes: Uint8List.fromList(<int>[1, 2, 3]),
                  format: format,
                );
              },
        ).mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '静止画'},
          compression: MiningMediaCompression.compressed,
          repo: repo,
          imageMode: VideoMiningImageMode.currentFrame,
        );

    expect(result.success, isTrue);
    expect(gifCalls, 0, reason: '用户选了截图就别再去抓 GIF——白花时间还白花体积');
    expect(repo.contexts.single.coverPath, endsWith('.png'));
    expect(result.degradedToStill, isFalse, reason: '主动选静态图不是降级，不该弹「已降级为静态图」');
  });

  // gal 抓图本身是 PNG，改动前落卡格式全看「这张图需不需要缩放」（需要 → 降采样重编码
  // JPEG，不需要 → 原样 PNG）：同一个设置下两种结果，用户既无从预测也无从选择。现在由
  // 「游戏卡片截图格式」偏好决定，且**扩展名跟随实际字节**。
  //
  // ⚠️ 这两条必须喂**真 PNG**：上面几条用的 `[80,78,71]`（"PNG" 三个字母）解不开，会走
  // 「原样返回入参 + 兜底 png」那条路，无论选什么格式都落 `.png` —— 用它做断言等于什么
  // 都没测（这正是本轮先踩过的坑）。
  Future<String> mineStillWith(MiningStillFormat stillFormat) async {
    final TexthookerLineEntry entry = service.appendLine(
      '無損の台詞${stillFormat.wireName}',
    )!;
    final _RecordingRepo repo = _RecordingRepo();
    final GalHookMiningResult result =
        await coordinator(
          validator: (_) => true,
          still: (int hwnd) async => WindowCaptureResult(
            pngBytes: Uint8List.fromList(
              img.encodePng(img.Image(width: 8, height: 8)),
            ),
          ),
          gif:
              ({
                required int hwnd,
                MiningAnimatedFormat format = MiningAnimatedFormat.gif,
              }) async => null,
        ).mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '無損'},
          compression: MiningMediaCompression.compressed,
          repo: repo,
          imageMode: VideoMiningImageMode.currentFrame,
          stillFormat: stillFormat,
        );
    expect(result.success, isTrue);
    return repo.contexts.single.coverPath!;
  }

  // 断言只看扩展名：制卡结束后 coordinator 会删掉 job 临时目录，落盘字节读不回来。
  // 「扩展名跟的是真实字节」这一步由 `mining_still_format_test.dart` 在降采样器与引擎
  // 两层分别钉死（那里能拿到字节），这里钉的是「gal 这条链把偏好传到了底」。
  test('gal 静图格式跟随偏好：选 PNG → 落 .png', () async {
    expect(await mineStillWith(MiningStillFormat.png), endsWith('.png'));
  });

  test('gal 静图格式跟随偏好：选 JPG → 落 .jpg（抓图是 PNG，必须真转码）', () async {
    expect(await mineStillWith(MiningStillFormat.jpg), endsWith('.jpg'));
  });

  // 捕获内部在编码器缺失时会**降级 GIF**，此时「用户所选格式」与「实际产出格式」不同。
  // 文件名必须跟实际产出：按所选格式拼名会写出 `external_window.avif` 里装 GIF 字节，
  // Anki 按扩展名判 MIME，卡片直接显示不出来。
  //
  // ⚠️ 假件必须返回一个**与请求不同**的格式。此前所有 gal 假件都写 `format: format`
  // 原样回传，「实际产出」与「用户所选」恒等，这条契约永远区分不出来（真空洞）。
  test(
    'cover name follows the produced format, not the requested one',
    () async {
      final TexthookerLineEntry entry = service.appendLine('降格した台詞')!;

      // ① 捕获内部降级：请求 avif，实际只编出 gif。
      final _RecordingRepo degradedRepo = _RecordingRepo();
      MiningAnimatedFormat? requested;
      final GalHookMiningResult degraded =
          await coordinator(
            validator: (_) => true,
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) async {
                  requested = format;
                  return (
                    bytes: Uint8List.fromList(<int>[71, 73, 70]),
                    format: MiningAnimatedFormat.gif,
                  );
                },
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '降格'},
            compression: MiningMediaCompression.compressed,
            repo: degradedRepo,
            animatedFormat: MiningAnimatedFormat.avif,
          );

      expect(degraded.success, isTrue);
      expect(requested, MiningAnimatedFormat.avif, reason: '用户所选格式必须透传给捕获');
      expect(
        degradedRepo.contexts.single.coverPath,
        endsWith('.gif'),
        reason: '实际产出是 GIF，若跟用户所选拼成 .avif 就是名不副实的容器',
      );
      expect(degraded.degradedToStill, isFalse, reason: '换格式不是降级为静态图');
      // ② 没降级：请求 avif、实际产出 avif → 名字是 .avif。两条一起才把「跟实际产出」
      // 与「跟用户所选」这两种实现区分开——只有 ① 会被「恒返回 gif」的假实现蒙混。
      final _RecordingRepo okRepo = _RecordingRepo();
      await coordinator(
        validator: (_) => true,
        gif:
            ({
              required int hwnd,
              MiningAnimatedFormat format = MiningAnimatedFormat.gif,
            }) async =>
                (bytes: Uint8List.fromList(<int>[0, 0, 0, 32]), format: format),
      ).mineLine(
        lineId: entry.id,
        fields: const <String, String>{'expression': '降格'},
        compression: MiningMediaCompression.compressed,
        repo: okRepo,
        animatedFormat: MiningAnimatedFormat.avif,
      );
      expect(okRepo.contexts.single.coverPath, endsWith('.avif'));
    },
  );

  test('gif is still the default when imageMode is omitted', () async {
    final TexthookerLineEntry entry = service.appendLine('動画の台詞')!;
    final _RecordingRepo repo = _RecordingRepo();

    // 不传 imageMode = 旧调用形态，必须逐字等价于原来的 GIF 优先链路。
    final GalHookMiningResult result = await coordinator(validator: (_) => true)
        .mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '動画'},
          compression: MiningMediaCompression.compressed,
          repo: repo,
        );

    expect(result.success, isTrue);
    expect(repo.contexts.single.coverPath, endsWith('.gif'));
    expect(result.degradedToStill, isFalse);
  });

  test('gif mode degrades to png and flags degradedToStill', () async {
    // 上一条只证明「默认仍是 GIF」，并没有走降级路径——名字曾写着 "still degrades
    // to png" 却没有任何断言覆盖它。这条把降级真验上：GIF 抓取返回空 → 退到单帧
    // PNG，并且**必须**置 degradedToStill（用户要看到「已降级为静态图」提示，这正是
    // 它与「主动选静态截图」的分水岭）。
    final TexthookerLineEntry entry = service.appendLine('降格の台詞')!;
    final _RecordingRepo repo = _RecordingRepo();

    final GalHookMiningResult result =
        await coordinator(
          validator: (_) => true,
          gif:
              ({
                required int hwnd,
                MiningAnimatedFormat format = MiningAnimatedFormat.gif,
              }) async => null,
        ).mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '降格'},
          compression: MiningMediaCompression.compressed,
          repo: repo,
          imageMode: VideoMiningImageMode.gif,
        );

    expect(result.success, isTrue);
    expect(repo.contexts.single.coverPath, endsWith('.png'));
    expect(
      result.degradedToStill,
      isTrue,
      reason: 'GIF 失败退到单帧是降级，必须置标志，否则用户拿不到降级提示',
    );
  });

  test('expired line is rejected before scene or audio capture', () async {
    final TexthookerLineEntry entry = service.appendLine('过期台词')!;
    int gifCalls = 0;
    int audioCalls = 0;
    final GalHookMiningResult result =
        await coordinator(
          validator: (_) => false,
          gif:
              ({
                required int hwnd,
                MiningAnimatedFormat format = MiningAnimatedFormat.gif,
              }) async {
                gifCalls++;
                return null;
              },
          audio:
              ({
                required String lineId,
                required String sentence,
                required String outputExtension,
                required GalMiningAudioLimit limit,
              }) async {
                audioCalls++;
                return null;
              },
        ).mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '过期'},
          compression: MiningMediaCompression.compressed,
          repo: _RecordingRepo(),
        );

    expect(result.aborted, isTrue);
    expect(result.failureStage, GalHookMiningFailureStage.lineUnavailable);
    expect(result.failureReason, contains('no longer available'));
    expect(gifCalls, 0);
    expect(audioCalls, 0);
  });

  test(
    'missing sentence audio still creates the scene card with warning state',
    () async {
      final TexthookerLineEntry entry = service.appendLine('无句音也保留画面')!;
      final _RecordingRepo repo = _RecordingRepo(
        settings: const AnkiSettings(
          fieldMappings: <String, String>{'Expression': '{expression}'},
        ),
      );
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async => null,
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '句音'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );

      expect(result.success, isTrue);
      expect(result.sentenceAudioMissing, isTrue);
      expect(repo.contexts.single.sentenceAudioPath, isNull);
      expect(
        result.unmappedTokens,
        containsAll(<String>['{sentence}', '{card-image}', '{audio}']),
      );
      expect(
        result.unmappedTokens,
        isNot(contains('{sentence-audio}')),
        reason: 'there is no sentence-audio media to map for this card',
      );
    },
  );

  test('legacy {book-cover} alias is not reported missing', () async {
    // TODO-1298 改名前建的 Lapis 卡组持久化里 Picture 仍是 {book-cover}（与
    // {card-image} 渲染同一媒体）。诊断必须认这个别名，否则误报「缺少游戏卡片
    // 字段: {card-image}」，尽管画面其实已通过别名落卡。
    // （句子音频旧别名 {sasayaki-audio} 已退役：存量模板由 loadSettings 载入期
    // 迁移改写为 {sentence-audio}，运行时映射只会是新键。）
    final TexthookerLineEntry entry = service.appendLine('旧别名映射台词')!;
    final _RecordingRepo repo = _RecordingRepo(
      settings: const AnkiSettings(
        fieldMappings: <String, String>{
          'Sentence': '{sentence}',
          'Picture': '{book-cover}',
          'SentenceAudio': '{sentence-audio}',
          'Audio': '{audio}',
        },
      ),
    );
    final GalHookMiningResult result =
        await coordinator(
          validator: (_) => true,
          audio:
              ({
                required String lineId,
                required String sentence,
                required String outputExtension,
                required GalMiningAudioLimit limit,
              }) async => Uint8List.fromList(<int>[1]),
        ).mineLine(
          lineId: entry.id,
          fields: const <String, String>{'expression': '别名'},
          compression: MiningMediaCompression.compressed,
          repo: repo,
        );

    expect(result.success, isTrue);
    expect(
      result.unmappedTokens,
      isEmpty,
      reason: '{book-cover} 是 {card-image} 的别名，不该报缺游戏卡片字段',
    );
  });

  test('制卡历史行标注 staleScene，制卡当前最新行不标（BUG-955 ②）', () async {
    final TexthookerLineEntry older = service.appendLine('古い台詞')!;
    final TexthookerLineEntry newer = service.appendLine('最新の台詞')!;
    final GalHookMiningCoordinator subject = coordinator(
      validator: (_) => true,
    );

    final GalHookMiningResult historical = await subject.mineLine(
      lineId: older.id,
      fields: const <String, String>{'expression': '古い'},
      compression: MiningMediaCompression.compressed,
      repo: _RecordingRepo(),
    );
    expect(historical.staleScene, isTrue, reason: '历史行的画面无法重建，当前帧只能标注为可能不对应');

    final GalHookMiningResult live = await subject.mineLine(
      lineId: newer.id,
      fields: const <String, String>{'expression': '最新'},
      compression: MiningMediaCompression.compressed,
      repo: _RecordingRepo(),
    );
    expect(live.staleScene, isFalse, reason: '制卡当前最新行时，当前帧就是该台词的画面');
  });

  test(
    'resource-only mode rejects a card when sentence audio is missing',
    () async {
      activeState = activeState.copyWith(
        audioFallbackPolicy: GalAudioFallbackPolicy.resourceOnly,
      );
      final TexthookerLineEntry entry = service.appendLine('必须匹配资源音频')!;
      final _RecordingRepo repo = _RecordingRepo();

      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async => null,
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '资源音频'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );

      expect(result.aborted, isTrue);
      expect(result.failureStage, GalHookMiningFailureStage.audioGate);
      expect(result.audioFallbackDisabled, isTrue);
      expect(result.sentenceAudioMissing, isTrue);
      expect(repo.contexts, isEmpty);
    },
  );

  test(
    'clean-source mode still mines the card when the line has no voice',
    () async {
      activeState = activeState.copyWith(
        audioFallbackPolicy: GalAudioFallbackPolicy.cleanOnly,
      );
      final TexthookerLineEntry entry = service.appendLine('無声の地の文')!;
      final _RecordingRepo repo = _RecordingRepo();

      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async => null,
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '地の文'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );

      // 「这句没配音」是常态而不是故障：卡照做，只是不带音频。把它也拦成制卡失败
      // 等于逼用户在「收一段 BGM」和「这张卡做不了」之间二选一。
      expect(result.aborted, isFalse);
      expect(result.audioFallbackDisabled, isFalse);
      expect(result.sentenceAudioMissing, isTrue);
      expect(repo.contexts, isNotEmpty);
    },
  );

  // 反馈 II3jOBIhT5：用户选「不截取音频」时根本不去取（无配音游戏只会取到 BGM），
  // 卡照做、不带句子音频，也不算「缺音频」——不弹缺音频警告，resourceOnly 也不拒卡。
  test(
    'audio mode off skips capture and mines without a missing-audio flag',
    () async {
      activeState = activeState.copyWith(
        audioFallbackPolicy: GalAudioFallbackPolicy.resourceOnly,
      );
      final TexthookerLineEntry entry = service.appendLine('BGMしか流れない地の文')!;
      final _RecordingRepo repo = _RecordingRepo();
      int captureCalls = 0;

      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async {
                  captureCalls++;
                  return Uint8List.fromList(<int>[7, 8, 9]);
                },
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '地の文'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
            audioLimit: const GalMiningAudioLimit(mode: GalMiningAudioMode.off),
          );

      expect(captureCalls, 0, reason: 'off 不得启动任何音频采集');
      expect(result.aborted, isFalse);
      expect(result.audioFallbackDisabled, isFalse);
      expect(result.sentenceAudioMissing, isFalse);
      expect(repo.contexts, hasLength(1));
      expect(repo.contexts.single.sentenceAudioPath, isNull);
    },
  );

  test(
    'the effective audio length limit is forwarded to the capture',
    () async {
      final TexthookerLineEntry entry = service.appendLine('長さ制限付き')!;
      final List<GalMiningAudioLimit> seen = <GalMiningAudioLimit>[];
      const GalMiningAudioLimit limit = GalMiningAudioLimit(
        mode: GalMiningAudioMode.maxLength,
        seconds: 6,
      );

      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            audio:
                ({
                  required String lineId,
                  required String sentence,
                  required String outputExtension,
                  required GalMiningAudioLimit limit,
                }) async {
                  seen.add(limit);
                  return Uint8List.fromList(<int>[7, 8, 9]);
                },
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '制限'},
            compression: MiningMediaCompression.compressed,
            repo: _RecordingRepo(),
            audioLimit: limit,
          );

      expect(result.success, isTrue);
      expect(seen, <GalMiningAudioLimit>[limit]);
    },
  );

  test(
    'concurrent jobs serialize and use isolated temporary directories',
    () async {
      final TexthookerLineEntry first = service.appendLine('第一句')!;
      final TexthookerLineEntry second = service.appendLine('第二句')!;
      final List<Directory> directories = <Directory>[];
      final _RecordingRepo repo = _RecordingRepo(
        delay: const Duration(milliseconds: 20),
      );
      final GalHookMiningCoordinator subject = coordinator(
        validator: (_) => true,
        tempFactory: () async {
          final Directory dir = await Directory(
            '${testRoot.path}${Platform.pathSeparator}job_${directories.length}',
          ).create();
          directories.add(dir);
          return dir;
        },
      );

      final List<GalHookMiningResult> results = await Future.wait(
        <Future<GalHookMiningResult>>[
          subject.mineLine(
            lineId: first.id,
            fields: const <String, String>{'expression': '一'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          ),
          subject.mineLine(
            lineId: second.id,
            fields: const <String, String>{'expression': '二'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          ),
        ],
      );

      expect(
        results.every((GalHookMiningResult result) => result.success),
        isTrue,
      );
      expect(repo.maxActiveCalls, 1);
      expect(directories, hasLength(2));
      expect(directories[0].path, isNot(directories[1].path));
      expect(directories.every((Directory dir) => !dir.existsSync()), isTrue);
    },
  );
  group('高级制卡打码', () {
    // 64×32 竖条纹（偶数列亮、奇数列暗）：打码区域内条纹被抹成灰，区域外原样。
    Uint8List stripes() {
      final img.Image image = img.Image(width: 64, height: 32);
      for (int y = 0; y < 32; y++) {
        for (int x = 0; x < 64; x++) {
          image.setPixelRgb(x, y, x.isEven ? 255 : 0, 0, 0);
        }
      }
      return Uint8List.fromList(img.encodePng(image));
    }

    const List<MiningMosaicRegion> leftHalf = <MiningMosaicRegion>[
      MiningMosaicRegion(left: 0, top: 0, right: 0.5, bottom: 1),
    ];

    test('用对话框冻结的那一帧出静图并打码；动图模式不录动图、不现抓', () async {
      final TexthookerLineEntry entry = service.appendLine('見せられない場面')!;
      final _CoverBytesRepo repo = _CoverBytesRepo();
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            still: (_) => throw StateError('预览帧已在手，不得现抓'),
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) => throw StateError('打了码不得录动图'),
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '場面'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
            imageMode: VideoMiningImageMode.gif,
            stillFormat: MiningStillFormat.png,
            mosaic: leftHalf,
            previewStill: GalHookLineScreenshot(
              lineId: entry.id,
              pngBytes: stripes(),
            ),
          );
      expect(result.success, isTrue);
      expect(result.degradedToStill, isFalse);
      final img.Image cover = img.decodePng(repo.covers.single)!;
      expect(cover.width, 64);
      // 左半（打码区）：相邻两列同为灰。
      expect(cover.getPixel(4, 4).r, closeTo(128, 1));
      expect(cover.getPixel(5, 4).r, closeTo(128, 1));
      // 右半原样条纹。
      expect(cover.getPixel(40, 4).r, 255);
      expect(cover.getPixel(41, 4).r, 0);
    });

    test('没有预览帧：现抓一帧再打码（不走动图阶梯）', () async {
      final TexthookerLineEntry entry = service.appendLine('もう一枚')!;
      final _CoverBytesRepo repo = _CoverBytesRepo();
      int stillCalls = 0;
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            still: (int hwnd) async {
              stillCalls++;
              return WindowCaptureResult(pngBytes: stripes());
            },
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) => throw StateError('打了码不得录动图'),
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '一枚'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
            stillFormat: MiningStillFormat.png,
            mosaic: leftHalf,
          );
      expect(result.success, isTrue);
      expect(stillCalls, 1);
      expect(
        img.decodePng(repo.covers.single)!.getPixel(4, 4).r,
        closeTo(128, 1),
      );
    });

    test('预览帧属于别的台词：拒绝制卡，不把码打到别的画面上', () async {
      service.foldProgressiveLinesReader = () => false;
      final TexthookerLineEntry a = service.appendLine('甲')!;
      final TexthookerLineEntry b = service.appendLine('乙')!;
      final _CoverBytesRepo repo = _CoverBytesRepo();
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            still: (_) => throw StateError('拒绝路径不得现抓'),
          ).mineLine(
            lineId: a.id,
            fields: const <String, String>{'expression': '甲'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
            mosaic: leftHalf,
            previewStill: GalHookLineScreenshot(
              lineId: b.id,
              pngBytes: stripes(),
            ),
          );
      expect(result.success, isFalse);
      expect(result.failureReason, 'screenshot does not match captured line');
      expect(repo.contexts, isEmpty);
    });

    test('解不开的源图：这张卡不带图（绝不退回没打码的原图）', () async {
      final TexthookerLineEntry entry = service.appendLine('壊れた画像')!;
      final _CoverBytesRepo repo = _CoverBytesRepo();
      final GalHookMiningResult result =
          await coordinator(validator: (_) => true).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '壊れ'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
            mosaic: leftHalf,
            previewStill: GalHookLineScreenshot(
              lineId: entry.id,
              pngBytes: Uint8List.fromList(<int>[80, 78, 71]),
            ),
          );
      expect(result.success, isTrue, reason: '有句子音频，照常成卡');
      expect(repo.contexts.single.coverPath, isNull);
    });

    test('没打码时预览帧不参与：照旧走动图', () async {
      final TexthookerLineEntry entry = service.appendLine('普通の台詞')!;
      final _RecordingRepo repo = _RecordingRepo();
      int gifCalls = 0;
      final GalHookMiningResult result =
          await coordinator(
            validator: (_) => true,
            gif:
                ({
                  required int hwnd,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                }) async {
                  gifCalls++;
                  return (
                    bytes: Uint8List.fromList(<int>[71, 73, 70]),
                    format: format,
                  );
                },
          ).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '普通'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
            previewStill: GalHookLineScreenshot(
              lineId: entry.id,
              pngBytes: stripes(),
            ),
          );
      expect(result.success, isTrue);
      expect(gifCalls, 1);
    });
  });

  group('反馈 y90oiVojic：查词弹窗只等采样，写卡后台落地', () {
    test('startMineLine 采样完即返回，写卡还在跑', () async {
      final TexthookerLineEntry entry = service.appendLine('慢い台詞')!;
      final _ScriptedRepo repo = _ScriptedRepo(<MineOutcome>[
        const MineOutcome.success(noteId: 42),
      ])..gate = Completer<void>();

      final GalHookMiningTicket ticket =
          await coordinator(validator: (_) => true).startMineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '台詞'},
            compression: MiningMediaCompression.compressed,
            repo: repo,
          );

      expect(ticket.captured, isTrue);
      bool landed = false;
      unawaited(ticket.result.then((_) => landed = true));
      await pumpEventQueue();
      expect(landed, isFalse, reason: '写卡被 gate 挡着，回执不能等它');
      expect(repo.writes, 0);

      repo.gate!.complete();
      final GalHookMiningResult result = await ticket.result;
      expect(result.success, isTrue);
      expect(result.outcome!.noteId, 42);
      expect(result.retryWrite, isNull);
    });

    test('采样阶段就失败：captured 为假，结论现成', () async {
      final TexthookerLineEntry entry = service.appendLine('消えた台詞')!;
      final GalHookMiningTicket ticket =
          await coordinator(validator: (_) => false).startMineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '台詞'},
            compression: MiningMediaCompression.compressed,
            repo: _ScriptedRepo(<MineOutcome>[]),
          );
      expect(ticket.captured, isFalse);
      final GalHookMiningResult result = await ticket.result;
      expect(result.aborted, isTrue);
      expect(result.retryWrite, isNull);
    });

    test('写卡失败可重试：用已做好的画面与句音重写，不重抓窗口', () async {
      final TexthookerLineEntry entry = service.appendLine('重試の台詞')!;
      int gifCalls = 0;
      int audioCalls = 0;
      final _ScriptedRepo repo = _ScriptedRepo(<MineOutcome>[
        MineOutcome.failure('AnkiConnect unreachable'),
      ]);
      // 用户看到失败后去改了设置（换了制卡目标）：重试写进点重试那一刻的仓库。
      final _ScriptedRepo retryRepo = _ScriptedRepo(<MineOutcome>[
        const MineOutcome.success(noteId: 7),
      ]);
      final GalHookMiningCoordinator subject = coordinator(
        validator: (_) => true,
        gif:
            ({
              required int hwnd,
              MiningAnimatedFormat format = MiningAnimatedFormat.gif,
            }) async {
              gifCalls++;
              return (
                bytes: Uint8List.fromList(<int>[71, 73, 70]),
                format: format,
              );
            },
        audio:
            ({
              required String lineId,
              required String sentence,
              required String outputExtension,
              required GalMiningAudioLimit limit,
            }) async {
              audioCalls++;
              return Uint8List.fromList(<int>[7, 8, 9]);
            },
      );

      final GalHookMiningResult failed = await (await subject.startMineLine(
        lineId: entry.id,
        fields: const <String, String>{'expression': '台詞'},
        compression: MiningMediaCompression.compressed,
        repo: repo,
      )).result;
      expect(failed.success, isFalse);
      expect(failed.retryWrite, isNotNull);

      // 重试时这一行已经不在会话里了（台词早翻过去）：重写的是冻结的材料，照样能写。
      service.appendLine('次の台詞');
      final GalHookMiningResult retried = await failed.retryWrite!(
        repo: retryRepo,
      );
      expect(retried.success, isTrue);
      expect(retried.outcome!.noteId, 7);
      expect(repo.writes, 1, reason: '重试不能写回失败那一刻的旧仓库');
      expect(retryRepo.writes, 1);
      expect(gifCalls, 1, reason: '重试不能重抓窗口画面');
      expect(audioCalls, 1, reason: '重试不能重抓句子音频');
    });

    test('重复卡片不给重试', () async {
      final TexthookerLineEntry entry = service.appendLine('重複の台詞')!;
      final GalHookMiningResult result =
          await coordinator(validator: (_) => true).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '台詞'},
            compression: MiningMediaCompression.compressed,
            repo: _ScriptedRepo(<MineOutcome>[const MineOutcome.duplicate()]),
          );
      expect(result.duplicate, isTrue);
      expect(result.retryWrite, isNull);
    });

    // #4362 审查遗留：画面与句音都已到手、写卡阶段被引擎中止，结果必须标成写卡阶段，
    // 提示才不会再说成「窗口截图失败」。
    test('写卡阶段被引擎中止：failureStage = write，可重试', () async {
      final TexthookerLineEntry entry = service.appendLine('中止の台詞')!;
      final _AbortingEngine engine = _AbortingEngine();
      final GalHookMiningResult result =
          await coordinator(validator: (_) => true, engine: engine).mineLine(
            lineId: entry.id,
            fields: const <String, String>{'expression': '中止'},
            compression: MiningMediaCompression.compressed,
            repo: _RecordingRepo(),
          );
      expect(engine.calls, 1);
      expect(result.aborted, isTrue);
      expect(result.failureStage, GalHookMiningFailureStage.write);
      expect(result.failureReason, 'required audio missing');
      expect(result.audioFallbackDisabled, isFalse);
      expect(result.retryWrite, isNotNull);
    });

    test('queued 回包：popup.js 画「已加入」并解锁，不报失败', () {
      expect(GalHookMiningResult.queuedPopupReply['queued'], isTrue);
      expect(GalHookMiningResult.queuedPopupReply['ankiConnect'], isFalse);
      expect(
        GalHookMiningResult.queuedPopupReply.containsKey('message'),
        isFalse,
      );
    });
  });
}
