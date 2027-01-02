import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/asr/asr_transcript_proofreader.dart';
import 'package:fushi_engine/asr/cloud_whisper_transcription_service.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart'
    show SubtitleAiUsageTally;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_pipeline_cancel.dart';
import 'package:fushi/src/asr_host/asr_ai_hosts.dart';
import 'package:fushi/src/asr_host/asr_model_catalog.dart';
import 'package:fushi/src/media/audiobook/asr_transcribe_sheet.dart';
import 'package:fushi_engine/media/audiobook/audiobook_text_coverage.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial, FushiGlassTheme;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show FushiAppleColors;
import 'package:fushi/src/media/import/import_surface_spec.dart'
    show ImportTone;
import 'package:fushi/src/utils/components/settings_shared.dart'
    show AdaptiveSettingsSection;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/platform/platform_providers.dart';

import '../../helpers/memory_prefs.dart';
import '../../helpers/test_platform_services.dart';

class _NoopSession implements OnnxSession {
  @override
  Future<Map<String, OnnxTensor>> run(Map<String, OnnxTensor> inputs) async =>
      <String, OnnxTensor>{};

  @override
  Future<void> close() async {}
}

class _FakePcm implements AsrPcmSource {
  _FakePcm({this.probedMs = 4000});

  /// 探测报的时长；实际永远只解出 4 秒。大于 4 秒 = 文件后半段解不出来（损坏 / 没下完）。
  final int probedMs;

  @override
  Future<int?> probeDurationMs(String audioPath) async => probedMs;

  @override
  Stream<AsrPcmChunk> decode(
    String audioPath, {
    int startSample = 0,
    int chunkSeconds = 600,
  }) async* {
    yield AsrPcmChunk(startSample: 0, samples: Float32List(4 * kAsrSampleRate));
  }
}

class _FakeSegmenter implements AsrSegmenter {
  @override
  Future<List<AsrSpeechSegment>> feed(
    AsrPcmChunk chunk,
  ) async => <AsrSpeechSegment>[
    AsrSpeechSegment(startSample: 0, samples: Float32List(2 * kAsrSampleRate)),
  ];

  @override
  Future<List<AsrSpeechSegment>> flush() async => <AsrSpeechSegment>[];

  @override
  void reset() {}

  @override
  int? get inProgressSpeechStartSample => null;
}

class _FakeDecoder implements AsrBatchDecoder {
  @override
  Future<List<AsrDecodedSegment>> decodeBatch(
    List<AsrSpeechSegment> segments,
  ) async => segments
      .map(
        (AsrSpeechSegment _) => AsrDecodedSegment(
          tokens: const <String>['今', '日', '。'],
          tokenOffsetsMs: const <int>[100, 300, 600],
        ),
      )
      .toList();
}

/// 假服务：模型就绪与否、已完成产物可编程；`start` 装配真任务 + 假会话。
/// 每次 plan / download / start 收到的语言都记下来，供「切语言真的传到了
/// service」的断言。
/// 在 `runAsync` 里泵帧，直到 [done]（后台任务在真实事件循环里跑：文件 IO / 隔离区）。按**真实时间**截止，
/// 不按固定轮数：条件一满足就返回，本机照样快；CI runner 负载高时任务跑超过两秒也不会被截断成假红
/// （原先 50 轮 × 40 ms 的预算在 Linux CI 上不够，PR #2562 的 unit-tests (3/4)）。
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  // 先泵一帧再判：点按之后旧状态（如上一轮的完成态按钮）可能还在树上，要先让点按生效。
  // 只看 [done]：[timeout] 是挂死兜底，到点按失败报出，不是「等够了就当成立」往下走。
  final Stopwatch clock = Stopwatch()..start();
  do {
    if (clock.elapsed > timeout) fail('_pumpUntil：$timeout 内条件没成立');
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  } while (!done());
}

class _FakeService extends AsrTranscriptionService {
  _FakeService({
    required this.ready,
    required this.jobsDir,
    this.existingSrt,
    this.probeError,
  }) : super(
         audioProfile: AsrAudioProfile.cleanSpeech,
         backend: const AsrIsolateBackend(buildFactory: _unusedOnnxFactory),
         pcm: _FakePcm(),
         openStore: (AsrLanguage l, AsrAudioProfile profile) async =>
             AsrModelStore(jobsDir, asrModelPackFor(l, profile: profile)),
         jobsRoot: () async => jobsDir,
       );

  bool ready;
  final Directory jobsDir;
  String? existingSrt;

  /// 非 null 时 plan 报「EP 探测失败」（模拟有 GPU 的机器探测抛错被推荐成 CPU）。
  final String? probeError;

  /// 非 null 时 `start` 抛它。装模型文件读不出图那条路径：引擎在 load 阶段把坏
  /// 档删掉再抛，所以抛之前 `ready` 归 false——与真实时序一致。
  Object? startError;

  /// [start] 建的任务用的 PCM 源探测时长（见 [_FakePcm.probedMs]）。
  int pcmProbedMs = 4000;
  int downloadCalls = 0;
  int discardCalls = 0;
  final List<AsrLanguage> planLanguages = <AsrLanguage>[];
  final List<AsrAccelerationPreference> planPreferences =
      <AsrAccelerationPreference>[];
  AsrAccelerationPreference? lastStartPreference;
  AsrLanguage? lastDownloadLanguage;
  AsrLanguage? lastStartLanguage;

  @override
  Future<AsrTranscribePlan> plan({
    required AsrLanguage language,
    required AsrAccelerationPreference preference,
  }) async {
    planLanguages.add(language);
    planPreferences.add(preference);
    return AsrTranscribePlan(
      language: language,
      variant: AsrEncoderVariant.int8,
      expectedProvider: OnnxExecutionProvider.cpu,
      modelStatus: AsrModelStatus(
        ready: ready,
        diskBytes: 0,
        totalBytes: 1000,
        obtainedBytes: ready ? 1000 : 250,
      ),
      probeError: probeError,
    );
  }

  @override
  Stream<ModelDownloadEvent> downloadModel({
    required AsrLanguage language,
    required AsrEncoderVariant variant,
  }) async* {
    downloadCalls++;
    lastDownloadLanguage = language;
    yield const ModelDownloadEvent(
      fileName: 'a.onnx',
      receivedBytes: 500,
      totalBytes: 1000,
    );
    ready = true;
    yield const ModelDownloadEvent(
      fileName: 'a.onnx',
      receivedBytes: 1000,
      totalBytes: 1000,
      done: true,
    );
  }

  @override
  Future<String?> finishedSrtPath(
    List<String> audioPaths,
    AsrLanguage language, {
    List<AsrSegmentSpan>? segments,
  }) async => existingSrt;

  @override
  Future<AsrJobState?> existingState(
    List<String> audioPaths,
    AsrLanguage language, {
    List<AsrSegmentSpan>? segments,
  }) async => null;

  @override
  Future<void> discard(
    List<String> audioPaths,
    AsrLanguage language, {
    List<AsrSegmentSpan>? segments,
  }) async {
    discardCalls++;
    existingSrt = null;
  }

  @override
  Future<AsrRunningTranscription> start({
    required List<String> audioPaths,
    required AsrLanguage language,
    required AsrEncoderVariant variant,
    required AsrAccelerationPreference preference,
    List<AsrSegmentSpan>? segments,
  }) async {
    lastStartLanguage = language;
    lastStartPreference = preference;
    final Object? failure = startError;
    if (failure != null) {
      // 引擎判定坏档时是「先删文件、再抛」，所以下一次 plan 必然未就绪。
      ready = false;
      Error.throwWithStackTrace(failure, StackTrace.current);
    }
    final AsrEngineSessions sessions = AsrEngineSessions(
      encoder: _NoopSession(),
      decoder: _NoopSession(),
      joiner: _NoopSession(),
      vad: _NoopSession(),
      tokens: AsrTokenTable.parse('<blk>\t0\n'),
      variant: variant,
      encoderResolution: const OnnxProviderResolution(
        requested: <OnnxExecutionProvider>[OnnxExecutionProvider.cpu],
        effective: OnnxExecutionProvider.cpu,
      ),
    );
    final AsrTranscribeJob job = AsrTranscribeJob(
      jobDir: Directory('${jobsDir.path}/job'),
      audioPaths: audioPaths,
      modelId: asrModelPackFor(language).id,
      pcm: _FakePcm(probedMs: pcmProbedMs),
      segmenter: _FakeSegmenter(),
      decoder: _FakeDecoder(),
      progressInterval: Duration.zero,
    );
    return AsrInProcessTranscription(sessions: sessions, job: job);
  }
}

/// 在语言下拉里选 [language]：先点开下拉（触发器显示当前语言），再点菜单里的
/// 母语名条目（触发器与条目可能同文，取最后一个即菜单项）。
Future<void> pickLanguage(WidgetTester tester, AsrLanguage language) async {
  await tester.tap(
    find.byKey(const ValueKey<String>('asr-transcribe-language')),
  );
  await tester.pumpAndSettle();
  final Finder entry = find.text(language.nativeName).last;
  // 菜单有最大高度、可滚动；条目可能在视口外。
  await tester.ensureVisible(entry);
  await tester.pumpAndSettle();
  await tester.tap(entry);
  await tester.pumpAndSettle();
}

/// 状态行（`asr-transcribe-status`）当前显示的文本。
String _statusText(WidgetTester tester) =>
    tester
        .widget<Text>(
          find.byKey(const ValueKey<String>('asr-transcribe-status')),
        )
        .data ??
    '';

/// 这几组用例都走进程内路径（`runInIsolate: false`）或只碰 UI，不会真起后台
/// isolate。真被调到说明用例走错了路径，直接炸比默默建个真后端好。
OnnxSessionFactory _unusedOnnxFactory() =>
    throw UnimplementedError('本用例不该在 isolate 里建 ONNX 后端');

/// 预览截图的根（MaterialApp.builder 包住导航器，弹层也在里面）。
final GlobalKey _previewBoundary = GlobalKey();

void main() {
  late Directory tmp;
  late MemoryHost testHost;

  /// 「上次选的语言」偏好桩：默认日语；setter 写回 [savedLanguage]。
  String savedLanguage = 'ja';
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('asr_sheet_test_');
    savedLanguage = 'ja';
    // 弹层没注入的口从宿主 AppModel 取（生产宿主必有，初始化完成后可达）。
    testHost = await openMemoryHost();
  });
  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Widget wrap(
    _FakeService service,
    void Function(String?) onResult, {
    Future<String?> Function({
      required String fileName,
      required String? initialDirectory,
    })?
    saveFilePicker,
    AsrLanguage? languageHint,
    AsrModelCatalog Function()? catalogGetter,
    Future<void> Function(AsrModelCatalog catalog)? catalogSetter,
    Future<String?> Function()? directoryPicker,
    ThemeData? theme,
    AsrTranscriptionService Function()? cloudService,
    AsrProofreadHost? proofreadHost,
    bool autoProofread = false,
    ImportTone tone = ImportTone.coral,
  }) {
    return ProviderScope(
      overrides: <Override>[
        platformServicesProvider.overrideWithValue(testPlatformServices()),
        memoryHostAppOverride(testHost),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          theme: theme,
          builder: theme == null
              ? null
              : (BuildContext context, Widget? child) =>
                    RepaintBoundary(key: _previewBoundary, child: child),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => Center(
                child: FilledButton(
                  key: const ValueKey<String>('open'),
                  onPressed: () async {
                    final String? r = await showAsrTranscribeSheet(
                      context: context,
                      audioPaths: const <String>['a.mp3'],
                      service: service,
                      saveFilePicker: saveFilePicker,
                      languageHint: languageHint,
                      languageGetter: () => savedLanguage,
                      languageSetter: (String tag) async => savedLanguage = tag,
                      catalogGetter: catalogGetter,
                      catalogSetter: catalogSetter,
                      directoryPicker: directoryPicker,
                      cloudService: cloudService,
                      proofreadHost: proofreadHost,
                      autoProofread: autoProofread,
                      tone: tone,
                    );
                    onResult(r);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('模型未就绪：先下载，下载完进入就绪态', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: false, jobsDir: tmp);
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_model_download),
      findsOneWidget,
    );
    expect(find.textContaining('750'), findsOneWidget); // 1000-250 字节待下载
    await tester.tap(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_model_download),
    );
    await tester.pumpAndSettle();
    expect(service.downloadCalls, 1);
    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
      findsOneWidget,
    );
  });

  testWidgets('切到英语：plan / 下载都带英语，且语言偏好被写成 en', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: false, jobsDir: tmp);
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    // 初值来自偏好（ja），模型就绪行标出日语包名。
    expect(service.planLanguages, <AsrLanguage>[AsrLanguage.japanese]);

    await pickLanguage(tester, AsrLanguage.english);
    expect(service.planLanguages.last, AsrLanguage.english);
    expect(savedLanguage, 'en');

    await tester.tap(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_model_download),
    );
    await tester.pumpAndSettle();
    expect(service.lastDownloadLanguage, AsrLanguage.english);
    // 下载完成后的就绪行带英语包名。（只看状态行：模型下拉里也会显示包名。）
    expect(_statusText(tester), contains(kAsrEnglishPack.displayName));
  });

  testWidgets('偏好里存的是 en：弹层初值就是英语，start 也带英语', (WidgetTester tester) async {
    savedLanguage = 'en';
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(service.planLanguages, <AsrLanguage>[AsrLanguage.english]);
    await tester.runAsync(() async {
      await tester.tap(
        find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
      );
      // 要等到任务真跑完（完成态）再回 fake async：运行中的不定进度条会让
      // pumpAndSettle 永远等不到安定。
      await _pumpUntil(
        tester,
        () => find
            .widgetWithText(FilledButton, t.audiobook_transcribe_use_result)
            .evaluate()
            .isNotEmpty,
      );
    });
    await tester.pumpAndSettle();
    expect(service.lastStartLanguage, AsrLanguage.english);
  });

  testWidgets('非 macOS：加速分段只有自动 / 仅 CPU，不露 CoreML', (
    WidgetTester tester,
  ) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(find.text(t.audiobook_transcribe_accel_auto), findsOneWidget);
    expect(find.text(t.audiobook_transcribe_accel_cpu), findsOneWidget);
    expect(find.text(t.audiobook_transcribe_accel_coreml), findsNothing);
  });

  testWidgets('macOS：露出 CoreML 分段，选中后 plan / start 都收到 coreml', (
    WidgetTester tester,
  ) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(service.planPreferences, <AsrAccelerationPreference>[
      AsrAccelerationPreference.auto,
    ]);

    final Finder coreml = find.text(t.audiobook_transcribe_accel_coreml);
    await tester.ensureVisible(coreml);
    await tester.pumpAndSettle();
    await tester.tap(coreml);
    await tester.pumpAndSettle();
    expect(service.planPreferences.last, AsrAccelerationPreference.coreml);

    await tester.runAsync(() async {
      await tester.tap(
        find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
      );
      // 等任务真正跑完再退出：提前退出会让 fake 任务还握着 jobsDir 里的文件
      // 句柄，tearDown 删临时目录在 Windows 上会撞 errno 32。
      await _pumpUntil(
        tester,
        () => find
            .widgetWithText(FilledButton, t.audiobook_transcribe_use_result)
            .evaluate()
            .isNotEmpty,
      );
    });
    await tester.pumpAndSettle();
    expect(service.lastStartPreference, AsrAccelerationPreference.coreml);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('就绪 → 开始 → 完成 → 使用字幕返回 SRT 路径', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
    String? result = 'unset';
    await tester.pumpWidget(wrap(service, (String? r) => result = r));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();

    // 任务里有真实文件 IO（segments.jsonl / transcript.srt），要在 runAsync 里让
    // 真事件循环跑完，再回到 fake async 泛起帧。
    await tester.runAsync(() async {
      await tester.tap(
        find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
      );
      await _pumpUntil(
        tester,
        () => find
            .widgetWithText(FilledButton, t.audiobook_transcribe_use_result)
            .evaluate()
            .isNotEmpty,
      );
    });
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_use_result),
      findsOneWidget,
    );
    expect(
      find.textContaining(t.audiobook_transcribe_done(cues: 1, segments: 1)),
      findsOneWidget,
    );
    // 本 sheet 里跑完的一轮要报总耗时（数值随机器而变，只认文案前缀）。
    expect(find.textContaining(_elapsedTotalPrefix()), findsOneWidget);
    await tester.tap(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_use_result),
    );
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result, endsWith(AsrJobFiles.srt));
    expect(File(result!).readAsStringSync(), contains('今日。'));
  });

  testWidgets('完成态有「导出字幕文件」：桌面存盘对话框拿到路径后拷贝产物', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
    final Directory exportDir = Directory(p.join(tmp.path, 'export'))
      ..createSync();
    String? askedName;
    String? askedDir;
    final String target = p.join(exportDir.path, 'out.srt');
    await tester.pumpWidget(
      wrap(
        service,
        (String? _) {},
        saveFilePicker:
            ({
              required String fileName,
              required String? initialDirectory,
            }) async {
              askedName = fileName;
              askedDir = initialDirectory;
              return target;
            },
      ),
    );
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(
        find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
      );
      await _pumpUntil(
        tester,
        () => find
            .widgetWithText(OutlinedButton, t.audiobook_transcribe_export)
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(
        find.widgetWithText(OutlinedButton, t.audiobook_transcribe_export),
      );
      await _pumpUntil(tester, () => File(target).existsSync());
    });
    await tester.pumpAndSettle();
    expect(File(target).existsSync(), isTrue);
    expect(File(target).readAsStringSync(), contains('今日。'));
    // 默认文件名 = 首个音频同名 .srt，起始目录 = 音频所在目录。
    expect(askedName, endsWith('.srt'));
    expect(askedDir, isNotNull);
    // 导出不消费产物：「使用字幕」仍在。
    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_use_result),
      findsOneWidget,
    );
  });

  test('字幕行点击分流：能转录且有音频才弹来源选择', () {
    expect(
      shouldOfferSubtitleSourceChooser(asrSupported: true, hasAudio: true),
      isTrue,
    );
    expect(
      shouldOfferSubtitleSourceChooser(asrSupported: true, hasAudio: false),
      isFalse,
    );
    expect(
      shouldOfferSubtitleSourceChooser(asrSupported: false, hasAudio: true),
      isFalse,
    );
  });

  test('只有音频没书没字幕：能转录提醒转录生成书籍，否则提醒选字幕', () {
    AudioOnlyImportHint hint({
      bool hasBook = false,
      bool hasSubtitle = false,
      bool hasAudio = true,
      bool asrSupported = true,
    }) => audioOnlyImportHint(
      hasBook: hasBook,
      hasSubtitle: hasSubtitle,
      hasAudio: hasAudio,
      asrSupported: asrSupported,
    );

    expect(hint(), AudioOnlyImportHint.transcribeToBook);
    expect(hint(asrSupported: false), AudioOnlyImportHint.pickSubtitleToBook);
    expect(hint(hasBook: true), AudioOnlyImportHint.none);
    expect(hint(hasSubtitle: true), AudioOnlyImportHint.none);
    expect(hint(hasAudio: false), AudioOnlyImportHint.none);
  });

  test('导出默认文件名：首个音频同名 .srt；无音频退回 transcript.srt', () {
    expect(
      // 用平台自己的分隔符拼路径：`basenameWithoutExtension` 走平台上下文，写死
      // `D:\...` 在 Linux CI 上 `\` 不是分隔符、会整串当文件名（曾让 CI 真红）。
      suggestedTranscriptFileName(<String>[
        p.join(tmp.path, '第01巻.m4b'),
        p.join(tmp.path, 'b.mp3'),
      ]),
      '第01巻.srt',
    );
    expect(suggestedTranscriptFileName(const <String>[]), 'transcript.srt');
  });

  test('asrLanguageHintFromBookLanguage：取 BCP-47 主子标签，认不出 / 空返回 null', () {
    expect(asrLanguageHintFromBookLanguage('ja-JP'), AsrLanguage.japanese);
    expect(asrLanguageHintFromBookLanguage('ja'), AsrLanguage.japanese);
    expect(asrLanguageHintFromBookLanguage('en-GB'), AsrLanguage.english);
    expect(asrLanguageHintFromBookLanguage('en_GB'), AsrLanguage.english);
    expect(asrLanguageHintFromBookLanguage('EN'), AsrLanguage.english);
    expect(asrLanguageHintFromBookLanguage(' en-US '), AsrLanguage.english);
    // 中文按口语分流：`zh` / `zh-CN` / `zh-Hant-TW` 是普通话，`HK` / `MO` 子标签与
    // `yue` 主子标签是粤语。
    expect(asrLanguageHintFromBookLanguage('zh'), AsrLanguage.mandarin);
    expect(asrLanguageHintFromBookLanguage('zh-CN'), AsrLanguage.mandarin);
    expect(asrLanguageHintFromBookLanguage('zh-Hant-TW'), AsrLanguage.mandarin);
    expect(asrLanguageHintFromBookLanguage('zh-HK'), AsrLanguage.cantonese);
    expect(
      asrLanguageHintFromBookLanguage('zh-Hant-HK'),
      AsrLanguage.cantonese,
    );
    expect(asrLanguageHintFromBookLanguage('yue'), AsrLanguage.cantonese);
    expect(asrLanguageHintFromBookLanguage('ko-KR'), AsrLanguage.korean);
    // Omnilingual 兜住的 9 种也能从书的语言标签推出来。
    expect(asrLanguageHintFromBookLanguage('de'), AsrLanguage.german);
    expect(asrLanguageHintFromBookLanguage('pt-BR'), AsrLanguage.portuguese);
    expect(asrLanguageHintFromBookLanguage('ar-SA'), AsrLanguage.arabic);
    expect(asrLanguageHintFromBookLanguage('xx'), isNull);
    expect(asrLanguageHintFromBookLanguage('zh-Hans-CN'), AsrLanguage.mandarin);
    expect(asrLanguageHintFromBookLanguage(null), isNull);
    expect(asrLanguageHintFromBookLanguage(''), isNull);
    expect(asrLanguageHintFromBookLanguage('   '), isNull);
  });

  testWidgets('languageHint=english 且偏好存 ja：初值英语、plan 收到英语、偏好不被改写', (
    WidgetTester tester,
  ) async {
    savedLanguage = 'ja';
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
    await tester.pumpWidget(
      wrap(service, (String? _) {}, languageHint: AsrLanguage.english),
    );
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(service.planLanguages, <AsrLanguage>[AsrLanguage.english]);
    expect(
      _statusText(tester),
      contains(kAsrEnglishPack.displayName),
      reason: '就绪行应标出英语包名（初值来自书的语言而非偏好）',
    );
    expect(savedLanguage, 'ja', reason: 'hint 只作初值，不写回偏好');

    // 用户手动切回日语才写回。
    await pickLanguage(tester, AsrLanguage.japanese);
    expect(service.planLanguages.last, AsrLanguage.japanese);
    expect(savedLanguage, 'ja');
  });

  testWidgets('plan 带 probeError：就绪行追加可读的 CPU 降级说明，不显示异常原文', (
    WidgetTester tester,
  ) async {
    // 反馈 eEnV5gBn1K 的原文：用户在面板上直接看到了这句 ArgumentError。
    const String rawError =
        'Invalid argument(s): Provider WEBGPU is not a valid OrtProvider.';
    final _FakeService service = _FakeService(
      ready: true,
      jobsDir: tmp,
      probeError: rawError,
    );
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(t.audiobook_transcribe_probe_failed_hint),
      findsOneWidget,
    );
    expect(find.textContaining('WEBGPU'), findsNothing);
    expect(find.textContaining('Invalid argument'), findsNothing);
  });

  group('asrEncoderFallbackLine（运行中那行回退说明）', () {
    const String probeRaw =
        'Invalid argument(s): Provider WEBGPU is not a valid OrtProvider.';

    test('探测失败导致的回退：给可读说明，不带异常原文', () {
      final String? line = asrEncoderFallbackLine(
        const OnnxProviderResolution(
          requested: <OnnxExecutionProvider>[OnnxExecutionProvider.cpu],
          effective: OnnxExecutionProvider.cpu,
          fallbackReason: 'accelerated provider probe failed: $probeRaw',
        ),
        probeError: probeRaw,
      );
      expect(line, t.audiobook_transcribe_probe_failed_hint);
      expect(line, isNot(contains('WEBGPU')));
    });

    test('GPU 会话被 ORT 拒绝的回退：照旧展示 code: message', () {
      expect(
        asrEncoderFallbackLine(
          const OnnxProviderResolution(
            requested: <OnnxExecutionProvider>[
              OnnxExecutionProvider.directml,
              OnnxExecutionProvider.cpu,
            ],
            effective: OnnxExecutionProvider.cpu,
            fallbackReason: 'ORT_ERROR: D3D12 device lost',
          ),
          probeError: null,
        ),
        t.audiobook_transcribe_fallback(reason: 'ORT_ERROR: D3D12 device lost'),
      );
    });

    test('没回退：不出这一行', () {
      expect(
        asrEncoderFallbackLine(
          const OnnxProviderResolution(
            requested: <OnnxExecutionProvider>[OnnxExecutionProvider.cpu],
            effective: OnnxExecutionProvider.cpu,
          ),
          probeError: probeRaw,
        ),
        isNull,
      );
    });
  });

  testWidgets('plan 无 probeError：就绪行不含探测失败提示', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(t.audiobook_transcribe_probe_failed_hint),
      findsNothing,
    );
  });

  test('导出：用户取消存盘对话框时不写文件、返回 false', () async {
    final File src = File(p.join(tmp.path, 'src.srt'))..writeAsStringSync('1');
    final bool r = await exportTranscribedSrt(
      srtPath: src.path,
      audioPaths: <String>[p.join(tmp.path, 'x.m4b')],
      desktop: true,
      saveFilePicker:
          ({
            required String fileName,
            required String? initialDirectory,
          }) async => null,
    );
    expect(r, isFalse);
  });

  for (final bool apple in <bool>[false, true]) {
    testWidgets('状态块按设计系统分：MD3 是模块色色块，Apple 是分组卡不画块色（apple=$apple）', (
      WidgetTester tester,
    ) async {
      final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
      await tester.pumpWidget(
        wrap(
          service,
          (String? _) {},
          theme: ThemeData(
            extensions: <ThemeExtension<dynamic>>[
              FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
            ],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();
      final Widget card = tester.widget(
        find.byKey(const ValueKey<String>('asr-transcribe-status-card')),
      );
      if (apple) {
        expect(card, isA<AdaptiveSettingsSection>());
      } else {
        expect(card, isA<AnimatedContainer>());
      }
    });
  }

  testWidgets('阶段轨：待下载高亮第一格，下完后打勾（本弹层下过，不算跳过）', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: false, jobsDir: tmp);
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-0-active')),
      findsOneWidget,
    );
    await tester.tap(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_model_download),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-0-done')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-2-pending')),
      findsOneWidget,
    );
  });

  testWidgets('完成态没匹配过正文：后两格空着并说明「使用字幕」后才匹配', (WidgetTester tester) async {
    final File srt = File('${tmp.path}/old.srt')..writeAsStringSync('1\n');
    final _FakeService service = _FakeService(
      ready: true,
      jobsDir: tmp,
      existingSrt: srt.path,
    );
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    // 模型本来就在：下载格是跳过；转录已完成。
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-0-skipped')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-2-done')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-3-pending')),
      findsOneWidget,
    );
    expect(
      _statusText(tester),
      contains(t.audiobook_transcribe_match_after_use),
    );
    expect(
      find.byKey(const ValueKey<String>('asr-coverage-summary')),
      findsNothing,
    );
  });

  testWidgets('完成态有上次匹配的覆盖情况：五格全完成，按档着色显示覆盖率', (WidgetTester tester) async {
    final File srt = File('${tmp.path}/old.srt')..writeAsStringSync('1\n');
    File(asrCoveragePathFor(srt.path)).writeAsStringSync(
      '{"matchedCues":1250,"totalCues":1260,"coveredChars":990,'
      '"spanChars":1000}',
    );
    final _FakeService service = _FakeService(
      ready: true,
      jobsDir: tmp,
      existingSrt: srt.path,
    );
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-4-done')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('asr-coverage-tag-excellent')),
      findsOneWidget,
    );
    expect(
      find.text(t.audiobook_transcribe_coverage_text(pct: '99.0')),
      findsOneWidget,
    );
    expect(
      _statusText(tester),
      isNot(contains(t.audiobook_transcribe_match_after_use)),
    );
  });

  testWidgets('已有完成产物：直接进入完成态，可放弃后重转', (WidgetTester tester) async {
    final File srt = File('${tmp.path}/old.srt')..writeAsStringSync('1\n');
    final _FakeService service = _FakeService(
      ready: true,
      jobsDir: tmp,
      existingSrt: srt.path,
    );
    String? result = 'unset';
    await tester.pumpWidget(wrap(service, (String? r) => result = r));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_use_result),
      findsOneWidget,
    );
    // 上一轮会话留下的产物：本 sheet 没计过时，不能编一个耗时出来。
    expect(find.textContaining(_elapsedTotalPrefix()), findsNothing);
    await tester.tap(
      find.widgetWithText(TextButton, t.audiobook_transcribe_discard),
    );
    await tester.pumpAndSettle();
    expect(service.discardCalls, 1);
    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(TextButton, t.cancel));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  // BUG-3138：完成态曾把语言 / 模型 / 加速全锁死，加速分段还传了个空回调——看着
  // 能点、点了没反应。现在完成态照样能改，改了提示并给「重新转录」。
  testWidgets('完成态能改加速：提示需要重新转录，「重新转录」放掉旧结果按新选项开跑', (
    WidgetTester tester,
  ) async {
    final File srt = File('${tmp.path}/old.srt')..writeAsStringSync('1\n');
    final _FakeService service = _FakeService(
      ready: true,
      jobsDir: tmp,
      existingSrt: srt.path,
    );
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_use_result),
      findsOneWidget,
    );
    expect(
      _statusText(tester),
      contains(t.audiobook_transcribe_retranscribe_hint),
    );
    final FushiSegmentedButton<AsrAccelerationPreference> accel = tester
        .widget<FushiSegmentedButton<AsrAccelerationPreference>>(
          find.byType(FushiSegmentedButton<AsrAccelerationPreference>),
        );
    expect(accel.onSelectionChanged, isNotNull, reason: '完成态加速分段可用');

    final Finder cpu = find.text(t.audiobook_transcribe_accel_cpu);
    await tester.ensureVisible(cpu);
    await tester.pumpAndSettle();
    await tester.tap(cpu);
    await tester.pumpAndSettle();
    expect(service.planPreferences.last, AsrAccelerationPreference.cpuOnly);
    expect(
      _statusText(tester),
      contains(t.audiobook_transcribe_options_changed_hint),
    );
    final Finder retranscribe = find.byKey(
      const ValueKey<String>('asr-transcribe-retranscribe'),
    );
    expect(retranscribe, findsOneWidget);

    await tester.ensureVisible(retranscribe);
    await tester.pumpAndSettle();
    // 重新转录真的开跑（与「就绪 → 开始 → 完成」同一种等法：任务在真实事件循环里跑）。
    await tester.runAsync(() async {
      await tester.tap(retranscribe);
      await _pumpUntil(
        tester,
        () => find
            .widgetWithText(FilledButton, t.audiobook_transcribe_use_result)
            .evaluate()
            .isNotEmpty,
      );
    });
    await tester.pumpAndSettle();
    expect(service.discardCalls, 1);
    expect(service.lastStartPreference, AsrAccelerationPreference.cpuOnly);
    expect(
      find.byKey(const ValueKey<String>('asr-transcribe-retranscribe')),
      findsNothing,
      reason: '按新选项重新生成后，结果与选项又一致了',
    );
  });

  // 真实像素预览（只在 FUSHI_PREVIEW=1 时跑，写 PNG 给 PR 当改后截图）：完成态改了
  // 加速之后的样子。
  testWidgets('preview: 完成态改选项后的弹层（BUG-3138）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(560, 760) * 1.5;
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      for (final String path in <String>[
        r'C:\Windows\Fonts\NotoSansSC-VF.ttf',
        r'C:\Windows\Fonts\segoeui.ttf',
      ]) {
        final File file = File(path);
        if (!file.existsSync()) continue;
        final Uint8List bytes = await file.readAsBytes();
        await (FontLoader(
          'PreviewCJK',
        )..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)))).load();
        return;
      }
    });
    LocaleSettings.setLocale(AppLocale.zhCn);
    addTearDown(() => LocaleSettings.setLocale(AppLocale.en));
    final File srt = File('${tmp.path}/old.srt')..writeAsStringSync('1\n');
    final _FakeService service = _FakeService(
      ready: true,
      jobsDir: tmp,
      existingSrt: srt.path,
    );
    await tester.pumpWidget(
      wrap(
        service,
        (String? _) {},
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF6750A4),
          fontFamily: 'PreviewCJK',
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(t.audiobook_transcribe_accel_cpu));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.audiobook_transcribe_accel_cpu));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final ui.Image image =
          await (_previewBoundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 1.5);
      final ByteData? png = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      final File out = File(
        Platform.environment['FUSHI_PREVIEW_OUT'] ??
            '../.claude/preview/video_library_chrome/05_asr_finished_after.png',
      );
      out.parent.createSync(recursive: true);
      out.writeAsBytesSync(png!.buffer.asUint8List());
    });
  }, skip: Platform.environment['FUSHI_PREVIEW'] != '1');

  // BUG-2375：模型文件被截断/内容不是 onnx 时 ORT 报 `Protobuf parsing failed`，
  // 而整本转录跑在后台 isolate，错误跨边界只剩字符串（`Bad state: ...`），所以
  // 这里的判据只能按文本走。引擎已经把坏档删掉，界面必须退回「需要下载」并说明
  // 原因——从前是停在错误态、把那句 protobuf 原文甩给用户，重试永远同一个错。
  testWidgets('模型读不出图：退回下载态并说明模型已被清除', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp)
      ..startError = StateError(
        'PlatformException(ORT_ERROR, Load model from '
        r'D:\fushi\support\asr_models\reazonspeech-k2-v2\'
        'encoder-epoch-99-avg-1.onnx failed:Protobuf parsing failed., '
        'false, null)',
      );
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();

    await tester.tap(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
    );
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_model_download),
      findsOneWidget,
      reason: '坏档已被删，界面该落回既有的下载阶段',
    );
    expect(
      find.textContaining(t.audiobook_transcribe_model_discarded),
      findsOneWidget,
      reason: '不说一句为什么，用户会以为刚下好的模型没生效',
    );
  });

  testWidgets('非坏档失败仍停在错误态，不谎报模型被清除', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp)
      ..startError = StateError('cuda out of memory');
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();

    await tester.tap(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('cuda out of memory'), findsOneWidget);
    expect(
      find.textContaining(t.audiobook_transcribe_model_discarded),
      findsNothing,
    );
  });

  // 音频文件只能解出开头一段（未下载完的 m4b 后面是全零）：引擎在收尾对账时整本失败，
  // 面板先给一句能照着做的话，原文仍附在后面供排查。从前是任务照样「完成」、
  // 产出只有开头几分钟的字幕。
  testWidgets('音频解不完：错误态提示文件损坏或没下完', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp)
      ..pcmProbedMs = 22257761;
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();

    // 真任务有文件 IO：在 runAsync 里让真事件循环跑到失败，再回 fake async 泛帧。
    await tester.runAsync(() async {
      await tester.tap(
        find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining(t.audiobook_transcribe_audio_incomplete)
            .evaluate()
            .isNotEmpty,
      );
    });
    await tester.pumpAndSettle();

    expect(
      find.textContaining(t.audiobook_transcribe_audio_incomplete),
      findsOneWidget,
    );
    expect(find.textContaining(kAsrIncompleteAudioMarker), findsOneWidget);
  });

  testWidgets('其他失败不带「文件不完整」提示', (WidgetTester tester) async {
    final _FakeService service = _FakeService(ready: true, jobsDir: tmp)
      ..startError = StateError('cuda out of memory');
    await tester.pumpWidget(wrap(service, (String? _) {}));
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    await tester.pumpAndSettle();

    await tester.tap(
      find.widgetWithText(FilledButton, t.audiobook_transcribe_start),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining(t.audiobook_transcribe_audio_incomplete),
      findsNothing,
    );
  });

  group('模型选择', () {
    late AsrModelCatalog catalog;

    Future<void> setCatalog(AsrModelCatalog next) async {
      catalog = next;
      asrModelRegistry = buildAsrModelRegistry(next);
    }

    // 真实 IO 只能在 setUp / tearDown 里做：testWidgets 体内是 fake async，
    // `Directory.systemTemp.createTemp()` 的 Future 永远不会完成，用例会一路挂到
    // 10 分钟超时（症状是「did not complete」，不是断言失败）。
    late Directory modelDir;

    setUp(() async {
      catalog = AsrModelCatalog.empty;
      asrModelRegistry = buildAsrModelRegistry(catalog);
      modelDir = await Directory.systemTemp.createTemp('asr_local_ui_');
      for (final String name in <String>[
        'tokens.txt',
        'encoder-epoch-99-avg-1.onnx',
        'decoder-epoch-99-avg-1.onnx',
        'joiner-epoch-99-avg-1.onnx',
      ]) {
        File(p.join(modelDir.path, name)).writeAsBytesSync(<int>[1, 2, 3]);
      }
    });
    tearDown(() async {
      asrModelRegistry = AsrModelRegistry.builtin();
      if (modelDir.existsSync()) await modelDir.delete(recursive: true);
    });

    Widget wrapWithCatalog(
      _FakeService service, {
      Future<String?> Function()? directoryPicker,
      AsrTranscriptionService Function()? cloudService,
      AsrProofreadHost? proofreadHost,
      bool autoProofread = false,
    }) => wrap(
      service,
      (String? _) {},
      catalogGetter: () => catalog,
      catalogSetter: setCatalog,
      directoryPicker: directoryPicker,
      cloudService: cloudService,
      proofreadHost: proofreadHost,
      autoProofread: autoProofread,
    );

    /// M3E 分段选项卡让弹层 body 变高，800x600 测试窗下模型行落在 body 可滚
    /// 视口之外（下面紧挨固定 footer 的「开始转录」）；先滚到控件再点，同用户操作。
    Future<void> tapScrolledIntoView(WidgetTester tester, String key) async {
      final Finder target = find.byKey(ValueKey<String>(key));
      await tester.ensureVisible(target);
      await tester.pump();
      await tester.tap(target);
    }

    testWidgets('默认显示该语言的内置模型，并列出可切换的备选', (WidgetTester tester) async {
      final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
      await tester.pumpWidget(wrapWithCatalog(service));
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();

      expect(find.text(kAsrJapanesePack.displayName), findsWidgets);

      await tapScrolledIntoView(tester, 'asr-transcribe-model');
      await tester.pumpAndSettle();
      expect(find.text(kAsrOmnilingualPack.displayName), findsWidgets);
    });

    testWidgets('换模型：写进目录并按新包重新规划', (WidgetTester tester) async {
      final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
      await tester.pumpWidget(wrapWithCatalog(service));
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();
      final int plansBefore = service.planLanguages.length;

      await tapScrolledIntoView(tester, 'asr-transcribe-model');
      await tester.pumpAndSettle();
      final Finder entry = find.text(kAsrOmnilingualPack.displayName).last;
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(catalog.choices[AsrLanguage.japanese.tag], kAsrOmnilingualPack.id);
      expect(service.planLanguages.length, greaterThan(plansBefore));
      // 只有日语改了：英语仍是内置英语包。
      expect(
        asrModelRegistry.packForLanguage(AsrLanguage.english)?.id,
        kAsrEnglishPack.id,
      );
    });

    testWidgets('手动指定本地模型：接入后自动选中', (WidgetTester tester) async {
      final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
      await tester.pumpWidget(
        wrapWithCatalog(service, directoryPicker: () async => modelDir.path),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();

      // 「手动指定模型」弹层里有文本框，光标闪烁是一个永不停的动画：
      // pumpAndSettle 会一直等到超时。这几步一律用有限 pump。
      Future<void> settle() async {
        for (int i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      await tapScrolledIntoView(tester, 'asr-transcribe-model-add');
      await settle();
      expect(
        find.byKey(const ValueKey<String>('asr-local-model-pick')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('asr-local-model-pick')),
      );
      await settle();
      await tester.tap(
        find.byKey(const ValueKey<String>('asr-local-model-confirm')),
      );
      await settle();

      expect(catalog.customPacks, hasLength(1));
      final String id = catalog.customPacks.single.id;
      expect(id, startsWith(kAsrCustomPackIdPrefix));
      expect(catalog.choices[AsrLanguage.japanese.tag], id);
      // 这个弹层服务的是有声书（cleanSpeech），选择记在老键上、按它生效。
      expect(
        asrModelRegistry
            .packForLanguage(
              AsrLanguage.japanese,
              profile: AsrAudioProfile.cleanSpeech,
            )
            ?.id,
        id,
      );
    });

    // 反馈 fvrYPia3kW ①：云端 Whisper 转录是下拉里的另一个引擎。
    group('云端转录', () {
      AiProviderConfig? provider;
      CloudWhisperTranscriptionService cloud() =>
          CloudWhisperTranscriptionService(
            resolveProvider: () => provider,
            ffmpeg: _UnusedFfmpeg(),
            jobsRoot: () async => tmp,
          );

      Future<void> pickCloud(WidgetTester tester) async {
        await tapScrolledIntoView(tester, 'asr-transcribe-model');
        await tester.pumpAndSettle();
        final Finder entry = find
            .text(t.audiobook_transcribe_engine_cloud)
            .last;
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await tester.pumpAndSettle();
      }

      FushiFilledButton startButton(WidgetTester tester) =>
          tester.widget<FushiFilledButton>(
            find.ancestor(
              of: find.text(t.audiobook_transcribe_start),
              matching: find.byType(FushiFilledButton),
            ),
          );

      testWidgets('没指派提供商：选云端后说清去哪里配，且不给开始', (WidgetTester tester) async {
        provider = null;
        final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
        await tester.pumpWidget(wrapWithCatalog(service, cloudService: cloud));
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();
        await pickCloud(tester);

        expect(
          catalog.choices[AsrLanguage.japanese.tag],
          kCloudWhisperEngineId,
        );
        expect(
          _statusText(tester),
          contains(t.audiobook_transcribe_engine_cloud_unset),
        );
        expect(startButton(tester).onPressed, isNull);
      });

      testWidgets('指派了提供商：就绪行报云端 + 提供商名，可以开始', (WidgetTester tester) async {
        provider = AiProviderConfig(
          id: 'groq-ui',
          presetId: 'groq',
          name: 'Groq',
          baseUrl: Uri.parse('https://api.groq.com/openai/v1'),
          apiKey: 'gsk_test',
          model: 'whisper-large-v3',
        );
        final _FakeService service = _FakeService(ready: true, jobsDir: tmp);
        await tester.pumpWidget(wrapWithCatalog(service, cloudService: cloud));
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();
        await pickCloud(tester);

        expect(
          _statusText(tester),
          contains('${t.audiobook_transcribe_engine_cloud} · Groq'),
        );
        expect(
          _statusText(tester),
          isNot(contains(t.audiobook_transcribe_engine_cloud_unset)),
        );
        expect(startButton(tester).onPressed, isNotNull);
      });
    });

    // 反馈 fvrYPia3kW ②：完成态的「AI 校对」。
    group('AI 校对', () {
      testWidgets('完成态点 AI 校对：报改了几行，出现「还原原稿」', (WidgetTester tester) async {
        final File srt = File(p.join(tmp.path, 'transcript.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nはい\n\n');
        final _FakeService service = _FakeService(
          ready: true,
          jobsDir: tmp,
          existingSrt: srt.path,
        );
        String? ranOn;
        String? ranLanguage;
        await tester.pumpWidget(
          wrapWithCatalog(
            service,
            proofreadHost: AsrProofreadHost(
              providerName: () => 'DeepSeek',
              run:
                  ({
                    required String srtPath,
                    required String languageTag,
                    required SubtitleCancelToken cancel,
                    void Function(int doneBatches, int totalBatches)?
                    onProgress,
                  }) async {
                    ranOn = srtPath;
                    ranLanguage = languageTag;
                    onProgress?.call(1, 1);
                    // 真实实现写的原稿备份（同步写：widget 测试体内是 fake async）。
                    File(
                      p.join(p.dirname(srtPath), kAsrRawTranscriptFileName),
                    ).writeAsStringSync(srt.readAsStringSync());
                    return AsrTranscriptProofreadFileOutcome(
                      result: AsrTranscriptProofreadOutcome(
                        cues: const <AsrCue>[],
                        totalBatches: 1,
                        appliedBatches: 1,
                        skippedBatches: 0,
                        changedCues: 3,
                        usage: SubtitleAiUsageTally(),
                      ),
                      tokenSidecarWritten: true,
                    );
                  },
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(
            const ValueKey<String>('asr-transcribe-proofread-restore'),
          ),
          findsNothing,
        );
        expect(
          _statusText(tester),
          contains(t.audiobook_transcribe_proofread_hint),
        );
        final Finder button = find.byKey(
          const ValueKey<String>('asr-transcribe-proofread'),
        );
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();

        expect(ranOn, srt.path);
        expect(ranLanguage, AsrLanguage.japanese.tag);
        expect(
          _statusText(tester),
          contains(
            t.audiobook_transcribe_proofread_done(changed: 3, skipped: 0),
          ),
        );
        expect(
          find.byKey(
            const ValueKey<String>('asr-transcribe-proofread-restore'),
          ),
          findsOneWidget,
        );
        // 校对完仍是完成态：「使用字幕」照常可点。
        expect(
          find.widgetWithText(FilledButton, t.audiobook_transcribe_use_result),
          findsOneWidget,
        );
      });

      // 反馈 6Tj3ECtB0Q：视频页「生成字幕」关了保存、开了 AI 校对 → 转录完自动校对一次。
      AsrProofreadHost countingHost(List<String> ranOn) => AsrProofreadHost(
        providerName: () => 'DeepSeek',
        run:
            ({
              required String srtPath,
              required String languageTag,
              required SubtitleCancelToken cancel,
              void Function(int doneBatches, int totalBatches)? onProgress,
            }) async {
              ranOn.add(srtPath);
              return AsrTranscriptProofreadFileOutcome(
                result: AsrTranscriptProofreadOutcome(
                  cues: const <AsrCue>[],
                  totalBatches: 1,
                  appliedBatches: 1,
                  skippedBatches: 0,
                  changedCues: 2,
                  usage: SubtitleAiUsageTally(),
                ),
                tokenSidecarWritten: true,
              );
            },
      );

      testWidgets('autoProofread：完成态的转录稿不用点按钮就校对一次', (
        WidgetTester tester,
      ) async {
        final File srt = File(p.join(tmp.path, 'transcript.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nはい\n\n');
        final _FakeService service = _FakeService(
          ready: true,
          jobsDir: tmp,
          existingSrt: srt.path,
        );
        final List<String> ranOn = <String>[];
        await tester.pumpWidget(
          wrapWithCatalog(
            service,
            proofreadHost: countingHost(ranOn),
            autoProofread: true,
          ),
        );
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();

        expect(ranOn, <String>[srt.path]);
        expect(
          _statusText(tester),
          contains(
            t.audiobook_transcribe_proofread_done(changed: 2, skipped: 0),
          ),
        );
      });

      testWidgets('autoProofread：接回的稿已有校对备份就不再校对；默认不自动校对', (
        WidgetTester tester,
      ) async {
        final File srt = File(p.join(tmp.path, 'transcript.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nはい\n\n');
        File(
          p.join(tmp.path, kAsrRawTranscriptFileName),
        ).writeAsStringSync(srt.readAsStringSync());
        final _FakeService service = _FakeService(
          ready: true,
          jobsDir: tmp,
          existingSrt: srt.path,
        );
        final List<String> ranOn = <String>[];
        await tester.pumpWidget(
          wrapWithCatalog(
            service,
            proofreadHost: countingHost(ranOn),
            autoProofread: true,
          ),
        );
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();
        expect(ranOn, isEmpty);

        File(p.join(tmp.path, kAsrRawTranscriptFileName)).deleteSync();
        await tester.pumpWidget(const SizedBox());
        // 卸掉作用域时 AppModel 连同它接管的偏好仓库一起释放；第二次挂是新的一次
        // 会话，接一份新的宿主资源。
        testHost = await openMemoryHost(tester: tester);
        await tester.pumpWidget(
          wrapWithCatalog(service, proofreadHost: countingHost(ranOn)),
        );
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();
        expect(ranOn, isEmpty);
      });

      testWidgets('没指派「字幕校对」提供商：不发请求，说清去哪里配', (WidgetTester tester) async {
        final File srt = File(p.join(tmp.path, 'transcript.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nはい\n\n');
        final _FakeService service = _FakeService(
          ready: true,
          jobsDir: tmp,
          existingSrt: srt.path,
        );
        int runs = 0;
        await tester.pumpWidget(
          wrapWithCatalog(
            service,
            proofreadHost: AsrProofreadHost(
              providerName: () => null,
              run:
                  ({
                    required String srtPath,
                    required String languageTag,
                    required SubtitleCancelToken cancel,
                    void Function(int doneBatches, int totalBatches)?
                    onProgress,
                  }) async {
                    runs++;
                    throw StateError('must not run');
                  },
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();
        final Finder button = find.byKey(
          const ValueKey<String>('asr-transcribe-proofread'),
        );
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();

        expect(runs, 0);
        expect(
          _statusText(tester),
          contains(t.audiobook_transcribe_proofread_unset),
        );
      });
    });
  });

  group('受限高度布局与流程步骤对比度 (#6297)', () {
    AsrProofreadHost dummyProofreadHost() => AsrProofreadHost(
      providerName: () => 'DeepSeek',
      run:
          ({
            required String srtPath,
            required String languageTag,
            required SubtitleCancelToken cancel,
            void Function(int doneBatches, int totalBatches)? onProgress,
          }) async => AsrTranscriptProofreadFileOutcome(
            result: AsrTranscriptProofreadOutcome(
              cues: const <AsrCue>[],
              totalBatches: 1,
              appliedBatches: 1,
              skippedBatches: 0,
              changedCues: 1,
              usage: SubtitleAiUsageTally(),
            ),
            tokenSidecarWritten: true,
          ),
    );

    Color statusCardBg(WidgetTester tester, ThemeData theme, bool apple) {
      final Widget card = tester.widget(
        find.byKey(const ValueKey<String>('asr-transcribe-status-card')),
      );
      if (card is AnimatedContainer && card.decoration is ShapeDecoration) {
        final Color? color = (card.decoration! as ShapeDecoration).color;
        if (color != null) return color;
      }
      if (apple) {
        return theme.extension<FushiAppleColors>()!.secondaryGroupedBackground;
      }
      return theme.colorScheme.surfaceContainerHigh;
    }

    double wcagContrast(Color fg, Color bg) {
      final Color effectiveFg = fg.a < 1 ? Color.alphaBlend(fg, bg) : fg;
      final double l1 = effectiveFg.computeLuminance();
      final double l2 = bg.computeLuminance();
      return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
    }

    void expectRailContrastAtLeast(
      WidgetTester tester,
      Color bg,
      double minRatio, {
      required String reasonPrefix,
    }) {
      final Finder railTexts = find.descendant(
        of: find.byKey(const ValueKey<String>('asr-pipeline-rail')),
        matching: find.byType(Text),
      );
      expect(railTexts, findsNWidgets(5));
      for (final Element el in railTexts.evaluate()) {
        final Text text = el.widget as Text;
        final Color fg =
            text.style?.color ?? DefaultTextStyle.of(el).style.color!;
        final double ratio = wcagContrast(fg, bg);
        expect(
          ratio,
          greaterThanOrEqualTo(minRatio),
          reason:
              '$reasonPrefix 步骤「${text.data}」对比度 '
              '${ratio.toStringAsFixed(2)}:1 低于 $minRatio:1 '
              '(fg=#${fg.toARGB32().toRadixString(16)}, '
              'bg=#${bg.toARGB32().toRadixString(16)})',
        );
      }
    }

    ThemeData makeTheme({required Brightness brightness, required bool apple}) {
      final ColorScheme scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xFF6750A4),
        brightness: brightness,
      );
      return ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        extensions: <ThemeExtension<dynamic>>[
          FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
          if (apple) FushiAppleColors.of(brightness, const Color(0xFF007AFF)),
        ],
      );
    }

    for (final ({
          String label,
          Size size,
          Brightness brightness,
          bool apple,
          AppLocale locale,
          bool expectPinned,
        })
        c
        in <
          ({
            String label,
            Size size,
            Brightness brightness,
            bool apple,
            AppLocale locale,
            bool expectPinned,
          })
        >[
          (
            label: '800x600 浅色 Fushi (zhCn)',
            size: const Size(800, 600),
            brightness: Brightness.light,
            apple: false,
            locale: AppLocale.zhCn,
            expectPinned: true,
          ),
          (
            label: '800x600 深色 Fushi (zhCn)',
            size: const Size(800, 600),
            brightness: Brightness.dark,
            apple: false,
            locale: AppLocale.zhCn,
            expectPinned: true,
          ),
          (
            label: '560x600 浅色 Fushi (zhCn)',
            size: const Size(560, 600),
            brightness: Brightness.light,
            apple: false,
            locale: AppLocale.zhCn,
            expectPinned: true,
          ),
          (
            label: '800x600 深色 Fushi (en 极限换行)',
            size: const Size(800, 600),
            brightness: Brightness.dark,
            apple: false,
            locale: AppLocale.en,
            expectPinned: false,
          ),
          (
            label: '800x720 深色 Fushi (en)',
            size: const Size(800, 720),
            brightness: Brightness.dark,
            apple: false,
            locale: AppLocale.en,
            expectPinned: false,
          ),
          (
            label: '800x600 浅色 Apple (zhCn)',
            size: const Size(800, 600),
            brightness: Brightness.light,
            apple: true,
            locale: AppLocale.zhCn,
            expectPinned: true,
          ),
          (
            label: '800x600 深色 Apple (zhCn)',
            size: const Size(800, 600),
            brightness: Brightness.dark,
            apple: true,
            locale: AppLocale.zhCn,
            expectPinned: true,
          ),
        ]) {
      testWidgets('完成态 ${c.label}：选项区独立滚动、完成面板与操作区不重叠、步骤文字对比度达标', (
        WidgetTester tester,
      ) async {
        LocaleSettings.setLocale(c.locale);
        addTearDown(() => LocaleSettings.setLocale(AppLocale.en));
        tester.view.physicalSize = c.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final File srt = File(p.join(tmp.path, 'done.srt'))
          ..writeAsStringSync('1\n');
        final _FakeService service = _FakeService(
          ready: true,
          jobsDir: tmp,
          existingSrt: srt.path,
        );
        final ThemeData theme = makeTheme(
          brightness: c.brightness,
          apple: c.apple,
        );
        await tester.pumpWidget(
          wrap(
            service,
            (String? _) {},
            theme: theme,
            proofreadHost: dummyProofreadHost(),
          ),
        );
        await tester.tap(find.byKey(const ValueKey<String>('open')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final Finder statusCard = find.byKey(
          const ValueKey<String>('asr-transcribe-status-card'),
        );
        final Finder optionsScroll = find.byKey(
          const ValueKey<String>('asr-transcribe-options-scroll'),
        );
        final Finder statusScroll = find.byKey(
          const ValueKey<String>('asr-transcribe-status-scroll'),
        );
        final Finder bodyScroll = find.byKey(
          const ValueKey<String>('asr-transcribe-body-scroll'),
        );
        final Finder useButton = find.ancestor(
          of: find.text(t.audiobook_transcribe_use_result),
          matching: find.byType(FushiFilledButton),
        );
        final Finder cancelButton = find.ancestor(
          of: find.text(t.cancel),
          matching: find.byType(FushiTextButton),
        );
        final double buttonsTop = math.min(
          tester.getRect(useButton).top,
          tester.getRect(cancelButton).top,
        );
        final Finder accelBlock = find.byKey(
          const ValueKey<String>('asr-transcribe-accel-block'),
        );

        final bool isPinned = optionsScroll.evaluate().isNotEmpty;
        if (c.expectPinned) {
          expect(isPinned, isTrue, reason: '${c.label} 应走上下分区固定完成面板布局');
        }
        if (isPinned) {
          expect(
            find.ancestor(of: statusCard, matching: optionsScroll),
            findsNothing,
          );
          final Rect optionsRect = tester.getRect(optionsScroll);
          final Rect statusViewportRect = tester.getRect(statusScroll);
          expect(
            optionsRect.bottom,
            lessThanOrEqualTo(statusViewportRect.top - 4),
            reason: '${c.label} 选项滚动视口下沿应与完成面板留有间距且不重叠',
          );
          expect(
            statusViewportRect.bottom,
            lessThanOrEqualTo(buttonsTop - 4),
            reason: '${c.label} 完成面板视口下沿应与操作按钮区留有间距且不重叠',
          );
          final ScrollableState optState = tester.state<ScrollableState>(
            find.descendant(
              of: optionsScroll,
              matching: find.byType(Scrollable),
            ),
          );
          optState.position.jumpTo(optState.position.maxScrollExtent);
          await tester.pumpAndSettle();
          final Rect accelRect = tester.getRect(accelBlock);
          final Rect statusTopRect = tester.getRect(statusScroll);
          expect(
            accelRect.bottom,
            lessThanOrEqualTo(tester.getRect(optionsScroll).bottom + 0.5),
            reason: '${c.label} 选项区滚到底后加速选项底边应完整可见',
          );
          expect(
            accelRect.bottom,
            lessThanOrEqualTo(statusTopRect.top - 4),
            reason: '${c.label} 加速选项滚动可见后不能被完成面板盖住',
          );
        } else {
          expect(bodyScroll, findsOneWidget);
          await tester.ensureVisible(statusCard);
          await tester.pumpAndSettle();
          expect(
            tester.getRect(accelBlock).bottom,
            lessThanOrEqualTo(tester.getRect(statusCard).top - 4),
            reason: '${c.label} 加速选项与完成面板不重叠',
          );
          expect(
            tester.getRect(bodyScroll).bottom,
            lessThanOrEqualTo(buttonsTop - 4),
            reason: '${c.label} 滚动视口下沿与操作按钮区留有间距且不重叠',
          );
        }

        expectRailContrastAtLeast(
          tester,
          statusCardBg(tester, theme, c.apple),
          4.5,
          reasonPrefix: c.label,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('极矮横屏 844x390 完成态：不溢出、不重叠、可滚动看到完成面板', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final File srt = File(p.join(tmp.path, 'done.srt'))
        ..writeAsStringSync('1\n');
      final _FakeService service = _FakeService(
        ready: true,
        jobsDir: tmp,
        existingSrt: srt.path,
      );
      final ThemeData theme = makeTheme(
        brightness: Brightness.dark,
        apple: false,
      );
      await tester.pumpWidget(
        wrap(
          service,
          (String? _) {},
          theme: theme,
          proofreadHost: dummyProofreadHost(),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final Finder accelBlock = find.byKey(
        const ValueKey<String>('asr-transcribe-accel-block'),
      );
      final Finder statusCard = find.byKey(
        const ValueKey<String>('asr-transcribe-status-card'),
      );
      await tester.ensureVisible(statusCard);
      await tester.pumpAndSettle();
      final Rect accelRect = tester.getRect(accelBlock);
      final Rect statusRect = tester.getRect(statusCard);
      final Rect scrollRect = tester.getRect(
        find.ancestor(
          of: statusCard,
          matching: find.byType(SingleChildScrollView),
        ),
      );
      final Rect useRect = tester.getRect(
        find.ancestor(
          of: find.text(t.audiobook_transcribe_use_result),
          matching: find.byType(FushiFilledButton),
        ),
      );
      expect(accelRect.bottom, lessThanOrEqualTo(statusRect.top - 4));
      expect(scrollRect.bottom, lessThanOrEqualTo(useRect.top - 4));
      expect(tester.takeException(), isNull);
    });
  });
}

/// 「总耗时 …」文案里占位符之前的那段，用来在不知道具体秒数时匹配。
String _elapsedTotalPrefix() {
  const String marker = '\u0000';
  return t
      .audiobook_transcribe_elapsed_total(elapsed: marker)
      .split(marker)
      .first;
}

/// 云端服务在这些用例里只做规划与就绪判定，不该真调 ffmpeg。
class _UnusedFfmpeg implements FfmpegBackend {
  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) =>
      throw UnimplementedError('cloud UI tests never run ffmpeg');

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) =>
      throw UnimplementedError('cloud UI tests never run ffprobe');
}
