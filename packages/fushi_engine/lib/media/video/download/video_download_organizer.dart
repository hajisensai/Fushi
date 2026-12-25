import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/media/media_extensions.dart' show kAudioExtensions;
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_download_disc_payload.dart';
import 'package:fushi_engine/media/video/download/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_release_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_local_extra_classifier.dart';
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show ParsedMediaName;
import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show isSidecarAudioExtension, isSidecarSubtitleSuffix;
import 'package:path/path.dart' as p;

enum VideoOrganizationKind { movie, episodic }

class VideoOrganizationRequest {
  VideoOrganizationRequest({
    required this.torrentId,
    required this.title,
    required this.kind,
    required this.sourceRoot,
    required this.pathMapping,
    this.year,
    this.defaultSeasonNumber,
    this.legacyUnderscoreNames = false,
    VideoReleaseSeasons? releaseSeasons,
  }) : releaseSeasons =
           releaseSeasons ??
           VideoReleaseSeasons(
             names: WorkNames(
               main: <List<String>>[
                 <String>[title],
               ],
             ),
           );

  final String torrentId;
  final String title;
  final int? year;
  final VideoOrganizationKind kind;

  /// 任务要的是第几季；没指定为 null，文件名、目录名都没写时按第 1 季。
  final int? defaultSeasonNumber;
  final String sourceRoot;
  final VideoDownloadPathMapping pathMapping;

  /// 用旧的 `_` 替身（[videoLibrarySafeSegment] 的 legacy 规则）而不是全角替身命名。只给「旧规则
  /// 已经落过盘 / 落过整理意图」的任务用，判据见
  /// [videoOrganizationKeepsLegacyNames]。
  final bool legacyUnderscoreNames;

  /// 种子里的文件名说的是第几季（末尾裸数字是不是季号）；缺省只凭 [title] 判。
  final VideoReleaseSeasons releaseSeasons;
}

/// 整理目标的作品目录名（`标题 (年份)`），与 [VideoDownloadOrganizer.plan] 同一
/// 口径；标题安全化后为空抛 [FormatException]。
///
/// 非法字符替身默认是全角（`Re:` → `Re：`，[videoLibrarySafeSegment]），与视频库
/// 「整理文件名」同一套——下载落盘的名字和库里刮削后的名字读起来一致。
/// [legacy] = 旧规则（逐个换成 `_`），只为旧任务的崩溃重放与已有作品目录保留。
///
/// 名字本身由 [videoWorkDirectoryName]（video_library_naming.dart）算，这里只把
/// 「空名」翻译成整理器的失败口径。
String videoOrganizationDisplayRoot(
  String title,
  int? year, {
  bool legacy = false,
}) =>
    videoWorkDirectoryName(title, year, legacy: legacy) ??
    (throw const FormatException('empty media title'));

/// 这条任务的整理要不要沿用旧的 `_` 替身（纯函数，IO 由调用方做）。
///
/// 换替身规则后，同一个 (标题, 年份) 在新旧规则下可能落到两个不同的目录名
/// （`Re_Re_ (2024)` / `Re：Re： (2024)`）。两种情况必须沿用旧规则，否则同一作品
/// 会被拆进两个目录：
/// 1. **崩溃重放**：上一轮（可能是升级前的版本）已经把整理意图落进任务文件行
///    （[persistedTargets] = `target_relative_path`），部分文件可能已按它改了名。
///    重放必须走向**同一组**目标路径——意图的作品目录段按旧规则算出来的，就按
///    旧规则重算；按新规则算出来的，就按新规则。
/// 2. **作品目录已存在**：没有落过意图的新任务（订阅追更的新一集等），来源库根下
///    已有旧规则的作品目录（[legacyRootExists]）而没有新规则的
///    （[currentRootExists]）——新集跟着已有的集走，别另起一个目录。用户用
///    「整理」把旧目录迁到新名字之后，新规则目录存在，自然切回新规则。
/// 两种规则算出同一个名字（标题里没有非法字符）时恒为 false。
bool videoOrganizationKeepsLegacyNames({
  required String title,
  required int? year,
  required Iterable<String?> persistedTargets,
  required bool legacyRootExists,
  required bool currentRootExists,
}) {
  final String legacyRoot;
  final String currentRoot;
  try {
    legacyRoot = videoOrganizationDisplayRoot(title, year, legacy: true);
    currentRoot = videoOrganizationDisplayRoot(title, year);
  } on FormatException {
    return false;
  }
  if (legacyRoot == currentRoot) return false;
  for (final String? target in persistedTargets) {
    if (target == null || target.trim().isEmpty) continue;
    final String root = target.replaceAll('\\', '/').split('/').first;
    if (root == legacyRoot) return true;
    if (root == currentRoot) return false;
  }
  return legacyRootExists && !currentRootExists;
}

class VideoOrganizationFilePlan {
  const VideoOrganizationFilePlan({
    required this.backendFileIndex,
    required this.originalRelativePath,
    required this.targetRelativePath,
    required this.finalLocalPath,
    this.seasonNumber,
    this.episodeNumber,
    this.siblingWork = false,
    this.disc,
    this.companion,
    this.companionOfBackendFileIndex,
  });

  final int backendFileIndex;
  final String originalRelativePath;
  final String targetRelativePath;
  final String finalLocalPath;
  final int? seasonNumber;
  final int? episodeNumber;

  /// 合集包里**另一部作品**的正片（kg41f2PGdC）：与任务作品同目录结构并列、季号
  /// 判不出、集号与任务作品重叠的续作目录（`Yama no Susume Next Summit [..]/[01]`）。
  /// 它不属于任务确认的那个身份，不进 `Season XX`、也不是特典；按源目录结构镜像
  /// 落位（与 BUG-2007 并列正片同口径），由导入阶段单独建合集。
  final bool siblingWork;

  /// 这个文件属于哪张原盘（BUG-4245）；不是盘内文件为 null。盘内文件按整盘平移
  /// （[VideoOrganizationDiscPlan]），不解集号、不抬正片、不进 `Extras/`，下游不把它
  /// 当散装视频（文件行 `kind: 'other'`，入库按盘走）。
  final VideoOrganizationDiscPlan? disc;

  /// 随某个视频发布的外挂件（外挂字幕 / 外挂音轨）；不是外挂件为 null。外挂件跟
  /// [companionOfBackendFileIndex] 那个视频落到同一目标目录、按视频目标主干改名
  /// （配对与落位名见 [planVideoReleaseCompanions]），文件行写
  /// [videoDownloadCompanionFileKind]，不当视频入库。
  final VideoReleaseCompanionKind? companion;

  /// [companion] 配对到的视频的后端文件序号。
  final int? companionOfBackendFileIndex;

  /// 落库的文件行 `kind`（唯一判据，整理意图写行与发布载荷认形态都读它）：外挂件
  /// [videoDownloadCompanionFileKind]；盘内文件 `other`（入库按整盘走）；`Extras/` 下
  /// 的非并列作品 `extra`；其余（含同包并列作品）`video`。
  String get jobFileKind => companion != null
      ? videoDownloadCompanionFileKind
      : disc != null
      ? 'other'
      : targetRelativePath.contains('/Extras/') && !siblingWork
      ? 'extra'
      : 'video';
}

/// 一张原盘的整盘落位（BUG-4245）：盘根整体平移到 `<作品目录>/<盘根相对路径>`，盘内
/// 目录结构与文件名一字不改。
class VideoOrganizationDiscPlan {
  const VideoOrganizationDiscPlan({
    required this.format,
    required this.originalRootRelativePath,
    required this.targetRootRelativePath,
    required this.finalLocalRootPath,
  });

  final DownloadDiscFormat format;

  /// 盘根在种子内的原相对路径（顶层盘为空串；镜像是 `.iso` 本身）。
  final String originalRootRelativePath;

  /// 盘根在来源根下的目标相对路径（`/` 分隔）。
  final String targetRootRelativePath;

  /// 盘根落位后的本机绝对路径：文件夹形态是含 `BDMV` / `VIDEO_TS` 的目录，镜像是
  /// `.iso` 文件。导入按它读盘。
  final String finalLocalRootPath;
}

class VideoOrganizationPlan {
  VideoOrganizationPlan({
    required this.remoteSourceRoot,
    required this.kind,
    required List<VideoOrganizationFilePlan> files,
    this.standaloneFeatureTitle,
    List<VideoOrganizationDiscPlan> discs = const <VideoOrganizationDiscPlan>[],
  }) : files = List<VideoOrganizationFilePlan>.unmodifiable(files),
       discs = List<VideoOrganizationDiscPlan>.unmodifiable(discs);

  /// 种子里认出的原盘（BUG-4245），按盘根路径排序；它们的文件都在 [files] 里
  /// （[VideoOrganizationFilePlan.disc] 非空）。
  final List<VideoOrganizationDiscPlan> discs;

  final String remoteSourceRoot;

  /// 实际采用的整理形态。通常等于请求的 kind；两个方向的改判：
  /// * 请求为 movie、但种子是多集合集包（[looksLikeEpisodicPack]）时改判为
  ///   episodic（BUG-2760）——调用方据此把任务改成剧集，导入才会建合集、逐集命名；
  /// * 请求为 episodic、但种子里只有**一部无集号的正片**（剧集身份下载到了单文件
  ///   剧场版，9Fpg5zXriP）时改判为 movie，见 [standaloneFeatureTitle]。
  final VideoOrganizationKind kind;
  final List<VideoOrganizationFilePlan> files;

  /// 剧集请求改判为单部正片时，按**文件本身**取的作品名（[standaloneFeatureTitleOf]）；
  /// 其余情况为 null。
  ///
  /// 任务标题属于剧集身份（「Hibike! Euphonium (2015)」），拿它给剧场版命名会把
  /// 「誓いのフィナーレ」改名成 TV 版，媒体库按文件名自动识别时只会再认回 TV 版。
  /// 目标路径按这个名字、无年份排布；调用方必须把任务的 title / year 同步改成它，
  /// 崩溃重放时以电影请求重算才会得到同一条路径。
  final String? standaloneFeatureTitle;
}

class VideoOrganizationResult {
  VideoOrganizationResult({
    required this.ok,
    required List<VideoOrganizationFilePlan> files,
    this.error,
  }) : files = List<VideoOrganizationFilePlan>.unmodifiable(files);

  final bool ok;
  final List<VideoOrganizationFilePlan> files;
  final String? error;
}

typedef VideoOrganizationFileCommitted =
    Future<void> Function(VideoOrganizationFilePlan file);

/// 只通过 torrent backend 改名和移动的受管来源整理器。
class VideoDownloadOrganizer {
  const VideoDownloadOrganizer();

  VideoOrganizationPlan plan(
    VideoOrganizationRequest request,
    List<TorrentFileEntry> files,
  ) {
    if (files.isEmpty) {
      throw const FormatException('torrent has no files');
    }
    final String displayRoot = videoOrganizationDisplayRoot(
      request.title,
      request.year,
      legacy: request.legacyUnderscoreNames,
    );
    final String? remoteRoot = request.pathMapping.localToRemote(
      request.sourceRoot,
    );
    if (remoteRoot == null) {
      throw const FormatException(
        'managed source is outside the backend path mapping',
      );
    }

    // 原盘先认（BUG-4245）：盘是一个整体，盘内的 `.m2ts` / `.vob` 不是散装视频，
    // 不能各自解集号、抬正片、进 Extras——那会把盘拆成两半（媒体文件改名搬走、
    // `index.bdmv` / `.mpls` / `.clpi` 留在原路径），整张盘再也读不出来。
    final List<DownloadDiscRoot> discRoots = planDownloadDiscRoots(
      files.map((TorrentFileEntry file) => file.name),
    );
    final Map<int, DownloadDiscRoot> discOf = <int, DownloadDiscRoot>{};
    final List<TorrentFileEntry> videoFiles = <TorrentFileEntry>[];
    final List<TorrentFileEntry> discFiles = <TorrentFileEntry>[];
    for (final TorrentFileEntry file in files) {
      final DownloadDiscRoot? root = downloadDiscRootOf(file.name, discRoots);
      if (root != null) {
        discOf[file.index] = root;
        discFiles.add(file);
      } else if (_isVideo(file.name)) {
        videoFiles.add(file);
      }
    }
    if (videoFiles.isEmpty && discFiles.isEmpty) {
      throw const FormatException('torrent has no supported video files');
    }
    final bool hasDiscs = discFiles.isNotEmpty;
    // 身份说是电影、种子却是一整套分集（BUG-2760：TMDB 电影身份配上 12 集合集
    // 包）：按电影整理只会把最大的一集抬成正片、其余 11 集原名塞进 Extras。
    // 文件名给出的「多个不同集号」是比身份 kind 更直接的证据，按剧集整理。
    //
    // 有原盘时不改判：盘才是这个种子的内容本体，盘外零散视频的集号形态不足以推翻
    // 身份给的 kind。
    final VideoOrganizationKind kind =
        request.kind == VideoOrganizationKind.movie &&
            !hasDiscs &&
            looksLikeEpisodicPack(
              videoFiles
                  .map((TorrentFileEntry file) => file.name)
                  .toList(growable: false),
            )
        ? VideoOrganizationKind.episodic
        : request.kind;
    // 共享发布根看视频与盘内文件（与 [videoDownloadSharedRoot] 同一口径）。
    final String? sharedRoot = _sharedRootOfNames(<String>[
      for (final TorrentFileEntry file in videoFiles) file.name,
      for (final TorrentFileEntry file in discFiles) file.name,
    ]);
    // 并列正片的体量门槛始终相对全种子最大的视频；「哪一部是任务身份」另判
    // （[mainMovieFeatureIndex]）——两者曾混成一个「最大文件」，合集包里体量
    // 最大的那部被改名成任务标题（BUG：孤独摇滚 Re：/Re：Re： 包，Re：被改名成
    // Re：Re：）。
    // 有原盘的电影种子：正片在盘里，盘外的零散视频一律不抬成正片 / 并列正片。
    TorrentFileEntry? largestVideo;
    if (kind == VideoOrganizationKind.movie && !hasDiscs) {
      for (final TorrentFileEntry file in videoFiles) {
        if (largestVideo == null || file.size > largestVideo.size) {
          largestVideo = file;
        }
      }
    }
    TorrentFileEntry? mainMovie;
    if (largestVideo != null) {
      final TorrentFileEntry largest = largestVideo;
      final List<TorrentFileEntry> features = <TorrentFileEntry>[
        for (final TorrentFileEntry file in videoFiles)
          if (identical(file, largest) ||
              _isStandaloneMovieCandidate(
                file,
                largestVideo: largest,
                sharedRoot: sharedRoot,
              ))
            file,
      ];
      mainMovie =
          features[mainMovieFeatureIndex(
            title: request.title,
            featurePaths: features
                .map((TorrentFileEntry file) => file.name)
                .toList(growable: false),
            sizes: features
                .map((TorrentFileEntry file) => file.size)
                .toList(growable: false),
          )!];
    }
    // 先按目录判正片/特典、再解析集号（BUG-1865）。纯特典种子（用户单独下的
    // SP 盘）在这一口径下会一集都认不出——那不是「种子与 kind 不符」，只是这个
    // 种子里根本没有正片。这种情况退回旧口径（只按文件名解集号）再走一遍，别
    // 把一个本来能整理的种子打成硬失败。
    //
    // 退回旧口径只在「种子里根本没有正片」时成立：所有视频都是发布组标出的特典、
    // 也没有原盘。种子里有原盘或有非特典视频时，第一趟一集没认出只说明正片不是按
    // 集号命名的，再把特典目录里的 `Making - 01` 改名成 S01E01 就是把特典冒充正片
    // （BUG-4245：BDMV + `Extra/xx - 01.mkv` 的种子里，真特典被改名成第 1 集）。
    _OrganizationPass pass = videoFiles.isEmpty
        ? const _OrganizationPass(
            files: <VideoOrganizationFilePlan>[],
            recognizedEpisodes: 0,
          )
        : _planFiles(
            request,
            videoFiles,
            kind: kind,
            displayRoot: displayRoot,
            sharedRoot: sharedRoot,
            mainMovie: mainMovie,
            largestVideo: largestVideo,
            classifyExtras: true,
          );
    if (kind == VideoOrganizationKind.episodic &&
        pass.recognizedEpisodes == 0 &&
        !hasDiscs &&
        videoFiles.every(
          (TorrentFileEntry file) =>
              _isExplicitExtra(file.name, sharedRoot: sharedRoot),
        )) {
      pass = _planFiles(
        request,
        videoFiles,
        kind: kind,
        displayRoot: displayRoot,
        sharedRoot: sharedRoot,
        mainMovie: mainMovie,
        largestVideo: largestVideo,
        classifyExtras: false,
      );
    }
    // 两种口径都一集认不出：种子与「剧集」判定不符。有原盘时不算——盘本身就是
    // 正片，盘外的零散视频按特典落位，集与盘的对应留给入库后的盘合集。
    if (kind == VideoOrganizationKind.episodic &&
        pass.recognizedEpisodes == 0 &&
        !hasDiscs) {
      // 剧集身份下载到了单部正片（9Fpg5zXriP：TV 版身份配上单文件剧场版
      // 「Chikai no Finale」）：与 BUG-2760 对称，文件结构是比身份 kind 更直接
      // 的证据，按电影整理。这部正片不是该剧的某一集，也不是它的 Season 00——
      // 剧场版在 AniDB / TMDB 都是独立条目，硬编一个 S00E01 只会把它绑错作品。
      final TorrentFileEntry? feature = _singleStandaloneFeature(
        videoFiles,
        sharedRoot: sharedRoot,
      );
      if (feature != null) {
        final String featureTitle = standaloneFeatureTitleOf(feature.name);
        final VideoOrganizationPlan moviePlan = plan(
          VideoOrganizationRequest(
            torrentId: request.torrentId,
            title: featureTitle,
            kind: VideoOrganizationKind.movie,
            sourceRoot: request.sourceRoot,
            pathMapping: request.pathMapping,
            legacyUnderscoreNames: request.legacyUnderscoreNames,
          ),
          files,
        );
        return VideoOrganizationPlan(
          remoteSourceRoot: moviePlan.remoteSourceRoot,
          kind: VideoOrganizationKind.movie,
          files: moviePlan.files,
          standaloneFeatureTitle: featureTitle,
        );
      }
      // 多个无集号的正片（或全是特典）：判不出哪个是作品、是不是电影，全
      // Extras 的静默入库只会把问题藏起来，仍然显式失败。
      throw FormatException(
        'unable to determine episode number: ${videoFiles.first.name}',
      );
    }
    final ({
      List<VideoOrganizationDiscPlan> discs,
      List<VideoOrganizationFilePlan> files,
    })
    discPlan = _planDiscs(
      request,
      discFiles,
      discOf: discOf,
      displayRoot: displayRoot,
      sharedRoot: sharedRoot,
    );
    final List<VideoOrganizationFilePlan> planned = <VideoOrganizationFilePlan>[
      ...discPlan.files,
      ...pass.files,
    ];
    if (discPlan.files.isNotEmpty) _rejectTargetCollisions(planned);
    // 随视频发布的外挂字幕 / 外挂音轨跟着视频走（不跟走的话整理后的视频丢了发布组
    // 自带的字幕与音轨，留在原发布目录的整片 `.mka` 还会被当纯音频交给音乐库）。
    // 外挂件排在全部视频之后：它的目标由视频目标推出，视频先落位；撞名的外挂件
    // 原地不动，不让一个附属文件把整条任务打成失败。
    final Set<int> discIndexes = discOf.keys.toSet();
    final List<VideoCompanionMove> companions = planVideoReleaseCompanions(
      videos: <VideoCompanionAnchor>[
        for (final VideoOrganizationFilePlan file in pass.files)
          VideoCompanionAnchor(
            backendFileIndex: file.backendFileIndex,
            sourceRelativePath: file.originalRelativePath,
            targetRelativePath: file.targetRelativePath,
          ),
      ],
      candidates: <VideoCompanionCandidate>[
        for (final TorrentFileEntry file in files)
          if (!discIndexes.contains(file.index) && !_isVideo(file.name))
            VideoCompanionCandidate(
              backendFileIndex: file.index,
              relativePath: file.name,
            ),
      ],
      reservedTargets: <String>[
        for (final VideoOrganizationFilePlan file in planned)
          file.targetRelativePath,
      ],
      legacyUnderscoreNames: request.legacyUnderscoreNames,
    );
    for (final VideoCompanionMove move in companions) {
      planned.add(
        VideoOrganizationFilePlan(
          backendFileIndex: move.backendFileIndex,
          originalRelativePath: move.originalRelativePath,
          targetRelativePath: move.targetRelativePath,
          finalLocalPath: p.normalize(
            p.joinAll(<String>[
              request.sourceRoot,
              ...move.targetRelativePath.split('/'),
            ]),
          ),
          companion: move.kind,
          companionOfBackendFileIndex: move.ownerBackendFileIndex,
        ),
      );
    }
    return VideoOrganizationPlan(
      remoteSourceRoot: remoteRoot,
      kind: kind,
      files: planned,
      discs: discPlan.discs,
    );
  }

  /// 原盘整盘平移（BUG-4245）：盘根落到 `<作品目录>/<盘根相对路径（剥共享发布根）>`，
  /// 盘根以上的目录段过 [_safeSegment]（与 Extras 镜像同口径），盘根以下（`BDMV/…`
  /// `VIDEO_TS/…`）一字不改——盘内文件按相对位置互相引用，改一个名字整张盘就坏了。
  /// 镜像是单个文件，按 Extras 同样的规则安全化文件名、扩展名转小写。
  ///
  /// 多卷盘（`MyGO/MYGO_1/BDMV` … `MYGO_N/BDMV`）各卷保留自己的卷目录，卷之间互不
  /// 覆盖；单盘种子（`[Group] Title/BDMV`）的盘根就是共享发布根，剥掉后盘直接落在
  /// 作品目录下。特典目录里的盘（`SP/BDMV`）同样整盘平移、保留 `SP` 段，不进
  /// `Extras/`——它仍是一张完整的盘，入库按盘走。
  ({
    List<VideoOrganizationDiscPlan> discs,
    List<VideoOrganizationFilePlan> files,
  })
  _planDiscs(
    VideoOrganizationRequest request,
    List<TorrentFileEntry> discFiles, {
    required Map<int, DownloadDiscRoot> discOf,
    required String displayRoot,
    required String? sharedRoot,
  }) {
    final Map<DownloadDiscRoot, VideoOrganizationDiscPlan> discs =
        <DownloadDiscRoot, VideoOrganizationDiscPlan>{};
    final List<VideoOrganizationFilePlan> planned =
        <VideoOrganizationFilePlan>[];
    final bool legacy = request.legacyUnderscoreNames;
    for (final TorrentFileEntry file in discFiles) {
      final DownloadDiscRoot root = discOf[file.index]!;
      final List<String> segments = _segments(file.name);
      // 剥共享发布根（[sharedRoot] 只在所有文件都至少两段时非空）。
      final List<String> rootSegments =
          sharedRoot != null &&
              root.segments.isNotEmpty &&
              root.segments.first == sharedRoot
          ? root.segments.sublist(1)
          : root.segments;
      final List<String> targetRoot;
      if (root.format == DownloadDiscFormat.image) {
        final String last = rootSegments.last;
        targetRoot = <String>[
          displayRoot,
          for (final String segment in rootSegments.sublist(
            0,
            rootSegments.length - 1,
          ))
            _safeSegment(segment, legacy: legacy),
          '${_safeSegment(p.basenameWithoutExtension(last), legacy: legacy)}'
              '${p.extension(last).toLowerCase()}',
        ];
      } else {
        targetRoot = <String>[
          displayRoot,
          for (final String segment in rootSegments)
            _safeSegment(segment, legacy: legacy),
        ];
      }
      final VideoOrganizationDiscPlan disc = discs[root] ??=
          VideoOrganizationDiscPlan(
            format: root.format,
            originalRootRelativePath: root.path,
            targetRootRelativePath: _portableJoin(targetRoot),
            finalLocalRootPath: p.normalize(
              p.joinAll(<String>[request.sourceRoot, ...targetRoot]),
            ),
          );
      final String relative = root.format == DownloadDiscFormat.image
          ? disc.targetRootRelativePath
          : _portableJoin(<String>[
              ...targetRoot,
              ...segments.sublist(root.segments.length),
            ]);
      planned.add(
        VideoOrganizationFilePlan(
          backendFileIndex: file.index,
          originalRelativePath: file.name,
          targetRelativePath: relative,
          finalLocalPath: p.normalize(
            p.joinAll(<String>[request.sourceRoot, ...relative.split('/')]),
          ),
          disc: disc,
        ),
      );
    }
    final List<VideoOrganizationDiscPlan> ordered = discs.values.toList()
      ..sort(
        (VideoOrganizationDiscPlan a, VideoOrganizationDiscPlan b) =>
            a.originalRootRelativePath.compareTo(b.originalRootRelativePath),
      );
    return (discs: ordered, files: planned);
  }

  /// 整份计划的目标撞名检查（盘内文件与散装视频之间也查，散装视频之间
  /// [_planFiles] 已查过）；消息点名两个源文件。
  static void _rejectTargetCollisions(List<VideoOrganizationFilePlan> files) {
    final Map<String, String> claimed = <String, String>{};
    for (final VideoOrganizationFilePlan file in files) {
      final String key = Platform.isWindows
          ? file.targetRelativePath.toLowerCase()
          : file.targetRelativePath;
      final String? claimedBy = claimed[key];
      if (claimedBy != null) {
        throw FormatException(
          'organization target collision: ${file.targetRelativePath} '
          '(claimed by "$claimedBy", also matched by '
          '"${file.originalRelativePath}")',
        );
      }
      claimed[key] = file.originalRelativePath;
    }
  }

  /// 单趟排布：把每个视频文件映射到目标相对路径，并记账认出了多少集正片。
  ///
  /// [classifyExtras] 为 false 时不判显式附件，退回「只按文件名解集号」的旧
  /// 口径——只有第一趟一集都没认出（纯特典种子）时才会用到。
  _OrganizationPass _planFiles(
    VideoOrganizationRequest request,
    List<TorrentFileEntry> videoFiles, {
    required VideoOrganizationKind kind,
    required String displayRoot,
    required String? sharedRoot,
    required TorrentFileEntry? mainMovie,
    required TorrentFileEntry? largestVideo,
    required bool classifyExtras,
  }) {
    final Map<String, String> claimedTargets = <String, String>{};
    final List<VideoOrganizationFilePlan> planned =
        <VideoOrganizationFilePlan>[];
    var recognizedEpisodes = 0;
    final _PackSeasonLayout layout = kind == VideoOrganizationKind.episodic
        ? _packSeasonLayout(request.releaseSeasons, <TorrentFileEntry>[
            for (final TorrentFileEntry file in videoFiles)
              if (!(classifyExtras &&
                  _isExplicitExtra(file.name, sharedRoot: sharedRoot)))
                file,
          ], sharedRoot: sharedRoot)
        : _PackSeasonLayout.empty;
    for (final TorrentFileEntry file in videoFiles) {
      final String extension = p.extension(file.name).toLowerCase();
      late final String relative;
      int? seasonNumber;
      int? episodeNumber;
      final bool siblingWork = layout.siblingIndexes.contains(file.index);
      // 剧集与电影共用同一条 Extras 规则：认得出集号的进 Season 目录，其余
      // 一律镜像进 Extras（预告/特典/菜单等，BUG-1785），下游 `kind: 'extra'`
      // 已是既有概念。电影额外把最大文件抬成正片。
      //
      // 集号只对**正片**有意义（BUG-1865）：发布组把特典收进 `EXTRA/` `SPs/`
      // `Previews/` 时，那些文件名同样以 `- 05` / `[SP05]` 结尾，硬解析会让
      // 「Making Video Collection - 05」和真正的第 5 集抢同一个目标名。所以
      // 先按目录判正片/特典、再解析集号；顺序反过来就只能靠撞号事后发现，
      // 而**没撞上的那些会被静默改名成正片**——后者才是更贵的一半。
      if (kind == VideoOrganizationKind.episodic &&
          !siblingWork &&
          !(classifyExtras &&
              _isExplicitExtra(file.name, sharedRoot: sharedRoot))) {
        final VideoNameInfo parsed = parseVideoFilename(
          _segments(file.name).last,
        );
        episodeNumber = parsed.episode;
        if (episodeNumber != null) {
          // 季号证据的优先级：文件名 > 所在季目录（只在多目录合集包里取，见
          // [_packSeasonLayout]）> 任务的默认季 > 作品自己那一季。
          seasonNumber =
              request.releaseSeasons.writtenSeasonOf(parsed) ??
              layout.directorySeasonByIndex[file.index] ??
              request.releaseSeasons.seasonOf(
                parsed,
                requested: request.defaultSeasonNumber,
              );
        }
      }
      if (siblingWork) {
        // 合集包里的并列作品：镜像源目录结构，不改名、不编季集号（见
        // [VideoOrganizationFilePlan.siblingWork]）。源路径唯一 ⇒ 目标唯一。
        relative = _portableJoin(<String>[
          displayRoot,
          ..._extraSegments(
            file.name,
            sharedRoot: sharedRoot,
            legacy: request.legacyUnderscoreNames,
          ),
        ]);
      } else if ((seasonNumber, episodeNumber) case (
        final int season,
        final int episode,
      )) {
        // 认出集号时季号一定已定（见上方取证），两者一起解构，不靠 `!`。
        recognizedEpisodes += 1;
        relative = _portableJoin(<String>[
          displayRoot,
          videoSeasonDirectoryName(season),
          '${videoEpisodeFileStem(displayRoot, season, episode)}$extension',
        ]);
      } else if (identical(file, mainMovie)) {
        relative = _portableJoin(<String>[
          displayRoot,
          '$displayRoot$extension',
        ]);
      } else if (largestVideo != null &&
          _isStandaloneMovieCandidate(
            file,
            largestVideo: largestVideo,
            sharedRoot: sharedRoot,
          )) {
        // 多部电影一个种子（BUG-2007）：修前只有最大文件算正片，其余剧场版被
        // 镜像进 Extras——下游标成 `kind: 'extra'`，从此不入库、不刮削。够体量
        // 的并列正片沿用与 Extras 完全相同的「镜像源目录结构」落位（源路径唯一
        // ⇒ 目标唯一），只是不进 `Extras/` 段，让下游按 `kind: 'video'` 入库。
        // 目录名**不做任何有损重命名**：拿解析出的标题当目录名会把
        // 「劇場版 X ～前編～」「～後編～」归约成同名，撞名后整条 job 硬失败。
        relative = _portableJoin(<String>[
          displayRoot,
          ..._extraSegments(
            file.name,
            sharedRoot: sharedRoot,
            legacy: request.legacyUnderscoreNames,
          ),
        ]);
      } else {
        relative = _portableJoin(<String>[
          displayRoot,
          kVideoLibraryExtrasDirectoryName,
          ..._extraSegments(
            file.name,
            sharedRoot: sharedRoot,
            legacy: request.legacyUnderscoreNames,
          ),
        ]);
      }
      final String targetKey = Platform.isWindows
          ? relative.toLowerCase()
          : relative;
      // 冲突消息必须点名**两个**源文件：只报目标名的话，用户看到
      // 「S03E05 撞了」根本不知道是哪两个文件在抢，也就无从判断该删哪个。
      final String? claimedBy = claimedTargets[targetKey];
      if (claimedBy != null) {
        throw FormatException(
          'organization target collision: $relative '
          '(claimed by "$claimedBy", also matched by "${file.name}")',
        );
      }
      claimedTargets[targetKey] = file.name;
      final String finalPath = p.normalize(
        p.joinAll(<String>[request.sourceRoot, ...relative.split('/')]),
      );
      planned.add(
        VideoOrganizationFilePlan(
          backendFileIndex: file.index,
          originalRelativePath: file.name,
          targetRelativePath: relative,
          finalLocalPath: finalPath,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
          siblingWork: siblingWork,
        ),
      );
    }
    return _OrganizationPass(
      files: planned,
      recognizedEpisodes: recognizedEpisodes,
    );
  }

  /// 「先来后到」闸：同一批目标路径同时只允许一条 job 走完
  /// 「查重 → 改名 → 落位」。
  ///
  /// [finalLocalPath] 是 (title, year, sourceRoot, season/episode) 的**纯函数**，
  /// 所以同一作品的两条 job 必然算出同一路径。此前查重只有下面那一趟
  /// `exists()` 前置检查：两条 job 并发进来会**双双通过**（那时磁盘上还什么都
  /// 没有），随后各自让后端往同一个路径搬 —— 内置引擎靠 libtorrent 的
  /// `fail_if_exist` 兜住（第二条直接 needsAttention，用户莫名其妙），而外接
  /// qBittorrent 的 `setLocation` 自己的注释就写着「不保证目标已存在时整体失败
  /// 不覆盖」且是异步的，存在真实的互相覆盖窗口。
  ///
  /// 作品页允许「下载中再下一个」之后，这条路径从「UI 不可达」变成一键可达，
  /// 所以必须把这个窗口关掉。两条 job 跑在同一个 app 进程里，进程内串行化就够：
  /// 第二条排队等第一条落位完成，再跑 `exists()` 时就能看到真实结果，走正常的
  /// 「organization target already exists」失败路径而不是覆盖。
  static final Map<String, Future<void>> _targetLocks =
      <String, Future<void>>{};

  static Future<T> _withTargetLock<T>(
    String key,
    Future<T> Function() body,
  ) async {
    final Future<void>? previous = _targetLocks[key];
    final Completer<void> release = Completer<void>();
    _targetLocks[key] = release.future;
    try {
      if (previous != null) {
        // 前一条的失败不该把后一条也拖死：只等它结束，不接它的异常。
        await previous.catchError((Object _) {});
      }
      return await body();
    } finally {
      release.complete();
      if (identical(_targetLocks[key], release.future)) {
        _targetLocks.remove(key);
      }
    }
  }

  Future<VideoOrganizationResult> organize({
    required TorrentBackend backend,
    required VideoOrganizationRequest request,
    VideoOrganizationFileCommitted? onFileCommitted,
    Set<int> excludedFileIndexes = const <int>{},
  }) async {
    // 被跳过（没下载 / 只下了半截）的文件不参与排布：改名落位它们只会把
    // 残缺文件伪装成已整理的正片或特典。
    final List<TorrentFileEntry> backendFiles =
        (await backend.listFiles(request.torrentId))
            .where(
              (TorrentFileEntry file) =>
                  !excludedFileIndexes.contains(file.index),
            )
            .toList(growable: false);
    final VideoOrganizationPlan planned;
    try {
      planned = plan(request, backendFiles);
    } on FormatException catch (error) {
      return VideoOrganizationResult(
        ok: false,
        files: const <VideoOrganizationFilePlan>[],
        error: error.message.toString(),
      );
    }
    // 查重 → 改名 → 落位必须是一个不可分割的段（见 [_withTargetLock]）。
    // 闸的键取本次计划的全部目标路径：同一作品的两条 job 键相同、排队；不同作品
    // 的 job 键不同、照常并行，不引入无谓的全局串行。
    final String lockKey =
        (planned.files
                .map((VideoOrganizationFilePlan f) => f.finalLocalPath)
                .toList()
              ..sort())
            .join('\u0000');
    return _withTargetLock(lockKey, () async {
      for (final VideoOrganizationFilePlan file in planned.files) {
        if (await File(file.finalLocalPath).exists()) {
          return VideoOrganizationResult(
            ok: false,
            files: planned.files,
            error: 'organization target already exists: ${file.finalLocalPath}',
          );
        }
      }
      final List<VideoOrganizationFilePlan> committed =
          <VideoOrganizationFilePlan>[];
      for (final VideoOrganizationFilePlan file in planned.files) {
        if (_normalizeRelative(file.originalRelativePath) !=
            _normalizeRelative(file.targetRelativePath)) {
          final TorrentStorageResult renamed = await backend.renameFile(
            request.torrentId,
            file.backendFileIndex,
            file.targetRelativePath,
          );
          if (!renamed.ok) {
            return VideoOrganizationResult(
              ok: false,
              files: committed,
              error: renamed.error ?? 'backend file rename failed',
            );
          }
        }
        committed.add(file);
        await onFileCommitted?.call(file);
      }
      final TorrentStorageResult moved = await backend.moveStorage(
        request.torrentId,
        planned.remoteSourceRoot,
      );
      if (!moved.ok) {
        return VideoOrganizationResult(
          ok: false,
          files: committed,
          error: moved.error ?? 'backend storage move failed',
        );
      }
      return VideoOrganizationResult(ok: true, files: planned.files);
    });
  }

  /// 多目录合集包的季布局（kg41f2PGdC）。[candidates] 是本趟会按集号解析的
  /// 正片候选（已剔除显式特典）。
  ///
  /// 只看文件名的旧口径在「一个发布根下按季/按作品分目录」的合集包里必然撞名：
  /// `Yama no Susume [..]/[01]` 与 `Yama no Susume Next Summit [..]/[01]` 文件名都
  /// 没写季号，双双落到默认季的 `S01E01`，整条任务硬失败。这里按目录结构补两条
  /// 证据，**都不是标题映射表**：
  /// 1. **季目录**：正片分布在 ≥2 个父目录时，父目录名走与 [parseVideoPath]
  ///    （BUG-1543）同一套规则（`Season 2` / `S02` / `第2季` / `2nd Season` / 尾部
  ///    裸数字）给出季号。单目录种子不取——目录就是发布根，季语义由任务身份
  ///    （默认季）决定，旧行为一字不变。
  /// 2. **并列续作**：季号仍判不出的目录 ≥2 个且集号重叠时，按「系列名是否为
  ///    其余目录系列名的词前缀」找**唯一**的基础作品（`Yama no Susume` 是
  ///    `Yama no Susume Next Summit` 的前缀）。基础作品沿用默认季；其余目录是
  ///    同包里的另一部作品，标 [VideoOrganizationFilePlan.siblingWork]。找不出唯一
  ///    基础作品（目录名同系列、互不为前缀）就什么都不改，撞名照旧显式失败，
  ///    绝不猜季号、更不覆盖。
  static _PackSeasonLayout _packSeasonLayout(
    VideoReleaseSeasons seasons,
    List<TorrentFileEntry> candidates, {
    required String? sharedRoot,
  }) {
    final Map<String, List<TorrentFileEntry>> groups =
        <String, List<TorrentFileEntry>>{};
    for (final TorrentFileEntry file in candidates) {
      final List<String> segments = _segments(file.name);
      if (segments.isEmpty) continue;
      if (parseVideoFilename(segments.last).episode == null) continue;
      final String key = segments
          .sublist(0, segments.length - 1)
          .join('/')
          .toLowerCase();
      (groups[key] ??= <TorrentFileEntry>[]).add(file);
    }
    if (groups.length < 2) return _PackSeasonLayout.empty;

    final Map<int, int> directorySeason = <int, int>{};
    final Map<String, List<TorrentFileEntry>> undetermined =
        <String, List<TorrentFileEntry>>{};
    groups.forEach((String key, List<TorrentFileEntry> files) {
      final List<String> segments = _segments(files.first.name);
      final String? parent = segments.length >= 2
          ? segments[segments.length - 2]
          : null;
      // 共享发布根是所有文件共同的目录，它的名字不区分季。
      final bool parentIsSharedRoot =
          parent != null && segments.length == 2 && parent == sharedRoot;
      final int? season = parent == null || parentIsSharedRoot
          ? null
          : _directorySeason(parent, seasons);
      if (season != null) {
        for (final TorrentFileEntry file in files) {
          directorySeason[file.index] = season;
        }
        return;
      }
      final bool anyFilenameSeason = files.any(
        (TorrentFileEntry file) =>
            seasons.writtenSeasonOf(
              parseVideoFilename(_segments(file.name).last),
            ) !=
            null,
      );
      if (!anyFilenameSeason) undetermined[key] = files;
    });

    final Set<int> siblings = <int>{};
    if (undetermined.length >= 2 && _episodesOverlap(undetermined.values)) {
      final Map<String, String> seriesByGroup = <String, String>{
        for (final MapEntry<String, List<TorrentFileEntry>> entry
            in undetermined.entries)
          entry.key: _seriesKey(entry.value.first.name),
      };
      final List<String> bases = <String>[
        for (final MapEntry<String, String> entry in seriesByGroup.entries)
          if (entry.value.isNotEmpty &&
              seriesByGroup.entries.every(
                (MapEntry<String, String> other) =>
                    other.key == entry.key ||
                    _isProperWordPrefix(entry.value, other.value),
              ))
            entry.key,
      ];
      if (bases.length == 1) {
        for (final MapEntry<String, List<TorrentFileEntry>> entry
            in undetermined.entries) {
          if (entry.key == bases.single) continue;
          for (final TorrentFileEntry file in entry.value) {
            siblings.add(file.index);
          }
        }
      }
    }
    return _PackSeasonLayout(
      directorySeasonByIndex: directorySeason,
      siblingIndexes: siblings,
    );
  }

  /// 目录名里的季号（与 [parseVideoPath] 的目录回落同一判据）。
  static int? _directorySeason(String directory, VideoReleaseSeasons seasons) {
    final ParsedMediaName parsed = FilenameParser.parse(directory);
    if (parsed.season case final int season) return season;
    final TrailingSeason? trailing = FilenameParser.takeTrailingNumericSeason(
      parsed.title,
    );
    return trailing != null && seasons.isSeason(trailing.title, trailing.season)
        ? trailing.season
        : null;
  }

  static bool _episodesOverlap(Iterable<List<TorrentFileEntry>> groups) {
    final Set<int> seen = <int>{};
    for (final List<TorrentFileEntry> files in groups) {
      final Set<int> episodes = <int>{
        for (final TorrentFileEntry file in files)
          if (parseVideoFilename(_segments(file.name).last).episode
              case final int episode)
            episode,
      };
      if (episodes.any(seen.contains)) return true;
      seen.addAll(episodes);
    }
    return false;
  }

  /// 归一的系列名：文件名解析出的标题，转小写、压空白。
  static String _seriesKey(String name) => parseVideoFilename(
    _segments(name).last,
  ).numberedSeries.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  /// [base] 是否是 [other] 的**真**词前缀（`a b` 之于 `a b c`；相等不算）。
  static bool _isProperWordPrefix(String base, String other) =>
      other.length > base.length && other.startsWith('$base ');

  static bool _isVideo(String value) => const <String>{
    '.3gp',
    '.avi',
    '.flv',
    '.m2ts',
    '.m4v',
    '.mkv',
    '.mov',
    '.mp4',
    '.mpeg',
    '.mpg',
    '.ts',
    '.webm',
    '.wmv',
  }.contains(p.extension(value).toLowerCase());

  /// 一个目标路径段的安全化（规则在 [videoLibrarySafeSegment]，与视频库
  /// 「整理文件名」同一套）；[legacy] = 旧规则（`_` 替身），只为旧任务保留。
  static String _safeSegment(String value, {required bool legacy}) {
    final String safe = videoLibrarySafeSegment(value, legacy: legacy);
    if (safe.isEmpty) throw const FormatException('empty media title');
    return safe;
  }

  static String _portableJoin(List<String> segments) => segments.join('/');

  static String _normalizeRelative(String value) =>
      value.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');

  /// 种子内相对路径切段（`/` 与 `\` 都认：qBittorrent 返回 `/`，内置引擎在
  /// Windows 上返回 `\`）。
  static List<String> _segments(String name) => name
      .split(RegExp(r'[\\/]+'))
      .where((String s) => s.trim().isNotEmpty)
      .toList(growable: false);

  /// 单根种子的发布目录名（所有 [names] 共享的第一段）；平铺种子返回 null。
  /// Extras 镜像时剥掉它，免得多出一层 `[Group] Title [1080p]` 噪音目录。
  static String? _sharedRootOfNames(List<String> names) {
    String? root;
    for (final String name in names) {
      final List<String> segments = _segments(name);
      if (segments.length < 2) return null;
      if (root == null) {
        root = segments.first;
      } else if (segments.first != root) {
        return null;
      }
    }
    return root;
  }

  /// 发布组显式划为「非正片」的目录名（归一化后比较，见 [_normalizedSegment]）。
  ///
  /// 只用来判**目录段**，绝不拿这张宽词表去扫文件名：正片文件名天然带 `S3` `BD Rip`
  /// `FLACx3` 这类词，同一张表扫文件名迟早误伤真番剧标题（`Extra Olympia
  /// Kyklos`、`Special A`）。目录是发布组自己划的边界，语义确定得多；表里没有
  /// 的目录名只会退回旧口径（按集号判），不会把正片错判成特典。
  static const Set<String> _extraDirectoryNames = <String>{
    'bdscan',
    'bdscans',
    'bonus',
    'cd',
    'cds',
    'cm',
    'extra',
    'extras',
    'interview',
    'interviews',
    'making',
    'menu',
    'menus',
    'misc',
    'nc',
    'nced',
    'ncop',
    'other',
    'others',
    'preview',
    'previews',
    'pv',
    'scan',
    'scans',
    'sp',
    'special',
    'specials',
    'sps',
    'trailer',
    'trailers',
    'webpreview',
    'webpreviews',
    // 中日文命名的特典目录（归一化保留汉字/假名后才谈得上命中，见
    // [_normalizedSegment]）。日语/华语发布组用这几个词比用 `EXTRA` 更常见。
    '映像特典',
    '特典',
    '特典映像',
    'メニュー',
    '予告',
    '菜单',
  };

  /// 剧集请求两趟都认不出集号时，种子里那**唯一一部**正片（9Fpg5zXriP）。
  ///
  /// 判据保守：除发布组标出的特典外只剩一个视频，且它是全种子最大的视频（电影
  /// 整理抬正片按体量取，两边必须指向同一个文件，否则改判后重放会排出另一套
  /// 路径）。多个无集号视频说不清谁是正片、是不是剧集，返回 null 让调用方显式
  /// 失败。调用前提是所有视频都已解不出集号（[plan] 的两趟口径）。
  static TorrentFileEntry? _singleStandaloneFeature(
    List<TorrentFileEntry> videoFiles, {
    required String? sharedRoot,
  }) {
    final List<TorrentFileEntry> features = videoFiles
        .where(
          (TorrentFileEntry file) =>
              !_isExplicitExtra(file.name, sharedRoot: sharedRoot),
        )
        .toList(growable: false);
    if (features.length != 1) return null;
    final TorrentFileEntry feature = features.single;
    for (final TorrentFileEntry file in videoFiles) {
      if (file.size > feature.size) return null;
    }
    return feature;
  }

  /// 并列正片判据（BUG-2007，只在 movie 形态种子里用）：
  /// * 不在发布组标记的特典目录、文件名也不是显式附件（NCOP/PV 等）；
  /// * 体量 ≥ 最大正片的 1/4——菜单/CM/预告即使躺在根目录也够不着这个门；
  /// * 文件名不带集号。带集号的多集种子根本走不到这里：[plan] 已先用
  ///   [looksLikeEpisodicPack] 把它改判成剧集整理（BUG-2760）；这里仍排除带
  ///   集号的文件，免得零散的 `Bonus - 01` 被抬成并列正片。
  /// * 带电影提示的序号是「第几部」不是集号（与 [looksLikeEpisodicPack] 同口径）：
  ///   `Doraemon Movie 01 (1980)` … `Movie 25 (2004)` 的合集包曾被解析成第 1…25
  ///   集，只有最大那部入库、其余 24 部全进 `Extras/`（BUG-2965）。
  static bool _isStandaloneMovieCandidate(
    TorrentFileEntry file, {
    required TorrentFileEntry largestVideo,
    required String? sharedRoot,
  }) {
    if (_isExplicitExtra(file.name, sharedRoot: sharedRoot)) return false;
    if (file.size * 4 < largestVideo.size) return false;
    // 带电影提示的文件解析层就不给集号（[VideoNameInfo.isMovieHint]）。
    return parseVideoFilename(_segments(file.name).last).episode == null;
  }

  /// 该文件是否躺在发布组标记的特典目录里（共享根与文件名段都不参与判定）。
  static bool _isInExtraDirectory(String name, {String? sharedRoot}) {
    final List<String> segments = _segments(name);
    final List<String> inner = sharedRoot != null && segments.length > 1
        ? segments.sublist(1)
        : segments;
    for (final String segment in inner.take(inner.length - 1)) {
      if (_extraDirectoryNames.contains(_normalizedSegment(segment))) {
        return true;
      }
    }
    return false;
  }

  /// 是否为发布组明确标出的非正片附件。
  ///
  /// 目录继续走整理器的宽词表；文件名只复用元数据链路的严格附件分类器，它按
  /// token 边界识别 `NCOP` / `NCED` / `creditless` / `PV` / `CM` / `Menu` /
  /// `Trailer` 等（词表见 `videoExtraMarkerKind`），不会把普通标题里的
  /// `Extra` / `Special` 等宽泛词直接当附件（BUG-1969）。
  static bool _isExplicitExtra(String name, {String? sharedRoot}) {
    if (_isInExtraDirectory(name, sharedRoot: sharedRoot)) return true;
    final List<String> segments = _segments(name);
    return segments.isNotEmpty &&
        classifyLocalVideoExtra(segments.last) != null;
  }

  /// 目录名归一化：转小写并去掉分隔符与标点，`SPs` → `sps`、`[SP]` → `sp`、
  /// `Web Previews` → `webpreviews`、`BD Scans` → `bdscans`、`【特典映像】` →
  /// `特典映像`。
  ///
  /// 去的是**标点**，不是「非 ASCII」：旧口径写成 `[^a-z0-9]`，等于把中日文目录
  /// 名整段删成空串，`特典` / `映像特典` / `メニュー` 在词表里永远不可能命中——
  /// 而这恰恰是本仓最常见的发布组命名。`\p{L}` 收字母（含汉字、假名，`ー` 是
  /// `Lm` 也在内），`\p{N}` 收数字，其余（空格 / `[]` / `【】` / `・` / `-`）全去。
  static final RegExp _segmentNoise = RegExp(r'[^\p{L}\p{N}]', unicode: true);

  static String _normalizedSegment(String value) =>
      value.toLowerCase().replaceAll(_segmentNoise, '');

  /// Extras 目标段：镜像种子内目录结构（剥共享根），路径天然唯一，不同子目录
  /// 里的同名特典不会互相顶掉。每段过 [_safeSegment]，末段扩展名统一小写。
  static List<String> _extraSegments(
    String name, {
    required bool legacy,
    String? sharedRoot,
  }) {
    final List<String> segments = _segments(name);
    final List<String> inner = sharedRoot != null && segments.length > 1
        ? segments.sublist(1)
        : segments;
    final String extension = p.extension(inner.last).toLowerCase();
    final String stem = _safeSegment(
      p.basenameWithoutExtension(inner.last),
      legacy: legacy,
    );
    return <String>[
      for (final String segment in inner.sublist(0, inner.length - 1))
        _safeSegment(segment, legacy: legacy),
      '$stem$extension',
    ];
  }
}

/// 单部正片按文件本身取的作品名（9Fpg5zXriP，见
/// [VideoOrganizationPlan.standaloneFeatureTitle]）。
///
/// 只剥发布组的方括号标签（`[FFF-Kantai]` `[BD][1080p-FLAC]` `【...】`），不走
/// 文件名解析器：`parseVideoFilename` / `FilenameParser` 都把 ` - ` 之后当集标题
/// 丢掉，「Hibike! Euphonium - Chikai no Finale」会被归约成 TV 版的名字。剥完为空
/// （整个名字都在括号里）时退回原文件名。
String standaloneFeatureTitleOf(String relativePath) {
  final String stem = p.basenameWithoutExtension(
    VideoDownloadOrganizer._segments(relativePath).last,
  );
  final String stripped = stem
      .replaceAll(RegExp(r'\[[^\]]*\]|【[^】]*】'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[\s\-_.]+|[\s\-_.]+$'), '');
  return stripped.isEmpty ? stem : stripped;
}

/// movie 形态任务里，**任务身份对应的那部正片**在 [featurePaths]（种子内相对
/// 路径，与 [sizes] 一一对应）里的下标；列表为空时返回 null。
///
/// 整理器（改名成任务标题）与下游（字幕、入库标题、身份绑定）必须调用同一个
/// 函数，否则各阶段会认出不同的「主片」。
///
/// 多部电影一个种子时，体量最大的不一定是任务那部：`BOCCHI THE ROCK! Re：` 与
/// `Re：Re：` 同包，任务是「Re:Re:」，但 Re： 文件更大，旧口径「取最大」把它改名
/// 成 Re:Re:，库里出现两部 Re:Re:。所以先按任务标题在并列正片里找**唯一**匹配
/// （[_titleMatchedFeature]），找不出才退回最大文件（平手取先出现的）。
int? mainMovieFeatureIndex({
  required String title,
  required List<String> featurePaths,
  required List<int> sizes,
}) {
  if (featurePaths.isEmpty) return null;
  final int? matched = _titleMatchedFeature(title, featurePaths);
  if (matched != null) return matched;
  var largest = 0;
  for (var i = 1; i < sizes.length; i++) {
    if (sizes[i] > sizes[largest]) largest = i;
  }
  return largest;
}

/// 按标题**尾部词元**对齐，在 ≥2 部并列正片里找与 [title] 唯一匹配的一部。
///
/// 同包续作 / 分部的差异几乎总在标题尾部（`Re：` / `Re：Re：`、`Movie 1` /
/// `Movie 2`），任务标题与文件名常是不同语言的前半段（「ぼっち・ざ・ろっく！」
/// vs `BOCCHI THE ROCK!`），所以只比尾部：
/// * 各文件名先剥发布组括号标签（[standaloneFeatureTitleOf]）与 `(2024)` 年份，
///   按非字母数字切词、转小写；
/// * 所有文件共有的词元前缀之后的部分是该文件的「区分段」；
/// * 一部文件算匹配，要求标题与它的尾部连续相同的词元数 **严格大于** 区分段长度
///   ——即对齐必须越过区分段、锚进共有部分。仅「尾部恰好相同」不够：任务是
///   「Re:」时 `Re：Re：` 末尾的 `re` 也能对上，但它的区分段 `re` 前面那个 `re`
///   对不上标题的「ろっく」，不算；
/// * 多部匹配取对齐最长的，最长者不唯一就返回 null（宁可退回旧口径，也不猜）。
int? _titleMatchedFeature(String title, List<String> featurePaths) {
  if (featurePaths.length < 2) return null;
  final List<String> titleTokens = _featureTitleTokens(title);
  if (titleTokens.isEmpty) return null;
  final List<List<String>> features = <List<String>>[
    for (final String path in featurePaths)
      _featureTitleTokens(standaloneFeatureTitleOf(path)),
  ];
  var common = features.first.length;
  for (final List<String> tokens in features.skip(1)) {
    var i = 0;
    while (i < common && i < tokens.length && tokens[i] == features.first[i]) {
      i += 1;
    }
    common = i;
  }
  int? best;
  var bestRun = 0;
  var tied = false;
  for (var index = 0; index < features.length; index++) {
    final List<String> tokens = features[index];
    var run = 0;
    while (run < tokens.length &&
        run < titleTokens.length &&
        tokens[tokens.length - 1 - run] ==
            titleTokens[titleTokens.length - 1 - run]) {
      run += 1;
    }
    if (run <= tokens.length - common) continue;
    if (run > bestRun) {
      best = index;
      bestRun = run;
      tied = false;
    } else if (run == bestRun) {
      tied = true;
    }
  }
  return tied ? null : best;
}

final RegExp _featureYearPattern = RegExp(r'[(（]\s*(?:19|20)\d{2}\s*[)）]');
final RegExp _featureTokenSplit = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

List<String> _featureTitleTokens(String value) => value
    .replaceAll(_featureYearPattern, ' ')
    .toLowerCase()
    .split(_featureTokenSplit)
    .where((String token) => token.isNotEmpty)
    .toList(growable: false);

/// 整理器眼里的「视频文件」（扩展名判据与 [VideoDownloadOrganizer.plan] 同一份）。
bool isVideoDownloadVideoFile(String relativePath) =>
    VideoDownloadOrganizer._isVideo(relativePath);

/// 整理器计算 Extras 判据时用的共享发布根：只看**视频文件**、所有视频共享的
/// 第一段目录；平铺种子返回 null。与 [VideoDownloadOrganizer.plan] 同一算法——
/// 调用方拿整个种子的文件列表调它，再把结果传给 [isVideoDownloadExtraFile]，
/// 判出来的才与整理阶段一致（发布根名恰好叫 `Extras` / `PV` 时不会被当特典目录）。
///
/// 原盘里的文件（BUG-4245，含 `index.bdmv` / `.mpls` 等非视频）同样参与，与整理阶段
/// 同一口径。
String? videoDownloadSharedRoot(List<TorrentFileEntry> files) {
  final List<DownloadDiscRoot> discs = planDownloadDiscRoots(
    files.map((TorrentFileEntry file) => file.name),
  );
  return VideoDownloadOrganizer._sharedRootOfNames(<String>[
    for (final TorrentFileEntry file in files)
      if (VideoDownloadOrganizer._isVideo(file.name) ||
          downloadDiscRootOf(file.name, discs) != null)
        file.name,
  ]);
}

/// 「下载时跳过特典」要跳过的文件 index（判据与整理阶段同一份）。
///
/// * 原盘按**整盘**判（BUG-4245）：盘根躺在发布组划的特典目录（`SP/` `特典/` …）
///   里，整张盘都是特典、整张跳过；否则整张都留。绝不跳过半张盘——盘内 `.m2ts`
///   单独看没有意义，跳掉一部分整张盘就读不出来。
/// * 盘外文件逐个按 [isVideoDownloadExtraFile] 判（特典目录里的扫图 / CD 音轨也跳）。
/// * 永远留至少一份正片（一个非特典视频或一张非特典盘）：整个种子都是特典时（用户
///   就是来下 SP 盘的）返回空集，原样全下。
Set<int> videoDownloadSkippableExtraIndexes(List<TorrentFileEntry> files) {
  final List<DownloadDiscRoot> discs = planDownloadDiscRoots(
    files.map((TorrentFileEntry file) => file.name),
  );
  final String? sharedRoot = videoDownloadSharedRoot(files);
  final Set<int> extras = <int>{};
  bool keepsMain = false;
  for (final TorrentFileEntry file in files) {
    final DownloadDiscRoot? disc = downloadDiscRootOf(file.name, discs);
    final bool extra;
    if (disc != null) {
      extra = _downloadDiscIsExtra(disc, sharedRoot: sharedRoot);
      if (!extra) keepsMain = true;
    } else {
      extra = VideoDownloadOrganizer._isExplicitExtra(
        file.name,
        sharedRoot: sharedRoot,
      );
      if (!extra && VideoDownloadOrganizer._isVideo(file.name)) {
        keepsMain = true;
      }
    }
    if (extra) extras.add(file.index);
  }
  return keepsMain ? extras : <int>{};
}

/// 整张盘是不是特典：盘根所在的目录链里有发布组的特典目录（镜像另看文件名本身）。
bool _downloadDiscIsExtra(DownloadDiscRoot disc, {String? sharedRoot}) {
  if (disc.format == DownloadDiscFormat.image) {
    return VideoDownloadOrganizer._isExplicitExtra(
      disc.path,
      sharedRoot: sharedRoot,
    );
  }
  if (disc.segments.isEmpty) return false;
  // 末段补一个占位文件名：[VideoDownloadOrganizer._isInExtraDirectory] 只看目录段。
  return VideoDownloadOrganizer._isInExtraDirectory(
    <String>[...disc.segments, 'BDMV'].join('/'),
    sharedRoot: sharedRoot,
  );
}

/// 种子内某个文件是不是整理器会当「特典」处理的附件：躺在发布组划的特典目录
/// （`SPs/` `PV/` `Menu/` `特典/` …）里，或文件名本身是 NCOP / NCED / PV /
/// Trailer 等严格附件名。判据就是整理器的 `_isExplicitExtra`，不另写词表。
///
/// [sharedRoot] 应传 [videoDownloadSharedRoot] 对**同一种子全部文件**的结果：
/// 单根种子的第一段是发布目录名，不参与特典目录判定；不传（null）时第一段也
/// 当普通目录判，只在调用方确实拿不到完整文件列表时才这样用。
///
/// 对非视频文件同样适用（特典目录里的扫图 / CD 音轨也是特典）。
bool isVideoDownloadExtraFile(String relativePath, {String? sharedRoot}) =>
    VideoDownloadOrganizer._isExplicitExtra(
      relativePath,
      sharedRoot: sharedRoot,
    );

/// [VideoDownloadOrganizer._packSeasonLayout] 的结果：按目录给出的季号证据 +
/// 判成并列作品的文件（都按后端文件 index 记）。
class _PackSeasonLayout {
  const _PackSeasonLayout({
    required this.directorySeasonByIndex,
    required this.siblingIndexes,
  });

  static const _PackSeasonLayout empty = _PackSeasonLayout(
    directorySeasonByIndex: <int, int>{},
    siblingIndexes: <int>{},
  );

  final Map<int, int> directorySeasonByIndex;
  final Set<int> siblingIndexes;
}

/// 一趟排布的产物：目标计划 + 认出的正片集数。
///
/// 集数是**换口径重来**的唯一判据（见 [VideoDownloadOrganizer.plan]），所以它跟
/// 计划一起返回，而不是让调用方回头去数 `episodeNumber != null`。
class _OrganizationPass {
  const _OrganizationPass({
    required this.files,
    required this.recognizedEpisodes,
  });

  final List<VideoOrganizationFilePlan> files;
  final int recognizedEpisodes;
}

/// 一组视频文件（种子内相对路径）是否是**多集合集包**（BUG-2760）。
///
/// 判据刻意保守——误判的代价是把一部真电影拆成「第 N 集」，比漏判更贵：
/// * 发布组标出的特典（特典目录 / NCOP / PV / Trailer 等，同整理器口径）不参与；
/// * 带电影提示（`劇場版` / `Movie` …）的文件不参与：`Movie 01`…`Movie 25`
///   这类剧场版合集是多部电影，不是分集；
/// * 其余每一个视频都必须解析得出集号——真电影种子的正片没有集号，只要它在场
///   就不算合集包（`正片 + Bonus - 01/02` 仍按电影整理）；
/// * 至少两个**不同**集号（同一集的两个版本不构成合集）。
bool looksLikeEpisodicPack(List<String> fileNames) {
  final VideoPackEpisodeEvidence evidence = videoPackEpisodeEvidence(fileNames);
  return evidence.unnumbered == 0 && evidence.episodes.length >= 2;
}

/// 一份种子文件清单里**正片视频**的集号证据，口径与整理器同一份：
/// * [episodes]：解析得出的不同集号；[numbered] 是解析得出集号的正片文件数；
/// * [unnumbered]：解析不出集号的正片文件数；
/// * [movieHinted]：带电影提示（`劇場版` / `Movie` …）的文件数，不计入集号；
/// * 发布组标出的特典（特典目录 / NCOP / PV / Trailer …）一律不算正片；
/// * [hasDisc]：清单里有原盘（BDMV / 镜像），盘内 `.m2ts` 的序号不是集号。
///
/// [looksLikeEpisodicPack]（整理阶段 movie → 剧集改判）与下载规划的整包证据
/// （`judgeVideoReleaseScope`）都从这里取数，规划认出的「整包」与落地时整理器
/// 看到的是同一批正片。
VideoPackEpisodeEvidence videoPackEpisodeEvidence(List<String> fileNames) {
  final List<String> videos = fileNames
      .where(VideoDownloadOrganizer._isVideo)
      .toList(growable: false);
  final String? sharedRoot = VideoDownloadOrganizer._sharedRootOfNames(videos);
  final Set<int> episodes = <int>{};
  int numbered = 0;
  int unnumbered = 0;
  int movieHinted = 0;
  for (final String name in videos) {
    if (VideoDownloadOrganizer._isExplicitExtra(name, sharedRoot: sharedRoot)) {
      continue;
    }
    final VideoNameInfo info = parseVideoFilename(
      VideoDownloadOrganizer._segments(name).last,
    );
    if (info.isMovieHint) {
      movieHinted++;
      continue;
    }
    final int? episode = info.episode;
    if (episode == null) {
      unnumbered++;
    } else {
      numbered++;
      episodes.add(episode);
    }
  }
  return (
    episodes: episodes,
    numbered: numbered,
    unnumbered: unnumbered,
    movieHinted: movieHinted,
    hasDisc: planDownloadDiscRoots(fileNames).isNotEmpty,
  );
}

/// [videoPackEpisodeEvidence] 的结果。
typedef VideoPackEpisodeEvidence = ({
  Set<int> episodes,
  int numbered,
  int unnumbered,
  int movieHinted,
  bool hasDisc,
});

/// 随视频发布的外挂件种类。
enum VideoReleaseCompanionKind {
  /// 外挂字幕（`.ass` / `.ssa` / `.srt` / `.vtt` / `.sup` / `.idx` / `.sub` / `.mks`）。
  subtitle,

  /// 外挂音轨（`.mka`、`.flac`、`.ac3` …，[kAudioExtensions] 加几种裸音轨扩展名）。
  audio,
}

/// 外挂件的任务文件行 `kind`。
///
/// 表上 `kind` 的 CHECK 只允许 `video` / `subtitle` / `extra` / `other`，其中
/// `subtitle` 建表时预留、此前从没写过；这里把它定义为「随视频发布、跟视频一起落位
/// 的外挂件」（外挂字幕与外挂音轨都算），不改表结构。选它而不是另外三个：`video`
/// 会被 `_importMedia` / 字幕 / 刮削当视频处理；`extra` 是「特典视频」，整任务删除时
/// 按它找库条目；`other` 是原盘文件（`videoDownloadJobDiscs` 按「已落位的 other 行」
/// 认盘，外挂件落在盘根目录里时会被算成盘内文件）。
const String videoDownloadCompanionFileKind = 'subtitle';

/// 外挂字幕扩展名（小写，带点）。
const Set<String> _companionSubtitleExtensions = <String>{
  '.ass',
  '.ssa',
  '.srt',
  '.vtt',
  '.sup',
  '.idx',
  '.sub',
  '.mks',
};

/// 播放器能按文件名认出的文字字幕扩展名（与 [isSidecarSubtitleSuffix] 同一组）。
const Set<String> _textSubtitleExtensions = <String>{
  '.ass',
  '.ssa',
  '.srt',
  '.vtt',
};

/// [relativePath] 若是外挂件候选，返回种类；否则 null（扫图、日志、字体等）。
VideoReleaseCompanionKind? videoReleaseCompanionKindOf(String relativePath) {
  final String ext = p.extension(relativePath).toLowerCase();
  if (_companionSubtitleExtensions.contains(ext)) {
    return VideoReleaseCompanionKind.subtitle;
  }
  // 与播放器发现本地外挂音轨同一份扩展名（[isSidecarAudioExtension]）。
  if (isSidecarAudioExtension(ext)) {
    return VideoReleaseCompanionKind.audio;
  }
  return null;
}

/// 一个已排布的视频：配对看它在种子里的位置，落位看它的目标。
class VideoCompanionAnchor {
  const VideoCompanionAnchor({
    required this.backendFileIndex,
    required this.sourceRelativePath,
    required this.targetRelativePath,
  });

  final int backendFileIndex;

  /// 配对用的种子内相对路径（整理前的位置）。
  final String sourceRelativePath;

  /// 整理目标相对路径（`/` 分隔）。
  final String targetRelativePath;
}

/// 一个还在种子内原位置的非视频文件。
class VideoCompanionCandidate {
  const VideoCompanionCandidate({
    required this.backendFileIndex,
    required this.relativePath,
  });

  final int backendFileIndex;
  final String relativePath;
}

/// 一个外挂件的搬动计划。
class VideoCompanionMove {
  const VideoCompanionMove({
    required this.backendFileIndex,
    required this.ownerBackendFileIndex,
    required this.originalRelativePath,
    required this.targetRelativePath,
    required this.kind,
  });

  final int backendFileIndex;
  final int ownerBackendFileIndex;
  final String originalRelativePath;

  /// 目标相对路径（`/` 分隔）。
  final String targetRelativePath;
  final VideoReleaseCompanionKind kind;
}

/// 纯函数：从 [candidates] 里挑出随 [videos] 发布的外挂字幕 / 外挂音轨，算出跟视频
/// 落到一起的目标路径。整理计划（[VideoDownloadOrganizer.plan]）和存量补搬共用。
///
/// **配对**（与音乐库 `music_audio_roots.dart` 规则 2 / 2b 同一口径，放宽了分隔符）：
/// * 外挂件与视频同目录，或在视频所在目录的**直接子目录**里（`Audio 5.1/`、
///   `Audio Guide/`、`Subs/`）；
/// * 外挂件文件名（不分大小写）以视频主干开头，紧跟 `.` / `_` / `-`（`ep01.chs.ass`、
///   `ep01.mka`、`ep01_Eng_Audio_5.1.mka`）。规则 2b 只认 `.`；真实发布（Beatrice-Raws
///   的 `<主干>_Jpn_Audio_5.1.mka`）用 `_`，不放宽就留在原地被当成「歌」；
/// * 子目录里的外挂件，纯数字主干（`01.mkv`）不参与：`CDs/01.flac` 与剧集同号很常见。
///   同目录的数字主干照常配对（`01.mkv` ↔ `01.ass`，播放器同样认）；
/// * 同目录配上的优先于子目录；同一层配上多个视频时取**最长主干**（与
///   `sidecarSubtitleOwnerStem` 的「最长主干认领」一致：`ep01.5.ass` 归 `ep01.5.mkv`）。
///
/// **落位**：视频目标目录下，`<视频目标主干><后缀>`；后缀 = 原文件名去掉视频主干的
/// 剩余部分，开头的 `_` / `-` 换成 `.`、扩展名转小写：
/// * `.chs.ass` → `<目标主干>.chs.ass`（播放器 `listSidecarSubtitles` 按
///   `<主干>[.标记].srt|ass|ssa|vtt` 认，标记只许一段 `[A-Za-z0-9_-]{1,32}`）；
/// * 文字字幕的后缀不合这条（`.sc.forced.ass`、`.chs&jpn.ass`）时，把标记里的点和
///   非法字符折成 `_`（`.sc_forced.ass`），否则搬过去播放器也认不出；
/// * `_Eng_Audio_5.1.mka` → `<目标主干>.Eng_Audio_5.1.mka`、`.Audio Guide.mka` 原样：
///   本机播放器按 `listSidecarAudioTracks`（`video_sidecar.dart`）认它（同目录、
///   `<主干>` 开头）；音乐库规则 2（与视频同目录的音频不收）和 2b（`<主干>.` 开头）
///   也都满足，不会被当成「歌」，也合 mpv `audio-file-auto` 的前缀约定。
///
/// [reservedTargets] 是计划里已占用的目标（视频、盘内文件）；与它或与先排的外挂件
/// 撞名（不分大小写）的外挂件不搬，原地不动。[legacyUnderscoreNames] 与视频同一套
/// 非法字符替身。
List<VideoCompanionMove> planVideoReleaseCompanions({
  required List<VideoCompanionAnchor> videos,
  required List<VideoCompanionCandidate> candidates,
  Iterable<String> reservedTargets = const <String>[],
  bool legacyUnderscoreNames = false,
}) {
  if (videos.isEmpty || candidates.isEmpty) return const <VideoCompanionMove>[];
  String dirKey(List<String> segments) =>
      segments.sublist(0, segments.length - 1).join('/').toLowerCase();
  // 视频所在目录 → 视频（带小写主干）。
  final Map<String, List<(VideoCompanionAnchor, String)>> videosByDir =
      <String, List<(VideoCompanionAnchor, String)>>{};
  for (final VideoCompanionAnchor video in videos) {
    final List<String> segments = VideoDownloadOrganizer._segments(
      video.sourceRelativePath,
    );
    if (segments.isEmpty) continue;
    final String stem = p.basenameWithoutExtension(segments.last).toLowerCase();
    if (stem.isEmpty) continue;
    videosByDir
        .putIfAbsent(dirKey(segments), () => <(VideoCompanionAnchor, String)>[])
        .add((video, stem));
  }
  final Set<String> claimed = <String>{
    for (final String target in reservedTargets)
      target.replaceAll('\\', '/').toLowerCase(),
  };
  final RegExp numericStem = RegExp(r'^\d+$');
  const Set<String> separators = <String>{'.', '_', '-'};
  final List<VideoCompanionMove> moves = <VideoCompanionMove>[];
  final List<VideoCompanionCandidate> ordered =
      List<VideoCompanionCandidate>.of(candidates)..sort(
        (VideoCompanionCandidate a, VideoCompanionCandidate b) =>
            a.relativePath.compareTo(b.relativePath),
      );
  for (final VideoCompanionCandidate candidate in ordered) {
    final VideoReleaseCompanionKind? kind = videoReleaseCompanionKindOf(
      candidate.relativePath,
    );
    if (kind == null) continue;
    final List<String> segments = VideoDownloadOrganizer._segments(
      candidate.relativePath,
    );
    if (segments.isEmpty) continue;
    final String name = segments.last;
    final String nameLower = name.toLowerCase();

    (VideoCompanionAnchor, String)? best(
      List<(VideoCompanionAnchor, String)>? pool, {
      required bool allowNumeric,
    }) {
      (VideoCompanionAnchor, String)? owner;
      for (final (VideoCompanionAnchor, String) entry
          in pool ?? const <(VideoCompanionAnchor, String)>[]) {
        final String stem = entry.$2;
        if (!allowNumeric && numericStem.hasMatch(stem)) continue;
        if (owner != null && stem.length <= owner.$2.length) continue;
        if (nameLower.length <= stem.length || !nameLower.startsWith(stem)) {
          continue;
        }
        if (!separators.contains(nameLower[stem.length])) continue;
        owner = entry;
      }
      return owner;
    }

    final (VideoCompanionAnchor, String)? owner =
        best(videosByDir[dirKey(segments)], allowNumeric: true) ??
        (segments.length >= 2
            ? best(
                videosByDir[dirKey(segments.sublist(0, segments.length - 1))],
                allowNumeric: false,
              )
            : null);
    if (owner == null) continue;
    final String ownerTarget = owner.$1.targetRelativePath.replaceAll(
      '\\',
      '/',
    );
    final String? targetName = _companionTargetName(
      name: name,
      ownerStemLength: owner.$2.length,
      targetStem: p.posix.basenameWithoutExtension(ownerTarget),
      legacy: legacyUnderscoreNames,
    );
    if (targetName == null) continue;
    final String targetDir = p.posix.dirname(ownerTarget);
    final String target = targetDir == '.'
        ? targetName
        : '$targetDir/$targetName';
    if (!claimed.add(target.toLowerCase())) continue;
    moves.add(
      VideoCompanionMove(
        backendFileIndex: candidate.backendFileIndex,
        ownerBackendFileIndex: owner.$1.backendFileIndex,
        originalRelativePath: candidate.relativePath,
        targetRelativePath: target,
        kind: kind,
      ),
    );
  }
  return moves;
}

/// 外挂件落位名（见 [planVideoReleaseCompanions]）；安全化后为空返回 null。
String? _companionTargetName({
  required String name,
  required int ownerStemLength,
  required String targetStem,
  required bool legacy,
}) {
  String rest = name.substring(ownerStemLength);
  if (!rest.startsWith('.')) rest = '.${rest.substring(1)}';
  final String rawExt = p.extension(name);
  final String ext = rawExt.toLowerCase();
  String middle = rest.substring(0, rest.length - rawExt.length);
  if (_textSubtitleExtensions.contains(ext) &&
      !isSidecarSubtitleSuffix('$middle$ext')) {
    String tag = middle
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (tag.length > 32) tag = tag.substring(0, 32);
    middle = tag.isEmpty ? '' : '.$tag';
  }
  try {
    final String stem = VideoDownloadOrganizer._safeSegment(
      '$targetStem$middle',
      legacy: legacy,
    );
    return '$stem$ext';
  } on FormatException {
    return null;
  }
}
