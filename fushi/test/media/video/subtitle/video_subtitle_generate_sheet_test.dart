import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_generate_sheet.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_model_ports.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiModalSheetFrame;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show VideoSubtitleEpisodeResult;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../helpers/fake_ai_text_completer.dart';
import '../../../helpers/fake_video_subtitle.dart';

class _FakePrefs implements VideoSubtitleGeneratePrefs {
  _FakePrefs({
    this.proofread = false,
    this.consented = false,
    this.saveBesideVideo = true,
    this.frames = false,
    this.framesConsented = false,
  });

  @override
  bool otherSubtitles = true;

  @override
  bool useGlossary = true;

  @override
  Future<void> setOtherSubtitles(bool value) async => otherSubtitles = value;

  @override
  Future<void> setUseGlossary(bool value) async => useGlossary = value;

  @override
  bool frames;

  @override
  bool framesConsented;

  @override
  Future<void> setFrames(bool value) async => frames = value;

  @override
  Future<void> setFramesConsented(bool value) async => framesConsented = value;

  @override
  bool saveBesideVideo;

  @override
  Future<void> setSaveBesideVideo(bool value) async => saveBesideVideo = value;

  @override
  bool proofread;

  @override
  bool consented;

  @override
  VideoSubtitleSegmenterMode segmenter = VideoSubtitleSegmenterMode.window;

  @override
  MossBackendPreference get mossBackend => MossBackendPreference.auto;

  @override
  Future<void> setProofread(bool value) async => proofread = value;

  @override
  Future<void> setConsented(bool value) async => consented = value;

  @override
  Future<void> setSegmenter(VideoSubtitleSegmenterMode value) async =>
      segmenter = value;

  /// 「开始」前问联网搜索抓页确认的次数。
  int webSearchAsks = 0;

  @override
  Future<void> ensureWebSearchPageFetchDecided(BuildContext context) async =>
      webSearchAsks++;
}

/// 模型没下好、而另一处（之前那次弹层 / 设置页）正在下（kZZmXQBv7E）。
class _DownloadingAsr implements VideoSubtitleAsrModelPort {
  final StreamController<ModelAssetProgress> running =
      StreamController<ModelAssetProgress>.broadcast();
  int downloads = 0;

  @override
  Future<bool> isReady({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) async => false;

  @override
  Stream<ModelAssetProgress> download({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) {
    downloads++;
    return running.stream;
  }

  @override
  Stream<ModelAssetProgress>? resumeDownload({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) => running.isClosed ? null : running.stream;
}

/// 按语言分开的识别模型：日语那包正在下（之前那次弹层发起的），普通话没下也没在下。
class _PerLanguageAsr implements VideoSubtitleAsrModelPort {
  final StreamController<ModelAssetProgress> japanese =
      StreamController<ModelAssetProgress>.broadcast();

  @override
  Future<bool> isReady({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) async => false;

  @override
  Stream<ModelAssetProgress> download({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) => language == VideoSubtitleLanguage.japanese
      ? japanese.stream
      : const Stream<ModelAssetProgress>.empty();

  @override
  Stream<ModelAssetProgress>? resumeDownload({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) => language == VideoSubtitleLanguage.japanese && !japanese.isClosed
      ? japanese.stream
      : null;
}

void main() {
  late FushiDatabase db;
  late Directory tmp;
  late FakeVideoSubtitleSettings settings;
  late AppVideoSubtitleTarget target;
  AiTextCompleter completer = FakeAiCompleter(answerAll);
  final List<String> probedAudio = <String>[];

  setUpAll(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDownAll(() => db.close());
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('vsub_sheet_');
    probedAudio.clear();
    settings = FakeVideoSubtitleSettings();
    final File video = File(p.join(tmp.path, 'ep01.mkv'))
      ..writeAsBytesSync(List<int>.filled(32, 1));
    target = AppVideoSubtitleTarget(
      title: 'K-ON 01',
      work: const SubtitleWorkContext(
        workKey: 'collection:1',
        title: 'K-ON',
        originalTitle: 'けいおん!',
      ),
      episodes: <AppVideoSubtitleEpisode>[
        AppVideoSubtitleEpisode(
          bookUid: 'a',
          videoPath: video.path,
          title: 'K-ON 01',
        ),
      ],
      bookUid: 'a',
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  AppVideoSubtitleService buildService({
    VideoSubtitleAsrModelPort asrModelPort = const ReadyModels(),
    List<AudioTrackFacts> audioTracks = const <AudioTrackFacts>[],
  }) => AppVideoSubtitleService(
    database: db,
    settings: settings,
    glossaryStore: MemoryGlossaryStore(),
    jobRegistry: VideoRemoteJobRegistry(),
    jobsRoot: () async => Directory(p.join(tmp.path, 'jobs')),
    probeDurationMs: (String _) async => 24 * 60 * 1000,
    probeAudioTracks: (String path) async {
      probedAudio.add(path);
      return audioTracks;
    },
    mossPort: const ReadyModels(),
    asrModelPort: asrModelPort,
    recognizerResolver:
        ({
          required VideoSubtitleSegmenterMode mode,
          MossBackendPreference mossBackend = MossBackendPreference.auto,
          VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
          AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
        }) async =>
            VideoSubtitleRecognizerChoice(recognizer: FakeVideoRecognizer()),
    // 音乐的歌曲档判定（真实现会探内存、建 ASR 服务）：测试里固定按歌曲。
    musicAudioProfile: (VideoSubtitleLanguage _) async => AsrAudioProfile.song,
    completerFactory: (AiProviderConfig _, {required Future<void> cancelled}) =>
        (completer: completer, close: () {}),
    // widget 测试里不起真 ffmpeg：画面一律取不到（开关与选项照常走）。
    frameSource: (String videoPath, int atMs) async => null,
  );

  Future<int> pumpSheet(
    WidgetTester tester,
    AppVideoSubtitleService service,
    _FakePrefs prefs, {
    VideoSubtitleInAppTranscribe? onTranscribeInApp,
  }) async {
    int openedSettings = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 900,
            child: VideoSubtitleGenerateSheet(
              service: service,
              target: target,
              prefs: prefs,
              openAiSettings: (BuildContext _) async => openedSettings++,
              onTranscribeInApp: onTranscribeInApp,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return openedSettings;
  }

  VideoSubtitleLanguage selectedLanguage(WidgetTester tester) => tester
      .widget<SegmentedButton<VideoSubtitleLanguage>>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('video-subtitle-ai-language')),
          matching: find.byWidgetPredicate(
            (Widget w) => w is SegmentedButton<VideoSubtitleLanguage>,
          ),
        ),
      )
      .selected
      .single;

  VoidCallback? startPressed(WidgetTester tester) => tester
      .widget<FushiFilledButton>(
        find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
      )
      .onPressed;

  testWidgets('云端转录独立指派，配置后显示计费提示，免本地模型和分段', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _PerLanguageAsr asr = _PerLanguageAsr();
    await asr.japanese.close();
    settings.provider = testProvider();
    final AppVideoSubtitleService service = buildService(asrModelPort: asr);
    await pumpSheet(tester, service, _FakePrefs());
    const ValueKey<String> cloud = ValueKey<String>('video-subtitle-cloud');
    expect(startPressed(tester), isNull);
    await tester.tap(find.byKey(cloud));
    await tester.pumpAndSettle();
    expect(
      find.text(t.audiobook_transcribe_engine_cloud_unset),
      findsOneWidget,
    );
    expect(startPressed(tester), isNull);
    expect(find.text(t.video_subtitle_ai_segmenter_label), findsNothing);
    final AiProviderConfig provider = testProvider();
    settings.cloudTranscriptionProvider = provider;
    await tester.tap(
      find.byKey(const ValueKey<String>('video-subtitle-cloud-settings')),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        t.audiobook_transcribe_engine_cloud_hint(name: provider.displayName),
      ),
      findsOneWidget,
    );
    expect(startPressed(tester), isNotNull);
    await tester.tap(find.byKey(cloud));
    await tester.pumpAndSettle();
    expect(startPressed(tester), isNull);
  });

  testWidgets('重开弹层接回进行中的模型下载：显示进度、下载钮不再可点（不另起写者）', (
    WidgetTester tester,
  ) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _DownloadingAsr asr = _DownloadingAsr();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSubtitleGenerateSheet(
            service: buildService(asrModelPort: asr),
            target: target,
            prefs: _FakePrefs(),
            openAiSettings: (BuildContext _) async {},
          ),
        ),
      ),
    );
    asr.running.add(
      const ModelAssetProgress(
        receivedBytes: 40,
        totalBytes: 100,
        currentItem: 'model.onnx_data',
        cancelling: false,
      ),
    );
    await tester.pump();
    await tester.pump();

    final Finder button = find.byKey(
      const ValueKey<String>('video-subtitle-ai-model-download'),
    );
    expect(button, findsOneWidget);
    expect(tester.widget<FushiOutlinedButton>(button).onPressed, isNull);
    expect(asr.downloads, 0, reason: '接回而不是重新发起');

    await asr.running.close();
    await tester.pump();
    await tester.pump();
    expect(
      tester.widget<FushiOutlinedButton>(button).onPressed,
      isNotNull,
      reason: '那条结束后（仍未就绪）才允许再点',
    );
  });

  testWidgets('AI 校对开着但没指派提供商：显示引导，「开始」不可点', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _FakePrefs prefs = _FakePrefs(proofread: true, consented: true);
    int opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSubtitleGenerateSheet(
            service: buildService(),
            target: target,
            prefs: prefs,
            openAiSettings: (BuildContext _) async => opened++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-ai-no-provider')),
      findsOneWidget,
    );
    expect(startPressed(tester), isNull);
    await tester.tap(
      find.byKey(const ValueKey<String>('video-subtitle-ai-open-settings')),
    );
    await tester.pumpAndSettle();
    expect(opened, 1);

    // 指派之后回到面板：显示提供商与费用预估，「开始」可点。
    settings.provider = testProvider();
    await tester.tap(
      find.byKey(const ValueKey<String>('video-subtitle-ai-open-settings')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-ai-provider')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-ai-estimate')),
      findsOneWidget,
    );
    expect(startPressed(tester), isNotNull);
  });

  // 字幕工作台把面板直接嵌进工具栏：选项与「开始」都在，但没有弹层外框和「关闭」
  // 按钮（那里 pop 掉的会是整个工作台），滚动交给外层。
  testWidgets('嵌入形态：选项与开始按钮照常，没有弹层外框和关闭按钮', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _FakePrefs prefs = _FakePrefs();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VideoSubtitleGenerateSheet(
              embedded: true,
              service: buildService(),
              target: target,
              prefs: prefs,
              openAiSettings: (BuildContext _) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FushiModalSheetFrame), findsNothing);
    expect(find.byType(FushiTextButton), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-ai-language')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
      findsOneWidget,
    );
  });

  // 反馈 6Tj3ECtB0Q：视频页单集入口合并后，面板里「保存字幕文件」决定走哪条原流程。
  group('保存字幕文件（合并入口）', () {
    Finder byKey(String key) => find.byKey(ValueKey<String>(key));

    testWidgets('整季 / 音乐入口不传回调：没有保存开关，照旧是管线面板', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(900, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpSheet(
        tester,
        buildService(),
        _FakePrefs(saveBesideVideo: false),
      );
      expect(byKey('video-subtitle-save-beside'), findsNothing);
      expect(byKey('video-subtitle-ai-language'), findsOneWidget);
      expect(byKey('video-subtitle-ai-start'), findsOneWidget);
      expect(byKey('video-subtitle-transcribe-start'), findsNothing);
    });

    testWidgets('默认开着保存：管线全部选项都在，「开始」起管线任务', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(900, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final List<bool> handedOff = <bool>[];
      final AppVideoSubtitleService service = buildService();
      await pumpSheet(
        tester,
        service,
        _FakePrefs(),
        onTranscribeInApp: ({required bool proofread}) =>
            handedOff.add(proofread),
      );
      expect(byKey('video-subtitle-save-beside'), findsOneWidget);
      expect(byKey('video-subtitle-save-beside-hint'), findsOneWidget);
      expect(byKey('video-subtitle-ai-language'), findsOneWidget);
      expect(byKey('video-subtitle-ai-segmenter'), findsOneWidget);
      expect(byKey('video-subtitle-transcribe-start'), findsNothing);
      await tester.tap(byKey('video-subtitle-ai-start'));
      await tester.pump();
      expect(handedOff, isEmpty);
      expect(service.latestJobFor(target), isNotNull);
    });

    testWidgets('关掉保存：只剩 AI 校对，「开始」交给本机转录并带上校对开关', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(900, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      settings.provider = testProvider();
      final _FakePrefs prefs = _FakePrefs(proofread: true, consented: true);
      final List<bool> handedOff = <bool>[];
      final AppVideoSubtitleService service = buildService();
      await pumpSheet(
        tester,
        service,
        prefs,
        onTranscribeInApp: ({required bool proofread}) =>
            handedOff.add(proofread),
      );
      expect(byKey('video-subtitle-ai-glossary'), findsOneWidget);

      await tester.tap(byKey('video-subtitle-save-beside'));
      await tester.pumpAndSettle();
      expect(prefs.saveBesideVideo, isFalse);
      expect(byKey('video-subtitle-save-off-hint'), findsOneWidget);
      expect(byKey('video-subtitle-ai-language'), findsNothing);
      expect(byKey('video-subtitle-ai-segmenter'), findsNothing);
      expect(byKey('video-subtitle-ai-glossary'), findsNothing);
      expect(byKey('video-subtitle-ai-estimate'), findsNothing);
      expect(byKey('video-subtitle-ai-proofread'), findsOneWidget);
      expect(byKey('video-subtitle-ai-start'), findsNothing);

      await tester.tap(byKey('video-subtitle-transcribe-start'));
      await tester.pumpAndSettle();
      expect(handedOff, <bool>[true]);
      expect(service.latestJobFor(target), isNull);
    });

    testWidgets('记住上次关了保存；不开 AI 时交出的校对开关为 false', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(900, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final List<bool> handedOff = <bool>[];
      await pumpSheet(
        tester,
        buildService(),
        _FakePrefs(saveBesideVideo: false),
        onTranscribeInApp: ({required bool proofread}) =>
            handedOff.add(proofread),
      );
      expect(byKey('video-subtitle-save-off-hint'), findsOneWidget);
      await tester.tap(byKey('video-subtitle-transcribe-start'));
      await tester.pumpAndSettle();
      expect(handedOff, <bool>[false]);
    });
  });

  testWidgets('开 AI 时「开始」先过联网搜索抓页确认', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings.provider = testProvider();
    final _FakePrefs ai = _FakePrefs(proofread: true, consented: true);
    await pumpSheet(tester, buildService(), ai);
    await tester.tap(
      find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
    );
    // 任务跑起来后进度条一直在动，不能 pumpAndSettle。
    await tester.pump();
    expect(ai.webSearchAsks, 1);
  });

  testWidgets('不开 AI：「开始」不问联网搜索抓页确认', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _FakePrefs plain = _FakePrefs();
    await pumpSheet(tester, buildService(), plain);
    await tester.tap(
      find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
    );
    await tester.pump();
    expect(plain.webSearchAsks, 0);
  });

  testWidgets('首次开启 AI 校对先说明会发送什么：取消则不开，同意才开并记下', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _FakePrefs prefs = _FakePrefs();
    await pumpSheet(tester, buildService(), prefs);
    final Finder toggle = find.byKey(
      const ValueKey<String>('video-subtitle-ai-proofread'),
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('What AI proofreading sends'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(prefs.proofread, isFalse);
    expect(prefs.consented, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(prefs.consented, isTrue);
    expect(prefs.proofread, isTrue);

    // 同意过：再关再开不再弹说明。
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('What AI proofreading sends'), findsNothing);
    expect(prefs.proofread, isTrue);
  });

  testWidgets('参考画面：首次打开先说明会发送什么，取消不开、同意才开并记下；'
      '提供商没开图片输入时直说画面不会发送', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings.provider = testProvider();
    final _FakePrefs prefs = _FakePrefs(proofread: true, consented: true);
    await pumpSheet(tester, buildService(), prefs);
    final Finder toggle = find.byKey(
      const ValueKey<String>('video-subtitle-ai-frames'),
    );
    final Finder unsupported = find.byKey(
      const ValueKey<String>('video-subtitle-ai-frames-unsupported'),
    );
    expect(toggle, findsOneWidget);
    expect(unsupported, findsNothing);

    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('Send video frames to the AI?'), findsOneWidget);
    await tester.tap(find.text("Don't send frames"));
    await tester.pumpAndSettle();
    expect(prefs.frames, isFalse);
    expect(prefs.framesConsented, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(prefs.frames, isTrue);
    expect(prefs.framesConsented, isTrue);
    // 这个提供商没开图片输入：开关开着也发不出去，面板直说。
    expect(unsupported, findsOneWidget);

    // 同意过：再关再开不再弹说明。
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(prefs.frames, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('Send video frames to the AI?'), findsNothing);
    expect(prefs.frames, isTrue);
  });

  testWidgets('参考画面开着且提供商能收图：任务带上画面选项与视频页交来的参考字幕；'
      '没开 AI 校对时不带画面', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings.provider = testProvider().copyWith(acceptsImages: true);
    const SubtitleEvidenceTrack pinned = SubtitleEvidenceTrack(
      label: 'player-secondary',
      kind: SubtitleEvidenceKind.text,
      language: 'zh',
      cues: <SubtitleEvidenceCue>[
        SubtitleEvidenceCue(startMs: 0, endMs: 1000, text: '你好'),
      ],
    );
    final String videoPath = target.episodes.single.videoPath;
    SubtitleEvidenceTrack? playing;

    Future<AppVideoSubtitleOptions> startWith(_FakePrefs prefs) async {
      playing = null;
      final AppVideoSubtitleService service = buildService();
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: Scaffold(
            body: SizedBox(
              height: 900,
              child: VideoSubtitleGenerateSheet(
                service: service,
                target: target,
                prefs: prefs,
                openAiSettings: (BuildContext _) async {},
                pinnedEvidence: () => <String, List<SubtitleEvidenceTrack>>{
                  videoPath: <SubtitleEvidenceTrack>[?playing],
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey<String>('video-subtitle-ai-frames-unsupported'),
        ),
        findsNothing,
      );
      // 面板开着期间换上的对照字幕：点「开始」时现取，不是打开那一刻的快照。
      playing = pinned;
      await tester.tap(
        find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
      );
      // 任务跑起来后进度条一直在动，不能 pumpAndSettle。
      await tester.pump();
      final AppVideoSubtitleJob job = service.latestJobFor(target)!;
      job.cancel();
      await tester.pump();
      return job.options;
    }

    final AppVideoSubtitleOptions withAi = await startWith(
      _FakePrefs(
        proofread: true,
        consented: true,
        frames: true,
        framesConsented: true,
      ),
    );
    expect(withAi.frames, isTrue);
    expect(withAi.pinnedEvidence[videoPath], <SubtitleEvidenceTrack>[pinned]);

    final AppVideoSubtitleOptions withoutAi = await startWith(
      _FakePrefs(frames: true, framesConsented: true),
    );
    expect(withoutAi.proofread, isFalse);
    expect(withoutAi.frames, isFalse);
  });

  testWidgets('三样 AI 参考不开 AI 校对也看得见；各自的开关进任务', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings.provider = testProvider().copyWith(acceptsImages: true);
    Finder row(String key) => find.byKey(ValueKey<String>(key));
    const List<String> rows = <String>[
      'video-subtitle-ai-subtitles',
      'video-subtitle-ai-use-glossary',
      'video-subtitle-ai-frames',
    ];
    Future<AppVideoSubtitleService> open(_FakePrefs prefs) async {
      final AppVideoSubtitleService service = buildService();
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: Scaffold(
            body: SizedBox(
              height: 1500,
              child: VideoSubtitleGenerateSheet(
                service: service,
                target: target,
                prefs: prefs,
                openAiSettings: (BuildContext _) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return service;
    }

    await open(_FakePrefs());
    for (final String key in rows) {
      expect(row(key), findsOneWidget, reason: key);
    }

    final _FakePrefs prefs = _FakePrefs(proofread: true, consented: true);
    final AppVideoSubtitleService service = await open(prefs);
    for (final String key in rows.take(2)) {
      await tester.tap(row(key));
      await tester.pumpAndSettle();
    }
    expect(prefs.otherSubtitles, isFalse);
    expect(prefs.useGlossary, isFalse);
    await tester.tap(row('video-subtitle-ai-start'));
    await tester.pump();
    final AppVideoSubtitleJob job = service.latestJobFor(target)!;
    job.cancel();
    await tester.pump();
    expect(job.options.otherSubtitles, isFalse);
    expect(job.options.useGlossary, isFalse);
    expect(job.options.frames, isFalse);
  });

  testWidgets('在旧说明下同意过的用户：开始时补看一次画面说明——点「不发画面」关掉开关、'
      '任务照常按纯文字开始；同意则带画面并记下', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings.provider = testProvider().copyWith(acceptsImages: true);

    Future<AppVideoSubtitleOptions> startAndAnswer(
      _FakePrefs prefs,
      String answer,
    ) async {
      final AppVideoSubtitleService service = buildService();
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: Scaffold(
            body: SizedBox(
              height: 900,
              child: VideoSubtitleGenerateSheet(
                service: service,
                target: target,
                prefs: prefs,
                openAiSettings: (BuildContext _) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Send video frames to the AI?'), findsOneWidget);
      expect(service.latestJobFor(target), isNull);
      await tester.tap(find.text(answer));
      // 任务跑起来后进度条一直在动，不能 pumpAndSettle。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final AppVideoSubtitleJob job = service.latestJobFor(target)!;
      job.cancel();
      await tester.pump();
      return job.options;
    }

    final _FakePrefs declined = _FakePrefs(
      proofread: true,
      consented: true,
      frames: true,
    );
    final AppVideoSubtitleOptions plain = await startAndAnswer(
      declined,
      "Don't send frames",
    );
    expect(plain.proofread, isTrue);
    expect(plain.frames, isFalse);
    expect(declined.frames, isFalse);
    expect(declined.framesConsented, isFalse);

    final _FakePrefs accepted = _FakePrefs(
      proofread: true,
      consented: true,
      frames: true,
    );
    final AppVideoSubtitleOptions withFrames = await startAndAnswer(
      accepted,
      'Turn on',
    );
    expect(withFrames.frames, isTrue);
    expect(accepted.frames, isTrue);
    expect(accepted.framesConsented, isTrue);
  });

  testWidgets('首次开 AI 校对的说明写明了画面：同意即两样都记下；提供商收不了图时开着也不带画面、'
      '不打扰用户', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings.provider = testProvider();
    final _FakePrefs prefs = _FakePrefs(frames: true);
    final AppVideoSubtitleService service = buildService();
    await pumpSheet(tester, service, prefs);
    await tester.tap(
      find.byKey(const ValueKey<String>('video-subtitle-ai-proofread')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(prefs.consented, isTrue);
    expect(prefs.framesConsented, isTrue);

    // 纯文字提供商：开关开着，画面不会发，开始时也不弹画面说明。
    final _FakePrefs textOnly = _FakePrefs(
      proofread: true,
      consented: true,
      frames: true,
    );
    final AppVideoSubtitleService plainService = buildService();
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: Scaffold(
          body: SizedBox(
            height: 900,
            child: VideoSubtitleGenerateSheet(
              service: plainService,
              target: target,
              prefs: textOnly,
              openAiSettings: (BuildContext _) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
    );
    await tester.pump();
    expect(find.text('Send video frames to the AI?'), findsNothing);
    final AppVideoSubtitleJob job = plainService.latestJobFor(target)!;
    job.cancel();
    await tester.pump();
    expect(job.options.frames, isFalse);
    expect(textOnly.frames, isTrue);
  });

  testWidgets('AI 请求失败的任务：重开面板接回，显示「暂停：AI 请求失败（原因）」与「继续」', (
    WidgetTester tester,
  ) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings.provider = testProvider();
    final AppVideoSubtitleService service = buildService();
    completer = ExplodingAiCompleter('quota_exhausted');
    await tester.runAsync(() async {
      await service
          .start(target, const AppVideoSubtitleOptions(proofread: true))
          .done;
    });
    await pumpSheet(
      tester,
      service,
      _FakePrefs(proofread: true, consented: true),
    );
    expect(find.textContaining('Paused: AI request failed'), findsOneWidget);
    expect(find.textContaining(t.ai_error_quota_exhausted), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-ai-resume')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-ai-start')),
      findsNothing,
    );
  });

  testWidgets('只有中文音轨：语言默认中文，可手动改回日语', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpSheet(
      tester,
      buildService(
        audioTracks: const <AudioTrackFacts>[
          AudioTrackFacts(index: 1, language: 'chi'),
        ],
      ),
      _FakePrefs(),
    );
    expect(selectedLanguage(tester), VideoSubtitleLanguage.mandarin);

    final Finder ja = find.byKey(
      const ValueKey<String>('video-subtitle-ai-language-ja'),
    );
    await tester.ensureVisible(ja);
    await tester.tap(ja);
    await tester.pumpAndSettle();
    expect(selectedLanguage(tester), VideoSubtitleLanguage.japanese);
  });

  testWidgets('日中双音轨：语言默认日语（原有行为）', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpSheet(
      tester,
      buildService(
        audioTracks: const <AudioTrackFacts>[
          AudioTrackFacts(index: 1, language: 'jpn'),
          AudioTrackFacts(index: 2, language: 'chi'),
        ],
      ),
      _FakePrefs(),
    );
    expect(selectedLanguage(tester), VideoSubtitleLanguage.japanese);
  });

  testWidgets('换了语言后，另一门语言那条下载的进度 / 失败不写进当前语言的模型状态', (
    WidgetTester tester,
  ) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _PerLanguageAsr asr = _PerLanguageAsr();
    // 只有中文音轨：面板先按日语接回日语那条下载，猜出普通话后切过去。
    await pumpSheet(
      tester,
      buildService(
        asrModelPort: asr,
        audioTracks: const <AudioTrackFacts>[
          AudioTrackFacts(index: 1, language: 'chi'),
        ],
      ),
      _FakePrefs(),
    );
    expect(selectedLanguage(tester), VideoSubtitleLanguage.mandarin);

    final Finder button = find.byKey(
      const ValueKey<String>('video-subtitle-ai-model-download'),
    );
    expect(
      tester.widget<FushiOutlinedButton>(button).onPressed,
      isNotNull,
      reason: '普通话模型没在下，下载钮可点',
    );

    asr.japanese.add(
      const ModelAssetProgress(
        receivedBytes: 40,
        totalBytes: 100,
        currentItem: 'parakeet.onnx',
        cancelling: false,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      tester.widget<FushiOutlinedButton>(button).onPressed,
      isNotNull,
      reason: '日语那条的进度不属于普通话模型，不能把普通话的下载钮挡掉',
    );

    asr.japanese.addError(StateError('ja download failed'));
    await asr.japanese.close();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('ja download failed'), findsNothing);
  });

  AppVideoSubtitleTarget retarget({
    String? contentLanguage,
    String? originalLanguage,
  }) => AppVideoSubtitleTarget(
    title: target.title,
    work: SubtitleWorkContext(
      workKey: target.work.workKey,
      title: target.work.title,
      originalTitle: target.work.originalTitle,
      originalLanguage: originalLanguage,
    ),
    episodes: <AppVideoSubtitleEpisode>[
      for (final AppVideoSubtitleEpisode e in target.episodes)
        AppVideoSubtitleEpisode(
          bookUid: e.bookUid,
          videoPath: e.videoPath,
          title: e.title,
          contentLanguage: contentLanguage,
        ),
    ],
    bookUid: target.bookUid,
  );

  String? languageHint(WidgetTester tester) {
    final Finder f = find.byKey(
      const ValueKey<String>('video-subtitle-ai-language-source'),
    );
    return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
  }

  testWidgets('视频设了内容语言 zh：压过只有 jpn 的音轨，不探测音轨，提示来由', (
    WidgetTester tester,
  ) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    target = retarget(contentLanguage: 'zh-Hans', originalLanguage: 'ja');
    await pumpSheet(
      tester,
      buildService(
        audioTracks: const <AudioTrackFacts>[
          AudioTrackFacts(index: 1, language: 'jpn'),
        ],
      ),
      _FakePrefs(),
    );
    expect(selectedLanguage(tester), VideoSubtitleLanguage.mandarin);
    expect(probedAudio, isEmpty);
    expect(languageHint(tester), t.video_subtitle_ai_language_from_content);
  });

  testWidgets('音轨没标语言：按刮削原语言 zh 选中文；手动改后提示消失', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    target = retarget(originalLanguage: 'zh');
    await pumpSheet(
      tester,
      buildService(
        audioTracks: const <AudioTrackFacts>[AudioTrackFacts(index: 1)],
      ),
      _FakePrefs(),
    );
    expect(selectedLanguage(tester), VideoSubtitleLanguage.mandarin);
    expect(probedAudio, hasLength(1));
    expect(languageHint(tester), t.video_subtitle_ai_language_from_metadata);

    final Finder ja = find.byKey(
      const ValueKey<String>('video-subtitle-ai-language-ja'),
    );
    await tester.ensureVisible(ja);
    await tester.tap(ja);
    await tester.pumpAndSettle();
    expect(selectedLanguage(tester), VideoSubtitleLanguage.japanese);
    expect(languageHint(tester), isNull);
  });

  testWidgets('什么语言信息都没有：日语，提示是默认', (WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpSheet(tester, buildService(), _FakePrefs());
    expect(selectedLanguage(tester), VideoSubtitleLanguage.japanese);
    expect(languageHint(tester), t.video_subtitle_ai_language_from_default);
  });

  group('音乐「先分离人声」开关（拍板 W_wrz-ZPU8）', () {
    Finder byKey(String key) => find.byKey(ValueKey<String>(key));

    AppVideoSubtitleTarget musicTarget() {
      final File song = File(p.join(tmp.path, 'news.flac'))
        ..writeAsBytesSync(List<int>.filled(32, 1));
      return AppVideoSubtitleTarget(
        title: 'NHK ニュース',
        work: const SubtitleWorkContext(workKey: 'album:nhk', title: 'NHK'),
        episodes: <AppVideoSubtitleEpisode>[
          AppVideoSubtitleEpisode(videoPath: song.path, title: 'NHK ニュース'),
        ],
        sink: _MusicSink(),
        key: 'music:track:n1',
        settingScopes: const <String>['music:track:n1', 'music:album:nhk'],
      );
    }

    bool switchValue(WidgetTester tester) => tester
        .widget<Switch>(
          find.descendant(
            of: byKey('music-subtitle-vocal-separation'),
            matching: find.byType(Switch),
          ),
        )
        .value;

    testWidgets('歌曲默认开：按歌曲档；关掉后按原音频档跑、记在条目上', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(900, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      target = musicTarget();
      final AppVideoSubtitleService service = buildService();
      await pumpSheet(tester, service, _FakePrefs());
      expect(switchValue(tester), isTrue);
      expect(byKey('music-subtitle-vocal-separation-on'), findsOneWidget);

      await tester.tap(byKey('music-subtitle-vocal-separation'));
      await tester.pumpAndSettle();
      expect(switchValue(tester), isFalse);
      expect(byKey('music-subtitle-vocal-separation-off'), findsOneWidget);
      expect(settings.vocalSeparation, <String, bool>{'music:track:n1': false});

      await tester.tap(byKey('video-subtitle-ai-start'));
      await tester.pump();
      final AppVideoSubtitleJob job = service.latestJobFor(target)!;
      expect(job.options.audioProfile, AsrAudioProfile.mixedAudio);
    });

    testWidgets('整张专辑上关过：单曲打开时沿用（关着），开回来只记在单曲上', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(900, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      target = musicTarget();
      settings.vocalSeparation['music:album:nhk'] = false;
      await pumpSheet(tester, buildService(), _FakePrefs());
      expect(switchValue(tester), isFalse);
      expect(byKey('music-subtitle-vocal-separation-off'), findsOneWidget);

      await tester.tap(byKey('music-subtitle-vocal-separation'));
      await tester.pumpAndSettle();
      expect(switchValue(tester), isTrue);
      expect(settings.vocalSeparation, <String, bool>{
        'music:album:nhk': false,
        'music:track:n1': true,
      });
    });

    testWidgets('视频目标没有这个开关', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(900, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpSheet(tester, buildService(), _FakePrefs());
      expect(byKey('music-subtitle-vocal-separation'), findsNothing);
    });
  });
}

/// 音乐库落点替身：面板只看 [domain]（音乐），任务登记什么都不写。
class _MusicSink implements AppSubtitleOutputSink {
  @override
  AppSubtitleTargetDomain get domain => AppSubtitleTargetDomain.music;

  @override
  Directory? exportDirFor(String mediaPath) => null;

  @override
  bool get usesStyleReference => false;

  @override
  VideoRemoteJobKind get mirrorKind => VideoRemoteJobKind.subtitleGenerate;

  @override
  String mirrorSubject(AppVideoSubtitleTarget target) => target.key;

  @override
  Future<List<String>> extraEvidenceFiles(
    AppVideoSubtitleEpisode episode,
  ) async => const <String>[];

  @override
  bool get registersSkippedExisting => false;

  @override
  Future<List<String>> register(
    AppVideoSubtitleEpisode episode,
    VideoSubtitleEpisodeResult result,
  ) async => const <String>[];
}
