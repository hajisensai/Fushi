// 「在 Fushi 中生成字幕」深链（[SubtitleGenerateLink]，拍板台 Cw5paA2akm）的落地：把浏览器
// 里正在看的这一集落成流媒体书、打开播放页，页面就绪后直接打开字幕工作台并开始拉整集音频
// （[VideoSubtitleGenerateLaunch]，消费端在 `video_fushi/subtitle_generate_launch.part.dart`）。
//
// 能不能落地只有一个判据 [subtitleGenerateLinkTarget]：本机能跑语音识别，且 app 在这台设备上
// 播得了这个网站（YouTube 五个平台都由播放页解析成流；其它已知视频站只在 Windows 由站点自己
// 的播放器播，`shouldOpenInWebVideoPlayer`），且地址是单个视频的观看页。DRM 站点在扩展那头
// 按页面的 EME 状态先拦下；漏过来的由播放页按同一个页面信号（`encrypted`）说明原因。
import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show VideoBookRow;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show isYoutubeUrl;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/source_review_navigation.dart'
    show ExternalMediaNavigation;
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/video/subtitle/subtitle_generate_link.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart'
    show shouldOpenInWebVideoPlayer;
import 'package:fushi/src/media/video/web_video_sites.dart'
    show
        ensureWebVideoEpisodeBook,
        refreshWebVideoEpisodeBook,
        webVideoEpisodeTitle,
        webVideoEpisodeUrl,
        webVideoSiteDefaultTitle;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptivePageRoute;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// [subtitleGenerateLinkTarget] 的裁决。
enum SubtitleGenerateLinkTarget {
  /// 能落地：开播放页。
  videoPage,

  /// 本机跑不了语音识别。
  asrUnavailable,

  /// app 在这台设备上播不了这个网站。
  unsupportedSite,

  /// 是能播的网站，但地址不是单个视频（首页、频道页、浏览页）。
  notEpisode,
}

/// 这条深链在本机能不能落地（纯函数，[openSubtitleGenerateLink] 与测试同源调用）。
SubtitleGenerateLinkTarget subtitleGenerateLinkTarget(
  String pageUrl, {
  required bool asrSupported,
  TargetPlatform? platform,
}) {
  if (!asrSupported) return SubtitleGenerateLinkTarget.asrUnavailable;
  if (!isYoutubeUrl(pageUrl) &&
      !shouldOpenInWebVideoPlayer(pageUrl, platform: platform)) {
    return SubtitleGenerateLinkTarget.unsupportedSite;
  }
  if (webVideoEpisodeUrl(pageUrl) == null) {
    return SubtitleGenerateLinkTarget.notEpisode;
  }
  return SubtitleGenerateLinkTarget.videoPage;
}

/// 落地一条「在 Fushi 中生成字幕」深链。落不了地的说明原因（toast），不静默。
///
/// 打开走与卡片回看 / 手机点播同一条媒体切换队列（[ExternalMediaNavigation]）：正开着的视频
/// 页先走它自己的退出流程（落进度、退全屏）再 push 新页，不叠出第二个播放器。push 不等页面
/// 关掉就返回（调用方的链接队列不被一个开着的播放页占住）。
Future<void> openSubtitleGenerateLink(
  SubtitleGenerateLink link,
  AppModel appModel,
) async {
  switch (subtitleGenerateLinkTarget(
    link.pageUrl,
    asrSupported: isAsrSupported,
  )) {
    case SubtitleGenerateLinkTarget.asrUnavailable:
      FushiToast.show(msg: t.video_subtitle_link_asr_unavailable);
      return;
    case SubtitleGenerateLinkTarget.unsupportedSite:
      FushiToast.show(msg: t.video_subtitle_link_unsupported_site);
      return;
    case SubtitleGenerateLinkTarget.notEpisode:
      FushiToast.show(msg: t.video_subtitle_link_not_episode);
      return;
    case SubtitleGenerateLinkTarget.videoPage:
      break;
  }
  if (!appModel.moduleVisibility.isEnabled(ModuleId.video)) {
    FushiToast.show(msg: t.module_disabled_hint);
    return;
  }
  await ExternalMediaNavigation.instance.navigate(
    () => _openEpisode(link, appModel),
  );
}

Future<void> _openEpisode(SubtitleGenerateLink link, AppModel appModel) async {
  // 存储只读期间不开新页（新页会落库、写进度），与卡片回看同一口径。
  if (appModel.database.writeGate.isReadonly) return;
  final String episodeUrl = webVideoEpisodeUrl(link.pageUrl)!;
  final VideoBookRepository repo = VideoBookRepository(appModel.database);
  final String episodeTitle = webVideoEpisodeTitle(
    pageTitle: link.title,
    episodeUrl: episodeUrl,
    siteTitle: webVideoSiteDefaultTitle(episodeUrl),
  );
  final VideoBookRow? row;
  try {
    row = await ensureWebVideoEpisodeBook(
      repo,
      episodeUrl: episodeUrl,
      title: episodeTitle,
    );
  } on Exception catch (error, stack) {
    ErrorLogService.instance.log('video.subtitleGenerateLink', error, stack);
    FushiToast.show(msg: t.video_subtitle_link_open_failed);
    return;
  }
  if (row == null) {
    FushiToast.show(msg: t.video_subtitle_link_open_failed);
    return;
  }
  // 封面与占位标题补全尽力而为、不阻塞打开播放页（与 PlayInFushiFeature / 订阅点播一致）。
  unawaited(
    refreshWebVideoEpisodeBook(
      repo,
      row,
      videoTitle: episodeTitle,
      pageImage: '',
    ).then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) => ErrorLogService.instance.log(
        'video.subtitleGenerateLink.refresh',
        error,
        stack,
      ),
    ),
  );
  final NavigatorState? navigator = appModel.navigatorKey.currentState;
  if (navigator == null || !navigator.mounted) return;
  await DesktopLookupService.instance.bringMainWindowToFront();
  if (!await ExternalMediaNavigation.instance.closeActive()) return;
  if (!navigator.mounted) return;
  final VideoBookRow book = row;
  unawaited(
    navigator.push<void>(
      adaptivePageRoute<void>(
        context: navigator.context,
        builder: (_) => VideoFushiPage.neutralized(
          bookUid: book.bookUid,
          repo: repo,
          subtitleGenerateLaunch: VideoSubtitleGenerateLaunch(
            subtitleLanguage: link.subtitleLanguage,
          ),
        ),
      ),
    ),
  );
}
