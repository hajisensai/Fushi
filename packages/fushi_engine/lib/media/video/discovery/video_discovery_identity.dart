/// 「按发现条目认同一部作品」的身份口径：发现条目与本机任务 / 订阅 / 库的比对都走这里。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';

/// 有专门 id 字段的跨源身份：这几家只认 [VideoMediaReference] 上的那个字段，
/// `externalIds` 里同名的条目不算。AniDB 例外：专门字段与 `externalIds['anidb']`
/// 都认（两条旧匹配器各认其一，合并后取并集，不让任何一处少认）。
const Set<String> _typedDiscoveryIdentityProviders = <String>{
  'tmdb',
  'anilist',
  'bangumi',
  'imdb',
  'tvdb',
};

/// 发现条目 [reference] 认作「同一部作品」的全部 (provider, externalId) 身份，两边都
/// 经 [videoIdentityFold] 规范化（视频元数据身份唯一口径，≡ SQLite `lower(trim(x))`）：
/// 主身份 `providerId:mediaId`、有专门字段的跨源 id（tmdb / anidb / anilist / bangumi /
/// imdb / tvdb）、其余 `externalIds` 条目。
///
/// 「按发现条目找任务 / 订阅」的唯一口径：[videoDiscoveryIdentityMatches] 就是对它的
/// 成员判断，按身份查库（`getVideoDownloadJobsByMetadataIdentities`）直接把它当参数，
/// 不再拿全表在内存里逐行比。
Set<({String provider, String externalId})> videoDiscoveryIdentityKeys(
  VideoMediaReference reference,
) {
  final Set<({String provider, String externalId})> keys =
      <({String provider, String externalId})>{};
  void add(String provider, String? externalId) {
    final String p = videoIdentityFold(provider);
    final String id = videoIdentityFold(externalId ?? '');
    if (p.isEmpty || id.isEmpty) return;
    keys.add((provider: p, externalId: id));
  }

  add(reference.providerId, reference.mediaId);
  add('tmdb', reference.tmdbId?.toString());
  add('anidb', reference.anidbId?.toString());
  add('anilist', reference.anilistId?.toString());
  add('bangumi', reference.bangumiId?.toString());
  add('imdb', reference.imdbId);
  add('tvdb', reference.tvdbId?.toString());
  for (final MapEntry<String, String> entry in reference.externalIds.entries) {
    if (_typedDiscoveryIdentityProviders.contains(
      videoIdentityFold(entry.key),
    )) {
      continue;
    }
    add(entry.key, entry.value);
  }
  return keys;
}

/// 发现条目的身份与一对 (provider, externalId) 是否是同一部作品（[videoDiscoveryIdentityKeys]
/// 的成员判断）。
bool videoDiscoveryIdentityMatches(
  VideoMediaReference reference,
  String? provider,
  String? externalId,
) {
  final String normalizedProvider = videoIdentityFold(provider ?? '');
  final String normalizedId = videoIdentityFold(externalId ?? '');
  if (normalizedProvider.isEmpty || normalizedId.isEmpty) return false;
  return videoDiscoveryIdentityKeys(
    reference,
  ).contains((provider: normalizedProvider, externalId: normalizedId));
}

/// 宿主上与这部作品同一身份的订阅（启用与否都算）。
Future<List<VideoDownloadSubscriptionRow>> matchingVideoDiscoverySubscriptions(
  FushiDatabase database,
  VideoMediaReference reference,
) async => (await database.getVideoDownloadSubscriptions())
    .where(
      (VideoDownloadSubscriptionRow row) => videoDiscoveryIdentityMatches(
        reference,
        row.metadataProvider,
        row.externalId,
      ),
    )
    .toList(growable: false);

/// 一个 id 管整部剧的资料源；别的都是一个 id 一季（一个条目）。
const Set<String> _wholeShowProviders = <String>{'tmdb', 'tvdb', 'imdb'};

/// [provider] 的一个 id 是不是管整部剧；不是的一个 id 只有一季。
bool isWholeShowVideoProvider(String provider) =>
    _wholeShowProviders.contains(videoIdentityFold(provider));

/// [identities] 里与主身份 [primaryProvider] 管同样大一块的那些。
///
/// 续作的 AniList 条目常带着整部剧的 TMDB id：拿它去查，查到的是整部剧的下载，第 1 季的集会被
/// 当成续作的集。只有同样是「一季一个 id」（或同样是「整部剧一个 id」）的才真是同一样东西。
Set<({String provider, String externalId})> sameScopeVideoIdentities(
  String primaryProvider,
  Iterable<({String provider, String externalId})> identities,
) {
  final bool whole = isWholeShowVideoProvider(primaryProvider);
  return <({String provider, String externalId})>{
    for (final ({String provider, String externalId}) identity in identities)
      if (isWholeShowVideoProvider(identity.provider) == whole) identity,
  };
}

/// [videoDiscoveryIdentityKeys] 里与主身份管同样大一块的那些（[sameScopeVideoIdentities]）。
Set<({String provider, String externalId})> videoDiscoverySameScopeIdentities(
  VideoMediaReference reference,
) => sameScopeVideoIdentities(
  reference.providerId,
  videoDiscoveryIdentityKeys(reference),
);
