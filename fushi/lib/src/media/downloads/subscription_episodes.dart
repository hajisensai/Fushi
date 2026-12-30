import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart'
    show DownloadTaskStatus;
import 'package:fushi/src/media/downloads/video_download_job_display.dart';
import 'package:fushi_core/fushi_core.dart';

/// 订阅页「每集一格」的数据：一条订阅的每一集现在是什么情况。
///
/// 全部来自本机已有的记录，不联网、不猜：
///
/// - 跟踪到的集：`video_download_subscription_items`；它入队后的进展看它指向的
///   下载任务（item 自己的状态入队后就停在 `queued`，不会再变）；
/// - 总集数 / 放送日期 / 已经在库里的集：作品刮削后存下的
///   `video_metadata_seasons` / `video_metadata_episodes`；
/// - 订阅范围：`start_after_episode`。
///
/// 作品没刮削过就不知道总集数：格子只画到见过的最大集号，不画后面的空格。
enum SubscriptionEpisodeState {
  /// 已经在库里：任务走完了整条管线，或这一集绑着本地视频。
  library,
  downloading,
  paused,

  /// 已入队还没开始，或刚发现等着入队。
  queued,
  failed,

  /// 规则判定不下（重复发布等）。
  skipped,

  /// 下过，但任务记录已经删了，库里也没有这一集。
  taskRemoved,

  /// 放送日期在今天之后。
  notAired,

  /// 这一集存在，但还没跟踪到能下的发布（没播、没人发、或规则对不上）。
  notFound,

  /// 订阅的起始集之前。
  outOfRange,
}

String subscriptionEpisodeStateLabel(
  SubscriptionEpisodeState state,
) => switch (state) {
  SubscriptionEpisodeState.library => t.subscription_item_status_processed,
  SubscriptionEpisodeState.downloading => t.download_task_status_downloading,
  SubscriptionEpisodeState.paused => t.download_task_status_paused,
  SubscriptionEpisodeState.queued => t.subscription_item_status_queued,
  SubscriptionEpisodeState.failed => t.subscription_item_status_failed,
  SubscriptionEpisodeState.skipped => t.subscription_item_status_skipped,
  SubscriptionEpisodeState.taskRemoved => t.subscription_episode_task_removed,
  SubscriptionEpisodeState.notAired => t.subscription_episode_not_aired,
  SubscriptionEpisodeState.notFound => t.subscription_episode_not_found,
  SubscriptionEpisodeState.outOfRange => t.subscription_episode_out_of_range,
};

/// 一集的本地刮削事实。
class SubscriptionEpisodeFact {
  const SubscriptionEpisodeFact({this.airDate, this.inLibrary = false});

  /// `YYYY-MM-DD`；源数据可能残缺（只有年）或没有。
  final String? airDate;
  final bool inLibrary;
}

/// 订阅对应的那一季在本地刮削表里的样子。
class SubscriptionSeasonFacts {
  const SubscriptionSeasonFacts({
    this.episodeCount,
    this.episodes = const <int, SubscriptionEpisodeFact>{},
  });

  final int? episodeCount;
  final Map<int, SubscriptionEpisodeFact> episodes;

  /// 这一季最后一集的集号；null = 不知道。
  int? get lastEpisode {
    int last = episodeCount ?? 0;
    for (final int episode in episodes.keys) {
      if (episode > last) last = episode;
    }
    return last > 0 ? last : null;
  }
}

/// 一格。
class SubscriptionEpisodeCell {
  const SubscriptionEpisodeCell({
    required this.episode,
    required this.state,
    this.season,
    this.item,
    this.job,
  });

  final int episode;

  /// 订阅跨多季时才有，用来在格子上区分；单季为 null。
  final int? season;
  final SubscriptionEpisodeState state;
  final VideoDownloadSubscriptionItemRow? item;
  final VideoDownloadJobRow? job;

  String get label => season == null ? '$episode' : '$season-$episode';
}

/// 跟踪到的一条发布现在的状态。
SubscriptionEpisodeState subscriptionItemState(
  VideoDownloadSubscriptionItemRow item,
  VideoDownloadJobRow? job, {
  bool inLibrary = false,
}) {
  if (inLibrary) return SubscriptionEpisodeState.library;
  switch (item.status) {
    case VideoDownloadSubscriptionItemStatus.processed:
      return SubscriptionEpisodeState.library;
    case VideoDownloadSubscriptionItemStatus.skipped:
      return SubscriptionEpisodeState.skipped;
    case VideoDownloadSubscriptionItemStatus.failed:
      return SubscriptionEpisodeState.failed;
    case VideoDownloadSubscriptionItemStatus.discovered:
      return SubscriptionEpisodeState.queued;
  }
  if (job == null) return SubscriptionEpisodeState.taskRemoved;
  final VideoDownloadJobDisplay display = videoDownloadJobDisplay(job, null);
  return switch (display.status) {
    DownloadTaskStatus.completed => SubscriptionEpisodeState.library,
    DownloadTaskStatus.attention => SubscriptionEpisodeState.failed,
    DownloadTaskStatus.cancelled ||
    DownloadTaskStatus.paused => SubscriptionEpisodeState.paused,
    DownloadTaskStatus.queued => SubscriptionEpisodeState.queued,
    DownloadTaskStatus.active =>
      display.transferring
          ? SubscriptionEpisodeState.downloading
          : SubscriptionEpisodeState.queued,
  };
}

/// 一条订阅的全部格子，按季、集升序。电影与只跟踪到整包的订阅没有格子。
List<SubscriptionEpisodeCell> subscriptionEpisodeCells({
  required VideoDownloadSubscriptionRow subscription,
  required List<VideoDownloadSubscriptionItemRow> items,
  required Map<String, VideoDownloadJobRow> jobs,
  required SubscriptionSeasonFacts? facts,
  required DateTime now,
}) {
  if (subscription.mediaKind == 'movie') {
    return const <SubscriptionEpisodeCell>[];
  }
  final int mainSeason = subscription.season ?? 1;
  final Map<(int, int), VideoDownloadSubscriptionItemRow> tracked =
      <(int, int), VideoDownloadSubscriptionItemRow>{
        for (final VideoDownloadSubscriptionItemRow item in items)
          if (item.episode case final int episode)
            (item.season ?? mainSeason, episode): item,
      };
  final Set<int> seasons = <int>{
    for (final (int season, _) in tracked.keys) season,
  };
  final bool multiSeason = seasons.length > 1;
  final int? total = facts?.lastEpisode;
  final Iterable<int> trackedMain = <int>[
    for (final (int season, int episode) in tracked.keys)
      if (season == mainSeason) episode,
  ];
  int maxTracked = 0;
  int? minTracked;
  for (final int episode in trackedMain) {
    if (episode > maxTracked) maxTracked = episode;
    if (minTracked == null || episode < minTracked) minTracked = episode;
  }
  final int last = total == null || maxTracked > total ? maxTracked : total;
  // 起始集按发布编号记（可能是跨季连续编号），格子按季内编号：对得上才拿它划范围。
  final int? start = subscription.startAfterEpisode;
  final bool rangeUsable =
      start != null &&
      start <= last &&
      (minTracked == null || minTracked >= start);
  final String today =
      '${now.year.toString().padLeft(4, '0')}-'
      '${now.month.toString().padLeft(2, '0')}-'
      '${now.day.toString().padLeft(2, '0')}';

  SubscriptionEpisodeCell cellOf(int season, int episode) {
    final VideoDownloadSubscriptionItemRow? item = tracked[(season, episode)];
    final SubscriptionEpisodeFact? fact = season == mainSeason
        ? facts?.episodes[episode]
        : null;
    final VideoDownloadJobRow? job = item?.jobId == null
        ? null
        : jobs[item!.jobId];
    final String airDate = fact?.airDate ?? '';
    final SubscriptionEpisodeState state = item != null
        ? subscriptionItemState(item, job, inLibrary: fact?.inLibrary ?? false)
        : fact?.inLibrary ?? false
        ? SubscriptionEpisodeState.library
        : rangeUsable && season == mainSeason && episode < start
        ? SubscriptionEpisodeState.outOfRange
        : airDate.length == 10 && airDate.compareTo(today) > 0
        ? SubscriptionEpisodeState.notAired
        : SubscriptionEpisodeState.notFound;
    return SubscriptionEpisodeCell(
      episode: episode,
      season: multiSeason ? season : null,
      state: state,
      item: item,
      job: job,
    );
  }

  final List<(int, int)> keys =
      <(int, int)>{
        for (int episode = 1; episode <= last; episode++) (mainSeason, episode),
        ...tracked.keys,
      }.toList()..sort(
        ((int, int) a, (int, int) b) =>
            a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2),
      );
  return <SubscriptionEpisodeCell>[
    for (final (int season, int episode) in keys) cellOf(season, episode),
  ];
}

/// 左栏的筛选。
enum SubscriptionFilter { all, airing, problem, finished }

/// 已经收齐：单次订阅下到即关，或已知总集数且范围内每一集都在库里。
bool subscriptionFinished(
  VideoDownloadSubscriptionRow subscription,
  List<SubscriptionEpisodeCell> cells,
  SubscriptionSeasonFacts? facts,
) {
  if (subscription.fulfilledAt != null) return true;
  if (facts?.lastEpisode == null || cells.isEmpty) return false;
  return cells.every(
    (SubscriptionEpisodeCell cell) =>
        cell.state == SubscriptionEpisodeState.library ||
        cell.state == SubscriptionEpisodeState.outOfRange,
  );
}

bool subscriptionHasProblem(
  VideoDownloadSubscriptionRow subscription,
  List<SubscriptionEpisodeCell> cells,
) =>
    (subscription.lastError?.trim().isNotEmpty ?? false) ||
    cells.any(
      (SubscriptionEpisodeCell cell) =>
          cell.state == SubscriptionEpisodeState.failed,
    );

bool subscriptionMatchesFilter(
  SubscriptionFilter filter, {
  required VideoDownloadSubscriptionRow subscription,
  required List<SubscriptionEpisodeCell> cells,
  required SubscriptionSeasonFacts? facts,
}) => switch (filter) {
  SubscriptionFilter.all => true,
  SubscriptionFilter.airing =>
    subscription.enabled && !subscriptionFinished(subscription, cells, facts),
  SubscriptionFilter.problem => subscriptionHasProblem(subscription, cells),
  SubscriptionFilter.finished => subscriptionFinished(
    subscription,
    cells,
    facts,
  ),
};

/// 每条订阅对应的那一季在本地刮削表里的事实；没刮削过的不在结果里。只读。
///
/// 作品按订阅自带的刮削源身份找，其次按它入库到的合集找。
Future<Map<String, SubscriptionSeasonFacts>> loadSubscriptionSeasonFacts(
  FushiDatabase database,
  List<VideoDownloadSubscriptionRow> subscriptions,
) async {
  final List<VideoDownloadSubscriptionRow> shows =
      <VideoDownloadSubscriptionRow>[
        for (final VideoDownloadSubscriptionRow subscription in subscriptions)
          if (subscription.mediaKind != 'movie') subscription,
      ];
  ({String provider, String externalId})? identityOf(
    VideoDownloadSubscriptionRow subscription,
  ) => switch ((subscription.metadataProvider, subscription.externalId)) {
    (final String provider, final String externalId) => (
      provider: provider,
      externalId: externalId,
    ),
    _ => null,
  };
  final Map<({String provider, String externalId}), VideoMetadataWorkRow>
  byIdentity = await database.getVideoMetadataWorksByProviderIdentities(
    <({String provider, String externalId})>[
      for (final VideoDownloadSubscriptionRow subscription in shows)
        ?identityOf(subscription),
    ],
  );
  final Map<int, VideoMetadataWorkRow> byCollection =
      <int, VideoMetadataWorkRow>{
        for (final VideoMetadataWorkRow work
            in await database.getVideoMetadataWorksFor(
              collectionIds: <int>{
                for (final VideoDownloadSubscriptionRow subscription in shows)
                  ?subscription.collectionId,
              },
              bookUids: const <String>[],
            ))
          if (work.collectionId case final int collectionId) collectionId: work,
      };
  final Map<String, int> workIds = <String, int>{
    for (final VideoDownloadSubscriptionRow subscription in shows)
      if (byIdentity[identityOf(subscription)] ??
              byCollection[subscription.collectionId]
          case final VideoMetadataWorkRow work)
        subscription.subscriptionId: work.id,
  };
  final Map<int, List<VideoMetadataSeasonEpisodes>> seasonsByWork =
      await database.getVideoMetadataSeasonsWithEpisodesOfWorks(
        workIds.values.toSet(),
      );
  final Map<String, SubscriptionSeasonFacts> out =
      <String, SubscriptionSeasonFacts>{};
  for (final VideoDownloadSubscriptionRow subscription in shows) {
    final int seasonNumber = subscription.season ?? 1;
    final VideoMetadataSeasonEpisodes? match =
        seasonsByWork[workIds[subscription.subscriptionId]]
            ?.where(
              (VideoMetadataSeasonEpisodes s) =>
                  s.season.seasonNumber == seasonNumber,
            )
            .firstOrNull;
    if (match == null) continue;
    out[subscription.subscriptionId] = SubscriptionSeasonFacts(
      episodeCount: match.season.episodeCount,
      episodes: <int, SubscriptionEpisodeFact>{
        for (final VideoMetadataEpisodeRow episode in match.episodes)
          episode.episodeNumber: SubscriptionEpisodeFact(
            airDate: episode.airDate,
            inLibrary: episode.bookUid != null,
          ),
      },
    );
  }
  return out;
}

/// 全部订阅跟踪到的集，按订阅分组；随表变化重发。只读。
Stream<Map<String, List<VideoDownloadSubscriptionItemRow>>>
watchSubscriptionItems(FushiDatabase database) => database
    .select(database.videoDownloadSubscriptionItems)
    .watch()
    .map((List<VideoDownloadSubscriptionItemRow> rows) {
      final Map<String, List<VideoDownloadSubscriptionItemRow>> out =
          <String, List<VideoDownloadSubscriptionItemRow>>{};
      for (final VideoDownloadSubscriptionItemRow row in rows) {
        (out[row.subscriptionId] ??= <VideoDownloadSubscriptionItemRow>[]).add(
          row,
        );
      }
      for (final List<VideoDownloadSubscriptionItemRow> items in out.values) {
        items.sort((
          VideoDownloadSubscriptionItemRow a,
          VideoDownloadSubscriptionItemRow b,
        ) {
          final int bySeason = (a.season ?? 0).compareTo(b.season ?? 0);
          if (bySeason != 0) return bySeason;
          final int byEpisode = (a.episode ?? 0).compareTo(b.episode ?? 0);
          return byEpisode != 0
              ? byEpisode
              : a.discoveredAt.compareTo(b.discoveredAt);
        });
      }
      return out;
    });
