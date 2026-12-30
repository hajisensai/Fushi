import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart';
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
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/profile/combo/settings_tree.dart'
    show ComboScope, SettingKey;
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_anki_repository.dart';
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

void main() {
  testWidgets('BUG-6399：不重开播放页，弹窗切配置和作品层进出都跟随生效值', (WidgetTester tester) async {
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
    await prefs.setVideoSubtitleStyle(_subtitle(33));
    await prefs.setVideoDanmakuStyle(const VideoDanmakuStyle(fontScale: 0.8));
    await prefs.setVideoDanmakuBlockRulesText('first');
    await prefs.setVideoHdrOutputMode(VideoHdrOutputMode.off);
    await repo.combos.writeSettings(other, <SettingKey, String?>{
      for (final MapEntry<String, Object> e in <String, Object>{
        'video_subtitle_style': _subtitle(52),
        'video_respect_ass_style': false,
        'video_danmaku_style': VideoDanmakuStyle.encode(
          const VideoDanmakuStyle(fontScale: 1.7),
        ),
        'video_danmaku_block_rules': r'/^second$/',
        'video_fit_mode': VideoFitMode.fill.storageValue,
      }.entries)
        SettingKey(ProfileKeys.categoryPref, e.key): PrefCodec.encode(e.value),
    }, scope: ComboScope.mediaType);

    // 与视频页 smoke 测试一样不打开原生媒体。保留同一个页面、同一批弹幕和同一份
    // 面板 getter，实际切换内存库里的配置，确保中途没有靠重新初始化读到新值。
    const String book = 'video/profile-switch';
    final ValueNotifier<bool> open = ValueNotifier<bool>(true);
    addTearDown(open.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(
            h.appModel.platformServices,
          ),
          ankiRepositoryProvider.overrideWithValue(anki),
          appProvider.overrideWith((ref) => h.appModel),
          profileViewModelProvider.overrideWith((ref) => vm),
        ],
        child: MaterialApp(
          home: ValueListenableBuilder<bool>(
            valueListenable: open,
            child: VideoFushiPage(
              bookUid: book,
              repo: VideoBookRepository(h.db),
            ),
            builder: (BuildContext context, bool visible, Widget? child) =>
                visible ? child! : const SizedBox(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder video = find.byType(VideoFushiPage);
    final WidgetRef ref = tester.element(video) as WidgetRef;
    final VideoFushiTestHooks page = tester.state(video) as VideoFushiTestHooks;
    final VideoQuickSettingsHost host = page.debugQuickSettingsHost();
    page.debugSetDanmakuItems(<VideoDanmakuItem>[
      _item('first'),
      _item('second'),
    ]);
    await host.onVideoFitModeChanged(VideoFitMode.cover);
    Future<void> select(int id) async {
      await applyDictionaryPopupMiningTarget(
        ref,
        DictionaryPopupProfileTarget(id),
      );
      await tester.pumpAndSettle();
      expect(tester.state(video), same(page));
    }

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

    await repo.setBookProfile(book, other);
    await vm.enterWorkSession(
      owner: page,
      bookUid: book,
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
      for (int i = 0; i < 200 && page.debugVisibleDanmakuItems.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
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
    open.value = false;
    await tester.pumpAndSettle();
    expect(video, findsNothing);
    await prefs.setVideoSubtitleStyle(_subtitle(30));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
