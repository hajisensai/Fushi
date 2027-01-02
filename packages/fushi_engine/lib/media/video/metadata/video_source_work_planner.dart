import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/bluray/bluray_disc_extras.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath, isDiscStreamFilePath;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_local_extra_classifier.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_engine/media/video/metadata/video_web_download_classifier.dart';
import 'package:fushi_engine/media/video/scraper/collection_member_policy.dart'
    show multiMemberCollectionIdByVideoUid;
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

/// 一个来源内的作品刮削单元。
///
/// 多成员合集只匹配一次，成员仍保持独立 [VideoBookRow]，后续按季集号写分集资料与
/// sidecar；不属于多成员合集的视频保持独立电影候选。混来源合集只携带当前来源成员，
/// 从数据入口上保证“刮削来源 A”不会写来源 B 的路径。
class VideoSourceScrapeWork {
  const VideoSourceScrapeWork({
    required this.source,
    required this.title,
    required this.members,
    this.collection,
  });

  /// 作品所属的扫描来源。计划器产出的单元恒非 null；**null 只出现在不经计划器
  /// 的元数据写入目标**（互联 7b 回写 / 7c 客户端同步，`resolveMetadataWorkTarget`）
  /// ——那条路只走 `VideoMetadataDatabaseStore.apply`，它不读来源；任何要真的去
  /// 刮（`scrapeSource`）的入口都要求非 null。
  final SourceLibraryRow? source;
  final MediaCollectionRow? collection;
  final String title;
  final List<VideoBookRow> members;

  bool get isEpisodic => collection != null;

  String get stableKey => collection == null
      ? 'book:${members.single.bookUid}'
      : 'collection:${collection!.id}';

  /// 标题本身是否携带可识别的作品信息。
  ///
  /// 「特典 S00E01」「S01E02」这类条目标题只是集号标签：单独一个没进合集的
  /// 集号文件（BUG-2001）拿它去资料源搜索必然失败，而按目录名候选反查又会把
  /// 特典误绑成正片作品。这类作品仍进计划（用户可在待确认队列里手动指定），
  /// 但自动补刮不该反复对它做注定失败或注定误绑的尝试。
  bool get hasIdentifiableTitle => !_bareEpisodeLabel.hasMatch(title.trim());

  /// 纯集号标签：可选的「特典/SP/OVA/Special/Extra」前缀 + SxxEyy，别无其他。
  static final RegExp _bareEpisodeLabel = RegExp(
    r'^(?:特典|SP|OVA|Special|Extras?)?[\s._-]*S\d{1,3}E\d{1,4}$',
    caseSensitive: false,
  );
}

/// [VideoSourceWorkPlanner.plan] 会不会为 [source] 产出作品单元：只有视频来源，
/// 且不是目录分组模式（目录模式按导入目录组织，不按作品识别），也不是「仅此一次」
/// 导入的临时行（[isOneShotImportSource]：扫完即删，它的视频在行删掉后归无来源
/// 范围刮削）。无来源范围（[sourcelessLocalVideoScrapeScope]）的目录模式按视频
/// 自己记下的分组判（[videoBookInScrapeScope]）。
bool videoSourcePlansScrapeWorks(SourceLibraryRow source) =>
    source.mediaKind == SourceLibraryKind.video.dbValue &&
    source.videoGroupingMode != 'folder' &&
    !isOneShotImportSource(source);

/// [VideoSourceWorkPlanner.plan] 会不会把 [book] 放进某个作品单元：NCOP/NCED/
/// 预告/花絮仍是 VideoBook，但不是可独立识别的作品；纯音频（原声专辑曲目等）
/// 同理——拿曲名去动画资料源搜只会失败或误绑，封面走同目录专辑封面。yt-dlp
/// 默认命名下载的 YouTube 视频（`标题 [videoId].ext`）也没有资料源作品身份，
/// 不进计划（[isYtDlpYoutubeDownloadPath]）。原盘内部的流文件（`BDMV/STREAM/
/// 00002.m2ts`，BUG-4245 修复前逐文件入库留下的行）同理：文件名只是片段号，盘由
/// 它的标题代表，各自当一部作品只会堆出一串认不出的「待确认」（BUG-5280）。
bool videoBookJoinsScrapePlan(VideoBookRow book) =>
    !isAudioOnlyMediaPath(rootRegistry.localPathOrEmpty(book.videoPath)) &&
    classifyLocalVideoExtra(rootRegistry.localPathOrEmpty(book.videoPath)) ==
        null &&
    !isYtDlpYoutubeDownloadPath(
      rootRegistry.localPathOrEmpty(book.videoPath),
    ) &&
    !isDiscStreamFilePath(rootRegistry.localPathOrEmpty(book.videoPath));

/// 合集成员 [book] 是不是合集那部作品的一集：文件名解得出集号，或是原盘标题（盘合集整体
/// 是一部作品，成员名是 `00001.mpls` / `TITLE_01.dvdtitle`，按文件名解集号要么解不出、
/// 要么把播放列表号当集号，BUG-4245）。
///
/// 不是的成员（放在剧集合集里的剧场版、解不出集号的文件）自成一部作品，资料挂在它自己
/// 名下：合集建档、同步落库都不动它的作品行。计划器与作品库按这一份判据分。
bool videoBookBelongsToCollectionWork(VideoBookRow book) =>
    isDiscMemberPath(rootRegistry.localPathOrEmpty(book.videoPath)) ||
    parseVideoFilename(
          p.basename(storedPathNamingText(book.videoPath)),
        ).episode !=
        null;

/// [VideoSourceWorkPlanner.plan] 要读的三张表的一次性快照。合集与成员只取含库内
/// 视频的那些（[FushiDatabase.getCollectionItemsOfLibraryVideos]）：计划只为库内
/// 视频归组，别的合集（媒体服务器镜像的播放列表）贡献不了任何一条。
///
/// 计划只按 `sourceId` 过滤、按合集归组，三张表与来源无关；一轮里要规划多个
/// 来源的调用方（后台补刮的待确认清单）读一次、每个来源复用，而不是每个来源
/// 各读三次整表。快照只在一轮计划内有效，不跨轮缓存。
class VideoLibraryPlanSnapshot {
  const VideoLibraryPlanSnapshot({
    required this.books,
    required this.collectionItems,
    required this.collections,
  });

  final List<VideoBookRow> books;
  final List<MediaCollectionItemRow> collectionItems;
  final List<MediaCollectionRow> collections;

  static Future<VideoLibraryPlanSnapshot> load(FushiDatabase database) async =>
      VideoLibraryPlanSnapshot(
        books: await database.allVideoBooks(),
        collectionItems: await database.getCollectionItemsOfLibraryVideos(),
        collections: await database.getCollectionsOfLibraryVideos(),
      );
}

/// 全库的「视频 uid → 所属作品合集 id」（与 [VideoSourceWorkPlanner] 同一口径：
/// 目录合集不算，成员数 ≥2 才算）。
Future<Map<String, int>> primaryVideoWorkCollections(FushiDatabase db) async {
  final Set<int> folderCollections = <int>{
    for (final MediaCollectionRow c in await db.getAllMediaCollections())
      if (c.sourceFolderPath != null) c.id,
  };
  return multiMemberCollectionIdByVideoUid(<MediaCollectionItemRow>[
    for (final MediaCollectionItemRow item in await db.getAllCollectionItems())
      if (!folderCollections.contains(item.collectionId)) item,
  ]);
}

/// 规划时达到该视频数即转入后台 isolate（`computeWithRoots`），避免大库文件名规则解析阻塞 UI。
const int _kBackgroundPlanBookThreshold = 32;

/// 传给后台 isolate 的纯数据规划输入（不含 Drift 行与数据库句柄）。
typedef _PlannerBookInput = ({
  int index,
  String bookUid,
  String localPath,
  String namingText,
  int? collectionId,
  int? assignedSeason,
  int? assignedEpisode,
});

typedef _PlannerInput = ({
  List<_PlannerBookInput> books,
  Set<String> discExtraPaths,
  Set<String> archivedExtras,
});

typedef _PlannerOutput = ({
  List<int> standaloneIndices,
  Map<int, List<int>> groupedByCollection,
  Set<int> mixedCandidateCollectionIds,
});

/// 顶层纯函数：在后台 isolate（或小库就地）完成过滤、整批 FFI 文件名解析与混装清单结构判定。
_PlannerOutput _computeVideoSourceWorkPlan(_PlannerInput input) {
  final List<_PlannerBookInput> joining = <_PlannerBookInput>[];
  for (final _PlannerBookInput book in input.books) {
    if (isAudioOnlyMediaPath(book.localPath) ||
        classifyLocalVideoExtra(book.localPath) != null ||
        isYtDlpYoutubeDownloadPath(book.localPath) ||
        isDiscStreamFilePath(book.localPath)) {
      continue;
    }
    if (input.discExtraPaths.contains(normalizeVideoPath(book.localPath))) {
      continue;
    }
    if (input.archivedExtras.contains(book.bookUid)) continue;
    joining.add(book);
  }

  // 合集成员「是否解得出集号」整批跨一次 FFI，避免逐文件调用 parseVideoFilename。
  final List<int> toParsePositions = <int>[];
  final List<String> toParseBasenames = <String>[];
  for (int i = 0; i < joining.length; i++) {
    final _PlannerBookInput book = joining[i];
    if (book.collectionId == null || isDiscMemberPath(book.localPath)) continue;
    toParsePositions.add(i);
    toParseBasenames.add(p.basename(book.namingText));
  }
  final List<bool> belongsToCollection = List<bool>.filled(
    joining.length,
    false,
  );
  if (toParseBasenames.isNotEmpty) {
    final List<VideoNameInfo> parsed = parseVideoFilenames(toParseBasenames);
    for (int k = 0; k < toParsePositions.length; k++) {
      belongsToCollection[toParsePositions[k]] = parsed[k].episode != null;
    }
  }

  final List<int> standalone = <int>[];
  final Map<int, List<int>> grouped = <int, List<int>>{};
  for (int i = 0; i < joining.length; i++) {
    final _PlannerBookInput book = joining[i];
    final int? collectionId = book.collectionId;
    if (collectionId == null ||
        (!isDiscMemberPath(book.localPath) && !belongsToCollection[i])) {
      standalone.add(book.index);
      continue;
    }
    grouped.putIfAbsent(collectionId, () => <int>[]).add(book.index);
  }

  // 批量解析所有非原盘多成员合集里可能用到的父目录名，用于 `_workRootDirectoryOf`。
  final List<int> nonDiscMultiCollections = <int>[];
  final Set<String> candidateSeasonDirs = <String>{};
  for (final MapEntry<int, List<int>> entry in grouped.entries) {
    if (entry.value.length < 2) continue;
    final bool hasDiscMember = entry.value.any(
      (int idx) => isDiscMemberPath(input.books[idx].localPath),
    );
    if (hasDiscMember) continue;
    nonDiscMultiCollections.add(entry.key);
    for (final int idx in entry.value) {
      final String? parentDir = _candidateSeasonParentSegment(
        input.books[idx].localPath,
      );
      if (parentDir != null) candidateSeasonDirs.add(parentDir);
    }
  }

  final Map<String, bool> pureSeasonDirByName = <String, bool>{};
  if (candidateSeasonDirs.isNotEmpty) {
    final List<String> names = candidateSeasonDirs.toList(growable: false);
    final List<ParsedMediaName> parsedDirs = FilenameParser.parseAll(names);
    for (int i = 0; i < names.length; i++) {
      pureSeasonDirByName[names[i]] =
          parsedDirs[i].season != null && parsedDirs[i].title.trim().isEmpty;
    }
  }

  final Set<int> mixedCandidates = <int>{};
  for (final int collectionId in nonDiscMultiCollections) {
    final List<int> memberIndices = grouped[collectionId]!;
    if (_membersAreDifferentWorksFast(
      memberIndices,
      input.books,
      pureSeasonDirByName,
    )) {
      mixedCandidates.add(collectionId);
    }
  }

  return (
    standaloneIndices: standalone,
    groupedByCollection: grouped,
    mixedCandidateCollectionIds: mixedCandidates,
  );
}

List<String> _splitPathSegments(String path) => path
    .split(RegExp(r'[\\/]+'))
    .map((String s) => s.trim())
    .where((String s) => s.isNotEmpty)
    .toList(growable: false);

String _decodePathSegment(String path, String segment) {
  if (!path.startsWith('http://') && !path.startsWith('https://')) {
    return segment;
  }
  try {
    return Uri.decodeComponent(segment);
  } catch (_) {
    return segment;
  }
}

/// 当路径至少有 3 段时，返回待判定「是否纯季目录」的父目录名（与 [videoWorkRootDirectory] 同口径）。
String? _candidateSeasonParentSegment(String path) {
  final List<String> segments = _splitPathSegments(path);
  if (segments.length < 3) return null;
  return _decodePathSegment(path, segments[segments.length - 2]);
}

String _workRootDirectoryWithCache(
  String path,
  Map<String, bool> pureSeasonDirByName,
) {
  final List<String> segments = _splitPathSegments(path);
  if (segments.length < 2) return '';
  int end = segments.length - 1;
  if (end >= 2) {
    final String parent = _decodePathSegment(path, segments[end - 1]);
    if (pureSeasonDirByName[parent] ?? false) end -= 1;
  }
  return segments
      .sublist(0, end)
      .map((String s) => _decodePathSegment(path, s))
      .join('/')
      .toLowerCase();
}

/// 与旧 [_membersAreDifferentWorks] 同判据：先检查全部成员是否根目录两两不同（同根直接早退，
/// 无需解析集位），全不同再检查是否存在 (季, 集) 冲突。
bool _membersAreDifferentWorksFast(
  List<int> memberIndices,
  List<_PlannerBookInput> books,
  Map<String, bool> pureSeasonDirByName,
) {
  if (memberIndices.length < 2) return false;
  final Set<String> roots = <String>{};
  for (final int idx in memberIndices) {
    if (!roots.add(
      _workRootDirectoryWithCache(books[idx].localPath, pureSeasonDirByName),
    )) {
      return false;
    }
  }
  final Set<(int, int)> slots = <(int, int)>{};
  for (final int idx in memberIndices) {
    final _PlannerBookInput member = books[idx];
    final VideoNameInfo info = parseVideoPath(
      member.localPath,
      directorySeason: member.assignedSeason,
    );
    final int? episode = member.assignedEpisode ?? info.episode;
    if (episode == null) continue;
    final int season = member.assignedSeason ?? info.season ?? 1;
    if (!slots.add((season, episode))) return true;
  }
  return false;
}

/// 从已入库的 `sourceId` 与合集成员关系生成按作品去重的刮削计划。
class VideoSourceWorkPlanner {
  const VideoSourceWorkPlanner(this._database);

  final FushiDatabase _database;

  /// 已归档、盘上又读不出划分的原盘特典（镜像形态的盘归档后整个 `.iso` 都没了）：沿用归档
  /// 前索引器挂好的绑定，仍当特典，不各自变成一部作品去识别。
  Future<Set<String>> _archivedDiscExtras(
    List<VideoBookRow> books,
    Map<String, String> discExtras,
  ) async {
    final List<String> candidates = <String>[
      for (final VideoBookRow book in books)
        if (book.archivedAt != null)
          if (rootRegistry.localPathOrEmpty(book.videoPath)
              case final String path
              when isDiscMemberPath(path) &&
                  !discExtras.containsKey(normalizeVideoPath(path)))
            book.bookUid,
    ];
    return <String>{
      for (final String uid in candidates)
        if ((await _database.getVideoMetadataExtraByBook(uid))?.sourceKind ==
            'local')
          uid,
    };
  }

  /// [source] 也可以是无来源范围（[sourcelessLocalVideoScrapeScope]），此时规划
  /// `sourceId` 为 NULL 的本机视频。
  ///
  /// [snapshot] 省略时自己读三张表（单来源调用方）；传入时不再读这三张表。
  /// [discExtras] / [assignedDirectories] 同样支持调用方复用已读快照，避免重复 IO / SQL。
  Future<List<VideoSourceScrapeWork>> plan(
    SourceLibraryRow source, {
    VideoLibraryPlanSnapshot? snapshot,
    Map<String, String>? discExtras,
    Map<String, (int, int?)>? assignedDirectories,
  }) async {
    if (!videoSourcePlansScrapeWorks(source)) {
      return const <VideoSourceScrapeWork>[];
    }

    final List<VideoBookRow> sourceBooks =
        (snapshot?.books ?? await _database.allVideoBooks())
            .where((VideoBookRow row) => videoBookInScrapeScope(row, source))
            .toList(growable: false);
    if (sourceBooks.isEmpty) return const <VideoSourceScrapeWork>[];
    final Map<String, (int, int?)> assigned =
        assignedDirectories ??
        await episodesInAssignedDirectories(_database, sourceBooks);
    // 蓝光盘的特典（正片集合之外、远短于正片的标题，以及没被选成标题的播放
    // 列表）：盘名就是片名，各自拿去识别只会把制作特辑认成整部电影。正片不在库时
    // 最长的那条特典顶上、照常进计划（[discMemberExtras]）。
    final Map<String, String> resolvedDiscExtras =
        discExtras ??
        await discMemberExtras(
          sourceBooks.map(
            (VideoBookRow row) => rootRegistry.localPathOrEmpty(row.videoPath),
          ),
        );

    final Set<String> archivedExtras = await _archivedDiscExtras(
      sourceBooks,
      resolvedDiscExtras,
    );

    final List<MediaCollectionItemRow> allItems =
        snapshot?.collectionItems ??
        await _database.getCollectionItemsOfLibraryVideos();
    final Map<int, MediaCollectionRow> collections = <int, MediaCollectionRow>{
      for (final MediaCollectionRow row
          in snapshot?.collections ??
              await _database.getCollectionsOfLibraryVideos())
        row.id: row,
    };
    // 目录合集是用户组织容器，切回作品模式后仍保留，但不能充当动画身份。
    final Map<String, int> primaryCollections =
        multiMemberCollectionIdByVideoUid(<MediaCollectionItemRow>[
          for (final MediaCollectionItemRow item in allItems)
            if (collections[item.collectionId]?.sourceFolderPath == null) item,
        ]);

    final _PlannerInput input = (
      books: <_PlannerBookInput>[
        for (int i = 0; i < sourceBooks.length; i++)
          (
            index: i,
            bookUid: sourceBooks[i].bookUid,
            localPath: rootRegistry.localPathOrEmpty(sourceBooks[i].videoPath),
            namingText: storedPathNamingText(sourceBooks[i].videoPath),
            collectionId: switch (primaryCollections[sourceBooks[i].bookUid]) {
              final int cid when collections.containsKey(cid) => cid,
              _ => null,
            },
            assignedSeason: assigned[sourceBooks[i].bookUid]?.$1,
            assignedEpisode: assigned[sourceBooks[i].bookUid]?.$2,
          ),
      ],
      discExtraPaths: resolvedDiscExtras.keys.toSet(),
      archivedExtras: archivedExtras,
    );

    final _PlannerOutput planned =
        sourceBooks.length >= _kBackgroundPlanBookThreshold
        ? await computeWithRoots(
            _computeVideoSourceWorkPlan,
            input,
            debugName: 'video-work-plan',
          )
        : _computeVideoSourceWorkPlan(input);

    final List<VideoSourceScrapeWork> result = <VideoSourceScrapeWork>[
      for (final int idx in planned.standaloneIndices)
        VideoSourceScrapeWork(
          source: source,
          title: sourceBooks[idx].title,
          members: <VideoBookRow>[sourceBooks[idx]],
        ),
    ];

    final Map<(int, String), int> sortIndex = <(int, String), int>{
      for (final MediaCollectionItemRow item in allItems)
        (item.collectionId, item.entryKey): item.sortIndex,
    };
    for (final MapEntry<int, List<int>> entry
        in planned.groupedByCollection.entries) {
      final MediaCollectionRow collection = collections[entry.key]!;
      final List<VideoBookRow> members = <VideoBookRow>[
        for (final int idx in entry.value) sourceBooks[idx],
      ];
      // 盘合集按盘上的标题顺序（入库时就按标题序写进合集，见
      // `DiscLibraryImporter`），不按路径字典序（`MYGO_10` 会排到 `MYGO_2` 前面）；
      // 其余合集沿用路径序。
      final bool discWork = members.every(
        (VideoBookRow book) =>
            isDiscMemberPath(rootRegistry.localPathOrEmpty(book.videoPath)),
      );
      // 盘合集里混着用户自己加进来的普通视频（BUG-5391）：仍是这部作品，按合集顺序
      // 排、不按「装着不同作品的清单」拆开。
      final bool hasDiscMember = members.any(
        (VideoBookRow book) =>
            isDiscMemberPath(rootRegistry.localPathOrEmpty(book.videoPath)),
      );
      if (discWork && members.length == 1) {
        // 电影盘：盘合集里除正片外的标题都是特典（[discMemberExtras] 已剔除），
        // 剩下的唯一正片就是这部电影本身，与修前同形（书作品），特典挂在它下面。
        final VideoBookRow book = members.single;
        result.add(
          VideoSourceScrapeWork(
            source: source,
            title: book.title,
            members: <VideoBookRow>[book],
          ),
        );
        continue;
      }
      if (!hasDiscMember &&
          planned.mixedCandidateCollectionIds.contains(collection.id) &&
          !await _collectionHasIdentity(collection.id)) {
        // 清单合集装的是几部不同的作品（「剧场版合集」「观看顺序」这类 m3u8：
        // 成员各在自己的作品目录、集位撞车）。把整个合集当一部作品去认，只能
        // 得到「候选都不像」的待确认；各成员各自识别才对得上（BUG-4696）。合集
        // 本身不动，它仍是用户的播放清单。合集上已记着作品身份（用户确认 / 已
        // 刮过）时那份身份优先，不按推断拆开绕过它。
        for (final VideoBookRow book in members) {
          result.add(
            VideoSourceScrapeWork(
              source: source,
              title: book.title,
              members: <VideoBookRow>[book],
            ),
          );
        }
        continue;
      }
      members.sort((VideoBookRow a, VideoBookRow b) {
        if (hasDiscMember) {
          final int byIndex = (sortIndex[(entry.key, a.bookUid)] ?? 0)
              .compareTo(sortIndex[(entry.key, b.bookUid)] ?? 0);
          if (byIndex != 0) return byIndex;
        }
        return rootRegistry
            .localPathOrEmpty(a.videoPath)
            .toLowerCase()
            .compareTo(
              rootRegistry.localPathOrEmpty(b.videoPath).toLowerCase(),
            );
      });
      result.add(
        VideoSourceScrapeWork(
          source: source,
          collection: collection,
          title: collection.name,
          members: List<VideoBookRow>.unmodifiable(members),
        ),
      );
    }

    result.sort((VideoSourceScrapeWork a, VideoSourceScrapeWork b) {
      final int byTitle = a.title.toLowerCase().compareTo(
        b.title.toLowerCase(),
      );
      if (byTitle != 0) return byTitle;
      return a.stableKey.compareTo(b.stableKey);
    });
    return List<VideoSourceScrapeWork>.unmodifiable(result);
  }

  /// 合集上是否已记着作品身份（用户确认过、或刮削写下的资料源 id）。
  Future<bool> _collectionHasIdentity(int collectionId) async {
    final VideoMetadataWorkRow? work = await _database
        .getVideoMetadataWorkByCollection(collectionId);
    if (work == null) return false;
    return (await _database.getVideoMetadataProviderIdentities(
      workId: work.id,
    )).isNotEmpty;
  }
}
