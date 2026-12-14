import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart' show StatCalendar;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

import 'package:fushi/src/media/manga/web/web_comic_reader_launch.dart';
import 'package:fushi/src/media/manga/web/web_comic_site_detector.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/settings/settings_schema_web_browser_extension.dart'
    show kWebBrowserSeekSecondsSetting, webBrowserSeekSecondsOf;
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_extension_host_feature.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_extension_storage_provider.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_video_activity.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_video_remote.dart';
import 'package:fushi/src/web_browser/features/login_import/web_browser_login_import_feature.dart';
import 'package:fushi/src/web_browser/features/open_in_fushi/web_page_content.dart';
import 'package:fushi/src/web_browser/features/page_visibility/web_browser_page_visibility_feature.dart';
import 'package:fushi/src/web_browser/features/play_in_fushi/play_in_fushi_feature.dart';
import 'package:fushi/src/web_browser/features/reader_mode/web_reader_mode_feature.dart';
import 'package:fushi/src/web_browser/features/study/web_study_feature.dart';
import 'package:fushi/src/web_browser/features/web_browser_feature.dart';
import 'package:fushi/src/web_browser/tabs/web_browser_tab.dart';
import 'package:fushi/src/web_browser/tab_view/features/web_comic_feature.dart';
import 'package:fushi/src/web_browser/tab_view/features/web_novel_feature.dart';
import 'package:fushi/src/web_browser/web_browser_site_launch.dart';
import 'package:fushi/src/web_browser/web_browser_sites.dart';

/// 浏览器功能的唯一装配点：浏览页 initState 时调一次，只保留 `available` 的。
/// 新功能 = 实现 [WebBrowserFeature] + 在这里加一行。
///
/// [closeTab] 是浏览页关标签页的入口（手机遥控「关闭视频」用）。
/// [lookup] 是浏览页的查词控制器（扩展宿主把网页视频字幕的查词交给它）；
/// [openExtensionSettings] 由浏览页用自己的 context 推「浏览器设置」的扩展分组。
///
/// [statCalendar]：学习时钟段 dateKey 的统计历法读取器（激活配置）。由页面在
/// initState 里绑到 ProviderContainer 上传进来——时钟活得比页面的 `ref` 长（关页后的
/// 收尾 flush），不在这里经 `ref` / AppModel 现取。
List<WebBrowserFeature> buildWebBrowserFeatures(
  WidgetRef ref, {
  required StatCalendar Function() statCalendar,
  SrsCardLookupController? lookup,
  void Function(WebBrowserTab tab)? closeTab,
  void Function()? openExtensionSettings,
}) {
  final AppModel app = ref.read(appProvider);
  final WebBrowserVideoActivity videoActivity = WebBrowserVideoActivity();
  // 「用 Fushi 播放 / 阅读」三个入口共用的页面内容探针：谁上工具栏由它定。
  // 站点适配判定（随包漫画站规则）只在网页漫画合规门开时装：门关时没有漫画动作可抬。
  final WebPageContentFeature pageContent = WebPageContentFeature(
    siteComic: webComicReaderActionAvailable()
        ? WebComicSiteComicDetector()
        : null,
  );
  final WebBrowserExtensionHostFeature
  extensionHost = WebBrowserExtensionHostFeature(
    // 与「浏览器设置」里的扩展分组共用同一个实例（见 provider 说明）。
    storage: ref.read(webBrowserExtensionStorageProvider),
    api: (String path, Map<String, dynamic> body) =>
        app.browserExtensionHost.extensionApiCore.handle(path, body),
    lookup: lookup,
    videoActivity: videoActivity,
    openSettings: openExtensionSettings,
    // 扩展查词弹窗里制卡带媒体：与扩展的 `/api/mine`、手机遥控制卡同一条沉浸制卡。
    mineImmersion: (ImmersionMinePayload payload) =>
        app.syncHost.createRemoteMiningService().mineImmersion(payload),
    // 手机视频遥控：前台标签页的网页正片登记进同一个遥控宿主（原生播放器页也登记在那）。
    videoRemote: (WebBrowserExtensionHostFeature host) => WebBrowserVideoRemote(
      ports: WebBrowserVideoRemotePorts(
        request:
            (
              WebBrowserTab tab,
              Map<String, Object?> message,
              Duration timeout,
            ) => host.request(tab, message, timeout: timeout),
        runtime: host.runtimeMessage,
        register: app.syncHost.videoRemoteHost.register,
        unregister: app.syncHost.videoRemoteHost.unregister,
        controlledBinding: app.syncHost.videoRemoteHost.controlledBinding,
        mineImmersion: (ImmersionMinePayload payload) =>
            app.syncHost.createRemoteMiningService().mineImmersion(payload),
        miningPads: () => (
          headPadMs: app.prefsRepo.miningAudioHeadPadMs,
          tailPadMs: app.prefsRepo.miningAudioTailPadMs,
        ),
        closeTab: closeTab,
        seekSteps: () => (
          seekSeconds: webBrowserSeekSecondsOf(
            ref.read(webBrowserExtensionStorageProvider).get(<String>[
              kWebBrowserSeekSecondsSetting,
            ])[kWebBrowserSeekSecondsSetting],
          ),
          longSeekSeconds: VideoAsbplayerConfig.decode(
            app.prefsRepo.videoAsbplayerConfig,
          ).longSeekSeconds,
        ),
      ),
    ),
  );
  return <WebBrowserFeature>[
    // 各功能实现在这里登记。
    pageContent,
    // 浏览页被播放页盖住时按住媒体并告诉 WebView 它已隐藏（正被手机遥控的那页除外）。
    WebBrowserPageVisibilityFeature(
      remoteControlledTabId: extensionHost.videoRemote?.remoteControlledTabId,
    ),
    WebComicFeature(ref: ref, pageContent: pageContent),
    WebNovelFeature(ref: ref, pageContent: pageContent),
    PlayInFushiFeature(
      repository: () => VideoBookRepository(app.database),
      youtubeTargetHeight: () => app.youtubeQualityTargetHeightOrNull,
      pageContent: pageContent,
      autoPlaySite: (Uri url) => webBrowserSiteAutoPlays(
        webBrowserSitesOf(app.prefsRepo.webBrowserSitesJson),
        url,
      ),
    ),
    extensionHost,
    WebBrowserReaderModeFeature(ref: ref),
    WebBrowserLoginImportFeature(),
    WebBrowserStudyFeature(
      videoActivity: videoActivity,
      clockFactory: ({required String mediaKey, required String title}) =>
          StudyClockWebPort(
            database: app.database,
            calendar: statCalendar,
            mediaKey: mediaKey,
            title: title,
            idleTimeout: app.prefsRepo.readingIdleTimeout,
          ),
    ),
  ].where((WebBrowserFeature f) => f.available).toList();
}
