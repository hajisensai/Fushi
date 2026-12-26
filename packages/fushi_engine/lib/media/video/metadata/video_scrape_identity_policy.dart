/// 视频刮削的身份判定规则：规范身份仲裁、NFO 冲突 / 退役源、文件哈希与已有身份的
/// 优先级、形态与年份 / 季号、识别词集号偏移、历史身份保留、AI 候选与挂起原因。
///
/// 全是纯计算：不读库、不联网、不碰文件；取数、落库与编排在
/// `video_source_scrape_coordinator.dart`。
library;

import 'dart:math' as math;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_episode_linker.dart'
    show discOrdinalEpisodeOverrides;
import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';
import 'package:fushi_engine/media/video/metadata/anidb_video_metadata_provider.dart'
    show AniDbVideoMetadataProvider;
import 'package:fushi_engine/media/video/metadata/anime_offline_identity_resolver.dart';
import 'package:fushi_engine/media/video/metadata/mal_video_metadata_provider.dart'
    show hasIncompleteMalCredits;
import 'package:fushi_engine/media/video/metadata/tmdb_episode_matcher.dart'
    show isVerifiedVideoMatchRating;
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart'
    show kUserVerifiedMatchRating, localEpisodeKeyFor, VideoBindingSlot;
import 'package:fushi_engine/media/video/metadata/video_metadata_merge.dart'
    show TmdbCardNumbering;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart'
    show kSelectableVideoMetadataProviders, videoMetadataFallbackProvider;
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/scraper/scrape_identifier_words.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show ParsedMediaName;
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:path/path.dart' as p;

/// 单元内全部成员经 AniDB 文件哈希汇总后的作品级与文件级证据。
class VideoScrapeHashEvidence {
  const VideoScrapeHashEvidence({
    this.animeId,
    this.malId,
    this.mappedMalIds = const <int>{},
    this.titles = const <String>[],
    this.conflicting = false,
    this.identities = const <String, AnidbFileIdentity>{},
    this.unlisted = const <String>{},
  });

  /// 成员 `bookUid` → 该文件的 AniDB 身份（集号 + 三语集标题），供 Shoko 式
  /// 「集标题 → TMDB 集」核对用。
  final Map<String, AnidbFileIdentity> identities;

  /// 这一轮算过哈希、AniDB 确认没有收录这份内容的成员 `bookUid`。没算哈希、没问成的不在里面。
  final Set<String> unlisted;

  /// 全部成员一致指向的 AniDB 作品；成员分属不同作品时为 null 且 [conflicting]。
  final int? animeId;

  /// anime-lists 唯一映射到的 MAL id；映射缺失或一对多时为 null。
  final int? malId;

  /// anime-lists 给出的全部 MAL 候选（一对多时 >1，供候选确认）。
  final Set<int> mappedMalIds;
  final List<String> titles;
  final bool conflicting;
}

/// 单元形态从哪来；决定离线标题命中能不能改形态。
enum VideoScrapeMediaKindSource {
  /// 多文件剧集单元。
  episodicWork,

  /// 已确认身份 / 下载任务记下的形态。
  identityEvidence,

  /// 看过播放列表结构的蓝光盘。
  discStructure,

  /// 文件名带剧场版 / Movie 等电影关键词。
  movieKeyword,

  /// 单文件、文件名没有集号，默认按电影。
  noEpisodeDefault,

  /// 单文件、只凭文件名里的集号猜成剧集。
  fileNameEpisode,
}

/// [evaluateCanonicalScrapeIdentity] 的结论。
class CanonicalScrapeIdentityDecision {
  const CanonicalScrapeIdentityDecision({
    required this.canonicalLookup,
    required this.reusableLookups,
    required this.effectiveNfo,
    required this.changedIdentity,
    required this.conflictingNfo,
    required this.warningMessage,
  });

  /// 作品已经成立的规范身份；null = 要靠哈希 / 标题识别。
  final VideoMetadataLookup? canonicalLookup;

  /// 库内已落、仍可沿用的身份；换了身份或旧主源已退役时为空。
  final List<VideoMetadataLookup> reusableLookups;

  /// 仍可用的 NFO；与确认身份冲突、或主身份来自退役源时为 null。
  final VideoMetadataWork? effectiveNfo;

  /// 本次确认的身份与库内已落的不同。
  final bool changedIdentity;

  /// NFO 与本次确认的身份冲突。
  final bool conflictingNfo;

  /// NFO 被弃用时给用户的说明。
  final String? warningMessage;
}

/// [evaluateHashAgainstCanonical] 的结论。
class HashScrapeIdentityDecision {
  const HashScrapeIdentityDecision({
    required this.hashDecidesIdentity,
    required this.effectiveKind,
    required this.canMapHash,
    required this.hashMappingAmbiguous,
    required this.hashContradictsCanonical,
    required this.hashLookup,
    required this.warningMessage,
  });

  /// 没有已确认 / 已落库 / NFO / 路径显式身份，作品是谁由哈希决定。
  final bool hashDecidesIdentity;

  /// 按 AniDB 动画类型修正后的形态。
  final VideoMetadataMediaKind effectiveKind;

  /// 所选主源能不能由 AniDB 身份映射过去。
  final bool canMapHash;

  /// 一个 AniDB 作品映到多个 MAL 条目，要 AI / 人工选。
  final bool hashMappingAmbiguous;

  /// 哈希指向的作品与已确认身份不是同一部。
  final bool hashContradictsCanonical;

  /// 哈希直接给出的身份。
  final VideoMetadataLookup? hashLookup;

  /// [hashContradictsCanonical] 时给用户的说明。
  final String? warningMessage;
}

/// 某来源的询问链：主源 + 兜底源（MAL ↔ TMDB 互为兜底；AniDB 等单源无兜底）。
List<VideoMetadataProviderKind> videoScrapeProviderChain(
  VideoMetadataProviderKind selected,
) => <VideoMetadataProviderKind>[
  selected,
  if (videoMetadataFallbackProvider(selected)
      case final VideoMetadataProviderKind fallback)
    fallback,
];

/// 是否为双源策略（有兜底源）。旧代码到处写 `selected == mal` 表达的其实就是
/// 这个意思；换成 TMDB 主源后语义一样成立。
bool videoScrapeIsTwoSourcePolicy(VideoMetadataProviderKind selected) =>
    videoMetadataFallbackProvider(selected) != null;

/// 进哈希 / 在线识别之前，对「本次确认 > 已落库主身份 > 本地 NFO」三份身份仲裁：
/// 谁是规范身份、NFO 还能不能用、旧的跨源关联还沿不沿用。
CanonicalScrapeIdentityDecision evaluateCanonicalScrapeIdentity({
  required VideoMetadataProviderKind selectedProvider,
  required VideoMetadataMediaKind kind,
  required VideoMetadataLookup? confirmedLookup,
  required VideoMetadataLookup? storedPrimary,
  required List<VideoMetadataLookup> storedLookups,
  required VideoMetadataWork? nfo,
}) {
  final List<VideoMetadataProviderKind> chain = videoScrapeProviderChain(
    selectedProvider,
  );
  final bool twoSourcePolicy = videoScrapeIsTwoSourcePolicy(selectedProvider);
  // 已确认 / 已落库 / NFO 默认身份只要来自**仍可选的生产主源**（AniDB / MAL /
  // TMDB）就是有效的规范绑定，不因用户切换默认主源而被静默换源重识别（对齐
  // 2026-09-20 默认从 MAL 切到 AniDB：存量 MAL 作品保持身份，由仍注册的 MAL
  // provider 续刮）。只有退役 provider（douban / anilist …）才算旧身份。
  bool acceptsCanonical(VideoMetadataLookup lookup) =>
      chain.contains(lookup.provider) ||
      kSelectableVideoMetadataProviders.contains(lookup.provider);
  final VideoMetadataLookup? confirmedCanonical =
      confirmedLookup != null && acceptsCanonical(confirmedLookup)
      ? confirmedLookup
      : null;
  // Only an identity flagged primary counts as "the" primary. A retired
  // primary's TMDB cross-reference must not silently become a new canonical
  // binding; a work that never had a primary (NFO-indexed cross references
  // only) has nothing retired and keeps its hints.
  final bool retiredStoredIdentity =
      twoSourcePolicy &&
      storedPrimary != null &&
      !acceptsCanonical(storedPrimary);
  final VideoMetadataLookup? storedCanonical = twoSourcePolicy
      ? (storedPrimary != null && acceptsCanonical(storedPrimary)
            ? storedPrimary
            : null)
      : storedLookups.where(acceptsCanonical).firstOrNull;
  final List<VideoMetadataLookup> nfoLookups = videoScrapeLookupsForNfo(nfo);
  final Set<String> defaultNfoSources = <String>{
    for (final VideoMetadataId id in nfo?.ids ?? <VideoMetadataId>[])
      if (id.isDefault) id.type,
  };
  final VideoMetadataLookup? nfoPrimary = nfoLookups
      .where(
        (VideoMetadataLookup lookup) =>
            defaultNfoSources.contains(lookup.provider.name),
      )
      .firstOrNull;
  final VideoMetadataLookup? nfoIdentityOwner =
      nfoPrimary ?? nfoLookups.firstOrNull;
  final bool retiredNfoIdentity =
      twoSourcePolicy &&
      nfoIdentityOwner != null &&
      !acceptsCanonical(nfoIdentityOwner);
  // TMDB 的 /movie 与 /tv 是两个 id 空间：`<movie>` NFO 里的 TMDB id 不能成为
  // 剧集单元的规范身份（反之亦然），否则一份放错的 NFO 会把整个合集刮成电影。
  // MAL / AniDB 同一 id 空间不分形态，不受此限（与协调器 `_tmdbSupplement` 的
  // incompatibleHint、`mergeNfoAuthority` 的 TMDB 形态门同一判据）。
  bool sameTmdbNamespace(VideoMetadataLookup lookup) =>
      lookup.provider != VideoMetadataProviderKind.tmdb ||
      lookup.mediaKind == kind;
  final VideoMetadataLookup? nfoCanonical = twoSourcePolicy
      ? (nfoPrimary != null &&
                acceptsCanonical(nfoPrimary) &&
                sameTmdbNamespace(nfoPrimary)
            ? nfoPrimary
            : null)
      : nfoLookups.where(acceptsCanonical).where(sameTmdbNamespace).firstOrNull;
  final VideoMetadataLookup? storedSameSource = confirmedCanonical == null
      ? null
      : videoScrapeLookupForProvider(
          storedLookups,
          confirmedCanonical.provider,
        );
  final bool changedIdentity =
      confirmedCanonical != null &&
      storedLookups.isNotEmpty &&
      (storedSameSource == null ||
          !videoScrapeSameLookup(confirmedCanonical, storedSameSource));
  final VideoMetadataLookup? nfoSameSource = confirmedCanonical == null
      ? null
      : videoScrapeLookupForProvider(nfoLookups, confirmedCanonical.provider);
  final bool conflictingNfo =
      nfo != null &&
      confirmedCanonical != null &&
      (nfoSameSource != null
          ? !videoScrapeSameLookup(confirmedCanonical, nfoSameSource)
          : changedIdentity ||
                nfoLookups.any(
                  (VideoMetadataLookup lookup) =>
                      kSelectableVideoMetadataProviders.contains(
                        lookup.provider,
                      ),
                ));

  VideoMetadataWork? effectiveNfo = nfo;
  String? warningMessage;
  if (conflictingNfo) {
    warningMessage =
        '本地 NFO 与本次确认的 ${confirmedCanonical.provider.name.toUpperCase()} 作品身份不一致，未应用其中的资料；原文件仍按已有写入保护策略保留。';
    effectiveNfo = null;
  }
  if (retiredNfoIdentity && effectiveNfo != null) {
    warningMessage =
        '本地 NFO 的主身份来自旧资料源，需按当前主源重新识别；未沿用旧跨源关联或展示资料，原文件仍按已有写入保护策略保留。';
    effectiveNfo = null;
  }

  final List<VideoMetadataLookup> reusableLookups =
      changedIdentity || retiredStoredIdentity
      ? const <VideoMetadataLookup>[]
      : storedLookups;
  final VideoMetadataLookup? canonicalLookup =
      confirmedCanonical ??
      storedCanonical ??
      (conflictingNfo || retiredNfoIdentity ? null : nfoCanonical);

  return CanonicalScrapeIdentityDecision(
    canonicalLookup: canonicalLookup,
    reusableLookups: reusableLookups,
    effectiveNfo: effectiveNfo,
    changedIdentity: changedIdentity,
    conflictingNfo: conflictingNfo,
    warningMessage: warningMessage,
  );
}

/// 文件哈希证据与已有身份谁说了算：已确认 / 已落库 / NFO / 路径显式 id 在前，哈希
/// 只在它们都没有时决定作品是谁、是什么形态；与已有身份打架时保留已有的、只报出来。
/// 成员分属多部作品且由哈希决定身份时（要拆分）由调用方先处理，不看这里的结论。
HashScrapeIdentityDecision evaluateHashAgainstCanonical({
  required VideoSourceScrapeWork work,
  required VideoMetadataProviderKind selectedProvider,
  required VideoMetadataMediaKind kind,
  required VideoMetadataLookup? canonicalLookup,
  required bool hasExplicitId,
  required VideoScrapeHashEvidence evidence,
}) {
  final bool hashDecidesIdentity = canonicalLookup == null && !hasExplicitId;
  // Shoko 的作品形态由 AniDB 动画类型决定：单文件单元、哈希决定身份时，`Movie`
  // 就是电影、其它就是剧集——文件名有没有序号不再作数。
  VideoMetadataMediaKind effectiveKind = kind;
  if (hashDecidesIdentity && !work.isEpisodic) {
    final AnidbFileIdentity? identity =
        evidence.identities[work.members.single.bookUid];
    if (identity != null && identity.animeType.isNotEmpty) {
      effectiveKind = identity.isMovieType
          ? VideoMetadataMediaKind.movie
          : VideoMetadataMediaKind.tv;
    }
  }
  // 主源是 AniDB（Shoko 形态）时哈希给出的 aid 直接就是作品身份，不经 Fribb；
  // 主源是 MAL 时才有「AniDB → MAL 一对多」这层。
  final bool anidbPrimary = selectedProvider == VideoMetadataProviderKind.anidb;
  // 跨站映射一对多（Fribb 把一个 AniDB 作品映到多个 MAL 条目）：AniDB 身份本身
  // 已经成立，只是 MAL 那边要选——把各候选拉出来交 AI / 人工，不再让作品悬空。
  // Bangumi 无可核实的 AniDB → subject 唯一映射。仍保存哈希证据，但不得由
  // MAL ID 或离线标题映射跳过用户选定的 Bangumi 主源。
  final bool canMapHash = selectedProvider != VideoMetadataProviderKind.bangumi;
  final bool hashMappingAmbiguous =
      canMapHash &&
      !anidbPrimary &&
      hashDecidesIdentity &&
      evidence.animeId != null &&
      evidence.mappedMalIds.length > 1;
  final int? canonicalMalId =
      canonicalLookup?.provider == VideoMetadataProviderKind.mal
      ? int.tryParse(canonicalLookup!.externalId)
      : null;
  final int? canonicalAnidbId =
      canonicalLookup?.provider == VideoMetadataProviderKind.anidb
      ? int.tryParse(canonicalLookup!.externalId)
      : null;
  // 哈希与已确认身份打架：文件确定属于 AniDB X，而当前已确认的是别的 AniDB
  // 作品 / X 映到的 MAL 里没有当前这个 MAL id。保留已确认身份（手动指定不得
  // 静默换源），只报出来。
  final bool hashContradictsCanonical =
      !hashDecidesIdentity &&
      (evidence.conflicting ||
          (evidence.animeId != null &&
              ((canonicalAnidbId != null &&
                      canonicalAnidbId != evidence.animeId) ||
                  (canonicalMalId != null &&
                      evidence.mappedMalIds.isNotEmpty &&
                      !evidence.mappedMalIds.contains(canonicalMalId)))));
  String? warningMessage;
  if (hashContradictsCanonical) {
    final String current = canonicalAnidbId != null
        ? 'AniDB $canonicalAnidbId'
        : canonicalMalId != null
        ? 'MAL $canonicalMalId'
        : canonicalLookup != null
        ? '${canonicalLookup.provider.name} ${canonicalLookup.externalId}'
        : '路径显式 id';
    warningMessage = evidence.conflicting
        ? '文件哈希分属多部 AniDB 作品（${evidence.identities.values.map((AnidbFileIdentity i) => i.animeId).toSet().map((int aid) => 'aid $aid').join('、')}），'
              '而作品已有身份 $current；已保留该身份、未拆分，本轮不按文件哈希做集级链接。'
        : '文件哈希指向 AniDB ${evidence.animeId}（anime-lists 映射 MAL ${evidence.mappedMalIds.join('/')}），'
              '与当前已确认身份 $current 不一致；已保留当前身份，未改写。';
  }
  final VideoMetadataLookup? hashLookup = !canMapHash || !hashDecidesIdentity
      ? null
      : anidbPrimary && evidence.animeId != null
      ? VideoMetadataLookup(
          provider: VideoMetadataProviderKind.anidb,
          externalId: '${evidence.animeId}',
          mediaKind: effectiveKind,
        )
      : evidence.malId == null
      ? null
      : VideoMetadataLookup(
          provider: VideoMetadataProviderKind.mal,
          externalId: '${evidence.malId}',
          mediaKind: effectiveKind,
        );
  return HashScrapeIdentityDecision(
    hashDecidesIdentity: hashDecidesIdentity,
    effectiveKind: effectiveKind,
    canMapHash: canMapHash,
    hashMappingAmbiguous: hashMappingAmbiguous,
    hashContradictsCanonical: hashContradictsCanonical,
    hashLookup: hashLookup,
    warningMessage: warningMessage,
  );
}

/// 没有身份证据时的形态判据：多集作品是剧；单文件作品解出集号也是剧。带电影
/// 关键词的文件（`Doraemon Movie 01 (1980)`）解析层就不给集号（`01` 是剧场版序号，
/// 见 [VideoNameInfo.isMovieHint]），按剧搜会让「Doraemon」唯一命中 TMDB 的 TV
/// 本体并自动绑上。
bool videoScrapeLooksEpisodic(
  VideoSourceScrapeWork work,
  VideoNameInfo parsed,
) => work.isEpisodic || parsed.episode != null;

/// 单元形态的来源（蓝光盘结构由调用方看过播放列表后另行覆盖）。只有
/// [VideoScrapeMediaKindSource.fileNameEpisode] 是可被离线标题命中推翻的弱证据。
VideoScrapeMediaKindSource videoScrapeMediaKindSource(
  VideoSourceScrapeWork work,
  VideoNameInfo parsed, {
  required bool hasIdentityEvidence,
}) {
  if (work.isEpisodic) return VideoScrapeMediaKindSource.episodicWork;
  if (hasIdentityEvidence) return VideoScrapeMediaKindSource.identityEvidence;
  if (parsed.isMovieHint) return VideoScrapeMediaKindSource.movieKeyword;
  if (parsed.episode != null) {
    return VideoScrapeMediaKindSource.fileNameEpisode;
  }
  return VideoScrapeMediaKindSource.noEpisodeDefault;
}

/// 识别词给每个成员算出的集号偏移（0 不入表）。词表空时恒为空表。
Map<String, int> videoScrapeIdentifierEpisodeOffsets(
  VideoSourceScrapeWork work,
  ScrapeIdentifierWords words,
) {
  if (words.isEmpty) return const <String, int>{};
  final Map<String, int> offsets = <String, int>{};
  for (final VideoBookRow member in work.members) {
    final int offset = words
        .apply(p.basename(storedPathNamingText(member.videoPath)))
        .episodeOffset;
    if (offset != 0) offsets[member.bookUid] = offset;
  }
  return offsets;
}

/// 每个成员从路径和目录指定（[directorySeasons]）得出的本地 (季, 集) 键，识别词的集号偏移已经
/// 套上；解不出集号的成员不在表里。偏移越界（≤ 0 或 > 9999）时保留原编号。
///
/// 原盘成员的文件名不带集号，集号是盘内顺序（[discOrdinalEpisodeOverrides]）。盘目录指定过季号
/// 时它们也在表里，这部作品有哪几季才算得全；没指定过的照旧不在。
Map<String, LocalEpisodeKey> videoScrapeFileKeys(
  VideoSourceScrapeWork work,
  Map<String, int> offsets,
  AssignedDirectorySeasons directorySeasons,
) {
  final Map<String, LocalEpisodeKey> keys = <String, LocalEpisodeKey>{};
  final Map<String, (int, int)> discs = discOrdinalEpisodeOverrides(
    work,
    directorySeasons,
  );
  final Map<String, int> assigned = directorySeasons.seasonsOf(work.members);
  final bool discsAssigned = discs.keys.any(assigned.containsKey);
  for (final VideoBookRow member in work.members) {
    final (int, int)? disc = discs[member.bookUid];
    if (disc != null && !discsAssigned) continue;
    final LocalEpisodeKey? key = disc == null
        ? localEpisodeKeyFor(
            member,
            const <String, (int, int)>{},
            directorySeasons,
          )
        : LocalEpisodeKey(
            disc.$1,
            disc.$2,
            assigned.containsKey(member.bookUid)
                ? VideoSeasonSource.assignedDirectory
                : VideoSeasonSource.unspecified,
          );
    if (key == null) continue;
    final int shifted = key.episode + (offsets[member.bookUid] ?? 0);
    keys[member.bookUid] = shifted > 0 && shifted <= 9999
        ? key.withEpisode(shifted)
        : key;
  }
  return keys;
}

/// 各成员写着的作品名（归一化后），文件名没写的取所在目录名。末尾带裸数字的不算：去掉数字的那
/// 半截只是解析出来的，不是谁写着的。
Set<String> videoScrapeFileTitles(VideoSourceScrapeWork work) {
  final Set<String> titles = <String>{};
  for (final VideoBookRow member in work.members) {
    final String path = normalizeVideoPath(
      storedPathNamingText(member.videoPath),
    );
    final ParsedMediaName file = FilenameParser.parse(p.posix.basename(path));
    if (file.trailingSeason != null) continue;
    titles.add(
      TitleNormalizer.normalize(
        file.title.trim().isEmpty
            ? FilenameParser.parse(
                p.posix.basename(p.posix.dirname(path)),
              ).title
            : file.title,
      ),
    );
  }
  return titles..remove('');
}

/// 判定季号线索用的证据。随刮削推进补全：搜索前只有本地标题与已有绑定，拿到主源资料、
/// 续季条目、TMDB 补充之后各再判一次，每次都从文件原始编号重新判，结论只看当时的全部证据。
class VideoSeasonEvidence {
  const VideoSeasonEvidence({
    required this.localTitle,
    this.resources = const <VideoMetadataWork>[],
    this.indexedTitles = const <String>{},
    this.held = const <String, VideoHeldSeason>{},
    this.pins = const <String, (int, int)>{},
    this.fileTitles = const <String>{},
  });

  /// 作品就是凭这个名字认出来的。
  final String localTitle;

  /// 已经认定是这部作品的资料；第一份是主源条目。
  final List<VideoMetadataWork> resources;

  /// 离线标题索引认定同属这部作品的名字（归一化后）。
  final Set<String> indexedTitles;

  /// `bookUid → 库里这个文件现在绑在第几季`，见 [heldVideoSeasons]。
  final Map<String, VideoHeldSeason> held;

  /// 用户指定了季集的文件 → 指定的 (季, 集)。
  final Map<String, (int, int)> pins;

  /// 这一批文件自己写着的作品名，见 [videoScrapeFileTitles]。
  final Set<String> fileTitles;
}

/// 一个文件现在绑在哪一季，以及那次绑定凭的是什么。
///
/// 现有数据里只有 [verified] 能和「当时没证据、暂按的」区分开；季号是核对目录名得来还是暂按
/// 得来，库里没有记。以后记了，就在 [heldVideoSeasons] 里并进 [verified]，判定规则不用动。
class VideoHeldSeason {
  const VideoHeldSeason(this.binding);

  final ScrapedVideoBinding binding;

  /// 只有 [verified] 的可能是 0（特典）。
  int get season => binding.season;

  (int, int) get key => (binding.season, binding.episode);

  /// 这个文件自己的 AniDB 身份与那一集逐集对上过（集名 / 播出日）。
  bool get verified => _isVerifiedBinding(binding);
}

/// 用户指定的不算：指定还在时走 [VideoSeasonEvidence.pins]，已经撤掉的不该再留着。
bool _isVerifiedBinding(ScrapedVideoBinding row) =>
    row.rating != kUserVerifiedMatchRating &&
    isVerifiedVideoMatchRating(row.rating);

/// 「文件换过内容」唯一的判定处：把 [bindings] 分成还是这份内容的 `current` 和旧内容的
/// `replaced`。绑定记着当时的 AniDB 集，这一轮识别出文件是别的集、或 AniDB 没收录现在这份内容
/// （[VideoScrapeHashEvidence.unlisted]），就是文件换过了，那条的 AniDB 身份与核对结论不再作数。
/// 没算哈希、没问成的一轮说明不了什么，照留。一文件多集逐条判，还在的那几集不受影响。
///
/// 用户指定的位置和评级跟着指定走（[VideoSeasonEvidence.pins]），不看这里。
({
  Map<String, List<ScrapedVideoBinding>> current,
  Set<VideoBindingSlot> replaced,
})
splitVideoBindingsByContent(
  Map<String, List<ScrapedVideoBinding>> bindings,
  VideoScrapeHashEvidence evidence,
) {
  bool isReplaced(String uid, ScrapedVideoBinding row) {
    if (evidence.unlisted.contains(uid)) {
      return row.anidbEpisodeId != null || _isVerifiedBinding(row);
    }
    final AnidbFileIdentity? identity = evidence.identities[uid];
    return identity != null &&
        row.anidbEpisodeId != null &&
        row.anidbEpisodeId != identity.episodeId &&
        !identity.otherEpisodes.any(
          (AnidbEpisodeShare share) => share.episodeId == row.anidbEpisodeId,
        );
  }

  final Map<String, List<ScrapedVideoBinding>> current =
      <String, List<ScrapedVideoBinding>>{};
  final Set<VideoBindingSlot> replaced = <VideoBindingSlot>{};
  bindings.forEach((String uid, List<ScrapedVideoBinding> rows) {
    for (final ScrapedVideoBinding row in rows) {
      if (isReplaced(uid, row)) {
        replaced.add((bookUid: uid, season: row.season, episode: row.episode));
      } else {
        (current[uid] ??= <ScrapedVideoBinding>[]).add(row);
      }
    }
  });
  return (current: current, replaced: replaced);
}

/// 用户给目录指定了季号之后，还能作数的绑定：[assigned] 是 `bookUid → 指定的季`（逐文件指定过
/// 的不在里面，那个更优先）。绑在别的季上的（`outside`）是指定之前的结论，用户已经说了不对：不
/// 保护、不沿用评级，这一轮没有新位置也要解开。
({Map<String, List<ScrapedVideoBinding>> within, Set<VideoBindingSlot> outside})
splitVideoBindingsByAssignedSeason(
  Map<String, List<ScrapedVideoBinding>> bindings,
  Map<String, int> assigned,
) {
  if (assigned.isEmpty) {
    return (within: bindings, outside: const <VideoBindingSlot>{});
  }
  final Map<String, List<ScrapedVideoBinding>> within =
      <String, List<ScrapedVideoBinding>>{};
  final Set<VideoBindingSlot> outside = <VideoBindingSlot>{};
  bindings.forEach((String uid, List<ScrapedVideoBinding> rows) {
    final int? season = assigned[uid];
    for (final ScrapedVideoBinding row in rows) {
      if (season == null || row.season == season) {
        (within[uid] ??= <ScrapedVideoBinding>[]).add(row);
      } else {
        outside.add((bookUid: uid, season: row.season, episode: row.episode));
      }
    }
  });
  return (within: within, outside: outside);
}

/// 一个文件绑着几集（一文件多集）时，主集之外核对过的那些：`bookUid → 绑定`。[held] 是主集。
Map<String, List<ScrapedVideoBinding>> verifiedExtraVideoBindings(
  Map<String, List<ScrapedVideoBinding>> bindings,
  Map<String, VideoHeldSeason> held,
) => <String, List<ScrapedVideoBinding>>{
  for (final MapEntry<String, List<ScrapedVideoBinding>> entry
      in bindings.entries)
    entry.key: <ScrapedVideoBinding>[
      for (final ScrapedVideoBinding row in entry.value)
        if (_isVerifiedBinding(row) && row != held[entry.key]?.binding) row,
    ],
};

/// 把库里的绑定（[FushiDatabase.getScrapedVideoBindings]）读成判定要用的季号。
///
/// 特典季只留核对过的：没核对的说明不了目录是第几季。
///
/// 一个文件绑着几集时只取主集，其余见 [verifiedExtraVideoBindings]：[identities] 说得出主集是
/// 哪个 AniDB 集就按它；说不出时，没核对上的那条是照文件名绑的主集（额外的集只能靠核对得来），
/// 都核对过就取最早的正片集。
Map<String, VideoHeldSeason> heldVideoSeasons(
  Map<String, List<ScrapedVideoBinding>> bindings, {
  Map<String, AnidbFileIdentity> identities =
      const <String, AnidbFileIdentity>{},
}) {
  final Map<String, VideoHeldSeason> held = <String, VideoHeldSeason>{};
  bindings.forEach((String uid, List<ScrapedVideoBinding> rows) {
    final int? main = identities[uid]?.episodeId;
    int order(ScrapedVideoBinding row) =>
        (main != null && row.anidbEpisodeId == main ? 0 : 1000000000) +
        (_isVerifiedBinding(row) ? 100000000 : 0) +
        (row.season > 0 ? 0 : 10000000) +
        row.season * 10000 +
        row.episode;
    for (final ScrapedVideoBinding row in rows) {
      if (row.rating == kUserVerifiedMatchRating ||
          row.rating == kReleasedVideoMatchRating ||
          (row.season <= 0 && !_isVerifiedBinding(row))) {
        continue;
      }
      final VideoHeldSeason? current = held[uid];
      if (current == null || order(row) < order(current.binding)) {
        held[uid] = VideoHeldSeason(row);
      }
    }
  });
  return held;
}

/// 位置不能动、而且现在就绑在那里的文件 → 所在的正片季：AniDB 身份核对过的，和指定的位置已经
/// 生效的（指定到资料里没有的季从没绑上，不算）。
Map<String, int> lockedVideoSeasons(
  Map<String, List<ScrapedVideoBinding>> bindings,
  Map<String, VideoHeldSeason> held,
  Map<String, (int, int)> pins,
) => <String, int>{
  for (final MapEntry<String, List<ScrapedVideoBinding>> entry
      in bindings.entries)
    if (pins[entry.key] case (final int season, _))
      if (season > 0 &&
          entry.value.any((ScrapedVideoBinding row) => row.season == season))
        entry.key: season,
  for (final MapEntry<String, VideoHeldSeason> entry in held.entries)
    if (!pins.containsKey(entry.key) &&
        entry.value.verified &&
        entry.value.season > 0)
      entry.key: entry.value.season,
};

/// 不许因为「这一轮资料里没有」而丢掉的位置：核对过的每一集（含一文件多集的其余集），和指定的
/// 位置已经生效的。[current] 是还说得上话的绑定（[splitVideoBindingsByContent]），[stored] 是
/// 全部绑定——指定的不看内容换没换。
Set<(int, int)> protectedVideoSlots(
  Map<String, List<ScrapedVideoBinding>> current,
  Map<String, List<ScrapedVideoBinding>> stored,
  Map<String, (int, int)> pins,
) => <(int, int)>{
  for (final MapEntry<String, List<ScrapedVideoBinding>> entry
      in current.entries)
    if (!pins.containsKey(entry.key))
      for (final ScrapedVideoBinding row in entry.value)
        if (_isVerifiedBinding(row)) (row.season, row.episode),
  for (final MapEntry<String, (int, int)> pin in pins.entries)
    if (isBoundVideoSlot(stored, pin.key, pin.value)) pin.value,
};

/// 库里 [uid] 现在就绑在 [slot]。
bool isBoundVideoSlot(
  Map<String, List<ScrapedVideoBinding>> stored,
  String uid,
  (int, int) slot,
) =>
    stored[uid]?.any(
      (ScrapedVideoBinding row) => (row.season, row.episode) == slot,
    ) ??
    false;

/// [judgeVideoSeasons] 的结果。
typedef VideoSeasonJudgement = ({
  /// 每个文件的季集键；还没有结论的仍带着线索（[LocalEpisodeKey.undecided]）。
  Map<String, LocalEpisodeKey> keys,

  /// 没有结论的目录，一个目录一组：跨站映射表对整组再判一次（[judgeMappedSeason]），它的
  /// 结论盖过 [keys] 里暂按的季号。
  List<OpenSeasonGroup> open,
});

/// 季号线索没有结论的一个目录。
///
/// 结论由 [voters] 得出、用在 [movable] 上。两者分开：自己核对过分集的文件不跟着目录走，但
/// 目录里有它没它是同一批文件，少算一个会让同样的输入前后两轮结论不同。
typedef OpenSeasonGroup = ({
  /// 参与判定的文件：用户指定过的除外。
  Set<String> voters,

  /// 跟着结论走的文件：再除去自己核对过分集的。
  Set<String> movable,

  /// 过半的集和合集里别的文件抢第 1 季的同一集。
  bool contested,
});

/// 映射表对一个目录的线索怎么说：true = 按线索，false = 按没写季号折算。[fits] 是目录里
/// 每个集号落不落得进线索上那一季（同一集有几个版本只算一次），[contested] 见 [OpenSeasonGroup.contested]。
///
/// 一个目录只有一个结论，不逐文件拆开，而且总有结论——留着不判就得去问上一轮绑在哪，同一批
/// 文件分几次加入、集数先后得知就会得出不同的结果：
/// - 过半落得进 → 按线索，多出来的文件留着不绑；
/// - 落得进的不到一半 → 目录里写的多半不是那一季的集号，除非按第 1 季也是过半撞号；
/// - 一个都落不进 → 一定不是（多半是总集号）。
bool judgeMappedSeason(Iterable<bool> fits, {required bool contested}) {
  final int fitting = fits.where((bool fit) => fit).length;
  return fitting > 0 && (fitting * 2 > fits.length || contested);
}

/// 判定目录名上的季号线索说的是不是这部作品的季。
///
/// 同一个目录的文件一起判。依次：
///
/// 1. **确定是**：线索从属的名字是这部作品的名字——资料的标题 / 别名（含带季号的
///    `Show 2nd Season`）、离线标题索引、作品赖以认出来的本地标题；或主源条目（一条 = 一季）
///    自己的标题就写着这个季号。末尾裸数字只认资料的正名（[WorkNames]，下载侧同一份）。
/// 2. **确定不是**：带着数字的整串本身就是作品名（`Babylon 5`），只认主源条目的
///    正名；正名是别的写法、里面有这个数（`怪獣8号`），而 TMDB 的季表里没有那一季的也是——除非
///    同一批文件里另有去掉数字的同名作品（`X` 与 `X 2`），那说的是两部；正名对不上就是未定，别名列着哪一种都说明不了（续作的叫法常列在整部剧的别名里）。从属于年份的「第 N 季」、
///    隔着一层作品目录的数字在解析路径时就已经排除。
/// 3. **未定**：名字对不上不等于第 1 季，缩写、收藏夹、归档目录看起来一样。线索不丢，搜索
///    照样带着它；暂按哪一季由强到弱：
///
///    | 依据 | 管多大 | 来自哪里 |
///    |---|---|---|
///    | 用户指定的季集 | 只管那个文件 | 用户 |
///    | 文件自己的 AniDB 身份核对过的绑定 | 只管那个文件 | 文件哈希 |
///    | 跨站映射表里有 / 没有那一季 | 整个目录 | 映射表 + 各季集数（[judgeMappedSeason]）；映射表坏一轮时用库里记着的条目与集数 |
///    | 和合集里别的文件抢第 1 季的同一集：过半的集 → 按线索，不到一半 → 第 1 季 | 整个目录 | 合集里现有的文件 |
///    | 库里已有的绑定 | 只管那个文件 | 上一轮 |
///    | 都没有 → 第 1 季 | 整个目录 | 缺省 |
///
/// 目录级的结论只由**现有的文件**和**这一轮拿到的资料**算出，不看上一轮绑在哪。所以同一批
/// 文件不论分几次、按什么顺序放进来，最后绑在同一季；集数、映射表后来才知道的也一样。代价是
/// 证据变了整个目录会一起换季，不会留一半在原处。
///
/// 上一轮的绑定可能只是猜的，只在目录级一条证据都没有时让那个文件待在原处，不替同目录的别的
/// 文件作证。这时结论仍会受历史影响：过半撞号绑到第 2 季之后，把撞号的文件移走，原来的留在
/// 第 2 季，此后再加进来的按第 1 季。库里没有记那次绑定凭的是什么，分不出来。
///
/// 过半一律按集数算，不按文件数：同一集的 v2 不是另一份证据。
///
/// 未定的不管暂按哪一季都要发说明，见 [videoSeasonNotes]。
VideoSeasonJudgement judgeVideoSeasons(
  Map<String, LocalEpisodeKey> fileKeys,
  VideoSeasonEvidence evidence,
) {
  final VideoMetadataWork? primary = evidence.resources.firstOrNull;
  if ((primary != null && primary.kind != VideoMetadataMediaKind.tv) ||
      !fileKeys.values.any((LocalEpisodeKey key) => key.hint != null)) {
    return (keys: fileKeys, open: const <OpenSeasonGroup>[]);
  }
  final List<String> raw = <String>[
    for (final VideoMetadataWork work in evidence.resources) ...<String>[
      work.title,
      ?work.originalTitle,
      ...work.aliases,
    ],
  ];
  final Set<String> titles = <String>{
    ...TitleNormalizer.normalizeAll(raw),
    ...evidence.indexedTitles,
  }..remove('');
  final Set<String> owners = <String>{
    ...titles,
    ...TitleNormalizer.normalizeAll(<String>[
      evidence.localTitle,
      for (final ParsedMediaName parsed in FilenameParser.parseAll(<String>[
        ...raw,
        evidence.localTitle,
      ]))
        parsed.title,
    ]),
  }..remove('');
  final WorkNames names = WorkNames(
    main: <List<String>>[
      <String>[?primary?.title, ?primary?.originalTitle],
    ],
  );
  final int? entrySeason =
      primary != null && primary.provider != VideoMetadataProviderKind.tmdb
      ? inferredVideoWorkSeason(primary)
      : null;

  // TMDB 的季表随作品详情一次给全；别的主源一个条目一季，说明不了没有哪一季。
  final Set<int> listed = primary?.provider == VideoMetadataProviderKind.tmdb
      ? <int>{
          for (final VideoMetadataSeason season in primary!.seasons)
            season.seasonNumber,
        }
      : const <int>{};

  /// true / false = 核对得出，null = 未定。
  bool? isSeason(VideoSeasonHint hint) {
    if (hint.season == 1 || entrySeason == hint.season) return true;
    if (!hint.marked) {
      return names.isSeasonNumber(hint.title, hint.season) ??
          // 正名里就有这个数，资料里又没有那一季，也没有去掉数字的另一部：没有别的可能了。
          (listed.contains(1) &&
                  !listed.contains(hint.season) &&
                  !evidence.fileTitles.contains(
                    TitleNormalizer.normalize(hint.title),
                  ) &&
                  names.mentions(hint.season)
              ? false
              : null);
    }
    return owners.contains(TitleNormalizer.normalize(hint.title)) ? true : null;
  }

  final Map<String, LocalEpisodeKey> keys = <String, LocalEpisodeKey>{};
  final Map<(String, int), List<String>> undecided =
      <(String, int), List<String>>{};
  fileKeys.forEach((String uid, LocalEpisodeKey key) {
    if (key.hint == null) {
      keys[uid] = key;
      return;
    }
    VideoSeasonHint? open;
    for (final VideoSeasonHint hint in key.hints) {
      switch (isSeason(hint)) {
        case true:
          keys[uid] = key.confirmHint(hint);
          return;
        case false:
          continue;
        case null:
          open ??= hint;
      }
    }
    if (open == null) {
      keys[uid] = key.rejectHint();
      return;
    }
    keys[uid] = key.keepHint(open);
    (undecided[(open.written, open.season)] ??= <String>[]).add(uid);
  });
  if (undecided.isEmpty) return (keys: keys, open: const <OpenSeasonGroup>[]);

  // 暂按第 1 季时各文件要占的位置 → 占它的有几个目录（确定了季号的文件算同一个）。用户指定
  // 过的文件占的是指定的位置。
  final Map<int, Set<(String, int)?>> claims = <int, Set<(String, int)?>>{};
  void claim(String uid, LocalEpisodeKey key, (String, int)? group) {
    final ((int, int) at, (String, int)? by) = switch (evidence.pins[uid]) {
      final (int, int) pin => (pin, null),
      null => ((1, key.episode), group),
    };
    if (at.$1 == 1) (claims[at.$2] ??= <(String, int)?>{}).add(by);
  }

  final Set<String> pending = <String>{
    for (final List<String> uids in undecided.values) ...uids,
  };
  keys.forEach((String uid, LocalEpisodeKey key) {
    if (pending.contains(uid)) return;
    if (key.season == 1 || evidence.pins.containsKey(uid)) {
      claim(uid, key, null);
    }
  });
  undecided.forEach(((String, int) group, List<String> uids) {
    for (final String uid in uids) {
      claim(uid, fileKeys[uid]!, group);
    }
  });
  final List<OpenSeasonGroup> open = <OpenSeasonGroup>[];
  undecided.forEach(((String, int) group, List<String> uids) {
    final Set<String> voters = <String>{
      for (final String uid in uids)
        if (!evidence.pins.containsKey(uid)) uid,
    };
    final Set<int> episodes = <int>{
      for (final String uid in voters) fileKeys[uid]!.episode,
    };
    final int clashes = episodes
        .where((int episode) => claims[episode]!.length > 1)
        .length;
    final bool contested = clashes * 2 > episodes.length;
    final Set<String> movable = <String>{};
    for (final String uid in uids) {
      final VideoHeldSeason? held = evidence.held[uid];
      final bool verified = held != null && held.verified;
      if (!verified && voters.contains(uid)) movable.add(uid);
      keys[uid] = keys[uid]!.leaveUndecided(
        verified || clashes == 0
            ? math.max(1, held?.season ?? 1)
            : contested
            ? group.$2
            : 1,
      );
    }
    if (movable.isNotEmpty) {
      open.add((voters: voters, movable: movable, contested: contested));
    }
  });
  return (keys: keys, open: open);
}

/// 未定的季号线索最后按什么处理的说明，一段写着季号的名字（目录名 / 文件名）一条。[boundKeyOf] 给出文件最终绑到的
/// (季, 集)，没绑上返回 null；[yielded] 是那一集已经被别的文件占了的，同样没绑上；[holding] 是
/// 占着的那一集另有确定是它的文件、因为先绑上而没动的；[settled] 是绑定已由文件身份 / 用户指定
/// 决定的文件，不需要说明。[seasonsKnown] 为 false 时这一轮有季没拿到，没有分集可绑只是暂时的。
List<SourceScrapeIssue> videoSeasonNotes({
  required VideoSourceScrapeWork work,
  required String title,
  required Map<String, LocalEpisodeKey> keys,
  required (int, int)? Function(VideoBookRow member) boundKeyOf,
  Set<String> yielded = const <String>{},
  Set<String> holding = const <String>{},
  Set<String> settled = const <String>{},
  bool seasonsKnown = true,
}) {
  final Map<(String, int), List<VideoBookRow>> groups =
      <(String, int), List<VideoBookRow>>{};
  for (final VideoBookRow member in work.members) {
    final LocalEpisodeKey? key = keys[member.bookUid];
    if (key == null || !key.undecided || settled.contains(member.bookUid)) {
      continue;
    }
    (groups[(key.hint!.written, key.hint!.season)] ??= <VideoBookRow>[]).add(
      member,
    );
  }
  return <SourceScrapeIssue>[
    for (final MapEntry<(String, int), List<VideoBookRow>> group
        in groups.entries)
      () {
        final Map<String, int> outcomes = <String, int>{};
        for (final VideoBookRow member in group.value) {
          final String outcome = yielded.contains(member.bookUid)
              ? '要占的那一集已经有别的文件、未绑定'
              : switch (boundKeyOf(member)) {
                  (final int season, _) => '暂按第 $season 季',
                  null when !seasonsKnown => '那一季的资料这一轮没拿到、未绑定',
                  null => '资料里没有对应的分集、未绑定',
                };
          outcomes[outcome] = (outcomes[outcome] ?? 0) + 1;
        }
        final String outcome = outcomes.length == 1
            ? outcomes.keys.single
            // 顺序不随文件放进来的先后变。
            : '里 ${(outcomes.keys.toList()..sort()).map((String key) => '${outcomes[key]} 个$key').join('；')}';
        final int held = group.value
            .where((VideoBookRow member) => holding.contains(member.bookUid))
            .length;
        final String rivals = held == 0
            ? ''
            : '。其中 $held 集另有文件写明是它，先绑上的没有动，后放进来的未绑定';
        return SourceScrapeIssue(
          workTitle: work.title,
          path: rootRegistry.tryResolveNullable(group.value.first.videoPath),
          message:
              '${group.value.any((VideoBookRow member) => !keys[member.bookUid]!.hint!.fromFileName) ? '目录' : '文件名'}'
              '「${group.key.$1}」写着第 ${group.key.$2} 季，但核对不出它说的是不是「$title」的季号：'
              '${group.value.length} 个文件$outcome$rivals。不对的话请在分集里手动指定，之后重刮不再改。',
        );
      }(),
  ];
}

/// [keys] 里与只看路径和目录指定的结果不同的那些（识别词偏移过、弱线索确认过），折成覆盖表给
/// 只认覆盖表的下游用。
Map<String, (int, int)> videoScrapeFileKeyOverrides(
  VideoSourceScrapeWork work,
  Map<String, LocalEpisodeKey> keys,
  AssignedDirectorySeasons directorySeasons,
) => <String, (int, int)>{
  for (final VideoBookRow member in work.members)
    if ((
          keys[member.bookUid],
          localEpisodeKeyFor(
            member,
            const <String, (int, int)>{},
            directorySeasons,
          ),
        )
        case (final LocalEpisodeKey key, final LocalEpisodeKey? path)
        // 线索被推翻的键与只看路径暂按的相同，但它已经有结论。
        when key.key != path?.key || (path!.undecided && !key.undecided))
      member.bookUid: key.key,
};

/// 搜索用的季号，取第一个文件的：所在目录指定过就是它，否则文件名、目录名。[tentative] = 来自未定的线索：同名作品里它能帮着挑出有这一季
/// 的那部，但不能因为没有这一季就否掉候选。
({int? season, bool tentative}) videoScrapeSearchSeason(
  VideoSourceScrapeWork work,
  VideoNameInfo filename,
  Map<String, LocalEpisodeKey> fileKeys,
  AssignedDirectorySeasons directorySeasons,
) {
  final VideoBookRow first = work.members.first;
  if (directorySeasons.seasonOf(first.videoPath) ?? filename.season
      case final int season) {
    return (season: season, tentative: false);
  }
  final LocalEpisodeKey? key = fileKeys[first.bookUid];
  if (key != null && key.undecided) {
    return (season: key.hint!.season, tentative: true);
  }
  return (
    season: key != null
        ? key.statedSeason
        // 没有集号的文件（原盘）没有键，只问目录。
        : directorySeasonOfVideoPath(storedPathNamingText(first.videoPath)),
    tentative: false,
  );
}

/// 单条目资料源（一个 id = 一季）的条目是本地的第几季。合集里几季都有时，条目标题写着季号
/// 的按标题，没写的按最早那一季。null = 本地没写季号。
///
/// [locked] = 用户指定或 AniDB 身份核对过、而且现在就绑着的文件 → 所在季（[lockedVideoSeasons]）。
/// 有它就只看它：条目当时就是那一季，改算成别的季，这些绑定会连同那一季一起消失。
int? videoScrapeEntrySeason(
  VideoSourceScrapeWork work,
  VideoNameInfo filename,
  Map<String, LocalEpisodeKey> fileKeys,
  AssignedDirectorySeasons directorySeasons,
  VideoMetadataWork entry, {
  Map<String, int> locked = const <String, int>{},
}) {
  final Set<int> seasons = <int>{
    if (locked.isNotEmpty)
      ...locked.values
    else
      for (final LocalEpisodeKey key in fileKeys.values)
        if (key.season > 0) key.season,
  };
  if (locked.isNotEmpty || seasons.length > 1) {
    final int? own = inferredVideoWorkSeason(entry);
    return seasons.contains(own) ? own : seasons.reduce(math.min);
  }
  final LocalEpisodeKey? first = fileKeys[work.members.first.bookUid];
  return first != null && first.undecided
      ? first.season
      : videoScrapeSearchSeason(
          work,
          filename,
          fileKeys,
          directorySeasons,
        ).season;
}

/// 补充资料合完之后，核对按文件编号的成员在卡片里有没有那一集，没有的换到真实位置：
///
/// 1. 键是 TMDB 编号（按整季集号命名的续作 `Show - 04`）→ 经 [numbering] 换算成卡片编号；
/// 2. 季号来自目录名、资料里没有这一季，而全部成员都在同一个季号下 → 那个数字不区分季
///    （`The 4th Season/`、资料源把几季排成一季），按第 1 季。这一轮有季没拿到
///    （[seasonsKnown] 为 false）时，资料里没有说明不了什么，不换；
/// 3. 季号是文件名明写的、TMDB 的季表里却根本没有这一季，而作品的正名里就有这个数字
///    （`Kaiju No. 8 - S08E01`）→ 旧版本把作品名里的数字当季号改的名，按第 1 季。别的资料源一个
///    条目一季，卡片上的季号本来就是照文件编的，没有季表可比。
///
/// [fileKeys] 是文件编号（[videoScrapeFileKeys]）；[assigned] 里的成员键已经是卡片编号
/// （多季折算 / AniDB 链接 / 用户手动），只占位、不动。换过去的位置已有别的成员时也不动。
Map<String, (int, int)> resolveCardEpisodeOverrides({
  required VideoMetadataWork metadata,
  required Map<String, LocalEpisodeKey> fileKeys,
  required Map<String, (int, int)> assigned,
  TmdbCardNumbering? numbering,
  bool seasonsKnown = true,
}) {
  if (metadata.kind != VideoMetadataMediaKind.tv) {
    return const <String, (int, int)>{};
  }
  final Set<(int, int)> card = <(int, int)>{
    for (final VideoMetadataSeason season in metadata.seasons)
      for (final VideoMetadataEpisode episode in season.episodes)
        (season.seasonNumber, episode.episodeNumber),
  };
  final Set<int> seasons = <int>{for (final (int season, _) in card) season};
  final Map<String, LocalEpisodeKey> open = <String, LocalEpisodeKey>{
    for (final MapEntry<String, LocalEpisodeKey> entry in fileKeys.entries)
      if (!assigned.containsKey(entry.key)) entry.key: entry.value,
  };
  final Set<int> listedSeasons = <int>{
    for (final VideoMetadataSeason season in metadata.seasons)
      season.seasonNumber,
  };
  final WorkNames names = WorkNames(
    main: <List<String>>[
      <String>[metadata.title, ?metadata.originalTitle],
    ],
  );
  final Set<int> localSeasons = <int>{
    for (final (int season, _) in assigned.values) season,
    for (final LocalEpisodeKey key in open.values) key.season,
  };
  final Set<(int, int)> taken = <(int, int)>{
    ...assigned.values,
    for (final LocalEpisodeKey key in open.values)
      if (card.contains(key.key)) key.key,
  };
  final Map<String, (int, int)> result = <String, (int, int)>{};
  void place(String bookUid, (int, int) key) {
    if (card.contains(key) && taken.add(key)) result[bookUid] = key;
  }

  open.forEach((String bookUid, LocalEpisodeKey key) {
    if (card.contains(key.key)) return;
    final (int, int)? projected = numbering?.cardKeyOf(key.season, key.episode);
    if (key.source == VideoSeasonSource.assignedDirectory) {
      // 用户说的是卡片上的第几季：换算只能换集号，资料里没有这一季也不能挪到别的季。
      if (projected != null && projected.$1 == key.season) {
        place(bookUid, projected);
      }
    } else if (projected != null && card.contains(projected)) {
      place(bookUid, projected);
    } else if (seasonsKnown &&
        (key.source == VideoSeasonSource.directory || key.undecided) &&
        !seasons.contains(key.season) &&
        localSeasons.length == 1) {
      place(bookUid, (1, key.episode));
    } else if (seasonsKnown &&
        metadata.provider == VideoMetadataProviderKind.tmdb &&
        key.source == VideoSeasonSource.fileName &&
        key.season > 1 &&
        listedSeasons.contains(1) &&
        !listedSeasons.contains(key.season) &&
        names.mentions(key.season)) {
      place(bookUid, (1, key.episode));
    }
  });
  return result;
}

int? videoScrapeParsedYear(VideoSourceScrapeWork work) {
  final List<String> candidates = <String>[
    work.title,
    for (final VideoBookRow row in work.members) ...<String>[
      p.basenameWithoutExtension(storedPathNamingText(row.videoPath)),
      p.basename(p.dirname(rootRegistry.localPathOrEmpty(row.videoPath))),
      p.basename(
        p.dirname(p.dirname(rootRegistry.localPathOrEmpty(row.videoPath))),
      ),
    ],
  ];
  // 年份必须经过仓内唯一的 anitomy 式解析器。直接在整段路径上找 4 位数字会
  // 把 `[1920x1080]` 的 1920 当成年份，随后严格匹配会把真正的 2015 候选拒掉。
  // 逐候选解析还保留了文件名 > 父目录 > 祖父目录的确定优先级。
  for (final String candidate in candidates) {
    final int? year = FilenameParser.parse(candidate).year;
    if (year != null) return year;
  }
  return null;
}

/// 主源分级是否成人向：MAL / Jikan `Rx - Hentai`，AniDB `restricted` 映射的
/// `R18+`，以及 TMDB 自己的 `adult` 折成的 `R18+`。`R+ - Mild Nudity` 不算。
bool videoScrapeIsAdultContentRating(String? contentRating) {
  final String rating = (contentRating ?? '').trim().toUpperCase();
  return rating.startsWith('RX') || rating.startsWith('R18');
}

bool videoScrapeNeedsTmdbSupplement(
  VideoMetadataWork work,
  bool episodesComplete,
) =>
    (work.plot?.trim().isEmpty ?? true) ||
    work.credits.isEmpty ||
    hasIncompleteMalCredits(work) ||
    !work.images.any(
      (VideoMetadataImage image) => image.kind == VideoMetadataImageKind.cover,
    ) ||
    !work.images.any(
      (VideoMetadataImage image) =>
          image.kind == VideoMetadataImageKind.backdrop,
    ) ||
    (work.kind == VideoMetadataMediaKind.tv &&
        (!episodesComplete || work.seasons.isEmpty));

bool videoScrapeIsUsableResolution(VideoMetadataResolution resolution) =>
    resolution.status == VideoMetadataResolutionStatus.matched ||
    resolution.status == VideoMetadataResolutionStatus.ambiguous;

List<VideoMetadataLookup> videoScrapeLookupsForNfo(VideoMetadataWork? nfo) {
  if (nfo == null) return const <VideoMetadataLookup>[];
  final List<VideoMetadataId> ids = <VideoMetadataId>[
    ...nfo.ids.where((VideoMetadataId id) => id.isDefault),
    ...nfo.ids.where((VideoMetadataId id) => !id.isDefault),
  ];
  return <VideoMetadataLookup>[
    for (final VideoMetadataId id in ids)
      if (VideoMetadataProviderKind.values.asNameMap()[id.type]
          case final VideoMetadataProviderKind provider)
        VideoMetadataLookup(
          provider: provider,
          externalId: id.value,
          mediaKind: nfo.kind,
          episodeGroupId: nfo.episodeGroupId,
        ),
  ];
}

VideoMetadataLookup? videoScrapeLookupForProvider(
  Iterable<VideoMetadataLookup> lookups,
  VideoMetadataProviderKind provider,
) {
  for (final VideoMetadataLookup lookup in lookups) {
    if (lookup.provider == provider) return lookup;
  }
  return null;
}

VideoMetadataLookup? videoScrapeLookupForCandidate(
  VideoMetadataWork work,
  VideoMetadataProviderKind provider,
) {
  final VideoMetadataId? id = work.ids
      .where(
        (VideoMetadataId value) =>
            value.type.toLowerCase() == provider.name &&
            value.value.trim().isNotEmpty,
      )
      .firstOrNull;
  return id == null
      ? null
      : VideoMetadataLookup(
          provider: provider,
          externalId: id.value,
          mediaKind: work.kind,
          episodeGroupId: work.episodeGroupId,
        );
}

bool videoScrapeSameLookup(
  VideoMetadataLookup first,
  VideoMetadataLookup second,
) =>
    first.provider == second.provider &&
    first.externalId == second.externalId &&
    first.mediaKind == second.mediaKind;

VideoMetadataWork videoScrapeWithAnidbId(VideoMetadataWork work, int anidbId) =>
    work.copyWith(
      ids: <VideoMetadataId>[
        ...work.ids.where((VideoMetadataId id) => id.type != 'anidb'),
        VideoMetadataId(type: 'anidb', value: '$anidbId'),
      ],
    );

VideoMetadataWork videoScrapePreserveTmdbIdentity(
  VideoMetadataWork primary,
  VideoMetadataLookup? persisted,
) {
  if (persisted == null ||
      persisted.provider != VideoMetadataProviderKind.tmdb ||
      persisted.mediaKind != primary.kind) {
    return primary;
  }
  final VideoMetadataId? current = primary.ids
      .where((VideoMetadataId id) => id.type.trim().toLowerCase() == 'tmdb')
      .firstOrNull;
  if (current != null && current.value.trim() != persisted.externalId) {
    // A fresh AniDB cross-reference explicitly changed. Do not attach the
    // episode group belonging to the old TMDB identity.
    return primary;
  }
  return primary.copyWith(
    ids: current == null
        ? <VideoMetadataId>[
            ...primary.ids,
            VideoMetadataId(type: 'tmdb', value: persisted.externalId),
          ]
        : primary.ids,
    episodeGroupId: primary.episodeGroupId ?? persisted.episodeGroupId,
  );
}

VideoMetadataWork videoScrapePreserveHistoricalIdentities(
  VideoMetadataWork primary,
  Iterable<VideoMetadataLookup> persisted,
) {
  final List<VideoMetadataId> ids = <VideoMetadataId>[...primary.ids];
  // 是否可选为主源与是否保留旧交叉引用是两件事。当前作品返回的同源
  // 身份优先，尤其不能把旧主键也写成 primary。TMDB 的 movie/tv 命名
  // 空间及 episode group 已由 videoScrapePreserveTmdbIdentity 单独判定。
  final Set<String> authoritative = <String>{
    primary.provider.name,
    for (final VideoMetadataId id in ids) id.type.trim().toLowerCase(),
  };
  final Set<(VideoMetadataProviderKind, String)> seen =
      <(VideoMetadataProviderKind, String)>{};
  for (final VideoMetadataLookup lookup in persisted) {
    if (lookup.provider == VideoMetadataProviderKind.local ||
        lookup.provider == VideoMetadataProviderKind.mediaserver ||
        lookup.provider == VideoMetadataProviderKind.tmdb ||
        authoritative.contains(lookup.provider.name)) {
      continue;
    }
    final String value = lookup.externalId.trim();
    if (value.isEmpty || !seen.add((lookup.provider, value))) continue;
    ids.add(VideoMetadataId(type: lookup.provider.name, value: value));
  }
  return ids.length == primary.ids.length
      ? primary
      : primary.copyWith(ids: ids);
}

/// 最终资料是否就是离线索引指到的那部作品（MAL id、TMDB id 或 AniDB id 对得上）。
bool videoScrapeResolvedFromOffline(
  VideoMetadataWork work,
  AnimeOfflineIdentity offline,
) {
  final String? malId = videoScrapeLookupForCandidate(
    work,
    VideoMetadataProviderKind.mal,
  )?.externalId;
  final String? tmdbId = videoScrapeLookupForCandidate(
    work,
    VideoMetadataProviderKind.tmdb,
  )?.externalId;
  final String? anidbId = videoScrapeLookupForCandidate(
    work,
    VideoMetadataProviderKind.anidb,
  )?.externalId;
  return (offline.malId != null && malId == '${offline.malId}') ||
      (tmdbId != null &&
          tmdbId ==
              offline
                  .lookupFor(VideoMetadataProviderKind.tmdb, work.kind)
                  ?.externalId) ||
      anidbId == '${offline.anidbId}';
}

/// 候选给 AI 的稳定键，与 resolver 合并候选时的去重键同形（provider:externalId）。
String videoScrapeAiCandidateKey(
  VideoSourceScrapeConfirmationCandidate candidate,
) => '${candidate.lookup.provider.name}:${candidate.lookup.externalId}';

/// 交给 AI 的候选类型：资料源**自己说了**的类型，说不出就 null（BUG-5282）。
///
/// AniDB 的 [VideoMetadataWork.kind] 不是候选的真实类型：标题目录命中只有标题
/// 与 id，kind 是本地这次的搜索类型；完整资料里 OVA / Web / TV Special 也按本地
/// 形态回填（`_mediaKindForAnime`）。把它当候选类型给模型，单文件（按电影搜）
/// 搜到的 TV 系列会被标成「movie」，模型看到「类型不符」就压低置信度、不采用。
/// AniDB 只认原始 `type` 里的 Movie / TV Series；MAL / TMDB 的 kind 来自资料源本身。
VideoMetadataMediaKind? videoScrapeAiCandidateKind(VideoMetadataWork work) {
  if (work.provider != VideoMetadataProviderKind.anidb) return work.kind;
  final Map<String, Object?>? payload = work.rawPayload;
  if (payload == null ||
      payload[AniDbVideoMetadataProvider.catalogOnlyPayloadKey] == true) {
    return null;
  }
  return switch ('${payload['type'] ?? ''}'.trim().toLowerCase()) {
    'movie' => VideoMetadataMediaKind.movie,
    'tv series' => VideoMetadataMediaKind.tv,
    _ => null,
  };
}

/// 候选的各语言标题：主标题 + 原名 + 别名（去空去重由 `AiVideoIdentityCandidate` 做）。
List<String> videoScrapeAiCandidateTitles(VideoMetadataWork work) => <String>[
  work.title,
  if (work.originalTitle != null) work.originalTitle!,
  ...work.aliases,
];

/// 每条让作品停在「没有身份」的运行记录都走这里，待确认清单才不会对刮过的
/// 作品说「没有记录」。来源级结账（整批没有资料源 / 封禁后跳过）一条带多个键。
String videoScrapeIssueNote(
  Iterable<VideoSourceScrapeWork> works,
  VideoScrapePendingCause cause,
  String message, {
  VideoScrapeAiOutcome aiOutcome = VideoScrapeAiOutcome.notAsked,
  int candidateCount = 0,
}) => encodeVideoScrapePendingNote(
  VideoScrapePendingNote(
    cause: cause,
    aiOutcome: aiOutcome,
    candidateCount: candidateCount,
    workKeys: <String>[
      for (final VideoSourceScrapeWork work in works) work.stableKey,
    ],
    reason: message,
  ),
);

/// 分支没显式给原因时按 resolver 状态推；推不出（状态缺失 / matched 却没
/// 资料）就是出错，不冒充「查无」。
VideoScrapePendingCause videoScrapeCauseOfStatus({
  required VideoMetadataResolutionStatus? status,
  required bool transient,
}) {
  if (transient) return VideoScrapePendingCause.providerUnavailable;
  return switch (status) {
    VideoMetadataResolutionStatus.providerUnavailable =>
      VideoScrapePendingCause.providerUnavailable,
    VideoMetadataResolutionStatus.notFound => VideoScrapePendingCause.notFound,
    VideoMetadataResolutionStatus.ambiguous =>
      VideoScrapePendingCause.awaitingConfirmation,
    VideoMetadataResolutionStatus.matched ||
    null => VideoScrapePendingCause.error,
  };
}

/// 把 resolver 的结构化失败状态翻成用户能看懂、能照着做的中文说明。
///
/// [fallback] 是 resolver 的英文诊断串，只在状态缺失时兜底。
String describeVideoScrapeFailure(
  VideoMetadataResolutionStatus? status,
  String? fallback,
) => switch (status) {
  VideoMetadataResolutionStatus.providerUnavailable =>
    '视频资料源不可用：请检查 MAL/Jikan 网络及 TMDB API 配置。${fallback == null ? '' : ' $fallback'}',
  VideoMetadataResolutionStatus.notFound =>
    '没有匹配到作品：标题、类型、年份或季号都没通过严格校验。'
        '可以改文件名/目录名，或在文件名里写明 mal=/tmdb:tv=/tmdb:movie= 等明确身份。',
  VideoMetadataResolutionStatus.ambiguous =>
    '匹配结果存在歧义，需要人工确认${fallback == null ? '' : '：$fallback'}',
  VideoMetadataResolutionStatus.matched || null => fallback ?? '没有找到严格匹配的作品',
};
