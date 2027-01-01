import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:media_kit/media_kit.dart' show AudioTrack;
import 'package:path/path.dart' as p;
import 'package:fushi/src/models/theme_notifier.dart';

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

const AudioTrack _trackA = AudioTrack('1', 'A', 'ja');
const AudioTrack _trackB = AudioTrack('2', 'B', 'en');

/// 不打开原生媒体的播放器：切轨结果由测试给。
class _FakeTrackController extends VideoPlayerController {
  _FakeTrackController(this._select);

  final Future<void> Function(AudioTrack track) _select;

  @override
  List<AudioTrack> get audioTracks => const <AudioTrack>[_trackA, _trackB];

  @override
  Future<void> selectAudioTrack(AudioTrack track) => _select(track);
}

/// 当前播放页的遥控面（CLI / 手机遥控走的同一份）。
VideoPlayerRemoteControl _remote() =>
    videoPlaybackRemotes.current.value! as VideoPlayerRemoteControl;

/// 发起 [action]，真实时间与假时钟一起推进到它结束。页面里的 future 归测试的假时钟区，
/// 只在 `runAsync` 里等会互相等死。
Future<T> _drive<T>(WidgetTester tester, Future<T> Function() action) async {
  bool done = false;
  late final T result;
  (Object, StackTrace)? failure;
  await tester.runAsync(() async {
    unawaited(
      action().then<void>(
        (T value) {
          result = value;
          done = true;
        },
        onError: (Object error, StackTrace stack) {
          failure = (error, stack);
          done = true;
        },
      ),
    );
  });
  await pumpRealUntil(tester, () => done, what: '操作结束');
  final (Object, StackTrace)? failed = failure;
  if (failed != null) Error.throwWithStackTrace(failed.$1, failed.$2);
  return result;
}

void main() {
  group('播放选择', () {
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();

    late FushiDatabase db;
    late PreferencesRepository prefs;
    late Directory storeDir;
    late PlatformServices platformServices;
    late FakeAnkiRepository ankiRepository;
    late AppModel appModel;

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
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      storeDir = Directory.systemTemp.createTempSync('fushi_video_choice');
      platformServices = testPlatformServices();
      ankiRepository = FakeAnkiRepository();
      appModel = _TestAppModel(platformServices, db)
        ..wireLocalAudioForTesting(
          prefsRepo: prefs,
          databaseDirectory: storeDir,
        );
    });

    tearDown(() async {
      await db.close();
      // 失败态的页面可能还握着假视频文件的句柄（Windows 上删不掉）：临时目录清理
      // 失败不影响断言，留给系统临时目录回收。
      try {
        if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
      } on FileSystemException {
        // 见上。
      }
    });

    Widget wrap(Widget page) => ProviderScope(
      overrides: <Override>[
        platformServicesProvider.overrideWithValue(platformServices),
        ankiRepositoryProvider.overrideWithValue(ankiRepository),
        appProvider.overrideWith((ref) => appModel),
      ],
      child: TranslationProvider(child: MaterialApp(home: page)),
    );

    const String uid = 'ep1';

    /// 开一部本机单视频（文件是假的，停在载入失败；偏好已经读完），挂上 [controller]。
    Future<VideoFushiTestHooks> open(
      WidgetTester tester,
      VideoPlayerController controller, {
      required Future<void> Function(VideoPlaybackSettingsStore store) seed,
    }) async {
      await tester.runAsync(() async {
        final String path = p.join(storeDir.path, '$uid.mkv');
        File(path).writeAsBytesSync(<int>[0, 1, 2, 3]);
        await db.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: const Value<String>(uid),
            title: const Value<String>(uid),
            videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
          ),
        );
        await seed(VideoPlaybackSettingsStore(db));
      });
      await tester.pumpWidget(
        wrap(VideoFushiPage(bookUid: uid, repo: VideoBookRepository(db))),
      );
      final VideoFushiTestHooks hooks =
          tester.state(find.byType(VideoFushiPage)) as VideoFushiTestHooks;
      await pumpRealUntil(
        tester,
        () => hooks.debugLoadFailed,
        what: '载入越过读偏好阶段',
        realStep: const Duration(milliseconds: 50),
        pumpStep: const Duration(milliseconds: 20),
      );
      hooks.debugAttachController(controller);
      await tester.pump();
      return hooks;
    }

    Future<VideoPlaybackSettingsRow?> closeAndRead(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      // 退页时的落库没有句柄可等：排在它后面的一次读写就是屏障。
      await pumpRealUntil(
        tester,
        () => videoPlaybackRemotes.current.value == null,
        what: '播放页退场',
      );
      return _drive(tester, () => db.getVideoPlaybackSettings(uid));
    }

    testWidgets('BUG-7050：音量上限调低只压实际音量，不改存盘的音量', (WidgetTester tester) async {
      final VideoPlayerController controller = VideoPlayerController();
      final VideoMpvConfig loud = VideoMpvConfig.defaults.copyWith(
        volumeMax: 200,
      );
      await tester.runAsync(
        () => prefs.setVideoMpvConfig(VideoMpvConfig.encode(loud)),
      );
      final VideoFushiTestHooks hooks = await open(
        tester,
        controller,
        seed: (VideoPlaybackSettingsStore store) =>
            store.setVolume(videoUid: uid, value: 180),
      );
      await _drive(tester, () async {
        await controller.applyMpvConfig(loud);
        await controller.setVolume(180);
        await hooks.debugQuickSettingsHost().onMpvConfigChanged(
          VideoMpvConfig.defaults,
        );
      });
      expect(controller.maxVolume, 100);
      expect(controller.requestedVolume, 100);
      expect((await closeAndRead(tester))?.volume, 180);
    });

    Future<VideoFushiTestHooks> openOnTrackA(
      WidgetTester tester,
      Future<void> Function(AudioTrack track) select,
    ) => open(
      tester,
      _FakeTrackController(select),
      seed: (VideoPlaybackSettingsStore store) =>
          store.stampAudioTrack(uid, _trackA.id, atMs: 7),
    );

    testWidgets('BUG-7051：切音轨失败不落库，选中态退回还在放的那条', (WidgetTester tester) async {
      final VideoFushiTestHooks hooks = await openOnTrackA(
        tester,
        (AudioTrack _) async => throw StateError('native refused'),
      );
      final VideoPlayerRemoteControl remote = _remote();
      Object? failure;
      await _drive(tester, () async {
        try {
          await remote.selectAudioTrack(_trackB.id);
        } on VideoRemoteFailure catch (error) {
          failure = error;
        }
      });
      await tester.pump();
      expect(failure, isNotNull, reason: '遥控方要知道没切上');
      expect(
        remote
            .audioTracks()
            .singleWhere((VideoRemoteAudioTrack track) => track.selected)
            .id,
        _trackA.id,
      );
      expect(
        hooks.debugOsdMessages,
        contains(t.video_audio_track_switch_failed(label: 'B')),
      );
      final VideoPlaybackSettingsRow? row = await closeAndRead(tester);
      expect(row?.audioTrackId, _trackA.id);
      expect(row?.audioTrackAt, 7, reason: '没生效的选择不该盖新的同步戳');
    });

    testWidgets('BUG-7051：切上了才落库', (WidgetTester tester) async {
      await openOnTrackA(tester, (AudioTrack _) async {});
      await _drive(tester, () => _remote().selectAudioTrack(_trackB.id));
      expect((await closeAndRead(tester))?.audioTrackId, _trackB.id);
    });

    testWidgets('BUG-7051：还没切完就退出页面，选择照样记住', (WidgetTester tester) async {
      await openOnTrackA(tester, (AudioTrack _) => Completer<void>().future);
      unawaited(_remote().selectAudioTrack(_trackB.id));
      await tester.pump();
      expect((await closeAndRead(tester))?.audioTrackId, _trackB.id);
    });
  });
}
