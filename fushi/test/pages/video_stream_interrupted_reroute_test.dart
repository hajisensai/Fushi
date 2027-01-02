// 播放途中断流（PR #4007，拍板台 design-media-server-failover-transport）的页面级
// 接线：EOF 远在片尾之前时，播放页问一次线路故障转移器；换到新线路就收尾旧会话
// （释放流 → 上报停止）并按 EOF 位置重新取流；换不了就在当前线路按断点续播（流断了
// 不是播完，绝不弹自动连播，BUG-6240）；同一处续播后没往前播就又断才停在失败态；
// 等待期间换了集就什么都不做。故障转移器本身的探测 / 写回见 test/sync/media_server_route_failover_test.dart。
import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show HlsVariant;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/session/video_quality_lock.dart';
import 'package:fushi/src/media/video/subtitle_track_pick.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/video/disc/remote_disc_menu_source.dart';
import 'package:fushi/src/media/video/video_episode_start_policy.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_resume.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/media/video/bluray/bluray_remote_title.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show DefaultEmbeddedSubtitleLoadResult, SubtitleTrackOff;
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/media/video/video_quality_menu.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/media_server/media_server_route_failover.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show YoutubeVariantSet, YoutubeVideoVariant;
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:media_kit/media_kit.dart'
    show
        AudioTrack,
        PlatformPlayer,
        Player,
        PlayerConfiguration,
        SubtitleTrack,
        Tracks;

import '../helpers/fake_anki_repository.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/pump_real_until.dart';

class _TestAppModel extends AppModel {
  _TestAppModel(PlatformServices platformServices, this._db)
    : super(platformServices) {
    themeNotifier = _TestAppModelTheme();
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

/// [_TestAppModel] 覆写的 [ThemeNotifier] 成员。
class _TestAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

/// 媒体服务器客户端替身：取流挂起（测试环境没有真实播放器，不需要真流），故障转移
/// 由测试决定何时、以什么结果返回；释放 / 停止上报 / 取流按发生顺序记进 [events]。
class _FailoverRemoteClient
    implements
        RemoteVideoClient,
        RemoteVideoRouteFailover,
        RemoteVideoPlaybackRelease,
        RemoteVideoPlaybackStop {
  final List<String> events = <String>[];
  final List<Object> failoverErrors = <Object>[];

  /// 非空时第 n 次取流（从 0 起）立即给出 `streams[n]`，不再挂起。
  List<RemoteVideoStreamUrls>? streams;
  int _streamCalls = 0;

  /// 非空时下一次取流挂在它上面（优先于 [streams]），用一次就摘掉。
  Completer<RemoteVideoStreamUrls>? nextStream;
  Completer<bool>? _failover;

  int streamRequests(String id) =>
      events.where((String e) => e == 'stream:$id').length;

  bool get failoverPending =>
      _failover != null && !_failover!.isCompleted && failoverErrors.isNotEmpty;

  void completeFailover(bool switched) => _failover!.complete(switched);

  @override
  String get remoteLibrarySourceId => 'test_failover_remote';

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async =>
      const <RemoteVideoInfo>[];

  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) {
    events.add('stream:$id');
    final Completer<RemoteVideoStreamUrls>? gate = nextStream;
    nextStream = null;
    if (gate != null) return gate.future;
    final List<RemoteVideoStreamUrls>? ready = streams;
    if (ready != null) {
      return Future<RemoteVideoStreamUrls>.value(ready[_streamCalls++]);
    }
    return Completer<RemoteVideoStreamUrls>().future;
  }

  @override
  Future<({int positionMs, int updatedAtMs})> remoteVideoPosition(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async => (positionMs: 0, updatedAtMs: 0);

  @override
  Future<bool> failoverRemoteVideoRoute(Object error) {
    failoverErrors.add(error);
    return (_failover = Completer<bool>()).future;
  }

  @override
  Future<void> releaseRemoteVideoPlayback(String id) async {
    events.add('release:$id');
  }

  @override
  Future<void> stopRemoteVideoPlayback(String id, int positionMs) async {
    events.add('stop:$id@$positionMs');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

/// 同时有几条线路可换的来源。
class _MultiLineClient extends _FailoverRemoteClient
    implements RemoteVideoStreamVariants {
  @override
  final List<RemoteVideoStreamVariant> streamVariants =
      const <RemoteVideoStreamVariant>[
        RemoteVideoStreamVariant(label: 'A'),
        RemoteVideoStreamVariant(label: 'B · 1080p'),
      ];

  @override
  int streamVariantIndex = 0;
}

/// 能按文件名下外挂字幕的来源（互联 host）。下载挂起，由测试放行。
class _SidecarClient extends _FailoverRemoteClient
    implements RemoteVideoSidecarSubtitleFetch {
  final Map<String, Completer<void>> downloads = <String, Completer<void>>{};

  @override
  Future<void> getRemoteVideoSidecarSubtitle(
    String id,
    File dest, {
    required String fileName,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    void Function(double progress)? onProgress,
  }) async {
    await (downloads[fileName] = Completer<void>()).future;
    await dest.writeAsString(_srt(fileName));
  }
}

String _srt(String text) => '1\n00:00:01,000 --> 00:00:02,000\n$text\n';

/// 真 [Player] 底下的假 libmpv：轨表由用例放出，记下选过的字幕轨。
class _FakeMpv extends PlatformPlayer {
  _FakeMpv() : super(configuration: const PlayerConfiguration());

  final List<String> selectedSubtitleIds = <String>[];

  Future<void> setProperty(String property, String value) async {}

  Future<int> setPropertyWithResult(String property, String value) async => 0;

  Future<String> getPropertyAsync(
    String property, {
    bool waitForInitialization = true,
  }) async => '';

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    selectedSubtitleIds.add(track.id);
    state = state.copyWith(track: state.track.copyWith(subtitle: track));
  }

  void setTracks(Tracks tracks) {
    state = state.copyWith(tracks: tracks);
    // ignore: invalid_use_of_protected_member
    tracksController.add(tracks);
  }
}

/// 不碰原生播放器的控制器：记下真正交给它的地址与字幕选轨。默认地址都能打开，
/// [dead] 里的打不开。
class _FakeController extends VideoPlayerController {
  final List<String?> loaded = <String?>[];
  final Set<String> dead = <String>{};

  /// 选进 libmpv 的图形轨序号，按发生顺序。
  final List<int> graphicSelections = <int>[];

  /// 非空时下一次 [load] 停在它上面，用一次就摘掉。
  Completer<void>? nextLoadGate;

  /// 页面正在为一次载入做准备（还没交给 [load]）时调一次就摘掉。
  VoidCallback? onPreparing;

  /// 非空时下一次选图形轨停在它上面、以它的结果返回（true 以外不算选上），用一次就摘掉。
  Completer<bool>? nextGraphicGate;

  /// 非空时下一次 [selectSubtitleTrack] 的原生下发停在它上面，用一次就摘掉。
  Completer<void>? nextSubtitleTrackGate;

  @override
  Future<void> selectSubtitleTrack(SubtitleTrack track) async {
    final Completer<void>? gate = nextSubtitleTrackGate;
    nextSubtitleTrackGate = null;
    await gate?.future;
    await super.selectSubtitleTrack(track);
  }

  /// 非空时下一次 [load] 打开的是它：之后的选轨走真控制器的那套等待与让位。
  _FakeMpv? nextMpv;
  bool _real = false;

  /// 每次 [selectAudioTrack] 的轨 id 和那时打开的是第几条流，按发生顺序。
  final List<(String, int)> audioSelections = <(String, int)>[];

  /// 非空时下一次 [selectAudioTrack] 的原生下发停在它上面，用一次就摘掉。
  Completer<void>? nextAudioGate;

  @override
  int get loadGeneration => loaded.length + super.loadGeneration;

  @override
  List<AudioTrack> get audioTracks => const <AudioTrack>[
    AudioTrack('1', null, 'jpn'),
    AudioTrack('2', null, 'eng'),
  ];

  @override
  Future<AudioTrack?> waitForAudioTrack(String trackId) async =>
      audioTracks.firstWhere((AudioTrack track) => track.id == trackId);

  @override
  Future<void> selectAudioTrack(AudioTrack track) async {
    audioSelections.add((track.id, loaded.length));
    final Completer<void>? gate = nextAudioGate;
    nextAudioGate = null;
    await gate?.future;
  }

  @override
  bool get mediaOpened => loaded.isNotEmpty && !dead.contains(loaded.last);

  @override
  void setSourceDolbyVisionHint(bool value) {
    super.setSourceDolbyVisionHint(value);
    final VoidCallback? hook = onPreparing;
    onPreparing = null;
    hook?.call();
  }

  @override
  Future<void> load({
    required String bookUid,
    File? videoFile,
    String? mediaUri,
    required List<AudioCue> cues,
    int initialPositionMs = 0,
    required EpisodeStartIntent startIntent,
    VideoResumeMode resumeMode = VideoResumeMode.all,
    double initialSpeed = 1.0,
    double initialVolume = 100.0,
    String? externalSubtitlePath,
    bool subtitleExplicitlyOff = false,
    int? renderGraphicStreamIndex,
    List<String> shaderPaths = const <String>[],
    List<String> luaScriptPaths = const <String>[],
    VideoMpvConfig mpvConfig = VideoMpvConfig.defaults,
    Map<String, String> httpHeaderFields = const <String, String>{},
    bool autoPlay = false,
    bool openBlurayMenu = false,
    BlurayRemoteTitle? remoteDiscTitle,
    RemoteDiscMenuSource? remoteDisc,
    String? verifiedBlurayJavaHome,
    List<RemoteVideoExternalAudioTrack> externalAudioTracks =
        const <RemoteVideoExternalAudioTrack>[],
    String? externalAudioTrackUrl,
    void Function(DefaultEmbeddedSubtitleLoadResult result)?
    onEmbeddedSubtitleAutoLoad,
    List<String> preferredSubtitleLanguages = const <String>[],
    String subtitleLanguageTag = '',
    String? preferredAudioTrackId,
    bool preserveSubtitlesForSameMedia = false,
    SubtitleRestoreTickets? subtitleRestore,
  }) async {
    loaded.add(mediaUri);
    if (!preserveSubtitlesForSameMedia) {
      installLoadSubtitles(cues, subtitleRestore);
    }
    final Completer<void>? gate = nextLoadGate;
    nextLoadGate = null;
    await gate?.future;
    final _FakeMpv? mpv = nextMpv;
    if (mpv == null) return;
    nextMpv = null;
    _real = true;
    debugAttachPlayerForTesting(Player(platformPlayer: mpv));
  }

  @override
  Future<bool> selectEmbeddedGraphicTrack(
    int streamIndex, {
    required SubtitleTrackPick pick,
    GraphicSubtitleTimingInput? timingInput,
  }) async {
    graphicSelections.add(streamIndex);
    if (_real) {
      return super.selectEmbeddedGraphicTrack(
        streamIndex,
        pick: pick,
        timingInput: timingInput,
      );
    }
    final Completer<bool>? gate = nextGraphicGate;
    nextGraphicGate = null;
    if (gate != null && !await gate.future) return false;
    if (pick case TicketedSubtitlePick(:final SubtitlePickTicket ticket)) {
      if (!ticket.isCurrent) return false;
      ticket.land();
    }
    return true;
  }
}

class _RealHttpOverrides extends HttpOverrides {}

/// 本机 HLS 源：`/<线路>/master.m3u8` 按 [masters] 给播放列表；没登记的线路回 503；登记成
/// null 的挂着不答（探测超时）。
class _HlsOrigin {
  _HlsOrigin(this._server) {
    _server.listen((HttpRequest request) async {
      final String line = request.uri.pathSegments.first;
      requests.add(line);
      if (masters.containsKey(line) && masters[line] == null) return;
      final String? body = masters[line];
      request.response.statusCode = body == null
          ? HttpStatus.serviceUnavailable
          : HttpStatus.ok;
      if (body != null) request.response.write(body);
      await request.response.close();
    });
  }

  final HttpServer _server;
  final Map<String, String?> masters = <String, String?>{};
  final List<String> requests = <String>[];

  Future<void> close() => _server.close(force: true);

  String url(String line, String file) =>
      'http://127.0.0.1:${_server.port}/$line/$file';

  RemoteVideoStreamUrls stream(String line) =>
      RemoteVideoStreamUrls(streamUrl: url(line, 'master.m3u8'));

  /// `(高度, 码率)` 列表 → master 正文，子地址是 `<高度>.m3u8`。
  static String master(List<(int, int)> variants) => <String>[
    '#EXTM3U',
    for (final (int height, int bandwidth) in variants) ...<String>[
      '#EXT-X-STREAM-INF:BANDWIDTH=$bandwidth,'
          'RESOLUTION=${height * 16 ~/ 9}x$height',
      '$height.m3u8',
    ],
  ].join('\n');
}

/// 每条用例都开一个真的播放页、按真时间等它恢复，合在一个文件里要近两分钟，分成两个测试文件跑。
enum StreamReroutePart {
  /// 换线路与锁定的画质档。
  line,

  /// 断流恢复途中的字幕选择。
  subtitles,
}

/// 换线路与锁定的画质档。
void main() => videoStreamInterruptedRerouteTests(StreamReroutePart.line);

void videoStreamInterruptedRerouteTests(StreamReroutePart part) {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late Directory storeDir;
  late PlatformServices platformServices;
  late FakeAnkiRepository ankiRepository;
  late AppModel appModel;

  const RemoteVideoInfo first = RemoteVideoInfo(id: 'ep-a', title: 'A');
  const RemoteVideoInfo second = RemoteVideoInfo(id: 'ep-b', title: 'B');
  // 24 分钟的片子在 10 分钟处 EOF：远在片尾之前 = 流断了。
  const int durationMs = 1440000;
  const int interruptedAtMs = 600000;

  setUpAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => Directory.systemTemp.path,
    );
  });

  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
  });

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    MediaSource.setDatabase(db);
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_video_reroute');
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = _TestAppModel(platformServices, db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    MediaSource.clearDatabase(db);
    await db.close();
    if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  });

  Widget wrap(Widget page) => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
    ],
    child: TranslationProvider(child: MaterialApp(home: page)),
  );

  /// 交替推真实异步与假时钟（与 video_page_load_failures_test 同一手法），直到 [done]。
  Future<void> driveUntil(WidgetTester tester, bool Function() done) async {
    await pumpRealUntil(
      tester,
      done,
      what: 'done()',
      realStep: const Duration(milliseconds: 50),
      pumpStep: const Duration(milliseconds: 20),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }

  /// 页面改用不碰原生的控制器（之后打开的都是它）。
  _FakeController useFakeController() {
    final _FakeController controller = _FakeController();
    final VideoPlayerController Function() saved =
        debugVideoPlayerControllerFactory;
    debugVideoPlayerControllerFactory = () => controller;
    addTearDown(() => debugVideoPlayerControllerFactory = saved);
    return controller;
  }

  /// 打开 [first]（与 [second] 组成合集），等它发出第一次取流。
  Future<(VideoFushiTestHooks, _FailoverRemoteClient)> openRemote(
    WidgetTester tester, {
    List<RemoteVideoStreamUrls>? streams,
    _FailoverRemoteClient? source,
  }) async {
    final _FailoverRemoteClient client = (source ?? _FailoverRemoteClient())
      ..streams = streams;
    await tester.pumpWidget(
      wrap(
        VideoFushiPage.remote(
          info: first,
          repo: VideoBookRepository(db),
          client: client,
          remoteCollectionMembers: const <RemoteVideoInfo>[first, second],
        ),
      ),
    );
    final VideoFushiTestHooks hooks =
        tester.state(find.byType(VideoFushiPage)) as VideoFushiTestHooks;
    await driveUntil(tester, () => client.streamRequests('ep-a') == 1);
    expect(client.streamRequests('ep-a'), 1);
    return (hooks, client);
  }

  /// 等 [controller] 的首次载入走完、归页面所有。
  Future<void> untilReady(
    WidgetTester tester,
    VideoFushiTestHooks hooks,
    _FakeController controller,
  ) => driveUntil(
    tester,
    () => controller.loaded.isNotEmpty && !hooks.debugHasPendingController,
  );

  if (part == StreamReroutePart.line) {
    testWidgets('流断了且换到新线路：先释放旧流、上报停止，再按断流位置重新取流', (WidgetTester tester) async {
      final (VideoFushiTestHooks hooks, _FailoverRemoteClient client) =
          await openRemote(tester);

      hooks.debugHandlePlaybackEnded(
        positionMs: interruptedAtMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);
      expect(client.failoverErrors.single, isA<MediaServerStreamInterrupted>());
      // 问故障转移器期间不收尾、不重载。
      expect(client.events, <String>['stream:ep-a']);

      client.completeFailover(true);
      await driveUntil(tester, () => client.streamRequests('ep-a') == 2);
      expect(client.events, <String>[
        'stream:ep-a',
        'release:ep-a',
        'stop:ep-a@$interruptedAtMs',
        'stream:ep-a',
      ]);
      expect(hooks.debugLoadFailed, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('流断了但没有别的可达线路：在当前线路按断点续播，不当播完、不弹下一集（BUG-6240）', (
      WidgetTester tester,
    ) async {
      final (VideoFushiTestHooks hooks, _FailoverRemoteClient client) =
          await openRemote(tester);

      hooks.debugHandlePlaybackEnded(
        positionMs: interruptedAtMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);
      client.completeFailover(false);
      await driveUntil(tester, () => client.streamRequests('ep-a') == 2);
      expect(client.events, <String>[
        'stream:ep-a',
        'release:ep-a',
        'stop:ep-a@$interruptedAtMs',
        'stream:ep-a',
      ]);
      expect(hooks.debugAutoAdvanceCountdownSeconds, isNull);
      expect(hooks.debugLoadFailed, isFalse);
      // 同线路无感恢复不弹居中换集加载遮罩（BUG-6920）。
      expect(
        find.byKey(const ValueKey<String>('video-remote-switch-overlay')),
        findsNothing,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('静默恢复换了一条流：画质档与外挂音轨改绑新流，不再指向断掉的旧流', (
      WidgetTester tester,
    ) async {
      RemoteVideoStreamUrls urls(String line) => RemoteVideoStreamUrls(
        streamUrl: 'http://127.0.0.1:9/$line/master.m3u8',
        externalAudioTracks: <RemoteVideoExternalAudioTrack>[
          RemoteVideoExternalAudioTrack(url: 'http://127.0.0.1:9/$line/ja.m4a'),
        ],
      );
      final (
        VideoFushiTestHooks hooks,
        _FailoverRemoteClient client,
      ) = await openRemote(
        tester,
        streams: <RemoteVideoStreamUrls>[urls('old'), urls('new')],
      );
      // 载入链还没走到绑定时是空串。
      String boundAudio() => hooks.debugEpisodeState.streamExternalAudioTracks
          .map((RemoteVideoExternalAudioTrack track) => track.url)
          .join();
      await driveUntil(
        tester,
        () => boundAudio() == 'http://127.0.0.1:9/old/ja.m4a',
      );

      // 旧流已探到画质档、正放着其中一档，但用户没有锁定（锁定的恢复见下面 BUG-6968 组）。
      hooks.debugEpisodeState
        ..hlsMasterUri = 'http://127.0.0.1:9/old/master.m3u8'
        ..hlsVariants = const <HlsVariant>[
          HlsVariant(
            url: 'http://127.0.0.1:9/old/720.m3u8',
            resolution: '1280x720',
          ),
        ]
        ..selectedHlsVariantIndex = 0
        ..selectedYoutubeVariantIndex = 1;

      hooks.debugHandlePlaybackEnded(
        positionMs: interruptedAtMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);
      client.completeFailover(true);
      await driveUntil(tester, () => client.streamRequests('ep-a') == 2);
      await driveUntil(
        tester,
        () => boundAudio() == 'http://127.0.0.1:9/new/ja.m4a',
      );

      final VideoEpisodeState state = hooks.debugEpisodeState;
      expect(state.hlsMasterUri, isNull);
      expect(state.hlsVariants, isEmpty);
      expect(state.selectedHlsVariantIndex, -1);
      expect(state.selectedYoutubeVariantIndex, -1);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    group('锁定的画质档跨断流恢复（BUG-6968）', () {
      const List<(int, int)> fullLadder = <(int, int)>[
        (1080, 5000000),
        (720, 2800000),
        (480, 1400000),
      ];

      late _HlsOrigin origin;

      Future<void> startOrigin(WidgetTester tester) async {
        final HttpOverrides? saved = HttpOverrides.current;
        HttpOverrides.global = _RealHttpOverrides();
        addTearDown(() => HttpOverrides.global = saved);
        origin = (await tester.runAsync(
          () async => _HlsOrigin(await HttpServer.bind('127.0.0.1', 0)),
        ))!;
        addTearDown(origin.close);
        origin.masters['old'] = _HlsOrigin.master(fullLadder);
      }

      /// 按菜单 id 走真实的选档路径。切档要重载，那条链上有真实文件 IO，不能在 fake zone
      /// 里直接 await；[loads] = 选完之后应有的总打开次数。
      Future<void> selectQuality(
        WidgetTester tester,
        VideoFushiTestHooks hooks,
        String choice, {
        required int loads,
      }) async {
        unawaited(hooks.debugQuickSettingsHost().onSelectQuality!(choice));
        await driveUntil(tester, () => hooks.debugStreamLoads.length == loads);
      }

      /// 摆出「旧流已探到 [fullLadder]」（测试环境没有播放器，打开后的那次探测走不到），
      /// 再按菜单 id [choice] 走真实的选档路径。
      Future<void> lockOnOldStream(
        WidgetTester tester,
        VideoFushiTestHooks hooks,
        String choice,
      ) async {
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 1);
        hooks.debugEpisodeState
          ..hlsMasterUri = origin.url('old', 'master.m3u8')
          ..hlsVariants = <HlsVariant>[
            for (final (int height, int bandwidth) in fullLadder)
              HlsVariant(
                url: origin.url('old', '$height.m3u8'),
                bandwidth: bandwidth,
                resolution: '${height * 16 ~/ 9}x$height',
              ),
          ];
        await selectQuality(tester, hooks, choice, loads: 2);
        // 选中的那档真正交给播放器之后才轮得到它断流。
        final VideoEpisodeState episode = hooks.debugEpisodeState;
        await driveUntil(
          tester,
          () =>
              (episode.loadedQuality?.rung.index ?? -1) ==
              episode.selectedHlsVariantIndex,
        );
      }

      /// 断流 → 故障转移答「没有别的线路」→ 等第 [loads] 次打开。
      Future<void> interrupt(
        WidgetTester tester,
        VideoFushiTestHooks hooks,
        _FailoverRemoteClient client, {
        required int loads,
        int atMs = interruptedAtMs,
      }) async {
        hooks.debugHandlePlaybackEnded(
          positionMs: atMs,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => client.failoverPending);
        client.completeFailover(false);
        await driveUntil(tester, () => hooks.debugStreamLoads.length == loads);
      }

      Future<String> selectedLabel(VideoFushiTestHooks hooks) async =>
          (await hooks.debugQuickSettingsHost().qualityMenu!()).choices
              .singleWhere((VideoQualityChoice c) => c.selected)
              .label;

      testWidgets('锁 HLS 720p：恢复后直接打开新流的 720p（档位换了序），菜单高亮同一档', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        origin.masters['new'] = _HlsOrigin.master(<(int, int)>[
          (480, 1400000),
          (720, 2900000),
          (1440, 9000000),
          (1080, 5000000),
        ]);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('new'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('old', '720.m3u8'),
        );

        await interrupt(tester, hooks, client, loads: 3);
        // 只打开一次，且就是锁定的那档、从断点起。
        expect(hooks.debugStreamLoads.last, (
          mediaUri: origin.url('new', '720.m3u8'),
          audioUrl: null,
          positionMs: interruptedAtMs,
        ));
        expect(await selectedLabel(hooks), '720p · 2.9 Mbps');
        expect(
          hooks.debugEpisodeState.hlsMasterUri,
          origin.url('new', 'master.m3u8'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('新流缺档：退到不高于锁定的最近一档并如实显示；下次恢复有了又回到原档', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        origin.masters['lacking'] = _HlsOrigin.master(<(int, int)>[
          (1080, 5000000),
          (480, 1400000),
        ]);
        origin.masters['full'] = _HlsOrigin.master(fullLadder);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('lacking'),
            origin.stream('full'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');

        await interrupt(tester, hooks, client, loads: 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('lacking', '480.m3u8'),
        );
        expect(await selectedLabel(hooks), '480p · 1.4 Mbps');

        await interrupt(
          tester,
          hooks,
          client,
          loads: 4,
          atMs: interruptedAtMs + 120000,
        );
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('full', '720.m3u8'),
        );
        expect(await selectedLabel(hooks), '720p · 2.8 Mbps');

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('探测失败 / 超时：按自动恢复、不挡播放，锁定意图保留到下一次', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        origin.masters['hung'] = null;
        origin.masters['full'] = _HlsOrigin.master(fullLadder);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('refused'),
            origin.stream('hung'),
            origin.stream('full'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');

        await interrupt(tester, hooks, client, loads: 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('refused', 'master.m3u8'),
        );
        expect(hooks.debugEpisodeState.selectedHlsVariantIndex, -1);
        expect(hooks.debugEpisodeState.qualityLock?.height, 720);

        await interrupt(
          tester,
          hooks,
          client,
          loads: 4,
          atMs: interruptedAtMs + 120000,
        );
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('hung', 'master.m3u8'),
        );
        expect(hooks.debugEpisodeState.selectedHlsVariantIndex, -1);

        await interrupt(
          tester,
          hooks,
          client,
          loads: 5,
          atMs: interruptedAtMs + 240000,
        );
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('full', '720.m3u8'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('恢复途中用户改档：不拿旧流地址重载，新流按新选的档打开', (WidgetTester tester) async {
        await startOrigin(tester);
        origin.masters['new'] = _HlsOrigin.master(fullLadder);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[origin.stream('old')],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');

        final Completer<RemoteVideoStreamUrls> pending = client.nextStream =
            Completer<RemoteVideoStreamUrls>();
        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => client.failoverPending);
        client.completeFailover(false);
        await driveUntil(tester, () => client.streamRequests('ep-a') == 2);

        await selectQuality(tester, hooks, 'hls:2', loads: 2);
        expect(await selectedLabel(hooks), '480p · 1.4 Mbps');

        pending.complete(origin.stream('new'));
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 3);
        expect(hooks.debugStreamLoads.last, (
          mediaUri: origin.url('new', '480.m3u8'),
          audioUrl: null,
          positionMs: interruptedAtMs,
        ));
        expect(await selectedLabel(hooks), '480p · 1.4 Mbps');

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('正在探新流的档位时用户改档：以新选择为准', (WidgetTester tester) async {
        await startOrigin(tester);
        origin.masters['new'] = null; // 先挂着，让探测停在途中。
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('new'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');

        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => client.failoverPending);
        client.completeFailover(false);
        await driveUntil(tester, () => origin.requests.contains('new'));
        await selectQuality(tester, hooks, 'hls:auto', loads: 2);

        await driveUntil(tester, () => hooks.debugStreamLoads.length == 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('new', 'master.m3u8'),
        );
        expect(hooks.debugEpisodeState.qualityLock, isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('选回「自动」后断流：仍是自动，也不为它多探一次', (WidgetTester tester) async {
        await startOrigin(tester);
        origin.masters['new'] = _HlsOrigin.master(fullLadder);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('new'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');
        await selectQuality(tester, hooks, 'hls:auto', loads: 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('old', 'master.m3u8'),
        );

        await interrupt(tester, hooks, client, loads: 4);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('new', 'master.m3u8'),
        );
        expect(origin.requests, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('恢复取流途中换了集：晚到的旧集流不打开，锁定不带到新集', (WidgetTester tester) async {
        await startOrigin(tester);
        origin.masters['new'] = _HlsOrigin.master(fullLadder);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('other-episode'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');
        final Completer<RemoteVideoStreamUrls> pending = client.nextStream =
            Completer<RemoteVideoStreamUrls>();
        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => client.failoverPending);
        client.completeFailover(false);
        await driveUntil(tester, () => client.streamRequests('ep-a') == 2);

        unawaited(hooks.debugLoadRemoteEpisode(1));
        await driveUntil(tester, () => client.streamRequests('ep-b') == 1);
        pending.complete(origin.stream('new'));
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('other-episode', 'master.m3u8'),
        );
        expect(hooks.debugEpisodeState.qualityLock, isNull);
        expect(origin.requests, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('放着放着断过一次：重连、重试都仍按锁定的档打开', (WidgetTester tester) async {
        await startOrigin(tester);
        origin.masters['new'] = _HlsOrigin.master(fullLadder);
        origin.masters['again'] = _HlsOrigin.master(fullLadder);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('new'),
            origin.stream('again'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');
        await interrupt(tester, hooks, client, loads: 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('new', '720.m3u8'),
        );

        hooks.debugRetryLoad();
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 4);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('again', '720.m3u8'),
        );
        expect(await selectedLabel(hooks), '720p · 2.8 Mbps');

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('锁定的档在同一处二次断流：重试跳过它走更低一档并如实显示；手动再选它重新允许', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        for (final String line in <String>['b', 'c', 'd']) {
          origin.masters[line] = _HlsOrigin.master(fullLadder);
        }
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('b'),
            origin.stream('c'),
            origin.stream('d'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');
        await interrupt(tester, hooks, client, loads: 3);
        await driveUntil(
          tester,
          () =>
              hooks.debugEpisodeState.loadedQuality?.rung.quality.height == 720,
        );

        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs + 2000,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => client.failoverPending);
        client.completeFailover(false);
        await driveUntil(
          tester,
          () =>
              hooks.debugLoadFailureReason == t.video_stream_interrupted_failed,
        );
        expect(hooks.debugStreamLoads.length, 3);

        hooks.debugRetryLoad();
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 4);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('c', '480.m3u8'),
        );
        expect(await selectedLabel(hooks), '480p · 1.4 Mbps');
        // 意图没被改写。
        expect(hooks.debugEpisodeState.qualityLock?.height, 720);

        await selectQuality(tester, hooks, 'hls:1', loads: 5);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('c', '720.m3u8'),
        );
        // 重新允许之后断一次仍续它。
        await interrupt(
          tester,
          hooks,
          client,
          loads: 6,
          atMs: interruptedAtMs + 120000,
        );
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('d', '720.m3u8'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('锁定的档从没打开过：重试走更低一档；都打不开时最终回到自动', (WidgetTester tester) async {
        await startOrigin(tester);
        final _FakeController controller = useFakeController()
          ..dead.addAll(<String>[
            origin.url('old', '720.m3u8'),
            origin.url('old', '480.m3u8'),
          ]);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient _,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            for (int i = 0; i < 3; i++) origin.stream('old'),
          ],
        );
        await untilReady(tester, hooks, controller);
        await lockOnOldStream(tester, hooks, 'hls:1');

        Future<void> failThenRetry(int loads) async {
          // 屏障：交给播放器之后同一串微任务里就挂上「没打开」看护，driveUntil 末尾那一帧
          // 已把它冲刷完；随后把假时钟推过宽限，失败原因同步落定。
          await driveUntil(tester, () => controller.loaded.length == loads - 1);
          await tester.pump(const Duration(minutes: 2)); // 网络宽限用尽。
          expect(hooks.debugLoadFailureReason, t.video_load_failed_not_opened);
          hooks.debugRetryLoad();
          await driveUntil(tester, () => controller.loaded.length == loads);
        }

        await failThenRetry(3);
        expect(controller.loaded.last, origin.url('old', '480.m3u8'));
        expect(await selectedLabel(hooks), '480p · 1.4 Mbps');

        await failThenRetry(4);
        expect(controller.loaded.last, origin.url('old', 'master.m3u8'));
        expect(await selectedLabel(hooks), t.video_quality_auto);
        expect(hooks.debugEpisodeState.qualityLock?.height, 720);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('探测失败但 master 地址没变：按上一次的档位表仍开锁定的档', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            for (int i = 0; i < 4; i++) origin.stream('old'),
          ],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');

        origin.masters.remove('old'); // 503。
        // 屏障：锁着档时先探测再打开，打开了就说明这次探测已发出并收尾。
        await interrupt(tester, hooks, client, loads: 3);
        expect(origin.requests, <String>['old']);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('old', '720.m3u8'),
        );
        expect(await selectedLabel(hooks), '720p · 2.8 Mbps');

        origin.masters['old'] = null; // 挂着不答，到上限。
        await interrupt(
          tester,
          hooks,
          client,
          loads: 4,
          atMs: interruptedAtMs + 120000,
        );
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('old', '720.m3u8'),
        );

        // 失败后重试是新的一程，旧档位表一样带过去。
        hooks.debugRetryLoad();
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 5);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('old', '720.m3u8'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('用户主动换线路：不被旧线路里锁的码率档压回去，提示的就是在放的', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        origin.masters['b'] = _HlsOrigin.master(fullLadder);
        final _FakeController controller = useFakeController();
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          source: _MultiLineClient(),
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('b'),
            origin.stream('b'),
          ],
        );
        await untilReady(tester, hooks, controller);
        await lockOnOldStream(tester, hooks, 'hls:2');
        await driveUntil(tester, () => controller.loaded.length == 2);

        await selectQuality(tester, hooks, 'stream:1', loads: 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('b', 'master.m3u8'),
        );
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.contains(
            t.video_quality_switched(label: 'B · 1080p'),
          ),
        );
        expect(hooks.debugEpisodeState.qualityLock, isNull);
        expect(hooks.debugEpisodeState.selectedHlsVariantIndex, -1);

        // 在新线路里锁的档，断流自动恢复时照旧保留。
        await driveUntil(
          tester,
          () => hooks.debugEpisodeState.hlsVariants.isNotEmpty,
        );
        await selectQuality(tester, hooks, 'hls:1', loads: 4);
        await driveUntil(tester, () => controller.loaded.length == 4);
        await interrupt(tester, hooks, client, loads: 5);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('b', '720.m3u8'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('换档载入还没返回时的位置节拍记在新档头上，不替上一档洗掉失败', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        final _FakeController controller = useFakeController();
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient _,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[origin.stream('old')],
        );
        await untilReady(tester, hooks, controller);
        await lockOnOldStream(tester, hooks, 'hls:1');
        await driveUntil(tester, () => controller.loaded.length == 2);
        final VideoEpisodeState episode = hooks.debugEpisodeState;
        // 720p 从没打开过。
        final LoadedVideoQuality broken = episode.loadedQuality!
          ..noteNeverOpened();
        Set<int> brokenRungs() =>
            episode.qualityHealth.brokenIn(broken.rung.table);
        expect(brokenRungs(), <int>{1});

        final Completer<void> gate = controller.nextLoadGate =
            Completer<void>();
        await selectQuality(tester, hooks, 'hls:2', loads: 3);
        await driveUntil(tester, () => controller.loaded.length == 3);
        expect(controller.loaded.last, origin.url('old', '480.m3u8'));
        expect(episode.loadedQuality?.rung.index, 2);
        episode.loadedQuality!.noteNeverOpened();
        expect(brokenRungs(), <int>{1, 2});
        unawaited(controller.onPositionWrite!('ep-a', interruptedAtMs));
        expect(brokenRungs(), <int>{1});

        gate.complete();
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.contains(
            t.video_quality_switched(label: '480p · 1.4 Mbps'),
          ),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('换线路后旧线路迟到的位置节拍不写进新账本', (WidgetTester tester) async {
        await startOrigin(tester);
        origin.masters['b'] = _HlsOrigin.master(fullLadder);
        final _FakeController controller = useFakeController();
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient _,
        ) = await openRemote(
          tester,
          source: _MultiLineClient(),
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('b'),
          ],
        );
        await untilReady(tester, hooks, controller);
        await lockOnOldStream(tester, hooks, 'hls:2');
        await driveUntil(tester, () => controller.loaded.length == 2);
        final VideoEpisodeState episode = hooks.debugEpisodeState;
        final VideoQualityRung rung = episode.loadedQuality!.rung;
        final Future<void> Function(String, int) oldWriter =
            controller.onPositionWrite!;

        await selectQuality(tester, hooks, 'stream:1', loads: 3);
        await driveUntil(
          tester,
          () => controller.loaded.length == 3 && episode.loadedQuality == null,
        );
        expect(episode.loadedQuality, isNull);
        // 新线路上同一档打不开；旧线路那一拍不能替它洗掉。
        episode.qualityHealth.load(rung).noteNeverOpened();
        unawaited(oldWriter('ep-a', interruptedAtMs));
        expect(episode.qualityHealth.brokenIn(rung.table), <int>{2});

        // 新线路的档位探测跑完再收，不留在途请求。
        await driveUntil(tester, () => episode.hlsVariants.isNotEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('恢复已绑定新流、还在准备交给播放器时用户切档：只有新选的那档交出去', (
        WidgetTester tester,
      ) async {
        await startOrigin(tester);
        origin.masters['new'] = _HlsOrigin.master(fullLadder);
        final _FakeController controller = useFakeController();
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            origin.stream('old'),
            origin.stream('new'),
          ],
        );
        await untilReady(tester, hooks, controller);
        await lockOnOldStream(tester, hooks, 'hls:1');
        await driveUntil(tester, () => controller.loaded.length == 2);

        bool? streamBound;
        controller.onPreparing = () {
          streamBound = !hooks.debugEpisodeState.awaitingStream;
          unawaited(hooks.debugQuickSettingsHost().onSelectQuality!('hls:2'));
        };
        // 屏障：第 4 次打开就是 onPreparing 里那次切档发起的，标记在它之前写好。
        await interrupt(tester, hooks, client, loads: 4);
        expect(streamBound, isTrue);
        // 屏障：换档提示在载入返回之后才弹，交出去的地址与选中的档那时都已落定。
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.contains(
            t.video_quality_switched(label: '480p · 1.4 Mbps'),
          ),
        );
        expect(controller.loaded, <String>[
          origin.url('old', 'master.m3u8'),
          origin.url('old', '720.m3u8'),
          origin.url('new', '480.m3u8'),
        ]);
        expect(await selectedLabel(hooks), '480p · 1.4 Mbps');

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('重试还在取流时选档：不立即载入，取到流后按新选择只开一次', (WidgetTester tester) async {
        await startOrigin(tester);
        origin.masters['new'] = _HlsOrigin.master(fullLadder);
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[origin.stream('old')],
        );
        await lockOnOldStream(tester, hooks, 'hls:1');
        final Completer<RemoteVideoStreamUrls> pending = client.nextStream =
            Completer<RemoteVideoStreamUrls>();
        hooks.debugRetryLoad();
        await driveUntil(tester, () => client.streamRequests('ep-a') == 2);

        await selectQuality(tester, hooks, 'hls:2', loads: 2);
        await driveUntil(
          tester,
          () => hooks.debugEpisodeState.qualityLock?.height == 480,
        );
        expect(hooks.debugStreamLoads.length, 2);

        pending.complete(origin.stream('new'));
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 3);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          origin.url('new', '480.m3u8'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('锁 YouTube 480p：恢复后打开 480p 画面 + 同一条分离音轨，菜单高亮 480p', (
        WidgetTester tester,
      ) async {
        final UrlStreamVideoClient client = UrlStreamVideoClient(
          streamUrl: 'http://127.0.0.1:9/yt/1080',
          audioStreamUrl: 'http://127.0.0.1:9/yt/audio',
          youtubeCaptionsUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
          youtubeVariantsResolver: (String _, int? _) async =>
              YoutubeVariantSet(
                variants: <YoutubeVideoVariant>[
                  for (final int height in <int>[1080, 720, 480])
                    YoutubeVideoVariant(
                      height: height,
                      label: '${height}p',
                      videoUrl: 'http://127.0.0.1:9/yt/$height',
                      codec: 'avc1',
                    ),
                ],
                audioStreamUrl: 'http://127.0.0.1:9/yt/audio',
                defaultIndex: 0,
              ),
        );
        await tester.pumpWidget(
          wrap(
            VideoFushiPage.remote(
              info: first,
              repo: VideoBookRepository(db),
              client: client,
            ),
          ),
        );
        final VideoFushiTestHooks hooks =
            tester.state(find.byType(VideoFushiPage)) as VideoFushiTestHooks;
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 1);
        await selectQuality(tester, hooks, 'youtube:2', loads: 2);
        const ({String? mediaUri, String? audioUrl, int positionMs}) locked = (
          mediaUri: 'http://127.0.0.1:9/yt/480',
          audioUrl: 'http://127.0.0.1:9/yt/audio',
          positionMs: interruptedAtMs,
        );
        expect(hooks.debugStreamLoads.last.mediaUri, locked.mediaUri);

        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 3);
        expect(hooks.debugStreamLoads.last, locked);
        expect(await selectedLabel(hooks), '480p');

        // 选回自动再断一次：回到默认地址。
        await selectQuality(tester, hooks, 'youtube:auto', loads: 4);
        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs + 120000,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => hooks.debugStreamLoads.length == 5);
        expect(
          hooks.debugStreamLoads.last.mediaUri,
          'http://127.0.0.1:9/yt/1080',
        );
        expect(hooks.debugEpisodeState.selectedYoutubeVariantIndex, -1);

        await tester.pumpWidget(const SizedBox.shrink());
      });
    });
  }

  if (part == StreamReroutePart.subtitles) {
    group('断流恢复途中的字幕选择', () {
      RemoteVideoStreamUrls stream(String line) => RemoteVideoStreamUrls(
        streamUrl: 'http://127.0.0.1:9/$line/movie.mkv',
        sidecarSubtitles: const <RemoteVideoSidecarSubtitle>[
          RemoteVideoSidecarSubtitle(fileName: 'ja.srt', format: 'srt'),
          RemoteVideoSidecarSubtitle(fileName: 'en.srt', format: 'srt'),
        ],
        embeddedSubtitleTracks: const <RemoteVideoEmbeddedSubtitleTrack>[
          RemoteVideoEmbeddedSubtitleTrack(
            streamIndex: 3,
            codec: 'hdmv_pgs_subtitle',
            isText: false,
            containerTrackOrdinal: 0,
          ),
          RemoteVideoEmbeddedSubtitleTrack(
            streamIndex: 4,
            codec: 'hdmv_pgs_subtitle',
            isText: false,
            containerTrackOrdinal: 1,
          ),
        ],
      );

      /// 选着 3 号图形轨播，跑完 [before] 后断流；[during] 在新流已取到、播放器还在打开它时
      /// 跑，跑完才放行。
      Future<(VideoFushiTestHooks, _FakeController)> recoverWhile(
        WidgetTester tester,
        Future<void> Function(
          VideoFushiTestHooks hooks,
          _FakeController controller,
        )
        during, {
        Future<void> Function(
          VideoFushiTestHooks hooks,
          _FakeController controller,
        )?
        before,
      }) async {
        final _FakeController controller = useFakeController();
        final (
          VideoFushiTestHooks hooks,
          _FailoverRemoteClient client,
        ) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[stream('old'), stream('new')],
        );
        await untilReady(tester, hooks, controller);
        unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(3));
        await driveUntil(
          tester,
          () =>
              hooks.debugCurrentSubtitleSource == 'embedded:3' &&
              controller.graphicSelections.length == 1,
        );
        expect(controller.graphicSelections, <int>[0]);
        await before?.call(hooks, controller);

        final Completer<void> gate = controller.nextLoadGate =
            Completer<void>();
        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => client.failoverPending);
        client.completeFailover(false);
        await driveUntil(tester, () => controller.loaded.length == 2);
        await during(hooks, controller);
        gate.complete();
        await driveUntil(tester, () => !hooks.debugEpisodeState.streamSwapping);
        return (hooks, controller);
      }

      testWidgets('没动字幕：同一条轨接回新流，不弹提示', (WidgetTester tester) async {
        late int osdBefore;
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(tester, (VideoFushiTestHooks hooks, _) async {
          osdBefore = hooks.debugOsdMessages.length;
        });
        await driveUntil(
          tester,
          () => controller.graphicSelections.length == 2,
        );
        expect(controller.graphicSelections, <int>[0, 0]);
        expect(hooks.debugCurrentSubtitleSource, 'embedded:3');
        expect(hooks.debugOsdMessages.sublist(osdBefore), isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('途中关了字幕：恢复后仍是关的，旧轨不重绑', (WidgetTester tester) async {
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(tester, (VideoFushiTestHooks hooks, _) async {
          unawaited(hooks.debugSelectSubtitleOff());
          await driveUntil(
            tester,
            () => hooks.debugCurrentSubtitleSource == null,
          );
        });
        await tester.pump(const Duration(seconds: 1));
        expect(hooks.debugCurrentSubtitleSource, isNull);
        expect(controller.graphicSelections, <int>[0]);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('途中换了轨：恢复后重绑的是新选的那条', (WidgetTester tester) async {
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(tester, (VideoFushiTestHooks hooks, _) async {
          unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(4));
          await driveUntil(
            tester,
            () => hooks.debugCurrentSubtitleSource == 'embedded:4',
          );
        });
        await driveUntil(
          tester,
          () => controller.graphicSelections.length == 3,
        );
        expect(controller.graphicSelections, <int>[0, 1, 1]);
        expect(hooks.debugCurrentSubtitleSource, 'embedded:4');
        expect(
          prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
          'embedded:4',
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('断流前选的轨等旧流轨表等过了整个恢复：仍算数，补接到新流', (WidgetTester tester) async {
        final Completer<bool> stale = Completer<bool>();
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(
          tester,
          (_, _) async {},
          before:
              (VideoFushiTestHooks hooks, _FakeController controller) async {
                controller.nextGraphicGate = stale;
                unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(4));
                await driveUntil(
                  tester,
                  () => controller.graphicSelections.length == 2,
                );
              },
        );
        // 新流已经打开，3 号轨接回过了；这时旧流那次选轨才返回「没选上」。
        await driveUntil(
          tester,
          () => controller.graphicSelections.length == 3,
        );
        stale.complete(false);
        await driveUntil(
          tester,
          () => hooks.debugCurrentSubtitleSource == 'embedded:4',
        );
        await driveUntil(
          tester,
          () => controller.graphicSelections.length == 4,
        );
        expect(controller.graphicSelections, <int>[0, 1, 0, 1]);
        expect(
          hooks.debugOsdMessages,
          isNot(contains(t.video_subtitle_import_unsupported)),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('途中选的轨在换流有结果之前没选成：先不落定，新流打开后再选一次', (
        WidgetTester tester,
      ) async {
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(tester, (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) async {
          controller.nextGraphicGate = Completer<bool>()..complete(false);
          unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(4));
          // 屏障：第二次选轨开始时闸门已给出「没选上」，它的处理全在微任务里，driveUntil 返回
          // 前又推了一帧，会提前落定的话这时已经落定。
          await driveUntil(
            tester,
            () => controller.graphicSelections.length == 2,
          );
          expect(hooks.debugCurrentSubtitleSource, 'embedded:3');
          expect(
            prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
            'embedded:3',
          );
        });
        // 屏障：提示是选上之后的最后一步，落定与记忆都在它之前。
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.contains(
            t.video_subtitle_graphic_shown(
              label: 'Embedded 4: hdmv_pgs_subtitle',
            ),
          ),
        );
        expect(hooks.debugCurrentSubtitleSource, 'embedded:4');
        expect(
          controller.graphicSelections,
          unorderedEquals(<int>[0, 1, 0, 1]),
        );
        expect(
          prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
          'embedded:4',
        );
        expect(
          hooks.debugOsdMessages,
          isNot(contains(t.video_subtitle_import_unsupported)),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('途中选的轨在新流上真的没选上：报失败，不记成选上了', (WidgetTester tester) async {
        final Completer<bool> refused = Completer<bool>();
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(tester, (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) async {
          // 载入已经开始：这次选轨等的就是新流的轨表。
          controller.nextGraphicGate = refused;
          unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(4));
          await driveUntil(
            tester,
            () => controller.graphicSelections.length == 2,
          );
        });
        await driveUntil(
          tester,
          () => controller.graphicSelections.length == 3,
        );
        refused.complete(false);
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.contains(
            t.video_subtitle_import_unsupported,
          ),
        );
        expect(hooks.debugCurrentSubtitleSource, 'embedded:3');
        expect(
          prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
          'embedded:3',
        );
        expect(controller.graphicSelections, <int>[0, 1, 0]);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('新流轨表还没到、重绑在等时改选另一条：后选为准，不弹失败', (WidgetTester tester) async {
        final _FakeMpv mpv = _FakeMpv();
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(tester, (_, _FakeController controller) async {
          controller.nextMpv = mpv;
        });
        await driveUntil(
          tester,
          () => controller.graphicSelections.length == 2,
        );
        unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(4));
        await driveUntil(
          tester,
          () => controller.graphicSelections.length == 3,
        );
        expect(controller.graphicSelections, <int>[0, 0, 1]);
        expect(mpv.selectedSubtitleIds, isEmpty);

        mpv.setTracks(
          const Tracks(
            subtitle: <SubtitleTrack>[
              SubtitleTrack('auto', null, null),
              SubtitleTrack('no', null, null),
              SubtitleTrack('1', 'a', 'jpn', codec: 'hdmv_pgs_subtitle'),
              SubtitleTrack('2', 'b', 'eng', codec: 'hdmv_pgs_subtitle'),
            ],
          ),
        );
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.any(
            (String message) =>
                message == t.video_subtitle_import_unsupported ||
                message ==
                    t.video_subtitle_graphic_shown(
                      label: 'Embedded 4: hdmv_pgs_subtitle',
                    ),
          ),
        );
        expect(hooks.debugCurrentSubtitleSource, 'embedded:4');
        expect(mpv.selectedSubtitleIds.last, '2');
        expect(
          prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
          'embedded:4',
        );
        expect(
          hooks.debugOsdMessages,
          isNot(contains(t.video_subtitle_import_unsupported)),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('断流前改选的音轨、旧流那次下发还没返回：新流放的是它', (WidgetTester tester) async {
        final Completer<void> stale = Completer<void>();
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
        ) = await recoverWhile(
          tester,
          (_, _) async {},
          before:
              (VideoFushiTestHooks hooks, _FakeController controller) async {
                final VideoPlayerRemoteControl remote =
                    videoPlaybackRemotes.current.value!
                        as VideoPlayerRemoteControl;
                await remote.selectAudioTrack('1');
                controller.nextAudioGate = stale;
                unawaited(remote.selectAudioTrack('2'));
                await driveUntil(
                  tester,
                  () => controller.audioSelections.length == 2,
                );
              },
        );
        await driveUntil(tester, () => controller.audioSelections.length == 3);
        expect(controller.audioSelections, <(String, int)>[
          ('1', 1),
          ('2', 1),
          ('2', 2),
        ]);

        // 旧流那次这才返回：照样记住并提示。
        stale.complete();
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.contains(
            t.video_audio_track_switched(label: 'eng'),
          ),
        );
        final VideoPlaybackSettingsRow? saved = await tester
            .runAsync<VideoPlaybackSettingsRow?>(
              () => VideoPlaybackSettingsStore(db).row('ep-a'),
            );
        expect(saved?.audioTrackId, '2');

        await tester.pumpWidget(const SizedBox.shrink());
      });

      /// 开播 → [start] 发起一次选择并停在途中 → 断流、旧一程已被续上的一程取代、新流还没
      /// 取到。返回时 [client] 的下一条流挂在返回的 completer 上。
      Future<
        (VideoFushiTestHooks, _FakeController, Completer<RemoteVideoStreamUrls>)
      >
      pickThenInterrupt(
        WidgetTester tester,
        _SidecarClient client,
        Future<void> Function(VideoFushiTestHooks hooks) start,
      ) async {
        final _FakeController controller = useFakeController();
        final (VideoFushiTestHooks hooks, _) = await openRemote(
          tester,
          source: client,
          streams: <RemoteVideoStreamUrls>[stream('old'), stream('other')],
        );
        await untilReady(tester, hooks, controller);
        await start(hooks);
        final Completer<RemoteVideoStreamUrls> pending = client.nextStream =
            Completer<RemoteVideoStreamUrls>();
        hooks.debugHandlePlaybackEnded(
          positionMs: interruptedAtMs,
          durationMs: durationMs,
        );
        await driveUntil(tester, () => client.failoverPending);
        client.completeFailover(false);
        await driveUntil(tester, () => client.streamRequests('ep-a') == 2);
        return (hooks, controller, pending);
      }

      /// 从字幕面板的同一入口选 host 外挂字幕 [fileName]，等到它开始下载。
      Future<void> pickSidecar(
        WidgetTester tester,
        _SidecarClient client,
        String fileName, {
        bool secondary = false,
        VideoPlayerRemoteControl? remote,
      }) async {
        unawaited(
          (remote ??
                  videoPlaybackRemotes.current.value!
                      as VideoPlayerRemoteControl)
              .selectSubtitle('hostsidecar:$fileName', secondary: secondary)
              // 被后一次选择取代 / 换了集时遥控命令如实报「没有应用」。
              .onError<VideoRemoteFailure>((_, _) {}),
        );
        await driveUntil(tester, () => client.downloads.containsKey(fileName));
      }

      /// 记在偏好 / 播放设置表里的那条。
      Future<String?> savedSource(
        WidgetTester tester, {
        required bool secondary,
      }) async => secondary
          ? localSubtitleSourceText(
              (await tester.runAsync<VideoPlaybackSettingsRow?>(
                () => VideoPlaybackSettingsStore(db).row('ep-a'),
              ))?.secondarySubtitle,
            )
          : prefs.remoteSubtitleSource('ep-a', episodeIndex: 0);

      String? sourceOf(VideoFushiTestHooks hooks, {required bool secondary}) =>
          secondary
          ? hooks.debugCurrentSecondarySubtitleSource
          : hooks.debugCurrentSubtitleSource;

      List<String> textsOf(
        _FakeController controller, {
        required bool secondary,
      }) => <String>[
        for (final AudioCue cue
            in secondary ? controller.secondaryCues : controller.cues)
          cue.text,
      ];

      for (final bool secondary in <bool>[false, true]) {
        final String layer = secondary ? '副字幕' : '主字幕';

        testWidgets('$layer：断流前点的 host 外挂字幕在恢复途中下完，恢复后用的是它', (
          WidgetTester tester,
        ) async {
          final _SidecarClient client = _SidecarClient();
          final (
            VideoFushiTestHooks hooks,
            _FakeController controller,
            Completer<RemoteVideoStreamUrls> pending,
          ) = await pickThenInterrupt(
            tester,
            client,
            (_) => pickSidecar(tester, client, 'ja.srt', secondary: secondary),
          );
          client.downloads['ja.srt']!.complete();
          await driveUntil(
            tester,
            () => sourceOf(hooks, secondary: secondary) == 'hostsidecar:ja.srt',
          );
          pending.complete(stream('new'));
          await driveUntil(
            tester,
            () =>
                controller.loaded.length == 2 &&
                !hooks.debugEpisodeState.streamSwapping,
          );
          expect(sourceOf(hooks, secondary: secondary), 'hostsidecar:ja.srt');
          expect(textsOf(controller, secondary: secondary), <String>['ja.srt']);
          if (!secondary) {
            expect(
              prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
              'hostsidecar:ja.srt',
            );
          }

          await tester.pumpWidget(const SizedBox.shrink());
        });

        testWidgets('$layer：断流前导入的字幕文件在恢复途中复制完，恢复后用的是它', (
          WidgetTester tester,
        ) async {
          final File picked = File('${storeDir.path}/picked/mine.srt')
            ..createSync(recursive: true)
            ..writeAsStringSync(_srt('导入的'));
          // 复制要先问数据目录：第一次问停住，断流恢复续上新一程之后才放行。
          final Completer<void> copyGate = Completer<void>();
          bool copying = false;
          addTearDown(() => AppPaths.debugDataRootReader = null);
          final _SidecarClient client = _SidecarClient();
          final (
            VideoFushiTestHooks hooks,
            _FakeController controller,
            Completer<RemoteVideoStreamUrls> pending,
          ) = await pickThenInterrupt(tester, client, (
            VideoFushiTestHooks hooks,
          ) async {
            AppPaths.debugDataRootReader = () async {
              if (!copying) {
                copying = true;
                await copyGate.future;
              }
              return storeDir.path;
            };
            unawaited(
              hooks.debugImportSubtitle(picked.path, secondary: secondary),
            );
            await driveUntil(tester, () => copying);
          });
          expect(sourceOf(hooks, secondary: secondary), isNull);
          copyGate.complete();
          await driveUntil(
            tester,
            () => sourceOf(hooks, secondary: secondary) != null,
          );
          pending.complete(stream('new'));
          await driveUntil(
            tester,
            () =>
                controller.loaded.length == 2 &&
                !hooks.debugEpisodeState.streamSwapping,
          );
          expect(sourceOf(hooks, secondary: secondary), endsWith('mine.srt'));
          expect(textsOf(controller, secondary: secondary), <String>['导入的']);
          expect(hooks.debugEpisodeState.importedSubtitleSources, hasLength(1));

          await tester.pumpWidget(const SizedBox.shrink());
        });

        testWidgets('$layer：下载途中换了集，下完不串到新一集', (WidgetTester tester) async {
          final _SidecarClient client = _SidecarClient();
          final (
            VideoFushiTestHooks hooks,
            _FakeController controller,
            Completer<RemoteVideoStreamUrls> _,
          ) = await pickThenInterrupt(
            tester,
            client,
            (_) => pickSidecar(tester, client, 'ja.srt', secondary: secondary),
          );
          unawaited(hooks.debugLoadRemoteEpisode(1));
          await driveUntil(tester, () => controller.loaded.length == 2);
          client.downloads['ja.srt']!.complete();
          // 屏障：同一集里另选一条并等它落定，先到的那次若会串早已串上。
          await pickSidecar(tester, client, 'en.srt', secondary: secondary);
          expect(sourceOf(hooks, secondary: secondary), isNull);
          client.downloads['en.srt']!.complete();
          await driveUntil(
            tester,
            () => sourceOf(hooks, secondary: secondary) == 'hostsidecar:en.srt',
          );
          expect(textsOf(controller, secondary: secondary), <String>['en.srt']);
          expect(prefs.remoteSubtitleSource('ep-a', episodeIndex: 0), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
        });
      }

      testWidgets('恢复途中又另选了一条：以后一次为准，先点的那条晚下完也不顶掉它', (
        WidgetTester tester,
      ) async {
        final _SidecarClient client = _SidecarClient();
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
          Completer<RemoteVideoStreamUrls> pending,
        ) = await pickThenInterrupt(
          tester,
          client,
          (_) => pickSidecar(tester, client, 'ja.srt'),
        );
        await pickSidecar(tester, client, 'en.srt');
        client.downloads['en.srt']!.complete();
        await driveUntil(
          tester,
          () => hooks.debugCurrentSubtitleSource == 'hostsidecar:en.srt',
        );
        client.downloads['ja.srt']!.complete();
        pending.complete(stream('new'));
        await driveUntil(
          tester,
          () =>
              controller.loaded.length == 2 &&
              !hooks.debugEpisodeState.streamSwapping &&
              hooks.debugEpisodeState.remoteSidecarSubtitlePaths.length == 2,
        );
        expect(hooks.debugCurrentSubtitleSource, 'hostsidecar:en.srt');
        expect(textsOf(controller, secondary: false), <String>['en.srt']);

        await tester.pumpWidget(const SizedBox.shrink());
      });

      /// 选着 3 号图形轨（已记住）→ 重新起播这一集，停在播放器打开新流的途中。新流的播放器
      /// 已经建好、轨表还没到。
      Future<
        (VideoFushiTestHooks, _FakeController, _FakeMpv, Completer<void> gate)
      >
      reopenWithGraphicTrack(
        WidgetTester tester, {
        List<RemoteVideoStreamUrls> more = const <RemoteVideoStreamUrls>[],
      }) async {
        final _FakeController controller = useFakeController();
        final (VideoFushiTestHooks hooks, _) = await openRemote(
          tester,
          streams: <RemoteVideoStreamUrls>[
            stream('old'),
            stream('new'),
            ...more,
          ],
        );
        await untilReady(tester, hooks, controller);
        unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(3));
        await driveUntil(
          tester,
          () =>
              prefs.remoteSubtitleSource('ep-a', episodeIndex: 0) ==
              'embedded:3',
        );
        controller.graphicSelections.clear();
        final _FakeMpv mpv = controller.nextMpv = _FakeMpv();
        final Completer<void> gate = controller.nextLoadGate =
            Completer<void>();
        unawaited(hooks.debugLoadRemoteEpisode(0));
        await driveUntil(tester, () => controller.loaded.length == 2);
        return (hooks, controller, mpv, gate);
      }

      const Tracks graphicTracks = Tracks(
        subtitle: <SubtitleTrack>[
          SubtitleTrack('auto', null, null),
          SubtitleTrack('no', null, null),
          SubtitleTrack('1', 'a', 'jpn', codec: 'hdmv_pgs_subtitle'),
          SubtitleTrack('2', 'b', 'eng', codec: 'hdmv_pgs_subtitle'),
        ],
      );

      testWidgets('起播恢复：没人插手时照记住的选', (WidgetTester tester) async {
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
          _FakeMpv mpv,
          Completer<void> gate,
        ) = await reopenWithGraphicTrack(
          tester,
        );
        gate.complete();
        mpv.setTracks(graphicTracks);
        await driveUntil(
          tester,
          () =>
              hooks.debugCurrentSubtitleSource == 'embedded:3' &&
              mpv.selectedSubtitleIds.isNotEmpty &&
              controller.graphicSelections.isNotEmpty,
        );
        expect(controller.graphicSelections, <int>[0]);
        expect(mpv.selectedSubtitleIds.last, '1');

        await tester.pumpWidget(const SizedBox.shrink());
      });

      for (final bool tracksFirst in <bool>[true, false]) {
        final String order = tracksFirst ? '轨表在载入返回前到' : '轨表在载入返回后到';

        testWidgets('换集载入中改选（$order）：以用户为准，记住的是用户选的', (
          WidgetTester tester,
        ) async {
          final (
            VideoFushiTestHooks hooks,
            _FakeController controller,
            _FakeMpv mpv,
            Completer<void> gate,
          ) = await reopenWithGraphicTrack(
            tester,
          );
          unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(4));
          await tester.pump(const Duration(milliseconds: 20));
          if (tracksFirst) mpv.setTracks(graphicTracks);
          gate.complete();
          await driveUntil(
            tester,
            () => !hooks.debugEpisodeState.streamSwapping,
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (!tracksFirst) mpv.setTracks(graphicTracks);
          await driveUntil(
            tester,
            () => hooks.debugOsdMessages.any(
              (String message) =>
                  message == t.video_subtitle_import_unsupported ||
                  message ==
                      t.video_subtitle_graphic_shown(
                        label: 'Embedded 4: hdmv_pgs_subtitle',
                      ),
            ),
          );
          await tester.pump(const Duration(seconds: 1));
          expect(hooks.debugCurrentSubtitleSource, 'embedded:4');
          expect(
            prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
            'embedded:4',
          );
          expect(mpv.selectedSubtitleIds.last, '2');
          expect(mpv.selectedSubtitleIds, isNot(contains('1')));
          expect(controller.graphicSelections, isNot(contains(0)));
          expect(
            hooks.debugOsdMessages,
            isNot(contains(t.video_subtitle_import_unsupported)),
          );

          await tester.pumpWidget(const SizedBox.shrink());
        });

        testWidgets('换集载入中关字幕（$order）：仍是关的，记住的是关', (WidgetTester tester) async {
          final (
            VideoFushiTestHooks hooks,
            _FakeController controller,
            _FakeMpv mpv,
            Completer<void> gate,
          ) = await reopenWithGraphicTrack(
            tester,
          );
          unawaited(hooks.debugSelectSubtitleOff());
          await tester.pump(const Duration(milliseconds: 20));
          if (tracksFirst) mpv.setTracks(graphicTracks);
          gate.complete();
          await driveUntil(
            tester,
            () => !hooks.debugEpisodeState.streamSwapping,
          );
          if (!tracksFirst) mpv.setTracks(graphicTracks);
          await tester.pump(const Duration(seconds: 1));
          expect(hooks.debugCurrentSubtitleSource, isNull);
          expect(
            prefs.remoteSubtitleSource('ep-a', episodeIndex: 0),
            const SubtitleTrackOff().persisted,
          );
          expect(controller.graphicSelections, isEmpty);
          expect(mpv.selectedSubtitleIds, isNot(contains('1')));

          await tester.pumpWidget(const SizedBox.shrink());
        });
      }

      for (final bool secondary in <bool>[false, true]) {
        final String layer = secondary ? '副字幕' : '主字幕';

        /// 记住 host 外挂 ja.srt → 重新起播这一集，停在播放器打开新流的途中。
        Future<
          (
            VideoFushiTestHooks,
            _FakeController,
            _SidecarClient,
            VideoPlayerRemoteControl,
            Completer<void> gate,
          )
        >
        reopenWithSidecar(WidgetTester tester) async {
          final _FakeController controller = useFakeController();
          final _SidecarClient client = _SidecarClient();
          final (VideoFushiTestHooks hooks, _) = await openRemote(
            tester,
            source: client,
            streams: <RemoteVideoStreamUrls>[stream('old'), stream('new')],
          );
          await untilReady(tester, hooks, controller);
          // 载入途中页面不登记遥控，先拿在手里：与面板的选字幕行同一个入口。
          final VideoPlayerRemoteControl remote =
              videoPlaybackRemotes.current.value! as VideoPlayerRemoteControl;
          await pickSidecar(tester, client, 'ja.srt', secondary: secondary);
          client.downloads.remove('ja.srt')!.complete();
          await driveUntil(
            tester,
            () => sourceOf(hooks, secondary: secondary) == 'hostsidecar:ja.srt',
          );
          await tester.pump(const Duration(milliseconds: 200));
          final Completer<void> gate = controller.nextLoadGate =
              Completer<void>();
          unawaited(hooks.debugLoadRemoteEpisode(0));
          await driveUntil(
            tester,
            () =>
                controller.loaded.length == 2 ||
                client.downloads.containsKey('ja.srt'),
          );
          // 主字幕的恢复在打开新流之前就下好；副字幕的在打开之后才开始。
          client.downloads.remove('ja.srt')?.complete();
          await driveUntil(tester, () => controller.loaded.length == 2);
          return (hooks, controller, client, remote, gate);
        }

        for (final bool downloadedFirst in <bool>[true, false]) {
          testWidgets('$layer：换集载入中改选 host 外挂字幕（'
              '${downloadedFirst ? '载入返回前' : '载入返回后'}下完），以用户为准', (
            WidgetTester tester,
          ) async {
            final (
              VideoFushiTestHooks hooks,
              _FakeController controller,
              _SidecarClient client,
              VideoPlayerRemoteControl remote,
              Completer<void> gate,
            ) = await reopenWithSidecar(
              tester,
            );
            await pickSidecar(
              tester,
              client,
              'en.srt',
              secondary: secondary,
              remote: remote,
            );
            if (!downloadedFirst) {
              gate.complete();
              await driveUntil(
                tester,
                () => !hooks.debugEpisodeState.streamSwapping,
              );
            }
            client.downloads['en.srt']!.complete();
            await driveUntil(
              tester,
              () =>
                  sourceOf(hooks, secondary: secondary) == 'hostsidecar:en.srt',
            );
            if (downloadedFirst) {
              gate.complete();
              await driveUntil(
                tester,
                () => !hooks.debugEpisodeState.streamSwapping,
              );
            }
            // 没让位的恢复会在这时再下一次记住的那条。
            await tester.pump(const Duration(seconds: 1));
            client.downloads['ja.srt']?.complete();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)),
            );
            await tester.pump(const Duration(seconds: 1));
            expect(sourceOf(hooks, secondary: secondary), 'hostsidecar:en.srt');
            expect(textsOf(controller, secondary: secondary), <String>[
              'en.srt',
            ]);
            expect(
              await savedSource(tester, secondary: secondary),
              'hostsidecar:en.srt',
            );

            await tester.pumpWidget(const SizedBox.shrink());
          });
        }

        testWidgets('$layer：换集载入中关掉，仍是关的', (WidgetTester tester) async {
          final (
            VideoFushiTestHooks hooks,
            _FakeController controller,
            _SidecarClient client,
            VideoPlayerRemoteControl remote,
            Completer<void> gate,
          ) = await reopenWithSidecar(
            tester,
          );
          await tester.runAsync(() => remote.subtitleOff(secondary: secondary));
          gate.complete();
          await driveUntil(
            tester,
            () => !hooks.debugEpisodeState.streamSwapping,
          );
          await tester.pump(const Duration(seconds: 1));
          client.downloads['ja.srt']?.complete();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(seconds: 1));
          expect(sourceOf(hooks, secondary: secondary), isNull);
          expect(textsOf(controller, secondary: secondary), isEmpty);
          expect(
            await savedSource(tester, secondary: secondary),
            secondary ? isNull : const SubtitleTrackOff().persisted,
          );

          await tester.pumpWidget(const SizedBox.shrink());
        });
      }

      testWidgets('换流还没结果就换集 / 退页：等它的选轨以「没打开」收尾', (WidgetTester tester) async {
        final (
          VideoFushiTestHooks hooks,
          _,
          _,
          _,
        ) = await reopenWithGraphicTrack(
          tester,
          more: <RemoteVideoStreamUrls>[stream('next')],
        );
        final List<bool> results = <bool>[];
        unawaited(hooks.debugEpisodeState.streamSwapped!.then(results.add));
        unawaited(hooks.debugLoadRemoteEpisode(1));
        await tester.pump();
        expect(results, <bool>[false]);

        unawaited(hooks.debugEpisodeState.streamSwapped!.then(results.add));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(results, <bool>[false, false]);
      });

      testWidgets('恢复取流失败：不再算「正在换流」，之后没选上的轨不会被当成选上了', (
        WidgetTester tester,
      ) async {
        final _SidecarClient client = _SidecarClient();
        final (
          VideoFushiTestHooks hooks,
          _FakeController controller,
          Completer<RemoteVideoStreamUrls> pending,
        ) = await pickThenInterrupt(
          tester,
          client,
          (_) async {},
        );
        expect(hooks.debugEpisodeState.streamSwapping, isTrue);
        pending.completeError(const SocketException('offline'));
        await driveUntil(tester, () => hooks.debugLoadFailed);
        expect(hooks.debugEpisodeState.streamSwapping, isFalse);

        controller.nextGraphicGate = Completer<bool>()..complete(false);
        unawaited(hooks.debugSelectRemoteEmbeddedSubtitle(4));
        await driveUntil(
          tester,
          () => hooks.debugOsdMessages.contains(
            t.video_subtitle_import_unsupported,
          ),
        );
        expect(hooks.debugCurrentSubtitleSource, isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      });
    });
  }

  if (part == StreamReroutePart.line) {
    group('本机视频的字幕选择', () {
      /// 开播一个记着 [subtitle] 的本机视频。
      Future<(VideoFushiTestHooks, _FakeController)> openLocal(
        WidgetTester tester, {
        String? subtitle,
      }) async {
        final _FakeController controller = useFakeController();
        final File video = File('${storeDir.path}/local.mkv')
          ..writeAsBytesSync(<int>[0, 1, 2, 3]);
        await tester.runAsync(
          () => db.upsertVideoBook(
            VideoBooksCompanion(
              bookUid: const Value<String>('local'),
              title: const Value<String>('local'),
              videoPath: Value<StoredPath?>(rootRegistry.toStored(video.path)),
              subtitleSource: Value<StoredSubtitleSource?>(
                storedSubtitleSourceOrNull(subtitle),
              ),
            ),
          ),
        );
        await tester.pumpWidget(
          wrap(VideoFushiPage(bookUid: 'local', repo: VideoBookRepository(db))),
        );
        final VideoFushiTestHooks hooks =
            tester.state(find.byType(VideoFushiPage)) as VideoFushiTestHooks;
        await untilReady(tester, hooks, controller);
        return (hooks, controller);
      }

      Future<String?> saved(WidgetTester tester) async =>
          localSubtitleSourceText(
            (await tester.runAsync<VideoBookRow?>(
              () => db.getVideoBookByBookUid('local'),
            ))?.subtitleSource,
          );

      testWidgets('导入还在复制时关了字幕：仍是关的，文件只进列表', (WidgetTester tester) async {
        final File picked = File('${storeDir.path}/picked/mine.srt')
          ..createSync(recursive: true)
          ..writeAsStringSync(_srt('导入的'));
        final (VideoFushiTestHooks hooks, _FakeController controller) =
            await openLocal(tester);
        // 复制要先问数据目录：第一次问停住。
        final Completer<void> copyGate = Completer<void>();
        bool copying = false;
        addTearDown(() => AppPaths.debugDataRootReader = null);
        AppPaths.debugDataRootReader = () async {
          if (!copying) {
            copying = true;
            await copyGate.future;
          }
          return storeDir.path;
        };
        bool imported = false;
        unawaited(
          hooks.debugImportSubtitle(picked.path).then((_) => imported = true),
        );
        await driveUntil(tester, () => copying);
        bool off = false;
        unawaited(hooks.debugSelectSubtitleOff().then((_) => off = true));
        await driveUntil(tester, () => off);
        copyGate.complete();
        // 屏障：导入整段跑完（顶掉「关」的话早已顶掉）。
        await driveUntil(tester, () => imported);
        expect(
          hooks.debugCurrentSubtitleSource,
          const SubtitleTrackOff().persisted,
        );
        expect(controller.cues, isEmpty);
        expect(await saved(tester), const SubtitleTrackOff().persisted);
        expect(hooks.debugEpisodeState.importedSubtitleSources, hasLength(1));

        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('关字幕后播放器还没切完就退页：记住的是关', (WidgetTester tester) async {
        final File chosen = File(
          '${storeDir.path}${Platform.pathSeparator}mine.srt',
        )..writeAsStringSync(_srt('选过的'));
        final (VideoFushiTestHooks hooks, _FakeController controller) =
            await openLocal(tester, subtitle: chosen.path);
        expect(controller.cues, isNotEmpty);
        expect(await saved(tester), chosen.path);
        final Completer<void> native = controller.nextSubtitleTrackGate =
            Completer<void>();
        final Future<void> turningOff = hooks.debugSelectSubtitleOff();
        await tester.pumpWidget(const SizedBox.shrink());
        native.complete();
        await tester.runAsync(() => turningOff);
        expect(await saved(tester), const SubtitleTrackOff().persisted);
      });
    });

    testWidgets('续播后没往前播就又在同一处断：停在失败态，不再续播、不弹下一集（BUG-6240）', (
      WidgetTester tester,
    ) async {
      final (VideoFushiTestHooks hooks, _FailoverRemoteClient client) =
          await openRemote(tester);

      hooks.debugHandlePlaybackEnded(
        positionMs: interruptedAtMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);
      client.completeFailover(false);
      await driveUntil(tester, () => client.streamRequests('ep-a') == 2);

      // 续播起点之后只播了 2 秒又断：这个位置续不上。
      const int againAtMs = interruptedAtMs + 2000;
      hooks.debugHandlePlaybackEnded(
        positionMs: againAtMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);
      client.completeFailover(false);
      // 停止上报不等（unawaited）、失败态同步落：终态是两者都到了。
      await driveUntil(
        tester,
        () =>
            hooks.debugLoadFailed &&
            client.events.contains('stop:ep-a@$againAtMs'),
      );
      expect(client.events.last, 'stop:ep-a@$againAtMs');
      expect(client.streamRequests('ep-a'), 2);
      expect(hooks.debugLoadFailureReason, t.video_stream_interrupted_failed);
      expect(hooks.debugAutoAdvanceCountdownSeconds, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('续播后往前播了一段又断：再续播一次', (WidgetTester tester) async {
      final (VideoFushiTestHooks hooks, _FailoverRemoteClient client) =
          await openRemote(tester);

      hooks.debugHandlePlaybackEnded(
        positionMs: interruptedAtMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);
      client.completeFailover(false);
      await driveUntil(tester, () => client.streamRequests('ep-a') == 2);

      const int laterMs = interruptedAtMs + 120000;
      hooks.debugHandlePlaybackEnded(
        positionMs: laterMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);
      client.completeFailover(false);
      await driveUntil(tester, () => client.streamRequests('ep-a') == 3);
      expect(client.events.sublist(client.events.length - 3), <String>[
        'release:ep-a',
        'stop:ep-a@$laterMs',
        'stream:ep-a',
      ]);
      expect(hooks.debugLoadFailed, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('EOF 就在片尾：正常播完，不问故障转移器', (WidgetTester tester) async {
      final (VideoFushiTestHooks hooks, _FailoverRemoteClient client) =
          await openRemote(tester);

      hooks.debugHandlePlaybackEnded(
        positionMs: durationMs - 1000,
        durationMs: durationMs,
      );
      await driveUntil(
        tester,
        () => client.events.contains('stop:ep-a@${durationMs - 1000}'),
      );
      expect(client.failoverErrors, isEmpty);
      expect(client.events, <String>[
        'stream:ep-a',
        'stop:ep-a@${durationMs - 1000}',
      ]);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('问故障转移器期间用户换了集：换线路成功也不收尾、不重载旧那一集', (WidgetTester tester) async {
      final (VideoFushiTestHooks hooks, _FailoverRemoteClient client) =
          await openRemote(tester);

      hooks.debugHandlePlaybackEnded(
        positionMs: interruptedAtMs,
        durationMs: durationMs,
      );
      await driveUntil(tester, () => client.failoverPending);

      unawaited(hooks.debugLoadRemoteEpisode(1));
      await driveUntil(tester, () => client.streamRequests('ep-b') == 1);
      expect(client.streamRequests('ep-b'), 1);
      final int eventsBefore = client.events.length;

      client.completeFailover(true);
      // 屏障：等的是「这一问已处理完」（标记落下与取代判定同一个同步段），不是「出了新事件」：
      // 正确实现恰恰不出新事件，等它只会挂到超时。
      await driveUntil(tester, () => !hooks.debugStreamRouteFailoverInFlight);
      expect(client.events.sublist(eventsBefore), isEmpty);
      expect(client.streamRequests('ep-a'), 1);
      expect(client.events, isNot(contains('stop:ep-a@$interruptedAtMs')));

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
