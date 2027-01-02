// 网页视频站在 Fushi 播放页里的入口：浏览器站点表里标了「用播放页打开」的站点、浏览页
// 的「用 Fushi 播放」按钮（`web_browser_site_launch.dart`）都走这里。
//
// 站点本身不是一本书：点入口就在原生播放器页的网页档里打开站点（选人 / 选剧 / 选集都是
// 站点自己的页面），不落库。真正播起某一集（进播放器档）时，这一集才按规范化的播放页
// 地址落成一本普通流媒体书（[ensureWebVideoEpisodeBook]）——继续观看、进度、制卡、观看
// 统计都按集记，不会全堆在一本「Netflix」上。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart'
    show commitAutoFrameCoverWrite, prepareAutoFrameCoverWrite;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart'
    show
        VideoCoverMutationGate,
        VideoScrapeOperationGate,
        VideoScrapeOperationLease;
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart'
    show CoverMetaStore;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show downloadVideoCoverToPath, videoCoverFileName;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show
        isYoutubePlaceholderTitle,
        isYoutubeUrl,
        youtubeThumbnailUrl,
        youtubeVideoIdOrNull;
import 'package:fushi/src/storage/app_paths.dart' show AppPaths;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart';
import 'package:fushi/src/webview/untrusted_page_urls.dart';

/// 旧「视频站点」子页里用户自己加的网站（JSON 数组，`[{title, url}]`）。2026-10-26 并进
/// 浏览器站点表后只剩迁移读取（`settleLegacyVideoSites`，读完清空）。
const String kWebVideoSitesPrefKey = 'video_web_sites';

/// 站点入口的伪书 id 前缀：只活在打开的页面里（[webVideoSiteRow]），从不写库。
const String kWebVideoSiteBookUidPrefix = 'video/site/';

@immutable
class WebVideoSite {
  const WebVideoSite({required this.title, required this.url});

  final String title;
  final String url;

  Map<String, String> toJson() => <String, String>{'title': title, 'url': url};

  @override
  bool operator ==(Object other) =>
      other is WebVideoSite && other.title == title && other.url == url;

  @override
  int get hashCode => Object.hash(title, url);
}

/// 本平台有没有播放页的网页档（站点自己的播放器 + WebView2，只有 Windows）。拿已知
/// 视频站当探针问同一个判据 [shouldOpenInWebVideoPlayer]。
bool webVideoSitesAvailable({TargetPlatform? platform}) =>
    shouldOpenInWebVideoPlayer(
      'https://www.netflix.com/browse',
      platform: platform,
    );

/// 偏好里的自加站点；坏数据逐条跳过。
List<WebVideoSite> decodeWebVideoSites(Object? raw) {
  if (raw is! String || raw.isEmpty) return const <WebVideoSite>[];
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const <WebVideoSite>[];
  }
  if (decoded is! List) return const <WebVideoSite>[];
  return <WebVideoSite>[
    for (final Object? e in decoded)
      if (e is Map &&
          e['url'] is String &&
          isPlayableStreamUrl(e['url'] as String))
        WebVideoSite(
          title: e['title'] is String && (e['title'] as String).isNotEmpty
              ? e['title'] as String
              : webVideoSiteDefaultTitle(e['url'] as String),
          url: e['url'] as String,
        ),
  ];
}

String encodeWebVideoSites(List<WebVideoSite> sites) =>
    jsonEncode(<Object>[for (final WebVideoSite s in sites) s.toJson()]);

/// 没给名字时的站名：去掉 `www.` 的 host。
String webVideoSiteDefaultTitle(String url) {
  final String host = Uri.tryParse(url)?.host ?? url;
  return host.startsWith('www.') ? host.substring(4) : host;
}

/// 站点入口在页面里用的伪书（不写库；见文件头）。
VideoBookRow webVideoSiteRow(WebVideoSite site) => VideoBookRow(
  bookUid:
      '$kWebVideoSiteBookUidPrefix${Uri.tryParse(site.url)?.host ?? site.url}',
  title: site.title,
  videoPath: rootRegistry.toStored(site.url),
  lastPositionMs: 0,
  currentEpisode: 0,
);

bool isWebVideoSiteBookUid(String bookUid) =>
    bookUid.startsWith(kWebVideoSiteBookUidPrefix);

/// 某一集的规范地址（落库身份）：Netflix `https://www.netflix.com/watch/<id>`（去掉
/// trackId 之类的跟踪参数），YouTube `https://www.youtube.com/watch?v=<id>`（与导入同一
/// 身份 `video/stream/yt:<id>`），其它站点去掉 `#` 片段。不是 http(s) 返回 null；Netflix /
/// YouTube 不是某一集的页面（首页、浏览页上的预告片）也返回 null——那不是一集，不落库。
String? webVideoEpisodeUrl(String href) {
  final Uri? uri = Uri.tryParse(href);
  if (uri == null || !isPlayableStreamUrl(href)) return null;
  final String host = uri.host.toLowerCase();
  bool on(String domain) => host == domain || host.endsWith('.$domain');
  if (on('netflix.com')) {
    final RegExpMatch? m = RegExp(r'^/watch/(\d+)').firstMatch(uri.path);
    return m == null ? null : 'https://www.netflix.com/watch/${m.group(1)}';
  }
  if (on('youtube.com') || on('youtu.be')) {
    final String? id = youtubeVideoIdOrNull(href);
    return id == null || id.isEmpty
        ? null
        : 'https://www.youtube.com/watch?v=$id';
  }
  return uri.removeFragment().toString();
}

/// 这一集的 id（YouTube `v`、Netflix `/watch/<id>`、其它站点路径末段）；占位书名里用。
String _webVideoEpisodeId(String episodeUrl) {
  final Uri? uri = Uri.tryParse(episodeUrl);
  if (uri == null) return '';
  return uri.queryParameters['v'] ??
      (uri.pathSegments.isEmpty ? '' : uri.pathSegments.last);
}

/// 书名还是落库时的占位（YouTube 与 [isYoutubePlaceholderTitle] 同口径；其它站点为
/// 「站名 · 集 id」/ 光站名）：拿到真名就该换掉。
bool webVideoEpisodeTitleIsPlaceholder(String title, String episodeUrl) {
  if (isYoutubeUrl(episodeUrl)) {
    return isYoutubePlaceholderTitle(title, episodeUrl);
  }
  final String id = _webVideoEpisodeId(episodeUrl);
  if (id.isNotEmpty && title.endsWith(' · $id')) return true;
  final String site = webVideoSiteDefaultTitle(episodeUrl).split('.').first;
  return title.trim().isEmpty || title.toLowerCase() == site.toLowerCase();
}

/// 这一集的封面地址：YouTube 用视频缩略图（不需要页面给），其它站点用页面的 og:image。
String? webVideoEpisodeCoverUrl(String episodeUrl, {String pageImage = ''}) {
  final String? ytId = youtubeVideoIdOrNull(episodeUrl);
  if (ytId != null && ytId.isNotEmpty) return youtubeThumbnailUrl(ytId);
  // 页面 og:image / 站点 metadata 剧照是不可信数据：只收 https 远端地址。
  return safeRemoteImageUrl(pageImage)?.toString();
}

/// 补全这一集的书：占位书名换成站点给的真名、没封面的下一张。返回更新后的行（没变就是原行）。
/// 尽力而为：下载失败只是继续没封面，绝不覆盖用户改过的标题或受保护封面。
Future<VideoBookRow> refreshWebVideoEpisodeBook(
  VideoBookRepository repo,
  VideoBookRow row, {
  required String videoTitle,
  required String pageImage,
}) async {
  final String rowUrl = rootRegistry.localPathOrEmpty(row.videoPath);
  final String trimmedTitle = videoTitle.trim();
  bool changed = false;
  if (trimmedTitle.isNotEmpty &&
      trimmedTitle != row.title &&
      webVideoEpisodeTitleIsPlaceholder(row.title, rowUrl) &&
      !webVideoEpisodeTitleIsPlaceholder(trimmedTitle, rowUrl)) {
    final bool wroteTitle = await repo.database.transaction<bool>(() async {
      final VideoBookRow? current = await repo.getByBookUid(row.bookUid);
      if (current == null || current.title != row.title) return false;
      final String currentUrl = rootRegistry.localPathOrEmpty(
        current.videoPath,
      );
      if (!webVideoEpisodeTitleIsPlaceholder(current.title, currentUrl)) {
        return false;
      }
      await repo.updateTitle(row.bookUid, trimmedTitle);
      return true;
    });
    if (wroteTitle) changed = true;
  }
  final String? coverUrl = webVideoEpisodeCoverUrl(
    rowUrl,
    pageImage: pageImage,
  );
  final String? existingCover = rootRegistry.tryResolveNullable(row.coverPath);
  final bool hasCover =
      existingCover != null &&
      existingCover.isNotEmpty &&
      await File(existingCover).exists();
  if (!hasCover && coverUrl != null) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease != null) {
      try {
        final bool wroteCover = await VideoCoverMutationGate.runExclusive<bool>(
          () async {
            final VideoBookRow? current = await repo.getByBookUid(row.bookUid);
            if (current == null) return false;
            final String? curCover = rootRegistry.tryResolveNullable(
              current.coverPath,
            );
            if (curCover != null &&
                curCover.isNotEmpty &&
                await File(curCover).exists()) {
              return false;
            }
            final CoverMetaStore? store = await prepareAutoFrameCoverWrite(
              row.bookUid,
            );
            if (store == null) return false;
            final String outputPath = p.join(
              (await AppPaths.videoCoversDirectory()).path,
              videoCoverFileName(row.bookUid),
            );
            final String? cover = await downloadVideoCoverToPath(
              coverUrl: coverUrl,
              outputPath: outputPath,
            );
            if (cover == null) return false;
            await repo.updateCover(row.bookUid, rootRegistry.toStored(cover));
            await commitAutoFrameCoverWrite(store, row.bookUid);
            return true;
          },
        );
        if (wroteCover) changed = true;
      } finally {
        lease.release();
      }
    }
  }
  if (!changed) return row;
  return await repo.getByBookUid(row.bookUid) ?? row;
}

/// 页面标题去掉站名后缀（「… - YouTube」）；站点只给站名（Netflix 播放页的
/// `document.title` 就是「Netflix」）时退回「站名 · 集 id」。
String webVideoEpisodeTitle({
  required String pageTitle,
  required String episodeUrl,
  required String siteTitle,
}) {
  String title = pageTitle.trim();
  for (final String suffix in <String>[' - YouTube', ' | Netflix']) {
    if (title.endsWith(suffix)) {
      title = title.substring(0, title.length - suffix.length).trim();
    }
  }
  final Uri? uri = Uri.tryParse(episodeUrl);
  final String host = webVideoSiteDefaultTitle(episodeUrl);
  if (title.isEmpty ||
      title.toLowerCase() == host.split('.').first.toLowerCase() ||
      title == siteTitle) {
    final String id = uri == null
        ? ''
        : (uri.queryParameters['v'] ??
              (uri.pathSegments.isEmpty ? '' : uri.pathSegments.last));
    return id.isEmpty ? siteTitle : '$siteTitle · $id';
  }
  return title;
}

/// 这一集的书：已有（导入过 / 看过）原样返回；没有就落一本普通流媒体书（与导入对话框
/// 同一身份 [streamVideoBookUid]、同一列），记一条「添加」活动。
Future<VideoBookRow?> ensureWebVideoEpisodeBook(
  VideoBookRepository repo, {
  required String episodeUrl,
  required String title,
}) async {
  final VideoAdmitted admitted =
      (await VideoLibraryIntake(repo.database).admitRemoteReferences(
        <RemoteVideoReferenceAdmission>[
          RemoteVideoReferenceAdmission(
            path: episodeUrl,
            identity: VideoUidIdentity(streamVideoBookUid(episodeUrl)),
            prepare: videoRowDraft(
              VideoRowDraft(
                title: title,
                fields: VideoBooksCompanion(
                  streamSpecJson: Value<String?>(
                    const StreamVideoSpec().toStorageJson(),
                  ),
                ),
              ),
            ),
          ),
        ],
      )).single.admittedOrThrow;
  if (admitted.isNew) {
    await repo.recordVideoImportActivity(
      bookUid: admitted.bookUid,
      title: title,
    );
  }
  return repo.getByBookUid(admitted.bookUid);
}
