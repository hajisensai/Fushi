import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart' show VideoBookRow;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/youtube_subscription_feed.dart'
    show YoutubeSubscriptionVideo;
import 'package:fushi/src/media/video/web_video_sites.dart'
    show ensureWebVideoEpisodeBook, refreshWebVideoEpisodeBook;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart'
    show openLocalVideoBook;
import 'package:fushi/src/web_browser/features/play_in_fushi/youtube_watch_page.dart'
    show youtubeCanonicalWatchUrl, youtubeWatchVideoIdOf;

/// RSS 列表只缓存元数据。用户点播时才与浏览器、URL 导入共用同一条流媒体书，
/// 让播放页按已有的网页 / 原生播放器偏好解析，不缓存有时效的媒体地址。
/// 返回 true 表示播放页已打开并返回，不代表视频已播完。
Future<bool> playYoutubeSubscription(
  BuildContext context,
  VideoBookRepository repository,
  YoutubeSubscriptionVideo video,
) async {
  if (!StoreRestrictedCapability.onlineVideoSource.isAvailable ||
      !context.mounted) {
    return false;
  }
  final String url = youtubeCanonicalWatchUrl(video.id);
  if (youtubeWatchVideoIdOf(Uri.tryParse(url)) != video.id) {
    throw const FormatException('Invalid YouTube video ID');
  }
  final VideoBookRow? row = await ensureWebVideoEpisodeBook(
    repository,
    episodeUrl: url,
    title: video.title,
  );
  if (row == null) throw StateError('YouTube episode was not saved');
  if (!context.mounted) return false;
  // 封面和占位书名的补全不应延迟进入播放器。
  unawaited(
    refreshWebVideoEpisodeBook(
      repository,
      row,
      videoTitle: video.title,
      pageImage: '',
    ).then<void>(
      (_) {},
      onError: (Object error) {
        debugPrint('[youtube-subscriptions] cover refresh failed: $error');
      },
    ),
  );
  await openLocalVideoBook(
    context: context,
    repo: repository,
    bookUid: row.bookUid,
  );
  return context.mounted;
}
