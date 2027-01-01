import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/video/dandanplay_client.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/media/video/video_custom_action_bindings.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_danmaku_source.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart';
import 'package:fushi/src/media/video/video_immersive_control_layout.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_quick_settings_host.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_mining_target.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/profile/combo/settings_tree.dart'
    show ComboScope, SettingKey;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/fake_anki_repository.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/video_quick_settings_harness.dart';

VideoDanmakuItem _item(String text) => VideoDanmakuItem(
  startMs: 200,
  text: text,
  mode: VideoDanmakuMode.scroll,
  colorArgb: 0xffffffff,
);

String _subtitle(double size) => VideoSubtitleStyle.encode(
  VideoSubtitleStyle.defaults.copyWith(fontSize: size),
);

const String _book = 'video/profile-switch';

/// 同一个已挂载的播放页，加上可以在它下面切换的两套配置。
class _Fixture {
  _Fixture._(
    this._harness,
    this._anki,
    this.repo,
    this.vm,
    this.original,
    this.other,
  );

  static Future<_Fixture> create() async {
    final WorkProfileScope scope = WorkProfileScope.instance;
    scope.debugReset();
    addTearDown(scope.debugReset);
    final VideoSheetHarness h = await VideoSheetHarness.create();
    addTearDown(h.dispose);
    final ThemeNotifier theme = ThemeNotifier(h.db, () => const TextTheme())
      ..onPreferencesLoaded();
    h.appModel.wireThemeForTesting(theme);
    addTearDown(theme.dispose);
    final FakeAnkiRepository anki = FakeAnkiRepository();
    final ProfileRepository repo = ProfileRepository(h.db, anki);
    final PreferencesRepository prefs = h.appModel.prefsRepo;
    final ProfileViewModel vm = ProfileViewModel(
      repo,
      () => prefs.refreshFromDb(PrefsSnapshotCause.profileSwitch),
      ProfileDraftCoordinator(),
      onWorkScopeSettled: () => prefs.core.settled,
    );
    await vm.loaded;
    final int original = await repo.getActiveProfileId();
    final int other = await repo.createProfile('other');
    return _Fixture._(h, anki, repo, vm, original, other);
  }

  final VideoSheetHarness _harness;
  final FakeAnkiRepository _anki;
  final ProfileRepository repo;
  final ProfileViewModel vm;
  final int original;
  final int other;
  final ValueNotifier<bool> visible = ValueNotifier<bool>(true);
  final Finder video = find.byType(VideoFushiPage);
  late final WidgetRef _ref;
  late final VideoFushiTestHooks page;
  late final VideoQuickSettingsHost host = page.debugQuickSettingsHost();

  PreferencesRepository get prefs => _harness.appModel.prefsRepo;

  /// 写进另一套配置，当前生效值不动。
  Future<void> writeOther(Map<String, Object> values) =>
      repo.combos.writeSettings(other, <SettingKey, String?>{
        for (final MapEntry<String, Object> e in values.entries)
          SettingKey(ProfileKeys.categoryPref, e.key): PrefCodec.encode(
            e.value,
          ),
      }, scope: ComboScope.mediaType);

  /// 与视频页 smoke 测试一样不打开原生媒体。保留同一个页面、同一批弹幕和同一份
  /// 面板 getter，实际切换内存库里的配置，确保中途没有靠重新初始化读到新值。
  Future<void> open(WidgetTester tester) async {
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(
            _harness.appModel.platformServices,
          ),
          ankiRepositoryProvider.overrideWithValue(_anki),
          appProvider.overrideWith((ref) => _harness.appModel),
          profileViewModelProvider.overrideWith((ref) => vm),
        ],
        child: MaterialApp(
          home: ValueListenableBuilder<bool>(
            valueListenable: visible,
            child: VideoFushiPage(
              bookUid: _book,
              repo: VideoBookRepository(_harness.db),
            ),
            builder: (BuildContext context, bool shown, Widget? child) =>
                shown ? child! : const SizedBox(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    _ref = tester.element(video) as WidgetRef;
    page = tester.state(video) as VideoFushiTestHooks;
  }

  /// 经查词弹窗的入口切换配置，页面必须还是同一个。
  Future<void> select(WidgetTester tester, int id) async {
    await applyDictionaryPopupMiningTarget(
      _ref,
      DictionaryPopupProfileTarget(id),
    );
    await tester.pumpAndSettle();
    expect(tester.state(video), same(page));
  }
}

/// 带同名弹幕文件的临时视频目录。每次弹幕加载恰好列一次这个目录，所以 [scans] 就是
/// 加载次数；[gate] 在位时加载停在列目录这一步。
final class _DanmakuDirectory extends IOOverrides {
  _DanmakuDirectory._(this._root);

  static _DanmakuDirectory create(String text) {
    final Directory root = Directory.systemTemp.createTempSync(
      'fushi_video_profile_danmaku_',
    );
    File(p.join(root.path, 'ep.mkv')).writeAsBytesSync(<int>[0]);
    File(p.join(root.path, 'ep.xml')).writeAsStringSync(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<i><d p="0.2,1,25,16777215,0,0,0,0">$text</d></i>',
    );
    final _DanmakuDirectory io = _DanmakuDirectory._(root.path);
    final IOOverrides? previous = IOOverrides.current;
    IOOverrides.global = io;
    addTearDown(() {
      IOOverrides.global = previous;
      root.deleteSync(recursive: true);
    });
    return io;
  }

  final String _root;
  int scans = 0;
  Completer<void>? gate;

  String get videoPath => p.join(_root, 'ep.mkv');

  @override
  Directory createDirectory(String path) {
    final Directory real = super.createDirectory(path);
    return p.equals(path, _root) ? _ScannedDirectory(real, this) : real;
  }
}

class _ScannedDirectory extends Fake implements Directory {
  _ScannedDirectory(this._real, this._io);

  final Directory _real;
  final _DanmakuDirectory _io;

  @override
  String get path => _real.path;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    _io.scans++;
    await _io.gate?.future;
    yield* _real.list(recursive: recursive, followLinks: followLinks);
  }
}

void main() {
  testWidgets('BUG-6399：不重开播放页，弹窗切配置和作品层进出都跟随生效值', (WidgetTester tester) async {
    final _Fixture f = await _Fixture.create();
    final PreferencesRepository prefs = f.prefs;
    final ProfileRepository repo = f.repo;
    final ProfileViewModel vm = f.vm;
    final int original = f.original;
    final int other = f.other;
    await prefs.setVideoSubtitleStyle(_subtitle(33));
    await prefs.setVideoDanmakuStyle(const VideoDanmakuStyle(fontScale: 0.8));
    await prefs.setVideoDanmakuBlockRulesText('first');
    await prefs.setVideoHdrOutputMode(VideoHdrOutputMode.off);
    await f.writeOther(<String, Object>{
      'video_subtitle_style': _subtitle(52),
      'video_respect_ass_style': false,
      'video_danmaku_style': VideoDanmakuStyle.encode(
        const VideoDanmakuStyle(fontScale: 1.7),
      ),
      'video_danmaku_block_rules': r'/^second$/',
      'video_fit_mode': VideoFitMode.fill.storageValue,
    });
    await f.open(tester);
    final Finder video = f.video;
    final VideoFushiTestHooks page = f.page;
    final VideoQuickSettingsHost host = f.host;
    page.debugSetDanmakuItems(<VideoDanmakuItem>[
      _item('first'),
      _item('second'),
    ]);
    await host.onVideoFitModeChanged(VideoFitMode.cover);
    Future<void> select(int id) => f.select(tester, id);

    void verify({required bool switched, bool bound = false}) {
      expect(host.subtitleStyle().fontSize, switched || bound ? 52 : 33);
      expect(prefs.videoRespectAssStyle, !(switched || bound));
      expect(host.danmakuStyle().fontScale, switched ? 1.7 : 0.8);
      expect(
        page.debugVisibleDanmakuItems.single.text,
        switched ? 'first' : 'second',
      );
      expect(
        page.debugVideoFitMode,
        switched ? VideoFitMode.fill : VideoFitMode.cover,
      );
      expect(prefs.videoHdrOutputMode, VideoHdrOutputMode.off);
    }

    verify(switched: false);
    await select(other);
    verify(switched: true);
    await select(original);
    verify(switched: false);

    await repo.setBookProfile(_book, other);
    await vm.enterWorkSession(
      owner: page,
      bookUid: _book,
      mediaType: ProfileMediaKind.video,
    );
    await tester.pumpAndSettle();
    verify(switched: false, bound: true);
    vm.leaveWorkSession(page);
    await tester.pumpAndSettle();
    verify(switched: false);

    // 本页滑条的临时预览不能因另一条偏好变动而被持久化值覆盖。
    host.onDanmakuStylePreview!(const VideoDanmakuStyle(fontScale: 1.4));
    host.onSubtitleStylePreview(
      VideoSubtitleStyle.defaults.copyWith(fontSize: 40),
    );
    await host.onDanmakuBlockRulesChanged!('');
    expect(page.debugVisibleDanmakuItems, hasLength(2));
    expect(host.danmakuStyle().fontScale, 1.4);
    expect(host.subtitleStyle().fontSize, 40);
    await host.onDanmakuStyleCommit!(const VideoDanmakuStyle(fontScale: 0.8));
    expect(host.danmakuStyle().fontScale, 0.8);

    // 弹幕开关也跟配置走：从「关」切到「开」要把当前视频的弹幕真正加载出来，切回去清空；
    // 面板上手动开关走同一条响应。
    final Directory media = Directory.systemTemp.createTempSync(
      'fushi_danmaku_switch_',
    );
    addTearDown(() => media.deleteSync(recursive: true));
    File(
      '${media.path}/movie.xml',
    ).writeAsStringSync('<i><d p="0.2,1,25,16777215,0,0,0,0">sidecar</d></i>');
    page.debugSetCurrentVideoPath('${media.path}/movie.mkv');
    await prefs.setVideoDanmakuOnlineEnabled(false);
    await repo.combos.writeSettings(other, <SettingKey, String?>{
      for (final MapEntry<String, Object> e in <String, Object>{
        'video_danmaku_enabled': true,
        'video_danmaku_online_enabled': false,
      }.entries)
        SettingKey(ProfileKeys.categoryPref, e.key): PrefCodec.encode(e.value),
    }, scope: ComboScope.mediaType);
    Future<void> waitForSidecar() async {
      await pumpRealUntil(
        tester,
        () => page.debugVisibleDanmakuItems.isNotEmpty,
        what: 'sidecar danmaku loaded',
      );
      expect(page.debugVisibleDanmakuItems.single.text, 'sidecar');
    }

    expect(prefs.videoDanmakuEnabled, isFalse);
    await select(other);
    expect(prefs.videoDanmakuEnabled, isTrue);
    await waitForSidecar();
    await select(original);
    expect(prefs.videoDanmakuEnabled, isFalse);
    expect(page.debugVisibleDanmakuItems, isEmpty);
    await host.onDanmakuEnabledChanged!(true);
    await waitForSidecar();
    await host.onDanmakuEnabledChanged!(false);
    expect(page.debugVisibleDanmakuItems, isEmpty);

    // 只关闭视频页，保留宿主及其偏好仓库，再发一次偏好变化。
    f.visible.value = false;
    await tester.pumpAndSettle();
    expect(video, findsNothing);
    await prefs.setVideoSubtitleStyle(_subtitle(30));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('BUG-6399：弹幕总开关和在线开关跟着配置加载或清空，每次变化只加载一次', (
    WidgetTester tester,
  ) async {
    final _Fixture f = await _Fixture.create();
    await f.prefs.setVideoDanmakuOnlineEnabled(false);
    await f.writeOther(<String, Object>{
      'video_danmaku_enabled': true,
      'video_danmaku_online_enabled': true,
    });
    await f.open(tester);
    final _DanmakuDirectory io = _DanmakuDirectory.create('sidecar');
    f.page.debugSetCurrentVideoPath(io.videoPath);
    Future<void> expectLoaded(int scans) async {
      await tester.pump();
      expect(io.scans, scans);
      await pumpRealUntil(
        tester,
        () => f.page.debugVisibleDanmakuItems.isNotEmpty,
        what: '同目录弹幕载入',
      );
      expect(f.page.debugVisibleDanmakuItems.single.text, 'sidecar');
      expect(io.scans, scans);
    }

    expect(f.page.debugVisibleDanmakuItems, isEmpty);
    // 两个开关同一批变化。
    await f.select(tester, f.other);
    expect(f.prefs.videoDanmakuEnabled, isTrue);
    await expectLoaded(1);
    await f.select(tester, f.original);
    expect(f.page.debugVisibleDanmakuItems, isEmpty);
    expect(io.scans, 1);

    // 总开关关着时，在线开关变化不加载。
    await f.host.onDanmakuOnlineEnabledChanged!(true);
    await tester.pump();
    expect(io.scans, 1);

    // 本页手动开关只写偏好，由同一处响应。
    await f.host.onDanmakuEnabledChanged!(true);
    await expectLoaded(2);
    await f.host.onDanmakuOnlineEnabledChanged!(false);
    await expectLoaded(3);
    await f.host.onDanmakuEnabledChanged!(false);
    expect(f.page.debugVisibleDanmakuItems, isEmpty);
    expect(io.scans, 3);
  });

  testWidgets('BUG-6399：手动绑定某集顺带打开弹幕时，自动加载不能盖掉它', (WidgetTester tester) async {
    final _Fixture f = await _Fixture.create();
    await f.prefs.setVideoDanmakuOnlineEnabled(false);
    await f.open(tester);
    final _DanmakuDirectory io = _DanmakuDirectory.create('sidecar');
    f.page.debugSetCurrentVideoPath(io.videoPath);

    final HttpOverrides? http = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = http);
    final HttpServer server = (await tester.runAsync(
      () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    ))!;
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(<String, Object>{
          'count': 1,
          'comments': <Object>[
            <String, Object>{'p': '0.20,1,16777215,0', 'm': 'manual'},
          ],
        }),
      );
      await request.response.close();
    });
    final DandanplayConfig config = DandanplayConfig.current;
    addTearDown(() => DandanplayConfig.current = config);
    DandanplayConfig.current = DandanplayConfig(
      baseUrl: 'http://127.0.0.1:${server.port}',
    );

    // 让开关带起的自动加载停在途中，等绑定完成后再放行。
    io.gate = Completer<void>();
    bool bound = false;
    unawaited(
      f.page
          .debugBindDanmakuEpisode(
            const DandanplaySearchEpisode(episodeId: 42, episodeTitle: '01'),
          )
          .then((_) => bound = true),
    );
    // 屏障：绑定的 Future 完成前，写开关、作废自动加载、换上这一集弹幕都已同步做完。
    await pumpRealUntil(tester, () => bound, what: '手动绑定完成');
    expect(f.prefs.videoDanmakuEnabled, isTrue);
    expect(f.page.debugVisibleDanmakuItems.single.text, 'manual');
    expect(io.scans, 1);

    io.gate!.complete();
    bool reread = false;
    unawaited(
      findDanmakuSidecar(io.videoPath)
          .then((String? path) => loadDanmakuSidecarFile(File(path!)))
          .then((_) => reread = true),
    );
    // 屏障：同样的读取步骤在放行之后才重走一遍，它走完时先放行的那次也已走完。
    await pumpRealUntil(tester, () => reread, what: '在途的自动加载走完');
    expect(f.page.debugVisibleDanmakuItems.single.text, 'manual');
  });

  testWidgets('BUG-6924：切配置时 mpv 配置下发给正在播的播放器', (WidgetTester tester) async {
    // 着色器目录从数据根派生。
    final Directory data = Directory.systemTemp.createTempSync('mpv_profile_');
    AppPaths.debugDataRootReader = () async => data.path;
    addTearDown(() {
      AppPaths.debugDataRootReader = null;
      data.deleteSync(recursive: true);
    });
    final _Fixture f = await _Fixture.create();
    String mpv(int volumeMax) => VideoMpvConfig.encode(
      VideoMpvConfig.defaults.copyWith(volumeMax: volumeMax),
    );
    await f.writeOther(<String, Object>{'video_mpv_config': mpv(200)});
    await f.open(tester);
    final VideoPlayerController controller = VideoPlayerController();
    f.page.debugAttachController(controller);
    await tester.pumpAndSettle();
    final double before = controller.maxVolume;
    expect(before, isNot(200));
    for (int round = 0; round < 2; round++) {
      await f.select(tester, f.other);
      await pumpRealUntil(
        tester,
        () => controller.maxVolume == 200,
        what: '切过去的 mpv 配置下发',
      );
      await f.select(tester, f.original);
      await pumpRealUntil(
        tester,
        () => controller.maxVolume == before,
        what: '切回来的 mpv 配置下发',
      );
    }
    // 设置面板走同一条：等它返回时已经生效。
    bool applied = false;
    unawaited(
      f.host
          .onMpvConfigChanged(VideoMpvConfig.defaults.copyWith(volumeMax: 150))
          .then((_) => applied = true),
    );
    // 屏障：要证的就是「它返回时已经下发」，所以等返回，不等音量上限变。
    await pumpRealUntil(tester, () => applied, what: '设置面板改的配置写完');
    expect(controller.maxVolume, 150);
  });

  testWidgets('BUG-6399：起播时缓存的播放设置都跟着配置来回切换', (WidgetTester tester) async {
    final _Fixture f = await _Fixture.create();
    const VideoAsbplayerConfig asb = VideoAsbplayerConfig.defaults;
    final VideoCustomActionBindings bindings = VideoCustomActionBindings.empty
        .withAction(0, ShortcutAction.videoToggleFullscreen);
    final String immersive = VideoImmersiveControlLayout.fromCore(
      VideoImmersiveControlLayout.derivedFrom(
        videoLegacyChromeLayoutFixture,
      ).core.moveItem(
        VideoImmersiveItem.playPause,
        VideoImmersiveSlot.screenRight,
      ),
    ).encode();
    await f.writeOther(<String, Object>{
      'video_asbplayer_config': VideoAsbplayerConfig.encode(
        asb.copyWith(seekSeconds: 7),
      ),
      'video_control_customization': videoLegacyChromeLayoutFixture.encode(),
      'video_immersive_control_layout': immersive,
      'video_custom_action_bindings': bindings.encode(),
      'video_lock_window_aspect_ratio': true,
    });
    await f.open(tester);
    final VideoControlLayout layout = f.host.controlLayout();
    final String derived = f.host.immersiveControlLayout!().encode();
    expect(layout, isNot(videoLegacyChromeLayoutFixture));
    expect(derived, isNot(immersive));

    void verify({required bool switched}) {
      expect(f.page.debugAsbConfig.seekSeconds, switched ? 7 : asb.seekSeconds);
      expect(
        f.host.controlLayout(),
        switched ? videoLegacyChromeLayoutFixture : layout,
      );
      expect(
        f.host.immersiveControlLayout!().encode(),
        switched ? immersive : derived,
      );
      expect(
        f.host.customActionBindings!(),
        switched ? bindings : VideoCustomActionBindings.empty,
      );
      expect(f.page.debugLockWindowAspectRatio, switched);
    }

    verify(switched: false);
    for (int round = 0; round < 2; round++) {
      await f.select(tester, f.other);
      verify(switched: true);
      await f.select(tester, f.original);
      verify(switched: false);
    }
  });
}
