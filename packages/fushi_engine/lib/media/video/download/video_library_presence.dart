/// 「这部作品在本地已经有哪些集」的公共判据。
///
/// 订阅调度器（`video_download_subscription_service.dart`）与 AI 下载流程共用
/// 同一份答案：一集要么已经有下载任务在管它的文件，要么已经作为视频条目入了
/// 作品对应的合集。两边只能问这里，不各自扫一遍任务表 / 合集表再各自解释。
///
/// 语义是**单作品**的：同一部作品可能在不同资料源身份下下过、订过，凭给出的身份认出库里
/// 的作品之后，按它的作品级身份一次查齐（只取与主身份管同样大一块的，见
/// [sameScopeVideoIdentities]）；还没入库的只认调用方给出的那些身份，这里不做跨源映射。
library;

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/discovery/video_discovery_identity.dart'
    show isWholeShowVideoProvider, sameScopeVideoIdentities;
import 'package:fushi_engine/media/video/download/video_release_seasons.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/library/release_file_roles.dart'
    show releaseSharedRoot;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/stored_video_card.dart'
    show videoEntrySeasonOf;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoNumberToken;
import 'package:path/path.dart' as p;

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
/// 作品名末尾带裸数字的发布（`Show 2 - 03`）另按「作品名 + 数字」成组，组内同样沿用偏移：资料把
/// 两季并成一季时（`Show 2 - 01` 绑在 S01E13）光凭季号会和 `Show - 01` 撞在一起。这一组没有锚点
/// 才落回按季的。
///
/// 已知局限：锚点的「发布编号」取自库内文件名。文件被整理成规范编号重命名后，锚点
/// 退化为恒等，换算也随之恒等。
class VideoEpisodeNumbering {
  const VideoEpisodeNumbering._(this._anchorsBySeason, this._anchorsByClue);

  /// 由「发布编号 → 规范编号」锚点建换算；同一发布编号有多个锚点时取规范编号最小的。
  /// [byClue] 是作品名末尾带裸数字的那些，键见 [VideoReleaseSeasons.clueKey]。
  factory VideoEpisodeNumbering.fromAnchors(
    Iterable<({(int, int) release, (int, int) canonical})> anchors, {
    Iterable<({(String, int) clue, int episode, (int, int) canonical})> byClue =
        const <({(String, int) clue, int episode, (int, int) canonical})>[],
  }) => VideoEpisodeNumbering._(
    _grouped(<(int, int, (int, int))>[
      for (final ({(int, int) release, (int, int) canonical}) anchor in anchors)
        (anchor.release.$1, anchor.release.$2, anchor.canonical),
    ]),
    _grouped(<((String, int), int, (int, int))>[
      for (final ({(String, int) clue, int episode, (int, int) canonical})
          anchor
          in byClue)
        (anchor.clue, anchor.episode, anchor.canonical),
    ]),
  );

  static Map<G, List<_NumberingAnchor>> _grouped<G>(
    List<(G, int, (int, int))> anchors,
  ) {
    final Map<G, Map<int, (int, int)>> groups = <G, Map<int, (int, int)>>{};
    for (final (G group, int episode, (int, int) canonical) in anchors) {
      final Map<int, (int, int)> byEpisode = groups[group] ??=
          <int, (int, int)>{};
      final (int, int)? current = byEpisode[episode];
      if (current == null || _compareKeys(canonical, current) < 0) {
        byEpisode[episode] = canonical;
      }
    }
    return <G, List<_NumberingAnchor>>{
      for (final MapEntry<G, Map<int, (int, int)>> group in groups.entries)
        group.key:
            <_NumberingAnchor>[
              for (final MapEntry<int, (int, int)> anchor
                  in group.value.entries)
                _NumberingAnchor(anchor.key, anchor.value),
            ]..sort(
              (_NumberingAnchor a, _NumberingAnchor b) =>
                  a.releaseEpisode.compareTo(b.releaseEpisode),
            ),
    };
  }

  /// 没有任何绑定：发布编号就是规范编号。
  static const VideoEpisodeNumbering identity = VideoEpisodeNumbering._(
    <int, List<_NumberingAnchor>>{},
    <(String, int), List<_NumberingAnchor>>{},
  );

  final Map<int, List<_NumberingAnchor>> _anchorsBySeason;
  final Map<(String, int), List<_NumberingAnchor>> _anchorsByClue;

  /// 发布编号 `(season, episode)` 对应的规范 `(季, 集)`。[clue] 是发布名末尾的裸数字
  /// （[VideoReleaseSeasons.clueOf]），没有时为 null。
  ///
  /// 先找正好是这一集的锚点：同名的，数字就是季号时再加上那一季的；都没有才沿用偏移。
  (int, int) canonicalOf(int season, int episode, {(String, int)? clue}) {
    final List<_NumberingAnchor>? named = _anchorsByClue[clue];
    final List<_NumberingAnchor>? bySeason = _anchorsBySeason[season];
    for (final List<_NumberingAnchor>? group in <List<_NumberingAnchor>?>[
      named,
      if (named == null || clue?.$2 == season) bySeason,
    ]) {
      for (final _NumberingAnchor anchor
          in group ?? const <_NumberingAnchor>[]) {
        if (anchor.releaseEpisode == episode) return anchor.canonical;
      }
    }
    final List<_NumberingAnchor>? anchors = named ?? bySeason;
    if (anchors == null || anchors.isEmpty) return (season, episode);
    _NumberingAnchor? below;
    _NumberingAnchor? above;
    for (final _NumberingAnchor anchor in anchors) {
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
  String? canonicalKeyOf(int season, int episode, {(String, int)? clue}) {
    final (int canonicalSeason, int canonicalEpisode) = canonicalOf(
      season,
      episode,
      clue: clue,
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
    this.releaseSeasons = const VideoReleaseSeasons(),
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

/// 解析一部作品在本地库的存在情况。
///
/// - `metadataProvider` / `externalId` 是主身份；[sameWorkIdentities] 是调用方知道的、同一部
///   作品的别的身份（续作条目带着的整部剧 id 不算，见 `videoDiscoverySameScopeIdentities`）。
/// - [mediaKind] 为电影时没有集可扫（订阅侧用 `movie` 逻辑键判重），但作品
///   身份照查：`inLibrary` / `workId` 对已刮到的剧场版必须为真，否则 AI 下载
///   流程会把库里已有的电影再下一遍。
/// - provider 归一为 [videoIdentityFold]、externalId 归一为 [videoIdentityTrim]（视频
///   元数据身份的唯一口径，与按身份查库的 SQL 表达式同一函数）；归一后任一为空的身份不算，
///   一个身份都没有时只剩名字上的判断。
/// - 任务扫描与合集扫描的取舍见函数体内注释。
/// - [mainTitles] 是调用方知道的作品正名（订阅 / 任务上记的），不要把别名传进来；用来认
///   `Babylon 5 - 01` 的数字是不是作品名（[WorkNames]）。
Future<VideoLibraryPresence> resolveVideoLibraryPresence(
  FushiDatabase database, {
  required String metadataProvider,
  required String externalId,
  required VideoMetadataMediaKind mediaKind,
  Iterable<({String provider, String externalId})> sameWorkIdentities =
      const <({String provider, String externalId})>[],
  Iterable<String> mainTitles = const <String>[],
}) async {
  final Set<({String provider, String externalId})> identities =
      <({String provider, String externalId})>{
        for (final ({String provider, String externalId}) identity
            in <({String provider, String externalId})>[
              (provider: metadataProvider, externalId: externalId),
              ...sameWorkIdentities,
            ])
          if (_normalizedIdentity(identity) case final normalized?) normalized,
      };
  if (identities.isEmpty && mainTitles.isEmpty) {
    return VideoLibraryPresence.none;
  }
  final VideoMetadataWorkRow? work = await database
      .getVideoMetadataWorkByProviderIdentities(identities.toList());
  final int? collectionId = work?.collectionId;
  final List<String> workTitles = <String>[?work?.title, ?work?.originalTitle];
  if (mediaKind == VideoMetadataMediaKind.movie || identities.isEmpty) {
    return VideoLibraryPresence(
      workId: work?.id,
      collectionId: collectionId,
      managedEpisodeKeys: const <String>{},
      releaseSeasons: VideoReleaseSeasons(
        names: WorkNames(main: <Iterable<String>>[workTitles, mainTitles]),
      ),
    );
  }

  final List<VideoMetadataProviderIdentityRow> workIdentities = work == null
      ? const <VideoMetadataProviderIdentityRow>[]
      : await database.getVideoMetadataProviderIdentities(workId: work.id);
  // 续作的作品常由补充资料带上整部剧的 id，那边的下载不是它的集。
  identities.addAll(
    sameScopeVideoIdentities(
      identities.first.provider,
      <({String provider, String externalId})>[
        for (final VideoMetadataProviderIdentityRow row in workIdentities)
          ?_normalizedIdentity((
            provider: row.provider,
            externalId: row.externalId,
          )),
      ],
    ),
  );
  // 身份查询按 [videoIdentityFold] 两边相等筛（外部 id 大小写不敏感），是这里口径的
  // 超集；外部 id 在这里区分大小写，用同一套函数逐行收窄。
  final Map<String, VideoDownloadJobRow> jobs = <String, VideoDownloadJobRow>{
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobsByMetadataIdentities(identities))
      if (identities.contains(
        _normalizedIdentity((
          provider: job.metadataProvider ?? '',
          externalId: job.externalId ?? '',
        )),
      ))
        job.jobId: job,
  };
  final List<VideoMetadataSeasonEpisodes> seasons = work == null
      ? const <VideoMetadataSeasonEpisodes>[]
      : await database.getVideoMetadataSeasonsWithEpisodes(work.id);
  final Map<int, List<VideoMetadataProviderIdentityRow>> seasonIdentities =
      await database.getVideoMetadataIdentitiesOfSeasons(<int>[
        for (final VideoMetadataSeasonEpisodes season in seasons)
          season.season.id,
      ]);
  // 要的是整部剧、任务却挂在某一季自己的条目（AniDB / AniList …）下：季行上记着这个条目是第
  // 几季，那些任务同样在管这部剧的集。任务 id → 它是第几季。
  final Map<String, int> entryJobSeasons = <String, int>{};
  if (isWholeShowVideoProvider(identities.first.provider)) {
    final Map<({String provider, String externalId}), int> entries =
        _seasonOfEntries(<VideoMetadataSeasonRow>[
          for (final VideoMetadataSeasonEpisodes season in seasons)
            season.season,
        ], seasonIdentities);
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobsByMetadataIdentities(
          entries.keys,
        )) {
      final int? season =
          entries[_normalizedIdentity((
            provider: job.metadataProvider ?? '',
            externalId: job.externalId ?? '',
          ))];
      if (season == null || jobs.containsKey(job.jobId)) continue;
      jobs[job.jobId] = job;
      entryJobSeasons[job.jobId] = season;
    }
  }
  final List<VideoDownloadJobFileRow> jobFiles = await database
      .getVideoDownloadJobFilesByJobIds(jobs.keys);
  final List<VideoBookRow> books = collectionId == null
      ? const <VideoBookRow>[]
      : await database.getCollectionVideoBooks(collectionId);
  // 用户给目录指定了季号的文件（逐文件指定过的不算），就算还没重新刮削也按那一季算。
  final Map<String, int> assignedSeasons = await assignedDirectorySeasonsOf(
    database,
    books,
  );
  final List<StoredPath> bookPaths = <StoredPath>[
    for (final VideoBookRow book in books) ?book.videoPath,
  ];
  // 库内文件当初的发布名按路径反查：任务可能挂在作品的别的身份、甚至某一季自己的身份下。
  final Map<StoredPath, String> releaseNames = <StoredPath, String>{
    for (final VideoDownloadJobFileRow file
        in await database.getVideoDownloadJobFilesByFinalPaths(bookPaths))
      file.finalAbsolutePath!: _releaseNameOf(file),
  };
  final Map<StoredPath, AnidbFileIdentityRow> anidbFiles = await database
      .anidbFileIdentitiesByPaths(bookPaths);
  final WorkNames names = WorkNames(
    main: <Iterable<String>>[
      workTitles,
      mainTitles,
      // 某一季条目的任务记的是那一季的名字，不是整部剧的正名。
      <String>[
        for (final VideoDownloadJobRow job in jobs.values)
          if (!entryJobSeasons.containsKey(job.jobId)) job.title,
      ],
    ],
  );
  final _WorkNumbering facts = _WorkNumbering.of(
    names: names,
    ownFileSeasons: _ownFileSeasons(names, books, seasons, assignedSeasons),
    workIdentities: workIdentities,
    seasons: <VideoMetadataSeasonRow>[
      for (final VideoMetadataSeasonEpisodes season in seasons) season.season,
    ],
    seasonIdentities: seasonIdentities,
  );

  final VideoReleaseSeasons releaseSeasons = VideoReleaseSeasons(
    names: names,
    ownSeason: facts.ownSeason,
  );
  final _LibraryNumbering library = _libraryNumbering(
    books: books,
    assignedSeasons: assignedSeasons,
    episodes: seasons,
    seasons: releaseSeasons,
    releaseNames: releaseNames,
    anidbFiles: anidbFiles,
    facts: facts,
    // 任务记录删掉之后，订阅条目还记着当时下的是哪一条发布。
    releasedAs: <(int, int)>{
      for (final VideoDownloadSubscriptionItemRow item
          in await database
              .getVideoDownloadSubscriptionItemsByMetadataIdentities(
                identities,
              ))
        if (item.jobId == null &&
            (item.status == VideoDownloadSubscriptionItemStatus.queued ||
                item.status == VideoDownloadSubscriptionItemStatus.processed))
          if (parseVideoFilename(item.title) case VideoNameInfo(
            :final String series,
            trailingSeason: final int number,
            :final int episode,
          ) when !releaseSeasons.isSeason(series, number))
            (number, episode),
    },
  );

  final AssignedDirectorySeasons directorySeasons =
      await AssignedDirectorySeasons.load(database);
  final Set<StoredPath> libraryPaths = bookPaths.toSet();
  final Map<String, Map<String, int>> packSeasons = _packDirectorySeasons(
    releaseSeasons,
    jobFiles,
  );
  for (final VideoDownloadJobFileRow file in jobFiles) {
    // 只有 active / completed 的任务才算「这一集的文件已经有人管」。
    //
    // 这份判据与订阅侧的 `subscriptionItemStillClaimed` **不同**且有意不同：
    // 那边按「是谁决定不下的」划，cancelled 算数；这边按「文件到底有没有人在
    // 弄」划，cancelled 不算数。needsAttention 归到不算数一侧：它正是订阅这一轮
    // 要恢复的对象（见订阅服务的 `_enqueueItem`），留着它，同一条卡住的任务会
    // 在文件级把自己的订阅条目判成「已经有人管」而走 `_markItemSkipped` —— 那
    // 是个终态写入，此后 `subscriptionItemStillClaimed` 永远返回 true，这一集被
    // 静默判了永久跳过。真正已经入库的集数由合集条目那一段（[_libraryNumbering]）兜
    // 住，不依赖这里的任务扫描。
    final VideoDownloadJobRow job = jobs[file.jobId]!;
    final String lifecycle = job.lifecycle;
    final int? season = file.season;
    final int? episode = file.episode;
    if (season == null ||
        episode == null ||
        file.status == VideoDownloadJobFileStatus.failed ||
        file.status == VideoDownloadJobFileStatus.skipped ||
        (lifecycle != VideoDownloadJobLifecycle.active &&
            lifecycle != VideoDownloadJobLifecycle.completed)) {
      continue;
    }
    // 下载时放在哪一季，被用户后来给目录指定的季号盖过。已经入库的以库里那一条为准。
    if (directorySeasons.seasonOf(file.finalAbsolutePath)
        case final int assigned) {
      if (!libraryPaths.contains(file.finalAbsolutePath) && assigned > 0) {
        library.claim(assigned, episode);
      }
      continue;
    }
    // 某一季自己的条目：集号从那一季的第 1 集编起，整理器放进的季号（多半是第 1 季）是条目自己的。
    if (entryJobSeasons[file.jobId] case final int entrySeason) {
      library.claim(entrySeason, episode);
      continue;
    }
    final VideoNameInfo name = parseVideoFilename(_releaseNameOf(file));
    final (String, int)? clue = VideoReleaseSeasons.clueOf(name);
    // 任务文件的集号是发布组编号（整理器从种子里的文件名解析）。当时放在哪一季算已有；末尾带
    // 裸数字的，季号当时可能是从数字读出来的，文件已经入库绑定就以绑定为准。
    if (clue == null ||
        !library.boundPaths.contains(
          normalizeVideoPath(storedPathNamingText(file.finalAbsolutePath)),
        )) {
      library.claim(season, episode);
    }
    // 明写着季号的不会再变；别的现在该放哪一季，那一季的这一集也算已有。
    if (name.season != null) continue;
    final int? directory = packSeasons[file.jobId]?[file.originalRelativePath];
    // 任务要的季只在整部剧里分得出是哪些集：一季一个条目的，条目的任务下的就是那一季。旧版本
    // 还把末尾的数字当成过任务要的季。
    final int? wanted =
        isWholeShowVideoProvider(job.metadataProvider ?? '') &&
            job.season != clue?.$2
        ? job.season
        : null;
    library.claim(
      releaseSeasons.placedSeasonOf(
        name,
        directory: directory,
        requested: wanted,
      ),
      episode,
      clue: clue,
    );
    // 订阅派的任务，要的季是发布编号换算之后的（`Show - 15` 是 S02E03）：不看它要的季读一遍，换算
    // 出来正是那一季的才算。
    final int unasked = releaseSeasons.placedSeasonOf(
      name,
      directory: directory,
    );
    if (library.numbering.canonicalOf(unasked, episode, clue: clue).$1 ==
        wanted) {
      library.claim(unasked, episode, clue: clue);
    }
  }

  return VideoLibraryPresence(
    workId: work?.id,
    collectionId: collectionId,
    managedEpisodeKeys: library.keys,
    episodeNumbering: library.numbering,
    releaseSeasons: releaseSeasons,
  );
}

/// 一季一个条目的资料源里，哪个条目是第几季（季行上记着的身份）。一个条目记在几季上、或一季在
/// 同一家有几个条目（分割放送，后一半从第 1 集另编）的，集号对不上，不算。
Map<({String provider, String externalId}), int> _seasonOfEntries(
  List<VideoMetadataSeasonRow> seasons,
  Map<int, List<VideoMetadataProviderIdentityRow>> seasonIdentities,
) {
  final Map<({String provider, String externalId}), Set<int>> seasonsOf =
      <({String provider, String externalId}), Set<int>>{};
  final Map<(int, String), Set<String>> entriesOf =
      <(int, String), Set<String>>{};
  for (final VideoMetadataSeasonRow season in seasons) {
    if (season.seasonNumber <= 0) continue;
    for (final VideoMetadataProviderIdentityRow row
        in seasonIdentities[season.id] ??
            const <VideoMetadataProviderIdentityRow>[]) {
      if (isWholeShowVideoProvider(row.provider)) continue;
      final ({String provider, String externalId})? entry = _normalizedIdentity(
        (provider: row.provider, externalId: row.externalId),
      );
      if (entry == null) continue;
      (seasonsOf[entry] ??= <int>{}).add(season.seasonNumber);
      (entriesOf[(season.seasonNumber, entry.provider)] ??= <String>{}).add(
        entry.externalId,
      );
    }
  }
  return <({String provider, String externalId}), int>{
    for (final MapEntry<({String provider, String externalId}), Set<int>> e
        in seasonsOf.entries)
      if (e.value.length == 1 &&
          entriesOf[(e.value.single, e.key.provider)]!.length == 1)
        e.key: e.value.single,
  };
}

/// 两个字段都归一（[videoIdentityFold] / [videoIdentityTrim]）的身份；缺一个就不是身份。
({String provider, String externalId})? _normalizedIdentity(
  ({String provider, String externalId}) identity,
) {
  final String provider = videoIdentityFold(identity.provider);
  final String externalId = videoIdentityTrim(identity.externalId);
  return provider.isEmpty || externalId.isEmpty
      ? null
      : (provider: provider, externalId: externalId);
}

/// 下载文件当初的发布文件名。
String _releaseNameOf(VideoDownloadJobFileRow file) =>
    p.posix.basename(file.originalRelativePath.replaceAll(r'\', '/'));

/// 各任务的多目录合集包里目录写着的季号：任务 id → 文件相对路径 → 季号。
Map<String, Map<String, int>> _packDirectorySeasons(
  VideoReleaseSeasons seasons,
  List<VideoDownloadJobFileRow> files,
) {
  final Map<String, List<VideoDownloadJobFileRow>> byJob =
      <String, List<VideoDownloadJobFileRow>>{};
  for (final VideoDownloadJobFileRow file in files) {
    if (file.kind == 'video' || file.kind == 'extra') {
      (byJob[file.jobId] ??= <VideoDownloadJobFileRow>[]).add(file);
    }
  }
  return <String, Map<String, int>>{
    for (final MapEntry<String, List<VideoDownloadJobFileRow>> job
        in byJob.entries)
      job.key: seasons.directorySeasonsOf(
        releaseEpisodeDirectories(<String>[
          for (final VideoDownloadJobFileRow file in job.value)
            if (file.kind == 'video') file.originalRelativePath,
        ]),
        sharedRoot: releaseSharedRoot(<String>[
          for (final VideoDownloadJobFileRow file in job.value)
            file.originalRelativePath,
        ]),
      ),
  };
}

/// 名字写的就是作品自己的文件（`Babylon 5 - 04`）绑在哪几季。路径上写着它绑的那一季的不算：可能
/// 就是照那个季号绑上的，说明不了作品自己是第几季。
Set<int> _ownFileSeasons(
  WorkNames names,
  List<VideoBookRow> books,
  List<VideoMetadataSeasonEpisodes> seasons,
  Map<String, int> assignedSeasons,
) {
  final Map<String, Set<int>> bound = <String, Set<int>>{};
  for (final VideoMetadataSeasonEpisodes season in seasons) {
    if (season.season.seasonNumber <= 0) continue;
    for (final VideoMetadataEpisodeRow episode in season.episodes) {
      if (episode.bookUid case final String uid) {
        (bound[uid] ??= <int>{}).add(season.season.seasonNumber);
      }
    }
  }
  final VideoReleaseSeasons releases = VideoReleaseSeasons(names: names);
  final Set<int> own = <int>{};
  for (final VideoBookRow book in books) {
    final Set<int>? at = bound[book.bookUid];
    if (at == null) continue;
    final String path = normalizeVideoPath(
      storedPathNamingText(book.videoPath),
    );
    if (!releases.namesWork(parseVideoFilename(p.posix.basename(path)))) {
      continue;
    }
    final int? stated = localEpisodeOfPath(
      path,
      directorySeason: assignedSeasons[book.bookUid],
    )?.statedSeason;
    own.addAll(at.where((int season) => season != stated));
  }
  return own;
}

/// 资料说得出的季号事实，用来核对文件路径上写着的季号。
class _WorkNumbering {
  const _WorkNumbering._({
    required this.anidbIds,
    required this.anidbIdsBySeason,
    required this.listedSeasons,
    required this.ownSeason,
  });

  factory _WorkNumbering.of({
    required WorkNames names,
    required Set<int> ownFileSeasons,
    required List<VideoMetadataProviderIdentityRow> workIdentities,
    required List<VideoMetadataSeasonRow> seasons,
    required Map<int, List<VideoMetadataProviderIdentityRow>> seasonIdentities,
  }) {
    Set<int> anidbOf(Iterable<VideoMetadataProviderIdentityRow> rows) => <int>{
      for (final VideoMetadataProviderIdentityRow row in rows)
        if (row.provider == 'anidb') ?int.tryParse(row.externalId),
    };
    final List<VideoMetadataSeasonRow> regular = <VideoMetadataSeasonRow>[
      for (final VideoMetadataSeasonRow season in seasons)
        if (season.seasonNumber > 0) season,
    ];
    // TMDB 的季表随作品详情一次给全，每一季都带着自己的 id。别的主源一个条目一季，卡片上的
    // 季号是照着文件编的；NFO、分集组来的季没有这个 id：都说明不了「没有那一季」。
    final bool complete =
        regular.isNotEmpty &&
        workIdentities.any(
          (VideoMetadataProviderIdentityRow row) =>
              row.isPrimary && row.provider == 'tmdb',
        ) &&
        regular.every(
          (VideoMetadataSeasonRow season) =>
              (seasonIdentities[season.id] ??
                      const <VideoMetadataProviderIdentityRow>[])
                  .any(
                    (VideoMetadataProviderIdentityRow row) =>
                        row.provider == 'tmdb',
                  ),
        );
    final VideoMetadataProviderIdentityRow? entry = workIdentities
        .where(
          (VideoMetadataProviderIdentityRow row) =>
              row.isPrimary && _entryProviders.contains(row.provider),
        )
        .firstOrNull;
    final int? own = entry == null
        ? null
        : videoEntrySeasonOf(
            <int, String?>{
              for (final VideoMetadataSeasonRow season in regular)
                season.seasonNumber: seasonIdentities[season.id]
                    ?.where(
                      (VideoMetadataProviderIdentityRow row) =>
                          row.provider == entry.provider,
                    )
                    .firstOrNull
                    ?.externalId,
            },
            entry.externalId,
            names,
            holding: ownFileSeasons,
          );
    return _WorkNumbering._(
      ownSeason: own ?? 1,
      anidbIds: anidbOf(workIdentities),
      anidbIdsBySeason: <int, Set<int>>{
        for (final VideoMetadataSeasonRow season in regular)
          season.seasonNumber: anidbOf(
            seasonIdentities[season.id] ??
                const <VideoMetadataProviderIdentityRow>[],
          ),
      },
      listedSeasons: complete
          ? <int>{
              for (final VideoMetadataSeasonRow season in regular)
                season.seasonNumber,
            }
          : null,
    );
  }

  /// 一季一个条目的资料源：作品的 id 是某一季的，季行上记着同一个 id。
  static final Set<String> _entryProviders = <String>{
    VideoMetadataProviderKind.anidb.name,
    VideoMetadataProviderKind.mal.name,
    VideoMetadataProviderKind.anilist.name,
    VideoMetadataProviderKind.bangumi.name,
  };

  /// 作品自己是卡片上的第几季（[videoEntrySeasonOf]）；说不出的按第 1 季。
  final int ownSeason;

  /// 作品自己的 AniDB 条目。
  final Set<int> anidbIds;

  /// 各季的 AniDB 条目。
  final Map<int, Set<int>> anidbIdsBySeason;

  /// 作品一共有哪几季；资料没给全时为 null。
  final Set<int>? listedSeasons;

  /// 路径上写着第 [season] 季的文件，其实是作品自己那一季（[ownSeason]）的：true / false = 说得出，null = 说不出。
  /// [carried] 是作品名里带着这个数字；没带的，季号不会是从名字里来的。
  bool? misread(
    int season,
    AnidbFileIdentityRow? anidb, {
    required bool carried,
  }) {
    final Set<int>? listed = listedSeasons;
    // 资料里真有第 [season] 季，写着的就是它：整部剧只有一个 AniDB 条目时，各季文件的身份都一样。
    if (listed != null && listed.contains(season)) return false;
    // 文件内容查出来的条目比路径可靠。一个条目自己从第 1 集编起，没有季号；卡片把它排成第几季，
    // 可能就是照这个写错的路径排的，所以先看是不是作品自己的条目。
    if (anidb?.anidbAnimeId case final int anime
        when anidbIds.isNotEmpty ||
            anidbIdsBySeason.values.any((Set<int> ids) => ids.isNotEmpty)) {
      return (carried && anidbIds.contains(anime)) ||
          (anidbIdsBySeason[ownSeason]?.contains(anime) ?? false);
    }
    return carried && listed != null && listed.contains(ownSeason)
        ? true
        : null;
  }
}

/// 作品合集里已有的集，与由它们的分集绑定得出的编号换算。
class _LibraryNumbering {
  final Set<String> keys = <String>{};

  /// 绑到了正片集的文件路径（[normalizeVideoPath]）。
  final Set<String> boundPaths = <String>{};
  VideoEpisodeNumbering numbering = VideoEpisodeNumbering.identity;

  /// 发布编号 `(season, episode)` 的那一集已有。
  void claim(int season, int episode, {(String, int)? clue}) {
    final String? key = numbering.canonicalKeyOf(season, episode, clue: clue);
    if (key != null) keys.add(key);
  }
}

/// [releaseNames] 是文件路径 → 它当初的发布文件名（下载任务记着的）；[releasedAs] 是发布名末尾
/// 的数字其实是作品名、只剩订阅条目记着的那些 `(数字, 集)`。
_LibraryNumbering _libraryNumbering({
  required List<VideoBookRow> books,
  required Map<String, int> assignedSeasons,
  required List<VideoMetadataSeasonEpisodes> episodes,
  required VideoReleaseSeasons seasons,
  required Map<StoredPath, String> releaseNames,
  required Map<StoredPath, AnidbFileIdentityRow> anidbFiles,
  required _WorkNumbering facts,
  required Set<(int, int)> releasedAs,
}) {
  final _LibraryNumbering library = _LibraryNumbering();
  // 已绑定分集的成员只认绑定的规范季集（只绑到特典季的成员不算正片集，也不回落
  // 文件名）；未绑定的成员按文件名解析后经同一份换算。
  final Map<String, List<(int, int)>> regularBoundByBookUid =
      <String, List<(int, int)>>{};
  for (final (
        :VideoMetadataSeasonRow season,
        episodes: List<VideoMetadataEpisodeRow> rows,
      )
      in episodes) {
    for (final VideoMetadataEpisodeRow episode in rows) {
      final String? uid = episode.bookUid;
      if (uid == null) continue;
      final List<(int, int)> bound = regularBoundByBookUid[uid] ??=
          <(int, int)>[];
      if (season.seasonNumber > 0 && episode.episodeNumber > 0) {
        bound.add((season.seasonNumber, episode.episodeNumber));
      }
    }
  }
  final List<_LibraryFile> files = <_LibraryFile>[
    for (final VideoBookRow book in books)
      _LibraryFile(
        path: normalizeVideoPath(storedPathNamingText(book.videoPath)),
        releaseName: releaseNames[book.videoPath],
        anidb: anidbFiles[book.videoPath],
        bound: regularBoundByBookUid[book.bookUid],
        assignedSeason: assignedSeasons[book.bookUid],
      ),
  ];

  /// 旧版本把作品名末尾的数字当季号，误放的文件。每个文件只凭自己的依据认，不替同目录的别的
  /// 文件作证——真的第 5 季和误放的可以在同一个目录里。都没有的与真的第 N 季分不出来，按真的算
  /// （BUG-6822 已拍板）。依据：
  ///
  /// 写着的就是作品自己那一季的（条目 `Show 2` 在卡片上是第 2 季）不是误放。
  ///
  /// 1. 发布名（下载任务记着的）末尾的数字是作品名，文件却在那个数字的季里、集号相同；
  /// 2. 路径写着第 N 季，刮削却绑在作品自己那一季的同一集，而作品名里就带着 N；
  /// 3. 任务记录删了，订阅条目还记着那条发布；
  /// 4. 文件的 AniDB 身份、资料的季表（[_WorkNumbering.misread]）。
  bool misplaced(_LibraryFile file) {
    // 用户指定的位置不是误放。
    if (file.assignedSeason != null) return false;
    final (int season, int episode)? at =
        file.canonical ?? (file.bound == null ? file.pathKey?.key : null);
    if (at == null) return false;
    if (file.clue case final VideoSeasonHint clue) {
      return clue.season != seasons.ownSeason &&
          at == (clue.season, file.releaseKey!.episode) &&
          !seasons.isSeason(clue.title, clue.season);
    }
    // 当初的发布名记着、又没有末尾裸数字的，季号是明写的。
    if (file.releaseName != null) return false;
    final LocalEpisodeKey? key = file.pathKey;
    final int? season = key?.statedSeason;
    if (key == null || season == null || season <= 1) return false;
    if (season == seasons.ownSeason) return false;
    if (at == (seasons.ownSeason, key.episode)) {
      return seasons.names.mentions(season);
    }
    if (at != key.key) return false;
    return releasedAs.contains(key.key) ||
        (facts.misread(
              season,
              file.anidb,
              carried: seasons.names.mentions(season),
            ) ??
            false);
  }

  final Set<_LibraryFile> misplacedFiles = files.where(misplaced).toSet();
  final List<({(int, int) release, (int, int) canonical})> anchors =
      <({(int, int) release, (int, int) canonical})>[];
  final List<({(String, int) clue, int episode, (int, int) canonical})> byClue =
      <({(String, int) clue, int episode, (int, int) canonical})>[];
  final Set<(String, int)> provenHints = <(String, int)>{};
  for (final _LibraryFile file in files) {
    final List<(int, int)>? bound = file.bound;
    final (int, int)? canonical = file.canonical;
    if (bound == null || canonical == null) continue;
    library.boundPaths.add(file.path);
    for (final (int season, int episode) in bound) {
      library.keys.add(videoEpisodeKey(season, episode));
    }
    // 误放的位置是我们自己写错的，说明不了发布组怎么编号。
    if (misplacedFiles.contains(file)) continue;
    final LocalEpisodeKey? release = file.releaseKey;
    if (release == null) continue;
    final VideoSeasonHint? clue = file.clue;
    if (clue != null) {
      byClue.add((
        clue: VideoReleaseSeasons.clueKey(clue.title, clue.season),
        episode: release.episode,
        canonical: canonical,
      ));
    }
    // 路径上还没核对的季号线索，刮削把文件绑到了那一季就是核对过了。
    final VideoSeasonHint? proven = release.hints
        .where((VideoSeasonHint hint) => hint.season == canonical.$1)
        .firstOrNull;
    if (proven != null) provenHints.add((proven.title, proven.season));
    final VideoSeasonHint? hint =
        proven ??
        (clue != null &&
                seasons.names.isSeasonNumber(clue.title, clue.season) == true
            ? clue
            : null);
    // 数字是不是季号还说不清、又没绑在那一季：它只说明同名的发布，不说明明写着季号的。
    if (hint == null &&
        clue != null &&
        seasons.isSeason(clue.title, clue.season)) {
      continue;
    }
    // 季号是用户指定的，发布名又没写：说明不了没写季号的发布都是那一季。
    if (file.assignedSeason != null && hint == null && clue != null) continue;
    anchors.add((
      release: hint == null
          ? file.releaseSlot(seasons)!
          : release.confirmHint(hint).key,
      canonical: canonical,
    ));
  }
  library.numbering = VideoEpisodeNumbering.fromAnchors(
    anchors,
    byClue: byClue,
  );

  for (final _LibraryFile file in files) {
    final LocalEpisodeKey? release = file.releaseKey;
    if (release == null) continue;
    final VideoSeasonHint? clue = file.clue;
    if (misplacedFiles.contains(file)) {
      // 两种编号都算已有：写着的那一季，和作品自己的那一季。
      final int season = clue?.season ?? file.pathKey!.season;
      library.keys.add(videoEpisodeKey(season, release.episode));
      library.claim(
        seasons.ownSeason,
        release.episode,
        clue: clue == null
            ? null
            : VideoReleaseSeasons.clueKey(clue.title, clue.season),
      );
      continue;
    }
    if (file.bound != null) continue;
    // 目录上的线索只认刮削证明过的；文件名上的与发布名同一判据，免得同名的新发布对不上。
    final VideoSeasonHint? hint = release.hints
        .where(
          (VideoSeasonHint hint) => hint.fromFileName
              ? seasons.isSeason(hint.title, hint.season)
              : provenHints.contains((hint.title, hint.season)),
        )
        .firstOrNull;
    final (int season, int episode) = hint == null
        ? file.releaseSlot(seasons)!
        : release.confirmHint(hint).key;
    library.claim(
      season,
      episode,
      clue: clue == null
          ? null
          : VideoReleaseSeasons.clueKey(clue.title, clue.season),
    );
  }
  return library;
}

/// 合集里的一个文件，带着判断它是哪一集要用的各种写法。
class _LibraryFile {
  _LibraryFile({
    required this.path,
    required this.releaseName,
    required this.anidb,
    required List<(int, int)>? bound,
    required this.assignedSeason,
  }) : pathKey = localEpisodeOfPath(path, directorySeason: assignedSeason) {
    this.bound = _boundWithin(assignedSeason, bound, pathKey);
  }

  /// 指定了季号的，绑在别的季上的旧结论不算；那一季里还没有绑定的按文件名上的集号算。第 0 季
  /// 不是正片，没有。
  static List<(int, int)>? _boundWithin(
    int? season,
    List<(int, int)>? bound,
    LocalEpisodeKey? pathKey,
  ) {
    if (season == null) return bound;
    final List<(int, int)> within = <(int, int)>[
      for (final (int, int) slot in bound ?? const <(int, int)>[])
        if (slot.$1 == season) slot,
    ];
    if (within.isNotEmpty || season <= 0 || pathKey == null) return within;
    return pathKey.episode > 0 ? <(int, int)>[pathKey.key] : within;
  }

  final String path;

  /// 当初的发布文件名；没有下载记录时为 null。
  final String? releaseName;

  /// 文件内容在 AniDB 是哪一集；没查过为 null。
  final AnidbFileIdentityRow? anidb;

  /// 绑到的正片集；没绑过分集为 null，只绑到特典时为空。
  late final List<(int, int)>? bound;

  /// 用户给所在目录指定的季号（没有逐文件指定时）；没有为 null。
  final int? assignedSeason;
  final LocalEpisodeKey? pathKey;

  /// 发布名（没有记录时是文件名）末尾的裸数字。
  VideoSeasonHint? get clue => switch (releaseKey?.hint) {
    final VideoSeasonHint hint when hint.fromFileName => hint,
    _ => null,
  };

  /// 文件按发布组的编号是哪一集。整理后的文件名是我们写的；当初的发布名末尾带裸数字时用它，
  /// 别的情况两者编号相同，照旧用路径。
  ///
  /// 指定了季号的路径键不再带文件名上的线索，没有发布名时从文件名上补回来。
  late final LocalEpisodeKey? releaseKey = switch (switch (releaseName ??
      (assignedSeason == null ? null : p.posix.basename(path))) {
    final String name => localEpisodeOfPath(name, directorySeason: null),
    null => null,
  }) {
    final LocalEpisodeKey key when key.hint?.fromFileName ?? false => key,
    _ => pathKey,
  };

  /// [releaseKey] 的编号，季号没写的与发布名同一口径（[VideoReleaseSeasons.seasonOf]），免得同名
  /// 的新发布对不上。
  (int, int)? releaseSlot(VideoReleaseSeasons seasons) {
    final LocalEpisodeKey? key = releaseKey;
    if (key == null || key.statedSeason != null || seasons.ownSeason == 1) {
      return key?.key;
    }
    return (
      seasons.seasonOf(
        parseVideoFilename(
          identical(key, pathKey) ? p.posix.basename(path) : releaseName!,
        ),
      ),
      key.episode,
    );
  }

  /// 绑到的最早一集。
  late final (int, int)? canonical = bound == null || bound!.isEmpty
      ? null
      : bound!.reduce(
          ((int, int) a, (int, int) b) =>
              VideoEpisodeNumbering._compareKeys(a, b) <= 0 ? a : b,
        );
}
