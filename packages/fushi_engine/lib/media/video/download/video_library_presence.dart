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
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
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
  (int, int) canonicalOf(int season, int episode, {(String, int)? clue}) {
    final List<_NumberingAnchor>? anchors =
        _anchorsByClue[clue] ?? _anchorsBySeason[season];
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

/// 解析 `metadataProvider` / `externalId` 这一对身份在本地库的存在情况。
///
/// - [mediaKind] 为电影时没有集可扫（订阅侧用 `movie` 逻辑键判重），但作品
///   身份照查：`inLibrary` / `workId` 对已刮到的剧场版必须为真，否则 AI 下载
///   流程会把库里已有的电影再下一遍。
/// - provider 归一为 [videoIdentityFold]、externalId 归一为 [videoIdentityTrim]（视频
///   元数据身份的唯一口径，与按身份查库的 SQL 表达式同一函数）；归一后任一为空也
///   返回 [VideoLibraryPresence.none]。
/// - 任务扫描与合集扫描的取舍见函数体内注释。
/// - [mainTitles] 是调用方知道的作品正名（订阅 / 任务上记的），[aliases] 是别名；与库里的作品
///   正名一起用来认 `Babylon 5 - 01` 的数字是不是作品名（[WorkNames]），两者不能混传。
Future<VideoLibraryPresence> resolveVideoLibraryPresence(
  FushiDatabase database, {
  required String metadataProvider,
  required String externalId,
  required VideoMetadataMediaKind mediaKind,
  Iterable<String> mainTitles = const <String>[],
  Iterable<String> aliases = const <String>[],
}) async {
  final String provider = videoIdentityFold(metadataProvider);
  final String normalizedExternalId = videoIdentityTrim(externalId);
  if (provider.isEmpty || normalizedExternalId.isEmpty) {
    if (mainTitles.isEmpty && aliases.isEmpty) return VideoLibraryPresence.none;
    return VideoLibraryPresence(
      managedEpisodeKeys: const <String>{},
      releaseSeasons: VideoReleaseSeasons(
        names: WorkNames(
          main: <Iterable<String>>[mainTitles],
          aliases: aliases,
        ),
      ),
    );
  }
  final VideoMetadataWorkRow? work = await database
      .getVideoMetadataWorkByProviderIdentity(
        provider: provider,
        externalId: normalizedExternalId,
      );
  final int? collectionId = work?.collectionId;
  if (mediaKind == VideoMetadataMediaKind.movie) {
    return VideoLibraryPresence(
      workId: work?.id,
      collectionId: collectionId,
      managedEpisodeKeys: const <String>{},
    );
  }

  // 身份查询按 [videoIdentityFold] 两边相等筛（外部 id 大小写不敏感），是这里口径的
  // 超集；外部 id 在这里区分大小写，用同一套函数逐行收窄。
  final Map<String, VideoDownloadJobRow> jobs = <String, VideoDownloadJobRow>{
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobsByMetadataIdentities(
          <({String provider, String externalId})>[
            (provider: provider, externalId: normalizedExternalId),
          ],
        ))
      if (videoIdentityFold(job.metadataProvider ?? '') == provider &&
          videoIdentityTrim(job.externalId ?? '') == normalizedExternalId)
        job.jobId: job,
  };
  final List<VideoDownloadJobFileRow> jobFiles = await database
      .getVideoDownloadJobFilesByJobIds(jobs.keys);

  final WorkNames names = WorkNames(
    main: <Iterable<String>>[
      <String>[?work?.title, ?work?.originalTitle],
      mainTitles,
      <String>[for (final VideoDownloadJobRow job in jobs.values) job.title],
    ],
    aliases: aliases,
  );
  final VideoReleaseSeasons releaseSeasons = VideoReleaseSeasons(names: names);
  final _LibraryNumbering library = await _libraryNumbering(
    database,
    work: work,
    seasons: releaseSeasons,
    releaseNames: <String, String>{
      for (final VideoDownloadJobFileRow file in jobFiles)
        if (file.finalAbsolutePath != null)
          normalizeVideoPath(storedPathNamingText(file.finalAbsolutePath)): p
              .posix
              .basename(file.originalRelativePath.replaceAll(r'\', '/')),
    },
    // 任务记录删掉之后，订阅条目还记着当时下的是哪一条发布。
    releasedAs: <(int, int)>{
      for (final VideoDownloadSubscriptionItemRow item
          in await database.getVideoDownloadSubscriptionItemsByMetadataIdentity(
            provider: provider,
            externalId: normalizedExternalId,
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
    final String lifecycle = jobs[file.jobId]!.lifecycle;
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
    final VideoNameInfo name = parseVideoFilename(
      p.posix.basename(file.originalRelativePath.replaceAll(r'\', '/')),
    );
    final (String, int)? clue = VideoReleaseSeasons.clueOf(name);
    // 任务文件的集号是发布组编号（整理器从种子里的文件名解析）。
    if (clue == null) {
      library.claim(season, episode);
      continue;
    }
    // 季号当时可能是从末尾裸数字读出来的：落在哪一季、现在按名字读是哪一季，都算已有。文件
    // 已经入库绑定的，落在哪一季以绑定为准。
    if (!library.boundPaths.contains(
      normalizeVideoPath(storedPathNamingText(file.finalAbsolutePath)),
    )) {
      library.claim(season, episode);
    }
    library.claim(releaseSeasons.seasonOf(name), episode, clue: clue);
  }

  return VideoLibraryPresence(
    workId: work?.id,
    collectionId: collectionId,
    managedEpisodeKeys: library.keys,
    episodeNumbering: library.numbering,
    releaseSeasons: releaseSeasons,
  );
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
Future<_LibraryNumbering> _libraryNumbering(
  FushiDatabase database, {
  required VideoMetadataWorkRow? work,
  required VideoReleaseSeasons seasons,
  required Map<String, String> releaseNames,
  required Set<(int, int)> releasedAs,
}) async {
  final _LibraryNumbering library = _LibraryNumbering();
  final int? collectionId = work?.collectionId;
  if (work == null || collectionId == null) return library;

  // 已绑定分集的成员只认绑定的规范季集（只绑到特典季的成员不算正片集，也不回落
  // 文件名）；未绑定的成员按文件名解析后经同一份换算。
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
      final List<(int, int)> bound = regularBoundByBookUid[uid] ??=
          <(int, int)>[];
      if (season.seasonNumber > 0 && episode.episodeNumber > 0) {
        bound.add((season.seasonNumber, episode.episodeNumber));
      }
    }
  }
  final List<_LibraryFile> files = <_LibraryFile>[
    for (final VideoBookRow book in await database.getCollectionVideoBooks(
      collectionId,
    ))
      _LibraryFile(
        path: normalizeVideoPath(storedPathNamingText(book.videoPath)),
        releaseName:
            releaseNames[normalizeVideoPath(
              storedPathNamingText(book.videoPath),
            )],
        bound: regularBoundByBookUid[book.bookUid],
      ),
  ];

  // 旧版本把作品名末尾的数字当季号，改名后路径上只剩一个写错的季号。目录里有文件重刮到了第 1 季
  // 的同一集，说明这个目录就是那样来的。
  final Set<(String, int)> misreadDirectories = <(String, int)>{
    for (final _LibraryFile file in files)
      if (file.releaseName == null)
        if (file.pathKey?.statedSeason case final int season
            when season > 1 &&
                file.canonical == (1, file.pathKey!.episode) &&
                seasons.names.endsWithNumber(season))
          (p.posix.dirname(file.path), season),
  };

  /// 旧版本误放的文件：发布名末尾的数字是作品名，文件却在那个数字的季里、集号相同。只按文件认
  /// ——作品真有那一季时，明写季号的文件不受影响。
  bool misplaced(_LibraryFile file) {
    final (int season, int episode)? at =
        file.canonical ?? (file.bound == null ? file.pathKey?.key : null);
    if (at == null) return false;
    if (file.clue case final VideoSeasonHint clue) {
      return at == (clue.season, file.releaseKey!.episode) &&
          !seasons.isSeason(clue.title, clue.season);
    }
    // 当初的发布名记着、又没有末尾裸数字的，季号是明写的。
    if (file.releaseName != null) return false;
    final LocalEpisodeKey? key = file.pathKey;
    final int? season = key?.statedSeason;
    if (key == null || season == null) return false;
    return (at == key.key &&
            releasedAs.contains(key.key) &&
            seasons.names.endsWithNumber(season)) ||
        ((at == key.key || at == (1, key.episode)) &&
            misreadDirectories.contains((p.posix.dirname(file.path), season)));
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
    anchors.add((
      release: (hint == null ? release : release.confirmHint(hint)).key,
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
      // 两种编号都算已有：写着的那一季，和本来的第 1 季。
      final int season = clue?.season ?? file.pathKey!.season;
      library.keys.add(videoEpisodeKey(season, release.episode));
      library.claim(
        1,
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
    final LocalEpisodeKey key = hint == null
        ? release
        : release.confirmHint(hint);
    library.claim(
      key.season,
      key.episode,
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
    required this.bound,
  }) : pathKey = localEpisodeOfPath(path);

  final String path;

  /// 当初的发布文件名；没有下载记录时为 null。
  final String? releaseName;

  /// 绑到的正片集；没绑过分集为 null，只绑到特典时为空。
  final List<(int, int)>? bound;
  final LocalEpisodeKey? pathKey;

  /// 发布名（没有记录时是文件名）末尾的裸数字。
  VideoSeasonHint? get clue => switch (releaseKey?.hint) {
    final VideoSeasonHint hint when hint.fromFileName => hint,
    _ => null,
  };

  /// 文件按发布组的编号是哪一集。整理后的文件名是我们写的；当初的发布名末尾带裸数字时用它，
  /// 别的情况两者编号相同，照旧用路径。
  late final LocalEpisodeKey? releaseKey = switch (releaseName == null
      ? null
      : localEpisodeOfPath(releaseName!)) {
    final LocalEpisodeKey key when key.hint?.fromFileName ?? false => key,
    _ => pathKey,
  };

  /// 绑到的最早一集。
  late final (int, int)? canonical = bound == null || bound!.isEmpty
      ? null
      : bound!.reduce(
          ((int, int) a, (int, int) b) =>
              VideoEpisodeNumbering._compareKeys(a, b) <= 0 ? a : b,
        );
}
