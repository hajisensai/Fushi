/// 动态里「这部作品在哪儿能看到」的反查：排行榜作品页（按书架身份）与刮削源的公开封面 /
/// 条目页。身份映射只借书架 / 同步层的唯一实现（[LocalShelfKey]、[videoShelfUnitKeyFor]），
/// 封面只经 [publicVideoCoverUrls] 取（媒体服务器的图带私有主机名，不出站）。
/// 与设计系统无关，纯数据。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/leaderboard/local_shelf.dart'
    show LocalShelfKey, videoShelfUnitKeyFor;
import 'package:fushi_engine/media/video/metadata/video_public_images.dart'
    show publicVideoCoverUrls;

import 'package:fushi/src/presence/discord_presence_payload.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 动态按钮链接的来源：自己的排行榜主页 + 当前作品的排行榜作品页。
///
/// 作品页按书架单位的 localKey 反查上次同步落到的 workId。书 / 漫画、galgame 的 key 由
/// 主体直接得出；视频要看它在书架上按单片还是按合集记账，这一步读库（[videoUnitKey]，
/// 生产用 [videoShelfUnitKeyFor]），查到前先给 null（按钮退回刮削源条目页），查到后
/// 通知重算。[changes]（排行榜服务：登录 / 退出 / 同步完成）一响就丢掉视频归属缓存——
/// 同步可能刚把剧集挪进合集单位——并转发通知。
final class DiscordPresenceLinkSource extends ChangeNotifier {
  DiscordPresenceLinkSource({
    required Uri? Function() profileUrl,
    required Uri? Function(String localKey) workUrl,
    required Future<String> Function(String bookUid) videoUnitKey,
    Listenable? changes,
  }) : _profileUrl = profileUrl,
       _workUrl = workUrl,
       _videoUnitKey = videoUnitKey,
       _changes = changes {
    _changes?.addListener(_onChanged);
  }

  final Uri? Function() _profileUrl;
  final Uri? Function(String localKey) _workUrl;
  final Future<String> Function(String bookUid) _videoUnitKey;
  final Listenable? _changes;

  final Map<String, String> _videoKeys = <String, String>{};
  final Set<String> _resolving = <String>{};
  int _generation = 0;
  bool _disposed = false;

  /// [activity] 的按钮链接。
  DiscordPresenceLinks linksFor(PresenceActivity activity) {
    final String? key = shelfKeyOf(activity.subject);
    return DiscordPresenceLinks(
      profile: _profileUrl(),
      leaderboardWork: key == null ? null : _workUrl(key),
    );
  }

  /// 主体在书架上的单位 localKey；视频还没查到 / 不上书架的种类为 null。
  @visibleForTesting
  String? shelfKeyOf(PresenceSubject subject) => switch (subject) {
    PresenceBookSubject(:final String bookKey) => LocalShelfKey.book(bookKey),
    PresenceGameSubject(:final String gameId) => LocalShelfKey.game(gameId),
    PresenceVideoSubject(:final String bookUid) => _videoKey(bookUid),
    PresenceSrtBookSubject() ||
    PresenceMusicSubject() ||
    PresenceReviewSubject() => null,
  };

  String? _videoKey(String bookUid) {
    final String? known = _videoKeys[bookUid];
    if (known != null) return known;
    if (_resolving.add(bookUid)) unawaited(_resolve(bookUid, _generation));
    return null;
  }

  Future<void> _resolve(String bookUid, int generation) async {
    String? key;
    try {
      key = await _videoUnitKey(bookUid);
    } on Object catch (e, st) {
      ErrorLogService.instance.log('DiscordPresenceLinkSource.video', e, st);
    }
    // 期间缓存被作废（同步完成 / 换账户）：这次结果按旧归属算的，丢掉；新一轮按需重查。
    if (_disposed || generation != _generation) return;
    _resolving.remove(bookUid);
    if (key == null) return;
    _videoKeys[bookUid] = key;
    notifyListeners();
  }

  void _onChanged() {
    _generation++;
    _videoKeys.clear();
    _resolving.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _changes?.removeListener(_onChanged);
    super.dispose();
  }
}

/// 一条视频在刮削源上的公开封面与条目页（[PresenceActivity.withScrapedLinks] 的输入）。
typedef VideoPresenceLinks = ({Uri? cover, Uri? page});

/// 查视频动态的刮削封面与条目页。作品挂在播放列表合集（[collectionId]）或单视频上；
/// 封面只取 [publicVideoCoverUrls] 放行的（媒体服务器资料图带私有主机名，不报），条目页取
/// 合集 / 单视频刮削记录的 `detailUrl`。都只认 http / https（[presenceRemoteUrl]）。
Future<VideoPresenceLinks> resolveVideoPresenceLinks(
  FushiDatabase db, {
  required String bookUid,
  int? collectionId,
}) async {
  final VideoMetadataWorkRow? work =
      (collectionId == null
          ? null
          : await db.resolveVideoMetadataWorkForCollection(collectionId)) ??
      await db.getVideoMetadataWorkByBook(bookUid);
  Uri? cover;
  if (work != null) {
    final List<String> urls =
        (await publicVideoCoverUrls(db, workId: work.id))[work.id] ??
        const <String>[];
    cover = urls.map(presenceRemoteCoverUrl).nonNulls.firstOrNull;
  }
  final String? detailUrl =
      (collectionId == null
          ? null
          : (await db.getCollectionScrapeMeta(collectionId))?.detailUrl) ??
      (await db.getVideoScrapeMeta(bookUid))?.detailUrl;
  return (cover: cover, page: presenceRemoteUrl(detailUrl));
}
