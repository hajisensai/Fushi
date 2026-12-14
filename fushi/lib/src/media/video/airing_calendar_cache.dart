import 'dart:convert';

import 'package:fushi/src/media/video/anilist_client.dart';

/// 放送日历缓存（TODO-2487）：内存 + 库表 `airing_calendar_cache` 两层，TTL 数小时。
/// 库表只留最近一次成功拉取（`FushiDatabase.putAiringCalendarCache`，签名不匹配视为
/// 未命中）；纯缓存，不随 Profile、不进备份（第 3 批 F5b 从偏好键搬来）。

/// 缓存有效期。放送表一天内基本不变，几小时足够新鲜且远离 AniList rate limit。
const Duration kAiringCalendarCacheTtl = Duration(hours: 3);

/// 一次成功拉取的完整周窗口结果。
class AiringScheduleCache {
  const AiringScheduleCache({
    required this.fetchedAtMs,
    required this.signature,
    required this.episodes,
  });

  /// 拉取完成时刻（epoch 毫秒），TTL 判定用。
  final int fetchedAtMs;

  /// 缓存身份，见 [airingCacheSignature]。
  final String signature;

  final List<AniListAiringEpisode> episodes;
}

/// 组缓存签名（纯函数）：`<weekStart epoch 秒>|all` 或
/// `<weekStart>|ids:<升序逗号 id>`。绑定集/订阅集变化 → 签名变化 → 未命中。
String airingCacheSignature({
  required int weekStartEpochSeconds,
  required List<int>? mediaIds,
}) {
  if (mediaIds == null) return '$weekStartEpochSeconds|all';
  final List<int> sorted = List<int>.of(mediaIds)..sort();
  return '$weekStartEpochSeconds|ids:${sorted.join(',')}';
}

/// 单日窗口的缓存签名（纯函数）：`day:<当日 00:00 epoch 秒>|all` 等。带 `day:`
/// 前缀，周一的单日窗口与整周窗口起点相同也不会撞签名。
String airingDayCacheSignature({
  required int dayStartEpochSeconds,
  required List<int>? mediaIds,
}) {
  return 'day:${airingCacheSignature(weekStartEpochSeconds: dayStartEpochSeconds, mediaIds: mediaIds)}';
}

/// 剧集列表编码成库表 `episodes_json`（与 [decodeAiringEpisodes] 往返，纯函数）。
String encodeAiringEpisodes(List<AniListAiringEpisode> episodes) {
  return jsonEncode(<Map<String, dynamic>>[
    for (final AniListAiringEpisode e in episodes)
      <String, dynamic>{
        'mediaId': e.mediaId,
        'episode': e.episode,
        'airingAt': e.airingAtSeconds,
        if (e.media.romaji != null) 'romaji': e.media.romaji,
        if (e.media.english != null) 'english': e.media.english,
        if (e.media.native != null) 'native': e.media.native,
        if (e.media.coverUrl != null) 'cover': e.media.coverUrl,
        if (e.media.bannerUrl != null) 'banner': e.media.bannerUrl,
        if (e.media.format != null) 'format': e.media.format,
      },
  ]);
}

/// 从库表一行还原缓存：超 TTL / 结构不符 → null（当无缓存）。纯函数，[nowMs] 由调用方
/// 注入便于单测。结构不合格的单项跳过。
AiringScheduleCache? decodeAiringScheduleCache({
  required String signature,
  required int fetchedAtMs,
  required String episodesJson,
  required int nowMs,
  Duration ttl = kAiringCalendarCacheTtl,
}) {
  if (nowMs - fetchedAtMs > ttl.inMilliseconds) return null;
  try {
    final dynamic episodes = jsonDecode(episodesJson);
    if (episodes is! List) return null;
    final List<AniListAiringEpisode> out = <AniListAiringEpisode>[];
    for (final dynamic e in episodes) {
      if (e is! Map) continue;
      final dynamic mediaId = e['mediaId'];
      final dynamic episode = e['episode'];
      final dynamic airingAt = e['airingAt'];
      if (mediaId is! int || episode is! int || airingAt is! int) continue;
      out.add(
        AniListAiringEpisode(
          mediaId: mediaId,
          episode: episode,
          airingAtSeconds: airingAt,
          media: AniListMedia(
            id: mediaId,
            romaji: e['romaji'] as String?,
            english: e['english'] as String?,
            native: e['native'] as String?,
            coverUrl: e['cover'] as String?,
            bannerUrl: e['banner'] as String?,
            format: e['format'] as String?,
          ),
        ),
      );
    }
    return AiringScheduleCache(
      fetchedAtMs: fetchedAtMs,
      signature: signature,
      episodes: out,
    );
  } catch (_) {
    return null;
  }
}

/// 进程内内存缓存（跨页面开关存活；app 重启后由库表兜底）。
class AiringMemoryCache {
  AiringMemoryCache._();

  static AiringScheduleCache? _latest;

  /// 命中条件与偏好层同口径：签名一致且未过 TTL。
  static AiringScheduleCache? get(
    String signature, {
    required int nowMs,
    Duration ttl = kAiringCalendarCacheTtl,
  }) {
    final AiringScheduleCache? cache = _latest;
    if (cache == null) return null;
    if (cache.signature != signature) return null;
    if (nowMs - cache.fetchedAtMs > ttl.inMilliseconds) return null;
    return cache;
  }

  static void put(AiringScheduleCache cache) => _latest = cache;

  /// 测试隔离用。
  static void reset() => _latest = null;
}
