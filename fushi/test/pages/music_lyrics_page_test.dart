import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show GestureSettings;

import 'package:file_picker/file_picker.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kMiddleMouseButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart';
import 'package:fushi/src/media/music/lyrics/lrclib_client.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/music_disc_art.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/music/music_study_tracker.dart';
import 'package:fushi/src/media/playback_route_marks.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show MinePopupResult;
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_display_sheet.dart';
import 'package:fushi/src/pages/implementations/music/music_settings_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_page.dart';
import 'package:fushi/src/pages/implementations/music/music_queue_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart';
import 'package:fushi/src/second_screen/companion/companion_context.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/test_music_host.dart';
import '../helpers/fake_anki_repository.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// 歌词页（音乐 P1，设计 §6 / §12）的 widget 测试：真 `MusicPlayerEngine`（替身输出后端）、
/// 真 `MusicLyricsService`（内存库 + 临时目录 sidecar，解析走真 Rust 库）、真弹窗宿主。
class _Backend implements MusicOutputBackend {
  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);
  final List<String> log = <String>[];

  @override
  Stream<MusicBackendEvent> get events => controller.stream;

  @override
  Future<void> applySettings(MusicOutputSettings settings) async {}

  @override
  Future<void> openPair(
    MusicPlayItem current,
    MusicPlayItem? next, {
    required bool play,
    MusicTransition transition = MusicTransition.gapless,
    Duration startAt = Duration.zero,
  }) async => log.add('open:${current.trackUid}');

  @override
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  }) async {}

  @override
  Future<void> play() async => log.add('play');

  @override
  Future<void> pause() async => log.add('pause');

  @override
  Future<void> seek(Duration position) async =>
      log.add('seek:${position.inMilliseconds}');

  @override
  Future<void> setAbLoop(Duration? a, Duration? b) async =>
      log.add('ab:${a?.inMilliseconds}-${b?.inMilliseconds}');

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() => controller.close();

  @override
  Future<MusicSignalPathSnapshot?> readSignalPath() async => null;

  @override
  Future<List<MusicAudioDevice>> listAudioDevices() async =>
      const <MusicAudioDevice>[];
}

class _OneFilePicker extends FilePicker {
  _OneFilePicker(this.path);

  final String path;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult(<PlatformFile>[
    PlatformFile(name: path.split(RegExp(r'[\\/]')).last, path: path, size: 1),
  ]);
}

class _NoDesktop implements MusicDesktopLyricsSurface {
  @override
  bool get isSupported => false;

  @override
  Future<bool> show() async => false;

  @override
  Future<void> hide() async {}

  @override
  Future<void> showBlock(
    String text,
    int currentStart,
    int currentLength,
  ) async {}

  @override
  Future<void> highlight(int start, int length) async {}

  @override
  Future<void> setPlaying(bool playing) async {}
}

class _RecordingAnki extends FakeAnkiRepository {
  final List<AnkiMiningContext> mined = <AnkiMiningContext>[];

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    mined.add(context);
    return const MineOutcome.success(
      note: AnkiNoteHandle(collection: 'test', noteId: 77),
    );
  }

  /// 覆写（点 ✓ 选「覆盖这张」）收到的 (noteId, 上下文)。
  final List<({int noteId, AnkiMiningContext context})> updated =
      <({int noteId, AnkiMiningContext context})>[];

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    updated.add((noteId: note.noteId, context: context));
    return MineOutcome.success(note: note);
  }
}

class _LyricsAppModel extends AppModel {
  _LyricsAppModel({
    required this.db,
    required this.backend,
    required PreferencesRepository prefs,
    required Directory dir,
  }) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _LyricsAppModelTheme();
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
    // 同正式 initialise：偏好变了经 AppModel 转发，watch appProvider 的页面跟着重建。
    // 订阅的是接上的那份（覆写版）：写入经 app.prefsRepo 走它，通知也由它发。
    prefsRepo.addListener(notifyListeners);
  }

  final FushiDatabase db;
  final _Backend backend;
  final List<String> searches = <String>[];

  // 与真 AppModel 同口径从偏好读音量（制卡句子音频跟随播放音量要读到它）。
  late final MusicPlayerEngine _engine = MusicPlayerEngine(
    backendFactory: () => backend,
    baseSettings: () => MusicOutputSettings(
      gapless: true,
      replayGain: MusicReplayGainMode.off,
      volume: MusicPreferences(prefsRepo).musicVolume,
    ),
  );

  late final MusicSession _session = MusicSession(
    engine: _engine,
    audio: audioCtrl,
    hasSystemMediaSession: platformServices.hasSystemMediaSession,
    audiobook: audiobookHost.audiobookSession,
    database: () => db,
    showMediaNotification: () => false,
  );

  /// 歌词页发出的 LRCLIB 请求（在线自动解析是关的，只有用户主动搜索会发）。
  final List<Uri> lrclibCalls = <Uri>[];

  /// 非 null 时 LRCLIB 请求挂在这里直到 complete（测搜索进行中的界面）。
  Completer<void>? lrclibGate;

  late final MusicLyricsService _lyrics = MusicLyricsService(
    database: () => db,
    lrclib: LrclibClient(
      transport: (Uri uri) async {
        lrclibCalls.add(uri);
        await lrclibGate?.future;
        return uri.path == '/api/search'
            ? (status: 200, body: '[]')
            : (status: 404, body: '');
      },
    ),
    onlineEnabled: () => false,
    readEmbedded: (String _, int? _) async => const <EmbeddedLyrics>[],
    parse: (Uint8List b, String h, int? d) async =>
        FushiLyrics.parse(b, hint: h, durationMs: d),
  );

  late final MusicLyricsLive _live = MusicLyricsLive(
    engine: _engine,
    service: _lyrics,
    desktop: _NoDesktop(),
    desktopEnabled: () => false,
    desktopSpan: () => (before: 0, after: 1),
    mediaSessionEnabled: () => false,
    sessionOwnerChanged: audioCtrl.sessionOwner,
    musicOwnsSession: () => true,
  );

  int learningActions = 0;

  late final MusicStudyTracker _study = _CountingTracker(this);

  @override
  MusicHost createMusicHost() => TestMusicHost(
    this,
    session: () => _session,
    lyrics: () => _lyrics,
    lyricsLive: () => _live,
    study: () => _study,
  );

  /// 「查词时暂停」设置（用例可关）。
  bool lookupPause = true;

  @override
  List<String> get enabledAudioSources => const <String>[];

  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    fakeLookup,
  );

  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    searches.add(query.rawTerm);
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _LyricsAppModelPrefs
            ? prefsRepo
            : _LyricsAppModelPrefs(prefsRepo, this),
      );
}

/// [_LyricsAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _LyricsAppModelPrefs extends PreferencesRepository {
  _LyricsAppModelPrefs(super.base, this._app) : super.sharing();

  final _LyricsAppModel _app;

  @override
  Object? getPref(String key, {Object? defaultValue}) {
    if (key == 'music_lyrics_lookup_pause') return _app.lookupPause;
    return super.getPref(key, defaultValue: defaultValue);
  }

  @override
  bool get popupBottomDocked => false;
}

/// [_LyricsAppModel] 覆写的 [ThemeNotifier] 成员。
class _LyricsAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class _CountingTracker extends MusicStudyTracker {
  _CountingTracker(this.app)
    : super(
        engine: app._engine,
        database: () => null,
        listeningCountsAsStudy: () => false,
        idleTimeout: () => const Duration(minutes: 10),
        statCalendar: () =>
            const StatCalendar(dayResetHour: 0, weekStartDay: DateTime.monday),
      );

  final _LyricsAppModel app;

  @override
  void noteLearningAction() {
    app.learningActions++;
    super.noteLearningAction();
  }
}

void main() {
  final MusicLyricsClipExtractor ffmpegClip = musicLyricsClipExtractor;
  late FushiDatabase db;
  late Directory dir;
  late _Backend backend;
  late _LyricsAppModel app;
  late _RecordingAnki anki;

  MusicPlayItem item() => MusicPlayItem(
    trackUid: 'uid-1',
    path: '${dir.path}${Platform.pathSeparator}song.flac',
    title: 'Night Run',
    artist: 'YOASOBI',
    durationMs: 60000,
  );

  Future<void> pumpPage(WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.en);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => app),
          ...popupMiningTargetTestOverrides(),
          ankiRepositoryProvider.overrideWith((Ref ref) => anki),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: const MusicLyricsPage(),
          ),
        ),
      ),
    );
    // sidecar 读文件 / 解析、后台 isolate 找 .cdg 都是真 IO：交替让真异步区跑一拍、推一帧，
    // 至少 10 拍，且推到页面报告这首的歌词已落地为止——不按真实时长猜（原先固定 10 × 20 ms，
    // 满载的慢 worker 上歌词还没出来，后面按语义标签找行就扑空）。
    final State<StatefulWidget> state = tester.state(
      find.byType(MusicLyricsPage),
    );
    bool settled() => (state as dynamic).lyricsLoadSettled as bool;
    for (int i = 0; i < 10 || !settled(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('fushi_lyrics_page_');
    File(
      '${dir.path}${Platform.pathSeparator}song.flac',
    ).writeAsBytesSync(<int>[0]);
    File(
      '${dir.path}${Platform.pathSeparator}song.lrc',
    ).writeAsStringSync('[00:01.00]夜に駆ける\n[00:04.00]沈むように\n[00:08.00]溶けていく\n');
    backend = _Backend();
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    app = _LyricsAppModel(db: db, backend: backend, prefs: prefs, dir: dir);
    app.shortcutRegistry.loadDefaults(TargetPlatform.windows);
    anki = _RecordingAnki();
    // 卡型有字段要 `{sentence-audio}`：句子音频只在落点有字段接时才裁（反馈
    // fvCxyVxE9l，BaseAnkiRepository.wantsSentenceAudio）；制卡用例要的是「映射了
    // 句子音频」这一前提，「不要音频」仍由 MiningRequestOverrides.omitAudio 单独覆盖。
    await anki.saveSettings(
      const AnkiSettings(
        fieldMappings: <String, String>{
          'Sentence': '{sentence}',
          'SentenceAudio': '{sentence-audio}',
        },
      ),
    );
    await app.musicHost.musicSession.engine.playQueue(<MusicPlayItem>[item()]);
    // 暂停态：歌词视图不挂逐帧 Ticker，pumpAndSettle 能停下来。
    await app.musicHost.musicSession.engine.pause();
  });

  // 系统媒体会话判据来自平台服务（假服务 = 没有）：setUp 里已经放过一首，也不该去起
  // audio_service——macOS 宿主上它会连带调 path_provider、在测试绑定里抛
  // MissingPluginException。宿主平台无关：判据只看注入的平台服务。
  test(
    'playing music under fake platform services never starts audio_service',
    () {
      expect(app.platformServices.hasSystemMediaSession, isFalse);
      expect(app.audioCtrl.audioHandler, isNull);
    },
  );

  final bool Function() asrGate = musicSubtitleAsrSupported;

  /// 卸载歌词页。页里的 MV 背景控制器（#4249）盯着 drift `.watch()` 的绑定流，卸载时退订
  /// 会让 drift `StreamQueryStore.markAsClosed` 排一个零延时 timer；不补一帧它就留到
  /// 用例结束的 pending-timer 校验，必红并把后面的用例全挂到超时（同
  /// home_dashboard_page_test 的说明）。
  Future<void> unmountPage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    // 必须带时长：不带时长的 pump() 不推进假时钟，零延时 timer 不会跑。
    await tester.pump(Duration.zero);
  }

  Future<void> settle(WidgetTester tester, {int rounds = 10}) async {
    for (int i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  tearDown(() async {
    musicSubtitleAsrSupported = asrGate;
    musicLyricsClipExtractor = ffmpegClip;
    await db.close();
    dir.deleteSync(recursive: true);
  });

  testWidgets('sidecar 歌词渲染成逐行（语义标签）；整首偏移实时生效并落库', (WidgetTester tester) async {
    await pumpPage(tester);
    expect(find.bySemanticsLabel('夜に駆ける'), findsOneWidget);
    expect(find.bySemanticsLabel('沈むように'), findsOneWidget);
    // 偏移在顶栏「设置」面板的「歌词」页里（用户 2026-12-10：主控件区不再放偏移）。
    expect(
      find.byKey(const ValueKey<String>('music_lyrics_offset_later')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('music_lyrics_settings')),
    );
    await tester.pumpAndSettle();
    final Finder offsetRow = find.byKey(
      const ValueKey<String>('music.lyrics_offset'),
    );
    expect(
      find.descendant(of: offsetRow, matching: find.text('0 ms')),
      findsOneWidget,
    );
    final Finder later = find.descendant(
      of: offsetRow,
      matching: find.byTooltip(t.increase),
    );
    await tester.ensureVisible(later);
    await tester.pumpAndSettle();
    await tester.tap(later);
    await tester.pump();
    expect(
      find.descendant(of: offsetRow, matching: find.text('100 ms')),
      findsOneWidget,
      reason: '面板订阅歌词页的偏移，开着就跟着变',
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    final MusicLyricRow row =
        await tester.runAsync(
              () =>
                  (db.select(db.musicLyrics)..where(
                        ($MusicLyricsTable r) => r.source.equals('sidecar'),
                      ))
                      .getSingle(),
            )
            as MusicLyricRow;
    expect(row.offsetMs, 100);

    await unmountPage(tester);
  });

  // 拍板台 left3645（方案 B）：QRC 自带注音轨和正文对不上时整首不挂，歌词页说一句「已隐藏」；
  // 对得上的不提示。
  const String qrcBody =
      '[1000,2000]夜(1000,500)に(1500,500)駆(2000,500)け(2500,500)';
  const ValueKey<String> rubyDroppedNotice = ValueKey<String>(
    'music_lyrics_ruby_dropped_notice',
  );
  void useQrcSidecar(String kana) {
    final String sep = Platform.pathSeparator;
    File('${dir.path}${sep}song.lrc').deleteSync();
    File('${dir.path}${sep}song.qrc').writeAsStringSync('$kana\n$qrcBody\n');
  }

  testWidgets('QRC 注音轨对不上：歌词照常显示，并提示注音已隐藏', (WidgetTester tester) async {
    useQrcSidecar('[kana:1よる]');
    await pumpPage(tester);
    expect(find.bySemanticsLabel(RegExp('夜に駆け')), findsWidgets);
    expect(find.byKey(rubyDroppedNotice), findsOneWidget);
    expect(find.text(t.music_lyrics_ruby_dropped_notice), findsOneWidget);
    await unmountPage(tester);
  });

  testWidgets('QRC 注音轨对得上：不提示注音已隐藏', (WidgetTester tester) async {
    useQrcSidecar('[kana:1よる1か]');
    await pumpPage(tester);
    expect(find.bySemanticsLabel(RegExp('夜に駆け')), findsWidgets);
    expect(find.byKey(rubyDroppedNotice), findsNothing);
    await unmountPage(tester);
  });

  // GitHub #3354 → 2026-12-10 三态：设置 › 音乐 › 歌词「非当前行」/ 字号 / 对齐 / 逐字高亮
  // 接到歌词视图，改了即时生效。
  testWidgets('歌词显示偏好（非当前行 / 字号 / 对齐 / 逐字高亮）接到歌词视图并即时生效', (
    WidgetTester tester,
  ) async {
    KaraokeLyricsAppearance appearance() => tester
        .widget<KaraokeLyricsView>(find.byType(KaraokeLyricsView))
        .appearance;

    await pumpPage(tester);
    expect(appearance().inactiveLines, KaraokeInactiveLines.blur);
    expect(appearance().align, KaraokeLyricsAlign.start);
    expect(appearance().syllableHighlight, isTrue);
    final double baseSize = appearance().fontSize;

    final MusicPreferences musicPrefs = MusicPreferences(app.prefsRepo);
    await tester.runAsync(() async {
      await musicPrefs.setMusicLyricsInactiveLines(KaraokeInactiveLines.hidden);
      await musicPrefs.setMusicLyricsFontScale(1.2);
      await musicPrefs.setMusicLyricsAlign(KaraokeLyricsAlign.center);
      await musicPrefs.setMusicLyricsSyllableHighlight(false);
    });
    await tester.pump();
    expect(appearance().inactiveLines, KaraokeInactiveLines.hidden);
    expect(appearance().fontSize, closeTo(baseSize * 1.2, 1e-6));
    expect(appearance().align, KaraokeLyricsAlign.center);
    expect(appearance().syllableHighlight, isFalse);

    await tester.runAsync(
      () => musicPrefs.setMusicLyricsInactiveLines(KaraokeInactiveLines.clear),
    );
    await tester.pump();
    expect(appearance().blurInactive, isFalse);

    await unmountPage(tester);
  });

  // 音乐设置入口：与视频 / 有声书同一机制，播放页顶栏直接开设置页「音乐」分类的同一份
  // schema（不用退出去到全局设置里调）。
  testWidgets('顶栏「设置」打开音乐设置面板（渲染 buildMusicDestination 的同一份 schema）', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('music_lyrics_settings')),
    );
    await tester.pumpAndSettle();
    // 有歌词时先开在「歌词」页，「音乐」是旁边那一页。
    expect(find.byType(MusicSettingsPanel), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('music_panel_tab_music')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MusicSettingsPanel), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text(t.music_gapless_title),
      200,
      scrollable: find
          .descendant(
            of: find.byType(MusicSettingsPanel),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text(t.music_gapless_title), findsOneWidget);
    await unmountPage(tester);
  });

  // 歌词显示快切：顶栏「设置」打开播放设置面板的「歌词」页（设置 › 音乐 › 歌词的投影）；歌词没有的
  // 那类副行整行禁用。
  testWidgets('播放设置「歌词」页：切翻译即时生效并落库，没有的罗马音 / 注音禁用', (
    WidgetTester tester,
  ) async {
    // LRC 同一时间戳的第二行 = 翻译。
    File(
      '${dir.path}${Platform.pathSeparator}song.lrc',
    ).writeAsStringSync('[00:01.00]夜に駆ける\n[00:01.00]奔向夜晚\n[00:04.00]沈むように\n');
    KaraokeLyricsView view() =>
        tester.widget<KaraokeLyricsView>(find.byType(KaraokeLyricsView));

    await pumpPage(tester);
    expect(view().appearance.showTranslation, isTrue, reason: '默认双语');
    expect(view().appearance.showRomanization, isTrue);
    expect(view().appearance.showRuby, isTrue);

    await tester.tap(
      find.byKey(const ValueKey<String>('music_lyrics_settings')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('music_player_settings_panel')),
      findsOneWidget,
    );

    FushiSwitch switchOf(String key) => tester.widget<FushiSwitch>(
      find.descendant(
        of: find.byKey(ValueKey<String>(key)),
        matching: find.byType(FushiSwitch),
      ),
    );
    expect(switchOf('music.lyrics_show_translation').onChanged, isNotNull);
    expect(switchOf('music.lyrics_show_romanization').onChanged, isNull);
    expect(switchOf('music.lyrics_show_ruby').onChanged, isNull);
    expect(find.text(t.music_lyrics_show_romanization_missing), findsOneWidget);
    expect(find.text(t.music_lyrics_show_ruby_missing), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey<String>('music.lyrics_show_translation')),
        matching: find.byType(FushiSwitch),
      ),
    );
    await settle(tester);
    final MusicPreferences musicPrefs = MusicPreferences(app.prefsRepo);
    expect(musicPrefs.musicLyricsShowTranslation, isFalse);
    expect(switchOf('music.lyrics_show_translation').value, isFalse);
    expect(view().appearance.showTranslation, isFalse, reason: '单语');

    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_side_sheet_close')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() => musicPrefs.setMusicLyricsShowTranslation(true));
    await tester.pump();
    expect(view().appearance.showTranslation, isTrue);

    // 设置页那两项（罗马音 / 注音）写同一组偏好，歌词页即时跟上。
    await tester.runAsync(
      () => musicPrefs.setMusicLyricsShowRomanization(false),
    );
    await tester.runAsync(() => musicPrefs.setMusicLyricsShowRuby(false));
    await tester.pump();
    expect(view().appearance.showRomanization, isFalse);
    expect(view().appearance.showRuby, isFalse);

    await unmountPage(tester);
  });

  // #4365 审查遗留：面板开着时切歌，置灰状态必须跟着新歌词走。原先面板拿的是打开那一刻
  // 算好的 MusicLyricsExtras 快照，切到没翻译的歌后「翻译」仍可点，关掉重开才对。
  testWidgets('播放设置「歌词」页开着时切歌：置灰状态跟着新歌词刷新', (WidgetTester tester) async {
    File(
      '${dir.path}${Platform.pathSeparator}song.lrc',
    ).writeAsStringSync('[00:01.00]夜に駆ける\n[00:01.00]奔向夜晚\n[00:04.00]沈むように\n');
    // 第二首：只有原文，没有翻译。
    File(
      '${dir.path}${Platform.pathSeparator}plain.flac',
    ).writeAsBytesSync(<int>[0]);
    File(
      '${dir.path}${Platform.pathSeparator}plain.lrc',
    ).writeAsStringSync('[00:01.00]群青\n[00:04.00]嗚呼\n');

    await pumpPage(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('music_lyrics_settings')),
    );
    await tester.pumpAndSettle();
    FushiSwitch switchOf(String key) => tester.widget<FushiSwitch>(
      find.descendant(
        of: find.byKey(ValueKey<String>(key)),
        matching: find.byType(FushiSwitch),
      ),
    );
    expect(switchOf('music.lyrics_show_translation').onChanged, isNotNull);

    await tester.runAsync(() async {
      await app.musicHost.musicSession.engine.playQueue(<MusicPlayItem>[
        MusicPlayItem(
          trackUid: 'uid-2',
          path: '${dir.path}${Platform.pathSeparator}plain.flac',
          title: 'Gunjo',
          artist: 'YOASOBI',
          durationMs: 60000,
        ),
      ]);
      await app.musicHost.musicSession.engine.pause();
    });
    final State<StatefulWidget> state = tester.state(
      find.byType(MusicLyricsPage),
    );
    bool settled() => (state as dynamic).lyricsLoadSettled as bool;
    for (int i = 0; i < 10 || !settled(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    // 面板没关：同一个面板里「翻译」已经置灰并换成缺失说明。
    expect(
      find.byKey(const ValueKey<String>('music_player_settings_panel')),
      findsOneWidget,
    );
    expect(switchOf('music.lyrics_show_translation').onChanged, isNull);
    expect(find.text(t.music_lyrics_show_translation_missing), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_side_sheet_close')),
    );
    await tester.pumpAndSettle();
    await unmountPage(tester);
  });

  test('MusicLyricsExtras：按时间轴里实际有的翻译 / 罗马音 / 注音判定', () {
    const LyricTimeline plain = LyricTimeline(
      format: 'lrc',
      lines: <LyricLine>[
        LyricLine(
          startMs: 0,
          endMs: 1000,
          syllables: <LyricSyllable>[
            LyricSyllable(text: '夜', startMs: 0, endMs: 1000),
          ],
        ),
      ],
    );
    final MusicLyricsExtras none = MusicLyricsExtras.of(plain);
    expect(
      (none.translation, none.romanization, none.ruby),
      (false, false, false),
    );
    expect(MusicLyricsExtras.of(null).ruby, isFalse);

    const LyricTimeline rich = LyricTimeline(
      format: 'ttml',
      lines: <LyricLine>[
        LyricLine(
          startMs: 0,
          endMs: 1000,
          romanization: 'yoru',
          syllables: <LyricSyllable>[
            LyricSyllable(text: '夜', startMs: 0, endMs: 1000, ruby: 'よる'),
          ],
        ),
      ],
    );
    final MusicLyricsExtras all = MusicLyricsExtras.of(rich);
    expect((all.romanization, all.ruby), (true, true));
  });

  // BUG-4084 追加（用户 2026-11-05）：音乐播放页也是「播放页」，盖住浏览器时浏览页要让
  // 网页停下。
  testWidgets('音乐播放页把自己的路由登记成播放页，关掉即撤登记', (WidgetTester tester) async {
    await pumpPage(tester);
    final Route<dynamic> route = ModalRoute.of(
      tester.element(find.byType(MusicLyricsPage)),
    )!;
    expect(playbackRouteMarks.isPlayback(route), isTrue);
    await unmountPage(tester);
    expect(playbackRouteMarks.isPlayback(route), isFalse);
  });

  testWidgets('唱片模式：专辑有盘面扫描图就转真盘面，没有才画黑胶 + 封面贴标', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1424, 951);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await MusicPreferences(
      app.prefsRepo,
    ).setMusicLyricsLayout(MusicLyricsLayout.disc.prefValue);
    final String disc = '${dir.path}${Platform.pathSeparator}disc.png';
    File(disc).writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      ),
    );
    addTearDown(
      () => MusicDiscArtIndex.instance.publish(const <String, String>{}),
    );
    MusicDiscArtIndex.instance.publish(<String, String>{'al-1': disc});
    await app.musicHost.musicSession.engine.playQueue(<MusicPlayItem>[
      MusicPlayItem(
        trackUid: 'uid-1',
        path: '${dir.path}${Platform.pathSeparator}song.flac',
        title: 'Night Run',
        albumUid: 'al-1',
        durationMs: 60000,
      ),
    ]);
    await app.musicHost.musicSession.engine.pause();
    await pumpPage(tester);
    const ValueKey<String> realDisc = ValueKey<String>(
      'music-player-real-disc',
    );
    expect(find.byKey(realDisc), findsOneWidget);
    // 中心轴孔挖空（扫描图孔里的底板白不再露出来）。
    final ClipPath hole = tester.widget<ClipPath>(
      find
          .descendant(of: find.byKey(realDisc), matching: find.byType(ClipPath))
          .first,
    );
    final Path clip = hole.clipper!.getClip(const Size(400, 400));
    expect(clip.contains(const Offset(200, 200)), isFalse);
    expect(clip.contains(const Offset(200, 20)), isTrue);

    // 盘面图映射里没有这张专辑：回退黑胶。
    MusicDiscArtIndex.instance.publish(const <String, String>{});
    await tester.pump();
    expect(find.byKey(realDisc), findsNothing);
    await unmountPage(tester);
  });

  testWidgets('歌词页开着时切配置：布局当场换成新配置的', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1424, 951);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await MusicPreferences(
      app.prefsRepo,
    ).setMusicLyricsLayout(MusicLyricsLayout.stage.prefValue);
    final String disc = '${dir.path}${Platform.pathSeparator}disc.png';
    File(disc).writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      ),
    );
    addTearDown(
      () => MusicDiscArtIndex.instance.publish(const <String, String>{}),
    );
    MusicDiscArtIndex.instance.publish(<String, String>{'al-1': disc});
    await app.musicHost.musicSession.engine.playQueue(<MusicPlayItem>[
      MusicPlayItem(
        trackUid: 'uid-1',
        path: '${dir.path}${Platform.pathSeparator}song.flac',
        title: 'Night Run',
        albumUid: 'al-1',
        durationMs: 60000,
      ),
    ]);
    await app.musicHost.musicSession.engine.pause();
    await pumpPage(tester);
    const ValueKey<String> realDisc = ValueKey<String>(
      'music-player-real-disc',
    );
    expect(find.byKey(realDisc), findsNothing, reason: '前提：歌词居中布局没有唱片');

    await switchProfilePrefs(app.prefsRepo, db, <String, Object>{
      'music_lyrics_layout': MusicLyricsLayout.disc.prefValue,
    });
    await tester.pump();
    expect(find.byKey(realDisc), findsOneWidget);
    await unmountPage(tester);
  });

  testWidgets('分栏布局：有盘面扫描图才把唱片插在封面后面，没有只摆封面', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1424, 951);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await MusicPreferences(
      app.prefsRepo,
    ).setMusicLyricsLayout(MusicLyricsLayout.split.prefValue);
    final String disc = '${dir.path}${Platform.pathSeparator}disc.png';
    File(disc).writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      ),
    );
    addTearDown(
      () => MusicDiscArtIndex.instance.publish(const <String, String>{}),
    );
    MusicDiscArtIndex.instance.publish(<String, String>{'al-1': disc});
    await app.musicHost.musicSession.engine.playQueue(<MusicPlayItem>[
      MusicPlayItem(
        trackUid: 'uid-1',
        path: '${dir.path}${Platform.pathSeparator}song.flac',
        title: 'Night Run',
        albumUid: 'al-1',
        durationMs: 60000,
      ),
    ]);
    await app.musicHost.musicSession.engine.pause();
    await pumpPage(tester);
    const ValueKey<String> sleeve = ValueKey<String>(
      'music-player-sleeve-disc',
    );
    expect(find.byKey(sleeve), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(sleeve),
        matching: find.byKey(const ValueKey<String>('music-player-real-disc')),
      ),
      findsOneWidget,
    );

    // 封面与唱片共用一层整组倾斜（HBK-AUDIT-228）：唱片的祖先里有 group 倾斜层，
    // 且封面（倾斜高光所在的封面框）也在同一层底下，两者不会一个倾、一个平。
    final Finder groupTilt = find.descendant(
      of: find.byKey(sleeve),
      matching: find.byWidgetPredicate((Widget w) => w is FushiTilt && w.group),
    );
    expect(groupTilt, findsOneWidget);
    expect(
      find.descendant(
        of: groupTilt,
        matching: find.byKey(const ValueKey<String>('music-player-real-disc')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: groupTilt, matching: find.byType(FushiTiltGlare)),
      findsWidgets,
    );

    // D2 方案 A：唱片在封面后面——封套 Stack 里唱片先画、封面后画（盖住唱片），
    // 封面整张可见，唱片只从封面右边缘露出。
    const ValueKey<String> realDisc = ValueKey<String>(
      'music-player-real-disc',
    );
    final Finder sleeveStack = find
        .ancestor(of: find.byKey(realDisc), matching: find.byType(Stack))
        .first;
    final Stack stack = tester.widget<Stack>(sleeveStack);
    // 中间一层是封面落在盘面上的投影。
    expect(stack.children, hasLength(3));
    expect(
      find.descendant(
        of: find.byWidget(stack.children.first),
        matching: find.byKey(realDisc),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byWidget(stack.children.last),
        matching: find.byType(FushiTiltGlare),
      ),
      findsWidgets,
    );
    // 进场滑完：唱片右缘越过封面右缘（露出），整组外框在左栏里居中。
    await tester.pump(const Duration(seconds: 2));
    final Rect coverRect = tester.getRect(sleeveStack);
    final Rect discRect = tester.getRect(find.byKey(realDisc));
    expect(discRect.right, greaterThan(coverRect.right + 1));
    expect(discRect.left, greaterThan(coverRect.left));
    final Rect group = coverRect.expandToInclude(discRect);
    expect(
      group.center.dx,
      moreOrLessEquals(tester.getCenter(find.byKey(sleeve)).dx, epsilon: 0.5),
    );

    // 没有盘面扫描图：只摆封面，不画任何唱片（拍板台 SsFKKF0bo0：银色 CD 与黑胶
    // 兜底都不要）。封面尺寸与有唱片时的封套一致，不随左栏列宽放大。
    final Size sleeveSize = tester.getSize(find.byKey(sleeve));
    MusicDiscArtIndex.instance.publish(const <String, String>{});
    await tester.pump();
    expect(find.byKey(sleeve), findsNothing);
    const ValueKey<String> plain = ValueKey<String>(
      'music-player-sleeve-plain',
    );
    expect(find.byKey(plain), findsOneWidget);
    expect(tester.getSize(find.byKey(plain)), sleeveSize);
    expect(
      find.descendant(
        of: find.byKey(plain),
        matching: find.byType(RotationTransition),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('music-player-real-disc')),
      findsNothing,
    );
    await unmountPage(tester);
  });

  testWidgets('宽屏歌词页有返回键（窄屏顶栏有关闭键，宽屏原本没有退出口）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1424, 951);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpPage(tester);
    expect(
      find.byKey(const ValueKey<String>('music_lyrics_back')),
      findsOneWidget,
    );
    await unmountPage(tester);
  });

  // 群反馈 2026-12-24：「有些是侧边栏有的是下拉框有的是 panel，统一」。播放页的面板都是
  // 同一条侧边栏，从一块切到另一块不关再开。
  const List<(String, String)> panels = <(String, String)>[
    ('music_lyrics_more', 'lyrics'),
    ('music_lyrics_search', 'search'),
    ('music_lyrics_queue', 'queue'),
    ('music_lyrics_settings', 'settings'),
  ];
  Finder k(String key) => find.byKey(ValueKey<String>(key));

  testWidgets('宽屏：每个面板入口都开同一条贴右侧边栏，点外面收起', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1424, 951);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpPage(tester);
    for (final (String button, String id) in panels) {
      await tester.tap(k(button));
      await tester.pumpAndSettle();
      expect(k('music_panel_page_$id'), findsOneWidget, reason: id);
      final Rect sheet = tester.getRect(k('fushi_reader_side_sheet'));
      expect(sheet.right, 1424, reason: id);
      expect(sheet.height, 951, reason: id);
      await tester.tapAt(const Offset(40, 400));
      await tester.pumpAndSettle();
      expect(k('fushi_reader_side_sheet'), findsNothing, reason: id);
    }
    await unmountPage(tester);
  });

  testWidgets('侧边栏旁的图标原地切换面板，路由不关；切到歌词动画就进全屏动画', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1424, 951);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpPage(tester);
    await tester.tap(k('music_lyrics_settings'));
    await tester.pumpAndSettle();
    final Element sheet = tester.element(k('fushi_reader_side_sheet'));
    for (final (String _, String id) in panels) {
      await tester.tap(k('music_panel_switch_$id'));
      await tester.pumpAndSettle();
      expect(k('music_panel_page_$id'), findsOneWidget, reason: id);
      expect(
        tester.element(k('fushi_reader_side_sheet')),
        same(sheet),
        reason: id,
      );
    }
    expect(find.byType(MusicLyricVisualizerView), findsNothing);
    await tester.tap(k('music_panel_switch_visualizer'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(k('music_visualizer_panel'), findsOneWidget);
    expect(find.byType(MusicLyricVisualizerView), findsOneWidget);
    await unmountPage(tester);
  });

  testWidgets('窄屏：底部弹层，切换图标横在弹层底部', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpPage(tester);
    await tester.ensureVisible(k('music_lyrics_queue'));
    await tester.tap(k('music_lyrics_queue'));
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueuePanel), findsOneWidget);
    final Rect sheet = tester.getRect(k('fushi_reader_side_sheet'));
    expect(sheet.bottom, 860);
    expect(sheet.top, greaterThan(40));
    await tester.tap(k('music_panel_switch_settings'));
    await tester.pumpAndSettle();
    expect(k('music_player_settings_panel'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('AB 循环：当前行 → 再加一行 → 关；循环点是曲目时间', (WidgetTester tester) async {
    await pumpPage(tester);
    backend.controller.add(
      const MusicBackendPosition(Duration(milliseconds: 1500), null),
    );
    await tester.pump();

    await tester.tap(
      find.byKey(const ValueKey<String>('music_lyrics_ab_loop')),
    );
    await tester.pump();
    // LRC 行级：第一行 [1 s, 4 s)（终点取下一行起点）。
    expect(backend.log, contains('ab:1000-4000'));
    expect(
      app.musicHost.musicSession.engine.abLoop?.b,
      const Duration(seconds: 4),
    );
    expect(app.learningActions, 1, reason: 'AB 循环算学习动作（D4）');

    await tester.pump(const Duration(milliseconds: 300));
    // 宽屏左栏（封面 + 标题 + 进度 + 按钮组 + 工具行）在 800×600 下超过一屏、本身可滚动；
    // 「再加一行」开 AB 后才出现在工具行里，先滚到可见再点（与用户操作一致）。
    final Finder extend = find.byKey(
      const ValueKey<String>('music_lyrics_ab_loop_extend'),
    );
    await tester.ensureVisible(extend);
    await tester.pump();
    await tester.tap(extend);
    await tester.pump();
    expect(backend.log, contains('ab:1000-8000'));

    await tester.tap(
      find.byKey(const ValueKey<String>('music_lyrics_ab_loop')),
    );
    await tester.pump();
    expect(backend.log.last, 'ab:null-null');
    expect(app.musicHost.musicSession.engine.abLoop, isNull);

    await unmountPage(tester);
  });

  test('动画里点中的字换算回原文下标', () {
    const LyricLine line = LyricLine(
      startMs: 0,
      endMs: 1000,
      syllables: <LyricSyllable>[
        LyricSyllable(text: ' 沈む', startMs: 0, endMs: 500),
        LyricSyllable(text: 'ように ', startMs: 500, endMs: 1000),
      ],
    );
    final KaraokeLookupHit hit = musicVisualizerLookupHit(
      const LyricVisualizerTextHit(
        timelineIndex: 4,
        text: '沈むように',
        charIndex: 2,
        globalRect: Rect.fromLTWH(1, 2, 3, 4),
      ),
      line,
    );
    expect(hit.lineIndex, 4);
    expect(hit.lineText, line.text);
    expect(hit.charIndexInLine, 3);
    expect(hit.syllableIndex, 1);
    expect(musicLyricsLookupTerm(hit), 'ように ');
  });

  testWidgets('开着查词弹窗时系统返回先关弹窗，再按才离开歌词页', (WidgetTester tester) async {
    await pumpPage(tester);
    final Rect row = tester.getRect(find.bySemanticsLabel('沈むように'));
    await tester.longPressAt(row.centerLeft + const Offset(14, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(app.searches, isNotEmpty);
    final dynamic page = tester.state(find.byType(MusicLyricsPage));
    expect(page.dictionaryPopupShown, isTrue);
    final ModalRoute<Object?> route = ModalRoute.of(
      tester.element(find.byType(MusicLyricsPage)),
    )!;
    expect(route.popDisposition, RoutePopDisposition.doNotPop);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    expect(page.dictionaryPopupShown, isFalse);
    expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
    await unmountPage(tester);
  });

  testWidgets('全屏动画点字查词；Esc 逐层关弹窗并续播、再退出动画', (WidgetTester tester) async {
    await pumpPage(tester);
    await app.musicHost.musicSession.engine.play();
    await tester.pump();
    backend.log.clear();
    await tester.tap(
      find.byKey(const ValueKey<String>('music_lyrics_visualizer')),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_side_sheet_close')),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    final Finder view = find.byType(MusicLyricVisualizerView);
    final MusicLyricVisualizerView v = tester.widget(view);
    final int row = v.timeline!.lines.indexWhere(
      (LyricLine l) => l.text == '沈むように',
    );
    v.onLookup!(
      LyricVisualizerTextHit(
        timelineIndex: row,
        text: '沈むように',
        charIndex: 0,
        globalRect: const Rect.fromLTWH(300, 200, 20, 20),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(app.searches, isNotEmpty);
    expect(app.searches.last, startsWith('沈むように'));
    List<String> playback() =>
        backend.log.where((String l) => l == 'play' || l == 'pause').toList();
    expect(playback(), <String>['pause'], reason: '查词时按设置暂停');

    // 弹窗开着时在动画里点另一个字：换词原地复用，不当成「关查词」续播。
    v.onLookup!(
      LyricVisualizerTextHit(
        timelineIndex: row,
        text: '沈むように',
        charIndex: 2,
        globalRect: const Rect.fromLTWH(340, 200, 20, 20),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(playback(), <String>['pause'], reason: '换词期间保持暂停');

    v.onExit();
    await tester.pump(const Duration(milliseconds: 500));
    expect(view, findsOneWidget, reason: '先关查词弹窗');
    expect(playback(), <String>['pause', 'play'], reason: '最后一层关掉即续播');
    tester.widget<MusicLyricVisualizerView>(view).onExit();
    await tester.pump(const Duration(milliseconds: 500));
    expect(view, findsNothing);
    await unmountPage(tester);
  });

  testWidgets('与有声书同一套交互：空格播放暂停、点字外 / 中键跳到该行、点字查词', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);
    backend.log.clear(); // setUp 里那次暂停不算

    // 空格 = 播放 / 暂停（打开歌词页即可收键，不用先点哪里）。
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(backend.log, <String>['play']);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(backend.log, <String>['play', 'pause']);
    backend.log.clear();

    final Rect row = tester.getRect(find.bySemanticsLabel('沈むように'));
    // 点在行内、字形之外（行是整宽的，右端是空白）= 跳到这一行，不查词。
    await tester.tapAt(row.centerRight - const Offset(4, 0));
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      backend.log.where((String l) => l.startsWith('seek:')),
      hasLength(1),
    );
    expect(app.searches, isEmpty, reason: '字外不查词');

    // 中键点在字上 = 跳转（与有声书「点句跳转」同一个绑定），不查词。
    backend.log.clear();
    await tester.tapAt(
      row.centerLeft + const Offset(14, 0),
      buttons: kMiddleMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      backend.log.where((String l) => l.startsWith('seek:')),
      hasLength(1),
    );
    expect(app.searches, isEmpty, reason: '中键不查词');

    // 左键点在字上 = 查词（从点中的字起查）。
    backend.log.clear();
    await tester.tapAt(row.centerLeft + const Offset(14, 0));
    await tester.pump(const Duration(milliseconds: 500));
    expect(app.searches, isNotEmpty);
    expect(app.searches.first, startsWith('沈'));
    expect(
      backend.log.where((String l) => l.startsWith('seek:')),
      isEmpty,
      reason: '点字查词不跳转',
    );

    await unmountPage(tester);
  });

  testWidgets('长按查词：查行内起点文本、按设置暂停；制卡带音乐出处与行时间窗', (WidgetTester tester) async {
    final List<({String input, int startMs, int endMs, double? gainDb})> clips =
        <({String input, int startMs, int endMs, double? gainDb})>[];
    musicLyricsClipExtractor =
        ({
          required String inputPath,
          required Map<String, String> httpHeaders,
          required int startMs,
          required int endMs,
          required String outputPath,
          required int audioChannels,
          required String audioBitrate,
          required double? gainDb,
          required void Function(String summary) onFailure,
        }) async {
          clips.add((
            input: inputPath,
            startMs: startMs,
            endMs: endMs,
            gainDb: gainDb,
          ));
          expect(httpHeaders, isEmpty, reason: '本机文件不带请求头');
          File(outputPath).writeAsBytesSync(<int>[1, 2, 3]);
          return outputPath;
        };
    await pumpPage(tester);
    // 反馈 d7mXlstcv9：句子音频跟随播放音量（默认开）——播放器音量调到 50。
    await tester.runAsync(() => app.musicHost.setMusicVolume(50));
    await app.musicHost.musicSession.engine.play();
    backend.controller.add(
      const MusicBackendPosition(Duration(milliseconds: 4200), null),
    );
    await tester.pump();

    backend.log.clear(); // setUp 里那次暂停不算
    // 长按落在行首第一个字上（行是整宽的，中心点可能落在字外）。
    final Rect row = tester.getRect(find.bySemanticsLabel('沈むように'));
    await tester.longPressAt(row.centerLeft + const Offset(14, 0));
    await tester.pump();
    expect(app.searches, isNotEmpty);
    expect(app.searches.first, startsWith('沈'));
    expect(backend.log, contains('pause'), reason: '查词时自动暂停');
    expect(app.learningActions, 1);

    final State<StatefulWidget> state = tester.state(
      find.byType(MusicLyricsPage),
    );
    await tester.runAsync(
      () =>
          (state as dynamic).onMineFromPopup(<String, String>{
                'expression': '沈む',
                'reading': 'しずむ',
                'glossary': 'sink',
              })
              as Future<Object?>,
    );
    expect(clips.single.input, item().path, reason: '本机文件原样交给 ffmpeg');
    expect(clips.single.startMs, 3500, reason: '行 [4 s, 8 s) 前后各扩 0.5 s');
    expect(clips.single.endMs, 8500);
    expect(
      clips.single.gainDb,
      closeTo(-18.06, 0.01),
      reason:
          '默认跟随播放音量：mpv 音量 50 是立方曲线 (0.5)³ ≈ -18.06 dB；曲目没有 '
          'ReplayGain 数据，与播放端一样不加响度增益',
    );
    final AnkiMiningContext ctx = anki.mined.single;
    expect(ctx.sentence, '沈むように');
    expect(ctx.sentenceAudioPath, isNotNull);
    expect(ctx.clipStartMs, 4000);
    expect(ctx.clipEndMs, 8000);
    // {subtitle-timings}：相对片段 [3.5 s, 8.5 s) 开头的秒数，留白里带到的邻句也在。
    expect(jsonDecode(ctx.subtitleTimings), <Object>[
      <String, Object>{'text': '夜に駆ける', 'start': 0, 'end': 0.5},
      <String, Object>{'text': '沈むように', 'start': 0.5, 'end': 4.5},
      <String, Object>{'text': '溶けていく', 'start': 4.5, 'end': 5},
    ]);
    expect(ctx.sourceLink?.toUri().toString(), contains('kind=music'));

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    final List<MinedSentenceRow> mined =
        await tester.runAsync(() => db.select(db.minedSentences).get())
            as List<MinedSentenceRow>;
    expect(mined.single.source, 'music');
    expect(mined.single.bookKey, 'uid-1');
    expect(mined.single.positionMs, 4000);
    expect(mined.single.durationMs, 4000);
    expect(mined.single.sentence, '沈むように');
    expect(mined.single.noteId, 77);
    // 制卡历史里 id 与收藏成对落库（拍板台 pr5240a）。
    expect(mined.single.ankiCollection, 'test');

    // 关掉「跟随播放音量」→ 片段按原始电平裁（gainDb = null，参数与现状逐字节相同）。
    app.prefsRepo.toggleMiningAudioFollowPlaybackVolume();
    expect(app.prefsRepo.miningAudioFollowPlaybackVolume, isFalse);

    // BUG-4933：点 ✓ 选「覆盖这张」真的按 id 覆写那张卡（此前落到基类空实现，静默
    // 不写），上下文与新制同一口径（句子 / 句子音频 / 出处）；覆写不新建卡、不进制卡历史。
    final Object? overwrite = await tester.runAsync<Object?>(
      () =>
          (state as dynamic).onUpdateFromPopup(
                const AnkiNoteHandle(collection: 'test', noteId: 41),
                <String, String>{
                  'expression': '沈む',
                  'reading': 'しずむ',
                  'glossary': 'sink',
                },
              )
              as Future<Object?>,
    );
    final MinePopupResult overwriteResult = overwrite! as MinePopupResult;
    expect(overwriteResult.ankiConnect, isTrue);
    expect(overwriteResult.note?.noteId, 41);
    expect(clips, hasLength(2), reason: '覆写同样重截句子音频');
    expect(clips.last.gainDb, isNull, reason: '开关关：不跟随播放音量');
    expect(anki.mined, hasLength(1), reason: '覆写不走 mineEntry 新建卡');
    final ({int noteId, AnkiMiningContext context}) update =
        anki.updated.single;
    expect(update.noteId, 41);
    expect(update.context.sentence, '沈むように');
    expect(update.context.sentenceAudioPath, isNotNull);
    expect(
      update.context.sourceLink?.toUri().toString(),
      contains('kind=music'),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    final List<MinedSentenceRow> afterOverwrite =
        await tester.runAsync(() => db.select(db.minedSentences).get())
            as List<MinedSentenceRow>;
    expect(afterOverwrite, hasLength(1), reason: '覆写不计入制卡历史');

    await unmountPage(tester);
  });

  // 反馈 l8XrV_IfXH：音乐高级制卡能选前后文行，句子与音频片段跟着合并；起止微调与
  // 试听经同一个区间，关窗把播放头放回查词位置。
  testWidgets('高级制卡：前后文行合成句子与合并区间，微调进片段，试听后放回播放头', (WidgetTester tester) async {
    File('${dir.path}${Platform.pathSeparator}song.lrc').writeAsStringSync(
      '[00:01.00]夜に駆ける\n[00:04.00]沈むように\n[00:08.00]溶けていく\n[00:12.00]月の光\n',
    );
    final List<({int startMs, int endMs})> clips =
        <({int startMs, int endMs})>[];
    musicLyricsClipExtractor =
        ({
          required String inputPath,
          required Map<String, String> httpHeaders,
          required int startMs,
          required int endMs,
          required String outputPath,
          required int audioChannels,
          required String audioBitrate,
          required double? gainDb,
          required void Function(String summary) onFailure,
        }) async {
          clips.add((startMs: startMs, endMs: endMs));
          File(outputPath).writeAsBytesSync(<int>[1, 2, 3]);
          return outputPath;
        };
    await pumpPage(tester);
    backend.controller.add(
      const MusicBackendPosition(Duration(milliseconds: 4200), null),
    );
    await tester.pump();
    final Rect row = tester.getRect(find.bySemanticsLabel('沈むように'));
    await tester.longPressAt(row.centerLeft + const Offset(14, 0));
    await tester.pump();

    final dynamic state = tester.state(find.byType(MusicLyricsPage));
    final AdvancedMiningSections sections =
        await tester.runAsync(
              () =>
                  state.buildAdvancedMiningSections(matched: '沈む')
                      as Future<AdvancedMiningSections>,
            )
            as AdvancedMiningSections;
    final AdvancedMiningSentenceSection sentence = sections.sentence!;
    final AdvancedMiningAudioSection audio = sections.audio!;

    // 单行：区间就是这一行（前后各扩 0.5 s）。
    AdvancedMiningAudioWindow? window = await tester
        .runAsync<AdvancedMiningAudioWindow?>(() => audio.describe(0, 0));
    expect((window!.startMs, window.endMs), (3500, 8500));

    // 上 1 行 + 下 1 行。
    expect(await tester.runAsync(() => sentence.setContext(1, 1)), 2);
    final Map<String, Object?> preview = (await tester.runAsync(
      sentence.fetchPreview,
    ))!;
    expect(preview['prev'], <String>['夜に駆ける']);
    expect(preview['current'], '沈むように');
    expect(preview['next'], <String>['溶けていく']);
    // 合并 [1 s, 12 s) → 留白 [0.5 s, 12.5 s) → 微调 [0.3 s, 12.8 s)。
    window = await tester.runAsync(() => audio.describe(-200, 300));
    expect((window!.startMs, window.endMs), (300, 12800));

    // 试听与写卡同一段；关窗停试听、播放头回到查词时的位置（打开时没在播：保持暂停）。
    backend.log.clear();
    final RangePlayback? playback = await tester.runAsync<RangePlayback?>(
      () => audio.preview(-200, 300),
    );
    expect(playback, isNotNull);
    expect(backend.log, <String>['seek:300', 'play']);
    await tester.runAsync(() => sections.onClosed!());
    // ended 的 Completer 是在 runAsync（真实 zone）里建的，在 fake-async 测试体里
    // 直接 await 它，回调永远排不上队（实测卡满 10 分钟超时）；同样包进 runAsync。
    expect(
      await tester.runAsync(() => playback!.ended),
      RangePlaybackEnd.interrupted,
    );
    expect(backend.log, <String>['seek:300', 'play', 'pause', 'seek:4200']);

    // 确认制卡：覆盖项里的起止微调进片段，句子按「上 → 本行 → 下」合成。
    await tester.runAsync(
      () =>
          state.onMineFromPopup(
                MiningRequestOverrides.attach(
                  <String, String>{
                    'expression': '沈む',
                    'reading': 'しずむ',
                    'glossary': 'sink',
                  },
                  const MiningRequestOverrides(
                    audioStartDeltaMs: -200,
                    audioEndDeltaMs: 300,
                  ),
                ),
              )
              as Future<Object?>,
    );
    expect(clips.single, (startMs: 300, endMs: 12800));
    final AnkiMiningContext ctx = anki.mined.single;
    expect(ctx.sentence, '夜に駆ける\n沈むように\n溶けていく');
    expect(ctx.sentenceAudioPath, isNotNull);
    expect((ctx.clipStartMs, ctx.clipEndMs), (1000, 12000));
    // 微调过的片段 [0.3 s, 12.8 s)：逐句时间跟着新的开头走。
    final List<Object?> timings =
        jsonDecode(ctx.subtitleTimings) as List<Object?>;
    expect(timings.first, <String, Object>{
      'text': '夜に駆ける',
      'start': 0.7,
      'end': 3.7,
    });
    expect(timings, hasLength(greaterThanOrEqualTo(3)));

    // 制卡成功后前后文清空：下一次「+」回到单行；「不要音频」不截片段。
    await tester.runAsync(
      () =>
          state.onMineFromPopup(
                MiningRequestOverrides.attach(<String, String>{
                  'expression': '沈む',
                }, const MiningRequestOverrides(omitAudio: true)),
              )
              as Future<Object?>,
    );
    expect(clips, hasLength(1), reason: '不要音频：不截片段');
    expect(anki.mined.last.sentence, '沈むように');
    expect(anki.mined.last.sentenceAudioPath, isNull);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await unmountPage(tester);
  });

  // #6353（rf--UcsGta）：无时间歌词同样有相邻行上下文，高级制卡必须提供句子分区
  // （不给音频分区）并把前后文写进卡片；只有单行无邻居时不显示句子分区。
  testWidgets('无时间歌词的高级制卡：有前后句选取、无音频分区，选中前后句写进卡片', (WidgetTester tester) async {
    final File lrc = File('${dir.path}${Platform.pathSeparator}song.lrc');
    if (lrc.existsSync()) lrc.deleteSync();
    File(
      '${dir.path}${Platform.pathSeparator}song.txt',
    ).writeAsStringSync('夜に駆ける\n沈むように\n溶けていく\n月の光\n');
    await pumpPage(tester);
    await tester.pump();
    final Rect row = tester.getRect(find.bySemanticsLabel('沈むように'));
    await tester.longPressAt(row.centerLeft + const Offset(14, 0));
    await tester.pump();

    final dynamic state = tester.state(find.byType(MusicLyricsPage));
    final AdvancedMiningSections sections =
        await tester.runAsync(
              () =>
                  state.buildAdvancedMiningSections(matched: '沈む')
                      as Future<AdvancedMiningSections>,
            )
            as AdvancedMiningSections;
    expect(sections.sentence, isNotNull, reason: '无时间多行歌词应提供前后句选取');
    expect(sections.audio, isNull, reason: '无时间歌词没有可裁剪的音频区间');

    final AdvancedMiningSentenceSection sentence = sections.sentence!;
    expect(await tester.runAsync(() => sentence.setContext(1, 1)), 2);
    final Map<String, Object?> preview = (await tester.runAsync(
      sentence.fetchPreview,
    ))!;
    expect(preview['prev'], <String>['夜に駆ける']);
    expect(preview['current'], '沈むように');
    expect(preview['next'], <String>['溶けていく']);

    await tester.runAsync(
      () =>
          state.onMineFromPopup(<String, String>{
                'expression': '沈む',
                'reading': 'しずむ',
                'glossary': 'sink',
              })
              as Future<Object?>,
    );
    expect(anki.mined.single.sentence, '夜に駆ける\n沈むように\n溶けていく');
    expect(anki.mined.single.sentenceAudioPath, isNull);

    // 锁定上下文在无时间歌词上同样生效：切行后依然能打开句子分区并沿用锁定的句子。
    await tester.runAsync(() => sentence.setContext(1, 0));
    await tester.runAsync(() => sentence.setLocked!(true));
    final Rect nextRow = tester.getRect(find.bySemanticsLabel('月の光'));
    await tester.longPressAt(nextRow.centerLeft + const Offset(14, 0));
    await tester.pump();
    await tester.runAsync(
      () =>
          state.onMineFromPopup(<String, String>{
                'expression': '月',
                'reading': 'つき',
              })
              as Future<Object?>,
    );
    expect(anki.mined.last.sentence, '夜に駆ける\n沈むように');
    await tester.runAsync(() => sentence.setLocked!(false));

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await unmountPage(tester);
  });

  testWidgets('无时间单行歌词没有上下文邻居时，高级制卡不显示句子分区', (WidgetTester tester) async {
    final File lrc = File('${dir.path}${Platform.pathSeparator}song.lrc');
    if (lrc.existsSync()) lrc.deleteSync();
    File(
      '${dir.path}${Platform.pathSeparator}song.txt',
    ).writeAsStringSync('沈むように\n');
    await pumpPage(tester);
    await tester.pump();
    final Rect row = tester.getRect(find.bySemanticsLabel('沈むように'));
    await tester.longPressAt(row.centerLeft + const Offset(14, 0));
    await tester.pump();

    final dynamic state = tester.state(find.byType(MusicLyricsPage));
    final AdvancedMiningSections sections =
        await tester.runAsync(
              () =>
                  state.buildAdvancedMiningSections(matched: '沈む')
                      as Future<AdvancedMiningSections>,
            )
            as AdvancedMiningSections;
    expect(sections.sentence, isNull, reason: '只有单行、没有前后句上下文时不显示句子分区');
    expect(sections.audio, isNull);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await unmountPage(tester);
  });

  // 双屏副屏：查词显示在副屏「查词」页时，「查词时暂停」仍按设置生效（与页内弹窗同一入口），
  // 副屏关掉查词时续播；副屏随屏幕 / 顶屏 stop 消失时只撤标记、不自己播起来。
  group('pause on lookup with the dual-screen companion', () {
    late List<String> routed;

    setUp(() {
      routed = <String>[];
      companionContexts
        ..setLookupsOnCompanion(true)
        ..bindLookupSink(({
          required String text,
          int charIndex = -1,
          String? sentence,
        }) async {
          routed.add(text);
          return true;
        })
        ..setActive(true);
    });

    tearDown(() {
      companionContexts
        ..lookupClosed(resume: false)
        ..setActive(false)
        ..bindLookupSink(null)
        ..setLookupsOnCompanion(true);
    });

    Future<void> playAndLongPressLine(WidgetTester tester) async {
      await pumpPage(tester);
      await app.musicHost.musicSession.engine.play();
      await tester.pump();
      backend.log.clear();
      final Rect row = tester.getRect(find.bySemanticsLabel('沈むように'));
      await tester.longPressAt(row.centerLeft + const Offset(14, 0));
      await tester.pump();
    }

    testWidgets('setting on: a routed lookup pauses, closing it on the '
        'companion resumes', (WidgetTester tester) async {
      await playAndLongPressLine(tester);
      expect(routed, <String>['沈むように']);
      expect(app.searches, isEmpty, reason: '副屏接手，本页不弹窗');
      expect(backend.log, <String>['pause']);
      // The panel reports the lookup open (repeats the pause: idempotent).
      companionContexts.lookupOpened();
      await tester.pump();
      expect(backend.log, <String>['pause']);

      companionContexts.lookupClosed(resume: true);
      await tester.pump();
      expect(backend.log, <String>['pause', 'play']);
      await unmountPage(tester);
    });

    testWidgets('setting off: a routed lookup neither pauses nor resumes', (
      WidgetTester tester,
    ) async {
      app.lookupPause = false;
      await playAndLongPressLine(tester);
      expect(routed, hasLength(1));
      companionContexts.lookupClosed(resume: true);
      await tester.pump();
      expect(backend.log, isEmpty);
      await unmountPage(tester);
    });

    testWidgets('a lookup started on the panel (its lyrics) pauses too; the '
        'companion going away keeps it paused', (WidgetTester tester) async {
      await pumpPage(tester);
      await app.musicHost.musicSession.engine.play();
      await tester.pump();
      backend.log.clear();
      companionContexts.lookupOpened();
      await tester.pump();
      expect(backend.log, <String>['pause']);
      companionContexts.lookupClosed(resume: false);
      await tester.pump();
      expect(backend.log, <String>['pause'], reason: '无人操作时不自己播起来');
      await unmountPage(tester);
    });

    testWidgets('"Lookups open on: Top screen": the in-page popup path pauses '
        'as before', (WidgetTester tester) async {
      companionContexts.setLookupsOnCompanion(false);
      await playAndLongPressLine(tester);
      expect(routed, isEmpty);
      expect(app.searches, isNotEmpty);
      expect(backend.log, <String>['pause']);
      await unmountPage(tester);
    });
  });

  // 音乐库生成字幕（Feedback QAondMh4M5）：没歌词的本机曲目就地给「生成日语字幕」，入口按
  // 本机转录能力（isAsrSupported）门控——不支持的平台不出入口，而不是点了才报错。
  // 每个用例只挂一次页面：ProviderScope 卸载会 dispose AppModel，同一用例里再挂会用到已
  // dispose 的模型。
  for (final bool supported in <bool>[false, true]) {
    testWidgets('没歌词：本机${supported ? '能' : '不能'}转录时'
        '${supported ? '出' : '不出'}「生成日语字幕」入口', (WidgetTester tester) async {
      File('${dir.path}${Platform.pathSeparator}song.lrc').deleteSync();
      musicSubtitleAsrSupported = () => supported;
      await pumpPage(tester);
      expect(
        find.byKey(const ValueKey<String>('music_lyrics_find')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('music_lyrics_generate')),
        supported ? findsOneWidget : findsNothing,
      );
      await unmountPage(tester);
    });
  }

  testWidgets('生成字幕写进当前这首：打开着的歌词页立即重载显示', (WidgetTester tester) async {
    File('${dir.path}${Platform.pathSeparator}song.lrc').deleteSync();
    await pumpPage(tester);
    expect(find.bySemanticsLabel('ドラマの台詞'), findsNothing);

    final Uint8List srt = Uint8List.fromList(
      utf8.encode('1\n00:00:02,000 --> 00:00:04,000\nドラマの台詞\n'),
    );
    await tester.runAsync(
      () async => app.musicHost.musicLyrics.saveGenerated(
        'uid-1',
        format: 'srt',
        raw: srt,
        timeline: FushiLyrics.parse(srt, hint: 'srt'),
      ),
    );
    await pumpRealUntil(
      tester,
      () => find.bySemanticsLabel('ドラマの台詞').evaluate().isNotEmpty,
      what: 'the page shows ドラマの台詞',
    );
    expect(find.bySemanticsLabel('ドラマの台詞'), findsOneWidget);
    await unmountPage(tester);
  });

  // 反馈 wSIjnVmhGJ：文件名与歌曲对不上的 SRT 从「选择歌词来源」里手动选。
  testWidgets('选择歌词来源 → 从文件选择：选中的文件成为这首的歌词', (WidgetTester tester) async {
    final File srt = File(
      '${dir.path}${Platform.pathSeparator}something else.srt',
    )..writeAsStringSync('1\n00:00:02,000 --> 00:00:04,000\n手で選んだ\n');
    FilePicker.platform = _OneFilePicker(srt.path);
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey<String>('music_lyrics_more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.music_lyrics_choose_source));
    await pumpRealUntil(
      tester,
      () => find.text(t.music_lyrics_pick_file).evaluate().isNotEmpty,
      what: 'the lyrics source dialog offers to pick a file',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.music_lyrics_pick_file));
    await pumpRealUntil(
      tester,
      () => find.bySemanticsLabel('手で選んだ').evaluate().isNotEmpty,
      what: 'the page shows 手で選んだ',
    );
    expect(find.bySemanticsLabel('手で選んだ'), findsOneWidget);
    await unmountPage(tester);
  });

  // 拍板台 D48CgzHUok：「搜索在线歌词」先弹关键词框（默认填曲目元数据），按用户改过的
  // 标题 / 艺人去搜。
  testWidgets('搜索在线歌词：关键词框默认填曲目元数据，按改过的关键词搜', (WidgetTester tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey<String>('music_lyrics_more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.music_lyrics_search_online));
    await tester.pumpAndSettle();
    Finder field(int i) => find.descendant(
      of: find.byKey(ValueKey<String>('fushi_form_field_$i')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(field(0)).controller.text, 'Night Run');
    expect(tester.widget<EditableText>(field(1)).controller.text, 'YOASOBI');
    expect(app.lrclibCalls, isEmpty, reason: '确认前不搜');
    await tester.enterText(field(0), '夜に駆ける');
    await tester.enterText(field(1), '');
    await tester.tap(find.byKey(const ValueKey<String>('fushi_form_confirm')));
    await settle(tester);
    final Uri search = app.lrclibCalls.single;
    expect(search.path, '/api/search');
    expect(search.queryParameters['track_name'], '夜に駆ける');
    expect(search.queryParameters['artist_name'], isNull);
    expect(find.text(t.music_lyrics_no_candidates), findsOneWidget);
    await unmountPage(tester);
  });

  // 搜索要串行走 LRCLIB + 各歌词插件，可能好几秒：进行中要有进度，且不能再触发第二次搜索
  // （否则用户以为没反应重复点，叠出多个候选框）。
  testWidgets('搜索在线歌词进行中：显示进度，「搜索在线歌词」不能再次触发', (WidgetTester tester) async {
    app.lrclibGate = Completer<void>();
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey<String>('music_lyrics_more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.music_lyrics_search_online));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('fushi_form_confirm')));
    await settle(tester);
    expect(app.lrclibCalls, hasLength(1));
    expect(
      find.byKey(const ValueKey<String>('music_lyrics_online_searching')),
      findsOneWidget,
    );
    expect(find.text(t.music_lyrics_no_candidates), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('music_lyrics_more')));
    await settle(tester);
    await tester.tap(find.text(t.music_lyrics_search_online));
    await settle(tester);
    expect(
      find.byKey(const ValueKey<String>('fushi_form_field_0')),
      findsNothing,
      reason: '搜索进行中再点不弹关键词框',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);

    app.lrclibGate!.complete();
    await settle(tester);
    expect(app.lrclibCalls, hasLength(1));
    expect(
      find.byKey(const ValueKey<String>('music_lyrics_online_searching')),
      findsNothing,
    );
    expect(find.text(t.music_lyrics_no_candidates), findsOneWidget);
    await unmountPage(tester);
  });

  testWidgets('曲内搜索：搜到的行点一下跳到那一行的时间', (WidgetTester tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey<String>('music_lyrics_search')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey<String>('music_lyrics_search_field')),
        matching: find.byType(EditableText),
      ),
      '沈む',
    );
    await tester.pump(const Duration(milliseconds: 250));
    final Finder hit = find.byKey(
      const ValueKey<String>('music_lyrics_search_result_0'),
    );
    await pumpRealUntil(
      tester,
      () => hit.evaluate().isNotEmpty,
      what: 'the search finds the line',
    );
    expect(hit, findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('music_lyrics_search_result_1')),
      findsNothing,
    );
    backend.log.clear();
    await tester.tap(hit);
    await pumpRealUntil(
      tester,
      () => backend.log.contains('seek:4000'),
      what: 'the hit seeks to its line',
    );
    await unmountPage(tester);
  });

  // #358s4Ae_fn（Android 荣耀 369x820@3.25）：「进度条只能拖、点按不跳转」。窄屏播放页
  // 的真实布局 + Android 设备手势参数（系统 touch slop 8dp，比 Flutter 默认 18 小：
  // 横向拖动识别器在手指抖 8dp 时就会赢过点按）下，点按和带抖动的点按都必须提交 seek。
  Future<Rect> pumpPhone(WidgetTester tester) async {
    tester.view.physicalSize = const Size(369 * 3.25, 820 * 3.25);
    tester.view.devicePixelRatio = 3.25;
    tester.view.gestureSettings = const GestureSettings(
      physicalTouchSlop: 8 * 3.25,
    );
    addTearDown(tester.view.reset);
    await pumpPage(tester);
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 5), Duration(seconds: 60)),
    );
    await tester.pump();
    final Finder seek = find.byKey(const ValueKey<String>('music_lyrics_seek'));
    expect(seek, findsOneWidget);
    return tester.getRect(
      find.descendant(of: seek, matching: find.byType(GestureDetector)).first,
    );
  }

  List<int> seeks() => <int>[
    for (final String e in backend.log)
      if (e.startsWith('seek:')) int.parse(e.substring(5)),
  ];

  testWidgets('窄屏播放页：点按进度条提交 seek（Android 手势参数）', (WidgetTester tester) async {
    final Rect bar = await pumpPhone(tester);
    await tester.tapAt(bar.center);
    await tester.pump(const Duration(milliseconds: 50));
    expect(seeks(), hasLength(1));
    expect(seeks().single, closeTo(30000, 1500));

    // 长一点的按压（超过 kPressTimeout，onTapDown 先于抬起触发）同样提交。
    final TestGesture press = await tester.startGesture(
      Offset(bar.left + bar.width * 0.75, bar.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await press.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(seeks(), hasLength(2));
    expect(seeks().last, closeTo(45000, 1500));

    await unmountPage(tester);
  });

  testWidgets('窄屏播放页：带手指抖动（越过 8dp 横向 slop）的点按也提交 seek', (
    WidgetTester tester,
  ) async {
    final Rect bar = await pumpPhone(tester);
    final Offset start = Offset(bar.left + bar.width * 0.25, bar.center.dy);
    final TestGesture g = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    await g.moveBy(const Offset(10, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await g.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(seeks(), hasLength(1));
    expect(seeks().single, closeTo(15000 + 10 / bar.width * 60000, 1500));

    await unmountPage(tester);
  });
}
