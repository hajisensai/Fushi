/// 「这部作品在本地已经有哪些集」的公共判据。
///
/// 订阅调度器（`video_download_subscription_service.dart`）与 AI 下载流程共用
/// 同一份答案：一集要么已经有下载任务在管它的文件，要么已经作为视频条目入了
/// 作品对应的合集。两边只能问这里，不各自扫一遍任务表 / 合集表再各自解释。
///
/// 语义是**单身份**的：一次调用只回答「某 provider 的某个 externalId」这一对
/// 身份在本地的存在情况。调用方若手上有同一作品的多个跨源 id（AniDB / MAL /
/// TMDB…），自己逐对查再合并，这里不做跨源映射。
library;

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/download/video_release_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoNumberToken;

/// 逻辑集的稳定键，`S01E05` 形态（季 / 集各至少两位补零）。
///
/// 订阅条目的 `logicalItemKey`、下载任务文件的集号判重都用这一个形态。
///
/// **格式冻结**：这是持久键（已落库的订阅条目 / 任务文件靠它判重），与磁盘命名
/// 规则（video_library_naming.dart 的 `videoEpisodeToken`）各自独立，命名规则改了
/// 它也不跟着变；只共用补零 helper [videoNumberToken]。
String videoEpisodeKey(int season, int episode) =>
    'S${videoNumberToken(season)}E${videoNumberToken(episode)}';

final RegExp _episodeKeyEpisodePattern = RegExp(r'E(\d+)$');

/// 一部作品的「发布 / 文件编号 → 规范季集号（资料源编号）」换算。
///
/// 存在判据（[VideoLibraryPresence.managedEpisodeKeys]）只有一个编号空间：规范季集号，
/// 即作品分集绑定上的 `(季, 集)`。发布标题（订阅候选）、下载任务文件、未绑定的库内
/// 文件给出的却是发布组的编号——发布组从 `[00]` 起编、识别词偏移、多季绝对集号时两者
/// 不同。凡是拿发布编号去比存在键的地方，都先经这里换成规范编号。
///
/// 依据只有作品已落库的分集绑定：每个绑定到正片集的库内文件给出一个锚点「文件名
/// 解析出的 (季, 集) → 它绑定到的规范 (季, 集)」。刮削协调器算出的分集覆盖（零起
/// 对齐、识别词偏移、多季绝对集号重定向、AniDB 逐集链接）只经这份绑定落库，这里读的
/// 就是它们的结果，不另写任何一条编号规则。
///
/// 正好落在锚点上的编号取锚点的规范季集；没有锚点的编号（订阅里新发布的下一集、尚未
/// 入库的任务文件）沿用同一季里最近锚点的偏移——先找比它小的最近锚点，没有再找比它
/// 大的；这一季一个锚点都没有时原样返回。
///
/// 已知局限：锚点的「发布编号」取自库内文件名。文件被整理成规范编号重命名后，锚点
/// 退化为恒等，换算也随之恒等。
class VideoEpisodeNumbering {
  const VideoEpisodeNumbering._(this._anchorsBySeason);

  /// 由「发布编号 → 规范编号」锚点建换算；同一发布编号有多个锚点时取规范编号最小的。
  factory VideoEpisodeNumbering.fromAnchors(
    Iterable<({(int, int) release, (int, int) canonical})> anchors,
  ) {
    final Map<(int, int), (int, int)> byRelease = <(int, int), (int, int)>{};
    for (final ({(int, int) release, (int, int) canonical}) anchor in anchors) {
      final (int, int)? current = byRelease[anchor.release];
      if (current == null || _compareKeys(anchor.canonical, current) < 0) {
        byRelease[anchor.release] = anchor.canonical;
      }
    }
    final Map<int, List<_NumberingAnchor>> bySeason =
        <int, List<_NumberingAnchor>>{};
    byRelease.forEach(((int, int) release, (int, int) canonical) {
      (bySeason[release.$1] ??= <_NumberingAnchor>[]).add(
        _NumberingAnchor(release.$2, canonical),
      );
    });
    for (final List<_NumberingAnchor> anchors in bySeason.values) {
      anchors.sort(
        (_NumberingAnchor a, _NumberingAnchor b) =>
            a.releaseEpisode.compareTo(b.releaseEpisode),
      );
    }
    return VideoEpisodeNumbering._(bySeason);
  }

  /// 没有任何绑定：发布编号就是规范编号。
  static const VideoEpisodeNumbering identity = VideoEpisodeNumbering._(
    <int, List<_NumberingAnchor>>{},
  );

  final Map<int, List<_NumberingAnchor>> _anchorsBySeason;

  /// 发布编号 `(season, episode)` 对应的规范 `(季, 集)`。
  (int, int) canonicalOf(int season, int episode) {
    final List<_NumberingAnchor>? anchors = _anchorsBySeason[season];
    if (anchors == null || anchors.isEmpty) return (season, episode);
    _NumberingAnchor? below;
    _NumberingAnchor? above;
    for (final _NumberingAnchor anchor in anchors) {
      if (anchor.releaseEpisode == episode) return anchor.canonical;
      if (anchor.releaseEpisode < episode) {
        below = anchor;
      } else {
        above ??= anchor;
      }
    }
    final _NumberingAnchor nearest = below ?? above!;
    return (
      nearest.canonical.$1,
      episode + nearest.canonical.$2 - nearest.releaseEpisode,
    );
  }

  /// 发布编号换成规范编号后的 [videoEpisodeKey]；换出来不是正片集（集号 ≤ 0）返回 null。
  String? canonicalKeyOf(int season, int episode) {
    final (int canonicalSeason, int canonicalEpisode) = canonicalOf(
      season,
      episode,
    );
    if (canonicalSeason < 0 || canonicalEpisode <= 0) return null;
    return videoEpisodeKey(canonicalSeason, canonicalEpisode);
  }

  static int _compareKeys((int, int) a, (int, int) b) {
    final int bySeason = a.$1.compareTo(b.$1);
    return bySeason != 0 ? bySeason : a.$2.compareTo(b.$2);
  }
}

class _NumberingAnchor {
  const _NumberingAnchor(this.releaseEpisode, this.canonical);

  final int releaseEpisode;
  final (int, int) canonical;
}

/// 一部作品（按单个 provider 身份）在本地库的存在情况。
class VideoLibraryPresence {
  const VideoLibraryPresence({
    this.workId,
    this.collectionId,
    required this.managedEpisodeKeys,
    this.episodeNumbering = VideoEpisodeNumbering.identity,
    this.releaseSeasons = VideoReleaseSeasons.none,
  });

  /// 什么都没有：身份为空、或本地既无任务也无作品。
  static const VideoLibraryPresence none = VideoLibraryPresence(
    managedEpisodeKeys: <String>{},
  );

  /// 命中的 `video_metadata_works.id`；本地没刮到这部作品则为 null。
  final int? workId;

  /// 作品挂着的合集 id；作品未入库（或没刮到）则为 null。
  final int? collectionId;

  /// 已经有人管的集（[videoEpisodeKey] 形态，**规范季集号**）：活跃 / 已完成任务的
  /// 文件 + 合集里的视频条目（已绑定的取绑定的规范季集，未绑定的按文件名解析后经
  /// [episodeNumbering] 换算）。
  final Set<String> managedEpisodeKeys;

  /// 这部作品的发布编号 → 规范编号换算。调用方拿发布标题解析出的集号与
  /// [managedEpisodeKeys] 比之前必须先经它换算。
  final VideoEpisodeNumbering episodeNumbering;

  /// 发布名说的是第几季。取发布编号必须先经它，再交给 [episodeNumbering]。
  final VideoReleaseSeasons releaseSeasons;

  /// 本地已经刮到这部作品（合集或单本都算）。只看作品身份，不看有没有集。
  bool get inLibrary => workId != null;

  /// [managedEpisodeKeys] 里最大的集号（**跨季**）；一集都没有则为 null。
  ///
  /// 键只剥 `E(\d+)`，不区分 `S01E12` 与 `S02E03` 谁在后面；要按季比较用
  /// [highestEpisodeOf]。
  int? get highestEpisode => _highest(managedEpisodeKeys);

  /// 第 [season] 季里最大的集号；这一季一集都没有则为 null。
  int? highestEpisodeOf(int season) {
    final String prefix = 'S${videoNumberToken(season)}E';
    return _highest(
      managedEpisodeKeys.where((String k) => k.startsWith(prefix)),
    );
  }

  static int? _highest(Iterable<String> keys) {
    int? highest;
    for (final String key in keys) {
      final RegExpMatch? match = _episodeKeyEpisodePattern.firstMatch(key);
      if (match == null) continue;
      final int? episode = int.tryParse(match.group(1)!);
      if (episode == null) continue;
      if (highest == null || episode > highest) highest = episode;
    }
    return highest;
  }
}

/// 解析 `metadataProvider` / `externalId` 这一对身份在本地库的存在情况。
///
/// - [mediaKind] 为电影时没有集可扫（订阅侧用 `movie` 逻辑键判重），但作品
///   身份照查：`inLibrary` / `workId` 对已刮到的剧场版必须为真，否则 AI 下载
///   流程会把库里已有的电影再下一遍。
/// - provider 归一为 [videoIdentityFold]、externalId 归一为 [videoIdentityTrim]（视频
///   元数据身份的唯一口径，与按身份查库的 SQL 表达式同一函数）；归一后任一为空也
///   返回 [VideoLibraryPresence.none]。
/// - 任务扫描与合集扫描的取舍见函数体内注释。
/// - [titles] 是调用方知道的作品名（别名、别的语言），与库里的作品名一起用来认
///   `Babylon 5 - 01` 的数字是不是作品名（[VideoReleaseSeasons]）。
Future<VideoLibraryPresence> resolveVideoLibraryPresence(
  FushiDatabase database, {
  required String metadataProvider,
  required String externalId,
  required VideoMetadataMediaKind mediaKind,
  Iterable<String> titles = const <String>[],
}) async {
  final String provider = videoIdentityFold(metadataProvider);
  final String normalizedExternalId = videoIdentityTrim(externalId);
  if (provider.isEmpty || normalizedExternalId.isEmpty) {
    if (titles.isEmpty) return VideoLibraryPresence.none;
    return VideoLibraryPresence(
      managedEpisodeKeys: const <String>{},
      releaseSeasons: VideoReleaseSeasons(titles: titles),
    );
  }
  if (mediaKind == VideoMetadataMediaKind.movie) {
    final VideoMetadataWorkRow? work = await database
        .getVideoMetadataWorkByProviderIdentity(
          provider: provider,
          externalId: normalizedExternalId,
        );
    return VideoLibraryPresence(
      workId: work?.id,
      collectionId: work?.collectionId,
      managedEpisodeKeys: const <String>{},
    );
  }
  final Set<String> result = <String>{};
  // 编号换算先于任务扫描：任务文件的集号是发布组编号，要经作品绑定换成规范编号
  // 才能与合集条目放进同一个集合。
  final VideoMetadataWorkRow? work = await database
      .getVideoMetadataWorkByProviderIdentity(
        provider: provider,
        externalId: normalizedExternalId,
      );
  final int? collectionId = work?.collectionId;
  VideoEpisodeNumbering numbering = VideoEpisodeNumbering.identity;
  final Map<(String, int), bool> verdicts = <(String, int), bool>{};
  final Set<int> occupied = <int>{};
  final List<LocalEpisodeKey> unboundReleaseKeys = <LocalEpisodeKey>[];
  final Set<(String, int)> provenHints = <(String, int)>{};
  if (work != null && collectionId != null) {
    // 已绑定分集的成员只认绑定的规范季集（只绑到特典季的成员不算正片集，也不回落
    // 文件名）；未绑定的成员按文件名解析后经同一份换算。
    final Set<String> boundBookUids = <String>{};
    final Map<String, List<(int, int)>> regularBoundByBookUid =
        <String, List<(int, int)>>{};
    for (final (
          :VideoMetadataSeasonRow season,
          :List<VideoMetadataEpisodeRow> episodes,
        )
        in await database.getVideoMetadataSeasonsWithEpisodes(work.id)) {
      for (final VideoMetadataEpisodeRow episode in episodes) {
        final String? uid = episode.bookUid;
        if (uid == null) continue;
        boundBookUids.add(uid);
        if (season.seasonNumber > 0 && episode.episodeNumber > 0) {
          (regularBoundByBookUid[uid] ??= <(int, int)>[]).add((
            season.seasonNumber,
            episode.episodeNumber,
          ));
        }
      }
    }
    final List<({(int, int) release, (int, int) canonical})> anchors =
        <({(int, int) release, (int, int) canonical})>[];
    for (final VideoBookRow book in await database.getCollectionVideoBooks(
      collectionId,
    )) {
      final LocalEpisodeKey? releaseKey = localEpisodeOfPath(
        storedPathNamingText(book.videoPath),
      );
      if (boundBookUids.contains(book.bookUid)) {
        final List<(int, int)> bound =
            regularBoundByBookUid[book.bookUid] ?? const <(int, int)>[];
        for (final (int season, int episode) in bound) {
          result.add(videoEpisodeKey(season, episode));
          occupied.add(season);
        }
        if (releaseKey != null && bound.isNotEmpty) {
          final (int, int) canonical = bound.reduce(
            ((int, int) a, (int, int) b) =>
                VideoEpisodeNumbering._compareKeys(a, b) <= 0 ? a : b,
          );
          // 路径上还没核对的季号线索，刮削把文件绑到了那一季就是核对过了。
          final VideoSeasonHint? proven = releaseKey.hints
              .where((VideoSeasonHint hint) => hint.season == canonical.$1)
              .firstOrNull;
          if (proven != null) provenHints.add((proven.title, proven.season));
          if (releaseKey.hint case final VideoSeasonHint hint
              when hint.fromFileName) {
            final (String, int) clue = VideoReleaseSeasons.clueKey(
              hint.title,
              hint.season,
            );
            verdicts[clue] =
                (verdicts[clue] ?? false) || hint.season == canonical.$1;
          }
          anchors.add((
            release:
                (proven == null ? releaseKey : releaseKey.confirmHint(proven))
                    .key,
            canonical: canonical,
          ));
        }
        continue;
      }
      if (releaseKey != null) unboundReleaseKeys.add(releaseKey);
    }
    numbering = VideoEpisodeNumbering.fromAnchors(anchors);
  }

  // 身份查询按 [videoIdentityFold] 两边相等筛（外部 id 大小写不敏感），是这里口径的
  // 超集；外部 id 在这里区分大小写，用同一套函数逐行收窄。
  bool sameIdentity(VideoDownloadJobRow job) =>
      videoIdentityFold(job.metadataProvider ?? '') == provider &&
      videoIdentityTrim(job.externalId ?? '') == normalizedExternalId;
  final List<VideoDownloadJobRow> jobs = <VideoDownloadJobRow>[];
  final List<VideoDownloadJobFileRow> jobFiles = <VideoDownloadJobFileRow>[];
  for (final VideoDownloadJobRow job
      in await database.getVideoDownloadJobsByMetadataIdentities(
        <({String provider, String externalId})>[
          (provider: provider, externalId: normalizedExternalId),
        ],
      )) {
    // 只有 active / completed 的任务才算「这一集的文件已经有人管」。
    //
    // 这份判据与订阅侧的 `subscriptionItemStillClaimed` **不同**且有意不同：
    // 那边按「是谁决定不下的」划，cancelled 算数；这边按「文件到底有没有人在
    // 弄」划，cancelled 不算数。needsAttention 归到不算数一侧：它正是订阅这一轮
    // 要恢复的对象（见订阅服务的 `_enqueueItem`），留着它，同一条卡住的任务会
    // 在文件级把自己的订阅条目判成「已经有人管」而走 `_markItemSkipped` —— 那
    // 是个终态写入，此后 `subscriptionItemStillClaimed` 永远返回 true，这一集被
    // 静默判了永久跳过。真正已经入库的集数由上面的 collection items 那一段兜
    // 住，不依赖这里的任务扫描。
    final bool jobOwnsEpisodeFiles =
        job.lifecycle == VideoDownloadJobLifecycle.active ||
        job.lifecycle == VideoDownloadJobLifecycle.completed;
    if (!sameIdentity(job) || !jobOwnsEpisodeFiles) continue;
    jobs.add(job);
    for (final VideoDownloadJobFileRow file
        in await database.getVideoDownloadJobFiles(job.jobId)) {
      if (file.season == null || file.episode == null) continue;
      if (file.status == VideoDownloadJobFileStatus.failed ||
          file.status == VideoDownloadJobFileStatus.skipped) {
        continue;
      }
      jobFiles.add(file);
    }
  }

  final VideoReleaseSeasons releaseSeasons = VideoReleaseSeasons(
    titles: <String>[
      ...titles,
      ?work?.title,
      ?work?.originalTitle,
      for (final VideoDownloadJobRow job in jobs) job.title,
    ],
    verdicts: verdicts,
    occupied: <int>{
      ...occupied,
      for (final LocalEpisodeKey key in unboundReleaseKeys) ?key.statedSeason,
      for (final VideoDownloadJobFileRow file in jobFiles) file.season!,
    },
  );
  void claim(int season, int episode) {
    final String? key = numbering.canonicalKeyOf(season, episode);
    if (key != null) result.add(key);
  }

  for (final LocalEpisodeKey unbound in unboundReleaseKeys) {
    // 目录上的线索只认刮削证明过的；文件名上的与发布名同一判据，免得同名的新发布对不上。
    final VideoSeasonHint? season = unbound.hints
        .where(
          (VideoSeasonHint hint) => hint.fromFileName
              ? releaseSeasons.isSeason(hint.title, hint.season)
              : provenHints.contains((hint.title, hint.season)),
        )
        .firstOrNull;
    final LocalEpisodeKey release = season == null
        ? unbound
        : unbound.confirmHint(season);
    claim(release.season, release.episode);
  }
  for (final VideoDownloadJobFileRow file in jobFiles) {
    // 任务文件的集号是发布组编号（整理器从种子里的文件名解析）。
    claim(file.season!, file.episode!);
    // 当时的季号是从末尾裸数字读出来的：同一个文件现在按哪一季也算已有。
    final VideoNameInfo name = parseVideoFilename(
      file.originalRelativePath.split(RegExp(r'[\\/]')).last,
    );
    if (name.trailingSeason == file.season) {
      claim(releaseSeasons.seasonOf(name), file.episode!);
    }
  }

  return VideoLibraryPresence(
    workId: work?.id,
    collectionId: collectionId,
    managedEpisodeKeys: result,
    episodeNumbering: numbering,
    releaseSeasons: releaseSeasons,
  );
}
