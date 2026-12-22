/// 下载任务确认过的作品身份，以及「这条任务对应库里的哪部作品」。
///
/// 下载入队时用户已经确认过身份（发现页 / AI 下视频选定的作品），它存在任务行
/// 里（`identity_json` + `metadata_provider` / `external_id`）。这份身份是持久的：
/// 下载管线的 scrape 阶段用它，库内自动补刮 / 整源刮削在作品还没有规范身份时也用
/// 它——否则一次资料源临时故障就让「用户确认过的身份」永久丢失，补刮只能退回按
/// 标题搜（俗称 / 译名搜不到，歧义还要人工确认）。
///
/// 两边必须用**同一个**「任务 → 作品」判据（[downloadJobWork]），不然同一个身份
/// 会被绑到不同作品上。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/video/discovery/discovery_metadata_identity.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show kManualVideoDownloadResourceProvider;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart'
    show planBlurayDiscRoots;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/media/video/download/video_download_disc_payload.dart'
    show downloadPayloadSegments;
import 'package:fushi_engine/media/video/download/video_download_organizer.dart'
    show isVideoDownloadExtraFile, mainMovieFeatureIndex;
import 'package:fushi_engine/media/video/dvd/dvd_disc.dart'
    show planDvdDiscRoots;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show isDiscImagePath;
import 'package:fushi_engine/media/video/download/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart'
    show parseSelectableVideoMetadataProvider;
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';

/// 任务行 → 入队时确认的作品引用。
VideoMediaReference videoDownloadJobMediaReference(VideoDownloadJobRow job) {
  final VideoMetadataMediaKind mediaKind =
      VideoMetadataMediaKind.values.asNameMap()[job.mediaKind] ??
      VideoMetadataMediaKind.tv;
  final VideoDiscoveryCategory category =
      VideoDiscoveryCategory.values.asNameMap()[job.discoveryCategory] ??
      (mediaKind == VideoMetadataMediaKind.movie
          ? VideoDiscoveryCategory.movie
          : VideoDiscoveryCategory.tv);
  // v94（BUG-2003）：身份面（原名/别名/全部外部 id）从入队快照恢复——字幕
  // 搜索从此拿得到日文原名与罗马字别名。任务列（title/year/season/kind）仍是
  // 用户可见与流程真值。旧行（NULL 快照）走修前的单 id 重建。
  final VideoMediaReference? stored = decodeVideoMediaReference(
    job.identityJson,
  );
  if (stored != null) {
    // 任务形态被整理器改判过（BUG-2760：电影身份配上多集合集包）：TMDB 的
    // /movie 与 /tv 是两个 id 空间，IMDb 的电影条目也不是剧集条目。这些 id
    // 描述的是**另一部作品**，带着它们刮削/搜字幕只会绑错，丢掉交给自动识别；
    // MAL / AniDB 等不分形态的 id 照旧保留。
    final bool kindDrifted = stored.mediaKind != mediaKind;
    final bool tmdbIdentity = stored.providerId.toLowerCase() == 'tmdb';
    return VideoMediaReference(
      providerId: kindDrifted && tmdbIdentity ? 'unknown' : stored.providerId,
      mediaId: stored.mediaId,
      mediaKind: mediaKind,
      discoveryCategory: category,
      title: job.title,
      originalTitle: stored.originalTitle,
      aliases: stored.aliases,
      year: job.year ?? stored.year,
      season: job.season ?? stored.season,
      tmdbId: kindDrifted ? null : stored.tmdbId,
      imdbId: kindDrifted ? null : stored.imdbId,
      tvdbId: stored.tvdbId,
      anidbId: stored.anidbId,
      anilistId: stored.anilistId,
      bangumiId: stored.bangumiId,
      externalIds: kindDrifted
          ? <String, String>{
              for (final MapEntry<String, String> entry
                  in stored.externalIds.entries)
                if (entry.key.toLowerCase() != 'tmdb' &&
                    entry.key.toLowerCase() != 'imdb')
                  entry.key: entry.value,
            }
          : stored.externalIds,
    );
  }
  final String provider = job.metadataProvider ?? 'unknown';
  final String id = job.externalId ?? job.title;
  return VideoMediaReference(
    providerId: provider,
    mediaId: id,
    mediaKind: mediaKind,
    discoveryCategory: category,
    title: job.title,
    year: job.year,
    season: job.season,
    anidbId: provider == 'anidb' ? int.tryParse(id) : null,
    tmdbId: provider == 'tmdb' ? int.tryParse(id) : null,
    anilistId: provider == 'anilist' ? int.tryParse(id) : null,
    bangumiId: provider == 'bangumi' ? int.tryParse(id) : null,
  );
}

/// 任务确认的刮削身份（[videoDownloadJobConfirmedLookups] 的首选）；拿不出可直取
/// 的 id 时为 null。
///
/// 下载管线的 scrape 阶段与库内补刮都只认这一个判据。
VideoMetadataLookup? videoDownloadJobConfirmedLookup(VideoDownloadJobRow job) =>
    videoDownloadJobConfirmedLookups(job).firstOrNull;

/// 任务记下的**全部**可直取身份，首选在前：手动任务显式给的 AniDB 身份（用户亲手
/// 指定、且是默认主源）排第一，其后是入队快照里的 MAL → TMDB
/// （[videoDiscoveryMetadataLookups]）。一家资料源连不上时后面的 id 照样可用
/// （BUG-3073）；单条判据 [videoDownloadJobConfirmedLookup] 与库内补刮的列表判据
/// [downloadConfirmedLookupListsForWorks] 都从这里取，两边不会各认各的。
List<VideoMetadataLookup> videoDownloadJobConfirmedLookups(
  VideoDownloadJobRow job,
) {
  final VideoMetadataLookup? manualIdentity = _manualIdentityLookup(job);
  return <VideoMetadataLookup>[
    ?manualIdentity,
    for (final VideoMetadataLookup lookup in videoDiscoveryMetadataLookups(
      videoDownloadJobMediaReference(job),
    ))
      if (manualIdentity == null || !_sameLookup(lookup, manualIdentity))
        lookup,
  ];
}

/// 只认手动给出的可选主源。发现快照中附带的交叉引用不升级为确认身份。
VideoMetadataLookup? _manualIdentityLookup(VideoDownloadJobRow job) {
  if (job.resourceProvider != kManualVideoDownloadResourceProvider ||
      job.identityJson != null) {
    return null;
  }
  final VideoMetadataProviderKind? provider =
      parseSelectableVideoMetadataProvider(job.metadataProvider?.toLowerCase());
  if (provider == null) return null;
  final int? id = int.tryParse(job.externalId?.trim() ?? '');
  final VideoMetadataMediaKind? kind = VideoMetadataMediaKind.values
      .asNameMap()[job.mediaKind];
  if (id == null || id <= 0 || kind == null) return null;
  return VideoMetadataLookup(
    provider: provider,
    externalId: '$id',
    mediaKind: kind,
  );
}

/// movie 形态 job 的主片行：与整理器抬正片**同一个判据**
/// （[mainMovieFeatureIndex]：先按任务标题 [title] 在并列正片里找唯一匹配，
/// 找不出取最大 `sizeBytes`，平手取先出现的行）。按种子内原始路径比对，
/// 与整理器看到的文件名一致。旧行没记体积时按 0 参与比较。
VideoDownloadJobFileRow? mainMovieDownloadFile(
  List<VideoDownloadJobFileRow> files, {
  required String title,
}) {
  final int? index = mainMovieFeatureIndex(
    title: title,
    featurePaths: files
        .map((VideoDownloadJobFileRow file) => file.originalRelativePath)
        .toList(growable: false),
    sizes: files
        .map((VideoDownloadJobFileRow file) => file.sizeBytes ?? 0)
        .toList(growable: false),
  );
  return index == null ? null : files[index];
}

/// 任务下到库里的视频文件（规范化路径）。
Set<String> downloadJobImportedVideoPaths(
  List<VideoDownloadJobFileRow> files,
) => <String>{
  for (final VideoDownloadJobFileRow row in files)
    if (row.kind == 'video' && row.finalAbsolutePath != null)
      normalizeVideoPath(rootRegistry.localPathOrEmpty(row.finalAbsolutePath!)),
};

/// 在 [works] 里包含任务导入文件的那些作品。
List<VideoSourceScrapeWork> downloadJobPathMatches(
  List<VideoDownloadJobFileRow> files,
  List<VideoSourceScrapeWork> works,
) {
  final Set<String> importedPaths = downloadJobImportedVideoPaths(files);
  return works
      .where(
        (VideoSourceScrapeWork work) => work.members.any(
          (VideoBookRow member) => importedPaths.contains(
            normalizeVideoPath(rootRegistry.localPathOrEmpty(member.videoPath)),
          ),
        ),
      )
      .toList(growable: false);
}

/// 任务落位后的一张原盘（BUG-4245）。
class VideoDownloadJobDisc {
  const VideoDownloadJobDisc({
    required this.rootPath,
    required this.isImage,
    required this.isFolderDvd,
    required this.isExtra,
    required this.fileIds,
  });

  /// 本机盘根：文件夹形态含 `BDMV` / `VIDEO_TS` 的那层目录，镜像是 `.iso` 本身。
  final String rootPath;

  /// `.iso` 镜像（导入时探测是 DVD 还是 BD）。
  final bool isImage;

  /// 文件夹形态的 DVD（`VIDEO_TS`）；两者都不是即文件夹形态的蓝光。
  final bool isFolderDvd;

  /// 盘根落在发布组划的特典目录（`SP/` `特典/` …）里：整张盘是特典，入库照常，
  /// 但不承接任务确认的身份。
  final bool isExtra;

  /// 属于这张盘的任务文件行 id。
  final Set<int> fileIds;

  bool get isFolderBluray => !isImage && !isFolderDvd;
}

/// 任务文件行里已落位的原盘（BUG-4245）。盘内文件行是 `kind: 'other'` 且有
/// `finalAbsolutePath`；盘形态由路径本身确证（与扫描器同一判据：精确大小写的
/// `BDMV/PLAYLIST/*.mpls` / `VIDEO_TS/VIDEO_TS.IFO`，加 `.iso`），不另存标记，崩溃
/// 重放、删除、补刮各自从行上算出同一组盘。
List<VideoDownloadJobDisc> videoDownloadJobDiscs(
  List<VideoDownloadJobFileRow> files,
) {
  final List<VideoDownloadJobFileRow> placed = <VideoDownloadJobFileRow>[
    for (final VideoDownloadJobFileRow row in files)
      if (row.kind == 'other' &&
          row.selected &&
          (rootRegistry
                  .tryResolveNullable(row.finalAbsolutePath)
                  ?.trim()
                  .isNotEmpty ??
              false) &&
          row.targetRelativePath != null)
        row,
  ];
  if (placed.isEmpty) return const <VideoDownloadJobDisc>[];
  final List<String> paths = <String>[
    for (final VideoDownloadJobFileRow row in placed)
      rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
  ];
  final Set<String> dvd = planDvdDiscRoots(paths).toSet();
  final List<String> folderRoots = <String>[
    ...planBlurayDiscRoots(paths),
    ...dvd,
  ];
  // 行 → 所属盘根：文件夹盘取包含它的**最深**盘根（盘根下还套着另一张盘时，
  // 内层盘的文件归内层），镜像就是 `.iso` 行本身。盘根下的已排布 `other` 行都是
  // 这张盘的文件（整理器只给盘内文件排 `other`），含 `CERTIFICATE/` `AUDIO_TS/`
  // 这类盘根级附属目录。
  final Map<String, List<VideoDownloadJobFileRow>> byRoot =
      <String, List<VideoDownloadJobFileRow>>{};
  for (final VideoDownloadJobFileRow row in placed) {
    final String path = rootRegistry.localPathOrEmpty(row.finalAbsolutePath!);
    // 镜像自成一张盘——除非它躺在某张文件夹盘的 `BDMV` / `VIDEO_TS` 树里（那是
    // 盘自带的数据文件，与 `planDownloadDiscRoots` 同一口径）。
    final bool image =
        isDiscImagePath(path) &&
        !folderRoots.any(
          (String root) =>
              p.isWithin(p.join(root, 'BDMV'), path) ||
              p.isWithin(p.join(root, 'VIDEO_TS'), path),
        );
    String? owner = image ? path : null;
    for (final String root in image ? const <String>[] : folderRoots) {
      if (!p.isWithin(root, path)) continue;
      if (owner == null || root.length > owner.length) owner = root;
    }
    if (owner != null) (byRoot[owner] ??= <VideoDownloadJobFileRow>[]).add(row);
  }
  final List<VideoDownloadJobDisc> discs = <VideoDownloadJobDisc>[];
  for (final MapEntry<String, List<VideoDownloadJobFileRow>> entry
      in byRoot.entries) {
    final String root = entry.key;
    final bool image = !folderRoots.contains(root);
    // 盘根的目标相对路径（第一段是作品目录，当共享根剥掉）：从任一成员行的目标路径
    // 截掉盘内部分得到。
    final VideoDownloadJobFileRow sample = entry.value.first;
    final List<String> target = downloadPayloadSegments(
      sample.targetRelativePath!,
    );
    final int inner = image
        ? 0
        : p
              .split(
                p.relative(
                  rootRegistry.localPathOrEmpty(sample.finalAbsolutePath!),
                  from: root,
                ),
              )
              .length;
    final List<String> rootTarget = target.sublist(
      0,
      (target.length - inner).clamp(0, target.length),
    );
    discs.add(
      VideoDownloadJobDisc(
        rootPath: root,
        isImage: image,
        isFolderDvd: dvd.contains(root),
        isExtra:
            rootTarget.length > 1 &&
            isVideoDownloadExtraFile(
              // 末段补一个占位文件名：特典判据只看目录段（镜像另看文件名本身）。
              image ? rootTarget.join('/') : '${rootTarget.join('/')}/BDMV',
              sharedRoot: rootTarget.first,
            ),
        fileIds: <int>{
          for (final VideoDownloadJobFileRow row in entry.value) row.id,
        },
      ),
    );
  }
  discs.sort(
    (VideoDownloadJobDisc a, VideoDownloadJobDisc b) =>
        naturalCompare(a.rootPath, b.rootPath),
  );
  return List<VideoDownloadJobDisc>.unmodifiable(discs);
}

/// [works] 里由任务的原盘入库出来的作品（BUG-4245）：每张盘是一个盘合集，计划器把
/// 盘合集当一部作品（见 [VideoSourceWorkPlanner]），成员全是本任务某张盘上的标题
/// 才算。特典目录里的盘不算（它不承接任务身份）。
List<VideoSourceScrapeWork> downloadJobDiscWorks(
  List<VideoDownloadJobFileRow> files,
  List<VideoSourceScrapeWork> works,
) {
  final Set<String> roots = <String>{
    for (final VideoDownloadJobDisc disc in videoDownloadJobDiscs(files))
      if (!disc.isExtra) normalizeVideoPath(disc.rootPath),
  };
  if (roots.isEmpty) return const <VideoSourceScrapeWork>[];
  bool onJobDisc(VideoBookRow member) {
    final String? root = discRootForMemberPath(
      rootRegistry.localPathOrEmpty(member.videoPath),
    );
    return root != null && roots.contains(normalizeVideoPath(root));
  }

  return <VideoSourceScrapeWork>[
    for (final VideoSourceScrapeWork work in works)
      if (work.members.isNotEmpty && work.members.every(onJobDisc)) work,
  ];
}

/// 这条任务的确认身份承接到 [works] 里的哪些作品：散装视频的那一部
/// （[downloadJobWork]）加上任务每张非特典原盘的盘作品（[downloadJobDiscWorks]，
/// BUG-4245）。多卷原盘（`MYGO_1` … `MYGO_N`）每卷是一个盘合集、一部盘作品，都是
/// 同一身份的分卷，一并承接。空 = 说不清，宁可不绑。
List<VideoSourceScrapeWork> downloadJobWorks(
  VideoDownloadJobRow job,
  List<VideoDownloadJobFileRow> files,
  List<VideoSourceScrapeWork> works,
) {
  final VideoSourceScrapeWork? loose =
      downloadJobImportedVideoPaths(files).isEmpty
      ? null
      : downloadJobWork(job, files, works);
  final List<VideoSourceScrapeWork> result = <VideoSourceScrapeWork>[
    if (loose != null) loose,
  ];
  for (final VideoSourceScrapeWork work in downloadJobDiscWorks(files, works)) {
    if (result.every(
      (VideoSourceScrapeWork value) => value.stableKey != work.stableKey,
    )) {
      result.add(work);
    }
  }
  return List<VideoSourceScrapeWork>.unmodifiable(result);
}

/// 这条任务的确认身份属于 [works] 里的哪一部；说不清（文件散在多部作品里且没有
/// 一部是任务的合集、也不是能挑出主片的电影包）为 null——宁可不绑，也不猜。
VideoSourceScrapeWork? downloadJobWork(
  VideoDownloadJobRow job,
  List<VideoDownloadJobFileRow> files,
  List<VideoSourceScrapeWork> works,
) {
  final List<VideoSourceScrapeWork> pathMatches = downloadJobPathMatches(
    files,
    works,
  );
  if (job.collectionId != null) {
    // 新入库的剧可能只有一集：计划器有意不把单成员合集提成剧集作品，它的精确
    // 路径匹配里就没有合集。那一个无歧义的路径匹配照样认——仍是按身份、不按
    // 标题比较。
    return pathMatches
            .where(
              (VideoSourceScrapeWork value) =>
                  value.collection?.id == job.collectionId,
            )
            .firstOrNull ??
        (pathMatches.length == 1 ? pathMatches.single : null);
  }
  if (pathMatches.length == 1) return pathMatches.single;
  if (pathMatches.length > 1 &&
      job.mediaKind == VideoMetadataMediaKind.movie.name) {
    // 多部电影一个种子（BUG-2007）：确认身份只属于用户选定的那一部（= 主片）。
    // 并列正片留给自动识别 / 人工认领——整批强绑必然误绑。
    final VideoDownloadJobFileRow? movieMain = mainMovieDownloadFile(
      files
          .where(
            (VideoDownloadJobFileRow row) =>
                row.kind == 'video' && row.finalAbsolutePath != null,
          )
          .toList(),
      title: job.title,
    );
    if (movieMain == null) return null;
    final String mainPath = normalizeVideoPath(
      rootRegistry.localPathOrEmpty(movieMain.finalAbsolutePath!),
    );
    return pathMatches
        .where(
          (VideoSourceScrapeWork value) => value.members.any(
            (VideoBookRow member) =>
                normalizeVideoPath(
                  rootRegistry.localPathOrEmpty(member.videoPath),
                ) ==
                mainPath,
          ),
        )
        .firstOrNull;
  }
  return null;
}

/// [works] 里每部由下载任务产出的作品 → 任务确认的身份（按 stableKey）。
///
/// 一部作品可能来自多条任务（逐集下载）：身份一致才收，不一致（用户先后确认了
/// 不同作品）就不替它选。「作品已经有规范身份就不该覆盖」由调用方判断——那是刮削
/// 层的优先级，这里只回答「下载确认过什么」。
Future<Map<String, VideoMetadataLookup>> downloadConfirmedLookupsForWorks(
  FushiDatabase database,
  List<VideoSourceScrapeWork> works,
) async => <String, VideoMetadataLookup>{
  for (final MapEntry<String, List<VideoMetadataLookup>> entry
      in (await downloadConfirmedLookupListsForWorks(database, works)).entries)
    entry.key: entry.value.first,
};

/// 同 [downloadConfirmedLookupsForWorks]，但给出任务记下的**全部**可直取身份
/// （首选在前，见 [videoDownloadJobConfirmedLookups]）：一家资料源连不上时，同一部
/// 作品的另一个 id 照样可用（BUG-3073）。身份一致性按首选身份判。
Future<Map<String, List<VideoMetadataLookup>>>
downloadConfirmedLookupListsForWorks(
  FushiDatabase database,
  List<VideoSourceScrapeWork> works,
) async {
  if (works.isEmpty) return const <String, List<VideoMetadataLookup>>{};
  final Map<String, List<VideoDownloadJobFileRow>> filesByJob =
      <String, List<VideoDownloadJobFileRow>>{};
  // 散装视频行 + 整盘落位的原盘行（BUG-4245：盘作品的成员是 `.mpls` / DVD title，
  // 不是任务的 video 行）。
  for (final VideoDownloadJobFileRow row in <VideoDownloadJobFileRow>[
    ...await database.getImportedVideoDownloadJobFiles(),
    ...await database.getPlacedDiscVideoDownloadJobFiles(),
  ]) {
    filesByJob
        .putIfAbsent(row.jobId, () => <VideoDownloadJobFileRow>[])
        .add(row);
  }
  if (filesByJob.isEmpty) return const <String, List<VideoMetadataLookup>>{};
  final Set<String> memberPaths = <String>{
    for (final VideoSourceScrapeWork work in works)
      for (final VideoBookRow member in work.members)
        normalizeVideoPath(rootRegistry.localPathOrEmpty(member.videoPath)),
  };
  final Map<String, List<VideoMetadataLookup>> result =
      <String, List<VideoMetadataLookup>>{};
  final Set<String> conflicted = <String>{};
  for (final VideoDownloadJobRow job
      in await database.getVideoDownloadJobsByIds(filesByJob.keys)) {
    final List<VideoDownloadJobFileRow> files = filesByJob[job.jobId]!;
    final bool loose = downloadJobImportedVideoPaths(
      files,
    ).any(memberPaths.contains);
    final List<VideoSourceScrapeWork> discWorks = loose
        ? const <VideoSourceScrapeWork>[]
        : downloadJobDiscWorks(files, works);
    if (!loose && discWorks.isEmpty) continue;
    final List<VideoMetadataLookup> lookups = videoDownloadJobConfirmedLookups(
      job,
    );
    if (lookups.isEmpty) continue;
    for (final VideoSourceScrapeWork work in downloadJobWorks(
      job,
      files,
      works,
    )) {
      final List<VideoMetadataLookup>? existing = result[work.stableKey];
      if (existing != null && !_sameLookup(existing.first, lookups.first)) {
        conflicted.add(work.stableKey);
      }
      result[work.stableKey] = lookups;
    }
  }
  conflicted.forEach(result.remove);
  return result;
}

bool _sameLookup(VideoMetadataLookup a, VideoMetadataLookup b) =>
    a.provider == b.provider &&
    a.externalId == b.externalId &&
    a.mediaKind == b.mediaKind;

/// 库里视频文件是哪条下载任务下的 → 那条任务入队时确认的作品引用。
///
/// 补字幕按**库内的刮削身份**搜，可动画的刮削主源常是 TMDB，落库的身份只有
/// tmdb / imdb / tvdb——不带 AniList / MAL 这类动画专库 id。Jimaku 的权威检索键
/// 恰恰是 `anilist_id`：TMDB 关联与 TMDB 的长标题（含副标题、中点写成 U+2027）在
/// Jimaku 都搜不到条目，于是字幕站明明有这一集，下载后缺字幕重试也永远补不上
/// （BUG-3926：《凶乱令嬢ニア・リストン》第 4 集）。下载入队时用户确认过的身份里
/// 正好有这些 id，同一个文件的字幕搜索要把它们带上（见 [mergeDownloadConfirmedIdentity]）。
///
/// **一批补字幕共用一个实例**（刮完整季逐集补、一轮下载后重试）：「规范化路径 →
/// 任务」索引在第一次 [referenceFor] 时由**一次**
/// `getImportedVideoDownloadJobFiles` 扫描建好，之后每集只查内存；任务行按 id
/// 取一次后缓存。逐集新建实例 = 逐集全表扫描（集数 × 下载文件数），正是这个类
/// 要消灭的。任务文件行只记原始 `final_absolute_path`（分隔符 / 大小写随平台），
/// 库里没有可索引的规范化路径列，所以只能在内存里按 [normalizeVideoPath] 建索引。
///
/// 索引是建立那一刻的快照：一批之内新导入的任务不会出现——批内不会有新导入，
/// 下一批新建实例即可。
final class DownloadConfirmedIdentityResolver {
  DownloadConfirmedIdentityResolver(this._database);

  final FushiDatabase _database;
  Future<Map<String, Set<String>>>? _jobIdsByPath;
  final Map<String, Future<VideoDownloadJobRow?>> _jobs =
      <String, Future<VideoDownloadJobRow?>>{};

  /// [videoPath] 这个库内文件的下载确认身份。
  ///
  /// 没有任务导入过这个文件、任务身份里没有任何外部 id、或多条任务给出互不相干
  /// 的身份（用户先后确认了不同作品）时为 null——宁可不补，也不猜。
  Future<VideoMediaReference?> referenceFor(String videoPath) async {
    final Map<String, Set<String>> index = await (_jobIdsByPath ??=
        _loadPathIndex());
    final Set<String>? jobIds = index[normalizeVideoPath(videoPath)];
    if (jobIds == null) return null;
    VideoMediaReference? found;
    for (final String jobId in jobIds) {
      final VideoDownloadJobRow? job = await (_jobs[jobId] ??= _database
          .getVideoDownloadJob(jobId));
      if (job == null) continue;
      final VideoMediaReference reference = videoDownloadJobMediaReference(job);
      final Map<String, String> ids = videoMediaReferenceStrongIds(reference);
      if (ids.isEmpty) continue;
      if (found == null) {
        found = reference;
        continue;
      }
      final Map<String, String> previous = videoMediaReferenceStrongIds(found);
      final bool sameWork = ids.entries.any(
        (MapEntry<String, String> entry) => previous[entry.key] == entry.value,
      );
      if (!sameWork) return null;
    }
    return found;
  }

  Future<Map<String, Set<String>>> _loadPathIndex() async {
    final Map<String, Set<String>> index = <String, Set<String>>{};
    for (final VideoDownloadJobFileRow row
        in await _database.getImportedVideoDownloadJobFiles()) {
      index
          .putIfAbsent(
            normalizeVideoPath(
              rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
            ),
            () => <String>{},
          )
          .add(row.jobId);
    }
    return index;
  }
}

/// 引用里全部外部 id，`命名空间 → id`（命名空间小写，空值丢弃）。类型字段与
/// [VideoMediaReference.externalIds] 合在一起；类型字段优先。
Map<String, String> videoMediaReferenceStrongIds(
  VideoMediaReference reference,
) {
  final Map<String, String> ids = <String, String>{};
  void add(String namespace, Object? value) {
    final String normalized = value?.toString().trim() ?? '';
    if (normalized.isNotEmpty) ids.putIfAbsent(namespace, () => normalized);
  }

  add('anilist', reference.anilistId);
  add('anidb', reference.anidbId);
  add('tmdb', reference.tmdbId);
  add('imdb', reference.imdbId);
  add('tvdb', reference.tvdbId);
  add('bangumi', reference.bangumiId);
  for (final MapEntry<String, String> entry in reference.externalIds.entries) {
    add(entry.key.trim().toLowerCase(), entry.value);
  }
  return ids;
}

/// 用下载确认身份 [confirmed] 补齐库内刮削身份 [scraped] 缺的外部 id 与检索标题。
///
/// - 两边同一命名空间都有 id 却不相等 = 不是同一部作品（用户事后改认过），原样
///   返回 [scraped]：刮削结论是用户最后一次的意思；
/// - 只**补缺**，不改 [scraped] 已有的任何 id、标题、季集号——库内身份仍是主身份；
/// - TMDB / IMDb 的电影与剧集是两个 id 空间：形态不一致时不搬这两个 id；
/// - 任务确认的是动画，则分类按动画走（Jimaku 的 anime 硬过滤，BUG-1694）。
VideoMediaReference mergeDownloadConfirmedIdentity(
  VideoMediaReference scraped,
  VideoMediaReference confirmed,
) {
  final Map<String, String> own = videoMediaReferenceStrongIds(scraped);
  final bool sameKind = scraped.mediaKind == confirmed.mediaKind;
  final Map<String, String> extra = <String, String>{
    for (final MapEntry<String, String> entry in videoMediaReferenceStrongIds(
      confirmed,
    ).entries)
      if (sameKind || (entry.key != 'tmdb' && entry.key != 'imdb'))
        entry.key: entry.value,
  };
  for (final MapEntry<String, String> entry in extra.entries) {
    final String? existing = own[entry.key];
    if (existing != null && existing != entry.value) return scraped;
  }
  final Map<String, String> ids = <String, String>{...extra, ...own};
  int? intId(String key) => int.tryParse(ids[key] ?? '');
  final Set<String> seenTitles = <String>{scraped.title.trim()};
  final List<String> aliases = <String>[
    for (final String? value in <String?>[
      ...scraped.aliases,
      confirmed.title,
      confirmed.originalTitle,
      ...confirmed.aliases,
    ])
      if (value != null &&
          value.trim().isNotEmpty &&
          seenTitles.add(value.trim()))
        value.trim(),
  ];
  return VideoMediaReference(
    providerId: scraped.providerId,
    mediaId: scraped.mediaId,
    mediaKind: scraped.mediaKind,
    discoveryCategory:
        confirmed.discoveryCategory == VideoDiscoveryCategory.anime
        ? VideoDiscoveryCategory.anime
        : scraped.discoveryCategory,
    title: scraped.title,
    originalTitle: scraped.originalTitle ?? confirmed.originalTitle,
    aliases: aliases,
    year: scraped.year,
    season: scraped.season,
    episode: scraped.episode,
    tmdbId: intId('tmdb'),
    imdbId: ids['imdb'],
    tvdbId: intId('tvdb'),
    anidbId: intId('anidb'),
    anilistId: intId('anilist'),
    bangumiId: intId('bangumi'),
    externalIds: ids,
  );
}
