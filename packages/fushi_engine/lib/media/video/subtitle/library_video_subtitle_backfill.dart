/// 「立即给库里这**一个**视频补字幕」：互联 host 的
/// `POST /api/library/videos/<id>/subtitle/backfill` 用它。
///
/// 与刮削后自动补字幕是同一个 [VideoSubtitleBackfillService]，差别只在身份从哪来：
/// 自动那条拿的是刚刮完的 [VideoMetadataWork]，这里从库里读回已落库的作品行 +
/// provider 身份（与合集字幕面板同一个原语 [identityMediaReference]）。没刮过的
/// 视频不猜身份——拿文件名去搜正是这套服务存在要消灭的东西——如实回
/// `noIdentity`，让用户先刮削 / 手动识别。
///
/// 服务的保护原样保留：视频已有字幕源（DB）或目录里已有 sidecar 时不补
/// （`alreadyHasSubtitle`）。要换字幕先 `DELETE .../subtitle` 清掉旧的。
library;

import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart'
    show LocalEpisodeKey;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart'
    show VideoMediaReference;
import 'package:fushi_engine/foundation/engine_paths.dart' show enginePaths;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath;
import 'package:fushi_engine/media/video/metadata/download_confirmed_identity.dart'
    show DownloadConfirmedIdentityResolver, mergeDownloadConfirmedIdentity;
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart'
    show localEpisodeKeyFor;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataMediaKind;
import 'package:fushi_subtitle_ref/fushi_subtitle_ref.dart'
    show SubtitleTrackEmbedded;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show VideoSubtitleBackfillReport;

import 'package:fushi_engine/media/video/subtitle/scraped_subtitle_targets.dart'
    show identityMediaReference;
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';

/// 给 [videoId] 补一条字幕。视频不存在返回 null。
///
/// [service] 为 null（下载 / 字幕运行时还没起来）或没配任何字幕来源时回
/// `unavailable`。[language] 是这次显式要的字幕语言（硬过滤），null 时用
/// [seriesLanguage] 查到的每系列记忆，再没有就按服务的全局链。
///
/// [embeddedSelectionBlocks] 与 [confirmedIdentities] 见 [libraryVideoSubtitleTarget]。
Future<VideoSubtitleBackfillReport?> backfillLibraryVideoSubtitle({
  required FushiDatabase database,
  required VideoSubtitleBackfillService? service,
  required String videoId,
  required DownloadConfirmedIdentityResolver confirmedIdentities,
  String? language,
  SubtitleFormatChoice? format,
  String? Function(String seriesKey)? seriesLanguage,
  bool embeddedSelectionBlocks = true,
}) async {
  final VideoBookRow? book = await database.getVideoBookByBookUid(videoId);
  if (book == null) return null;
  if (service == null || service.registry.providers.isEmpty) {
    (service?.ledger ?? subtitleSearchLedger).recordSearch(
      videoId,
      language,
      SubtitleSearchFinding.failed,
    );
    return VideoSubtitleBackfillReport(
      outcome: 'unavailable',
      detail: 'no online subtitle source is configured on this host',
      searchLanguage: language,
    );
  }
  final ({SubtitleBackfillTarget? target, String? reason}) built =
      await libraryVideoSubtitleTarget(
        database,
        book,
        confirmedIdentities: confirmedIdentities,
        explicitLanguage: language,
        seriesLanguage: seriesLanguage,
        embeddedSelectionBlocks: embeddedSelectionBlocks,
      );
  final SubtitleBackfillTarget? target = built.target;
  if (target == null) {
    service.ledger.recordSearch(
      videoId,
      language,
      SubtitleSearchFinding.failed,
    );
    return VideoSubtitleBackfillReport(
      outcome: 'noIdentity',
      detail: built.reason,
      searchLanguage: language,
    );
  }
  final SubtitleBackfillResult result = await service.backfill(
    target,
    format: format,
  );
  // 原盘成员的字幕落在托管目录，播放页不会按目录发现它：没有字幕选择时登记成
  // 这一集的字幕源（与下载后重试同一条「只补空」规则，不顶掉用户的选择）。
  final String? installedPath = result.installedPath;
  if (result.installed &&
      installedPath != null &&
      target.isDiscMember &&
      !subtitleSourceBlocksBackfill(book.subtitleSource)) {
    await database.updateVideoBookSubtitleSource(
      book.bookUid,
      StoredSubtitleSource.file(rootRegistry.toStored(installedPath)),
    );
  }
  return VideoSubtitleBackfillReport(
    outcome: result.outcome.name,
    installedPath: result.installedPath,
    language: result.language,
    detail: result.detail,
    searchLanguage: service.searchLanguageOf(target),
  );
}

/// 库里一个视频 → 补字幕目标（身份取自已落库的刮削结论）。拿不出可信身份时
/// target 为 null，reason 说明为什么。
///
/// [embeddedSelectionBlocks] 为 false 时，库里存的内嵌轨选择（`embedded:<n>`）不算
/// 「已有字幕」：下载后缺字幕重试用它——那一集本该由下载流水线装上 sidecar，内嵌轨
/// 只是没有 sidecar 时的退路（实测 Crunchyroll 片源的第 0 条内嵌轨是英文）。
/// `off:` 与外挂文件路径无论如何都挡住。
///
/// [confirmedIdentities] 补下载确认身份（见 [withDownloadConfirmedIdentity]）：一批
/// 目标（一轮下载后重试）共用调用方建的同一个实例，单个视频的入口新建一个。
Future<({SubtitleBackfillTarget? target, String? reason})>
libraryVideoSubtitleTarget(
  FushiDatabase database,
  VideoBookRow book, {
  required DownloadConfirmedIdentityResolver confirmedIdentities,
  String? explicitLanguage,
  String? Function(String seriesKey)? seriesLanguage,
  bool embeddedSelectionBlocks = true,
}) async {
  if (rootRegistry.localPathOrEmpty(book.videoPath).trim().isEmpty) {
    return (target: null, reason: 'video has no local file');
  }
  // 作品行要么挂在这一集上（单文件作品 / 按集刮的成员），要么挂在它的合集上。
  final VideoMetadataWorkRow? own = await database.getVideoMetadataWorkByBook(
    book.bookUid,
  );
  VideoMetadataWorkRow? work = own;
  MediaCollectionRow? collection;
  int memberCount = 1;
  for (final MediaCollectionItemRow item
      in await database.getAllCollectionItems()) {
    if (item.mediaType != 'video' || item.entryKey != book.bookUid) continue;
    final MediaCollectionRow? row = await database.getMediaCollectionById(
      item.collectionId,
    );
    if (row == null) continue;
    // 合集名只用来查每系列字幕语言记忆；作品行已挂在这一集上时就够了。
    collection ??= row;
    if (work != null) break;
    final VideoMetadataWorkRow? shared = await database
        .resolveVideoMetadataWorkForCollection(row.id);
    if (shared == null) continue;
    work = shared;
    collection = row;
    memberCount = (await database.getCollectionItems(
      row.id,
    )).where((MediaCollectionItemRow i) => i.mediaType == 'video').length;
    break;
  }
  if (work == null) {
    return (
      target: null,
      reason: 'video has not been scraped; scrape or identify it first',
    );
  }
  final List<VideoMetadataProviderIdentityRow> identities = await database
      .getVideoMetadataProviderIdentities(workId: work.id);
  if (identities.isEmpty) {
    return (target: null, reason: 'scraped work has no provider identity');
  }
  final VideoMetadataProviderIdentityRow primary = identities.firstWhere(
    (VideoMetadataProviderIdentityRow row) => row.isPrimary,
    orElse: () => identities.first,
  );
  // 季集号：先取刮削落库的逐文件分集绑定（[libraryVideoEpisodeBinding]），没有再
  // 退回文件名解析（与刮削后自动补同一判据，见 scrapedSubtitleTargets）。原盘
  // 分集成员的文件名是 `00001.p03.mpls`，解析不出集号；它的集号是刮削协调器按
  // 盘内顺序给的覆盖，只在绑定表里。多集作品里两样都认不出集号就不配，配上去只能
  // 是碰运气。
  final bool single = own != null || memberCount <= 1;
  final bool disc = isDiscMemberPath(
    rootRegistry.localPathOrEmpty(book.videoPath),
  );
  final ({int season, int episode, int? runtimeMinutes})? bound =
      await libraryVideoEpisodeBinding(database, book.bookUid);
  final LocalEpisodeKey? parsed = disc
      ? null
      : localEpisodeKeyFor(
          book,
          const <String, (int, int)>{},
          await AssignedDirectorySeasons.load(database),
        );
  // 单文件电影没有集号（「Doraemon Movie 25」的 25 是系列序号），同
  // scrapedSubtitleTargets。
  final bool movie = single && work.mediaType == 'movie';
  final int? episode = movie ? null : (bound?.episode ?? parsed?.episode);
  if (episode == null && !single) {
    return (
      target: null,
      reason: disc
          ? 'disc episode has no scraped episode binding; rescrape the disc'
          : 'cannot tell which episode this file is from its name',
    );
  }
  // 没绑定、路径上又只有没核对过的季号线索时不猜季号：暂按的第 1 季会把真正那一季的字幕滤掉。
  final int? season = episode == null || (bound == null && parsed!.undecided)
      ? null
      : (bound?.season ?? parsed?.season);
  final String? series = collection?.name.trim().toLowerCase();
  final VideoMediaReference scraped = identityMediaReference(
    providerId: primary.provider,
    kind: work.mediaType == 'movie'
        ? VideoMetadataMediaKind.movie
        : VideoMetadataMediaKind.tv,
    externalIds: libraryWorkExternalIds(identities),
    title: work.title,
    originalTitle: work.originalTitle,
    year: work.year,
    season: season,
    episode: episode,
  );
  return (
    target: SubtitleBackfillTarget(
      bookUid: book.bookUid,
      videoPath: rootRegistry.localPathOrEmpty(book.videoPath),
      hasExistingSubtitle: subtitleSourceBlocksBackfill(
        book.subtitleSource,
        embeddedSelectionBlocks: embeddedSelectionBlocks,
      ),
      media: await withDownloadConfirmedIdentity(
        confirmedIdentities,
        videoPath: rootRegistry.localPathOrEmpty(book.videoPath),
        media: scraped,
      ),
      // 分集自己的时长比作品级 runtime 准（作品级常是「每集约 24 分钟」的均值，
      // 电影就是片长）。
      scrapedRuntimeMinutes: bound?.runtimeMinutes ?? work.runtimeMinutes,
      contentLanguage: await declaredContentLanguage(
        database,
        MediaKind.video,
        book.bookUid,
        own: book.language,
        preferredCollectionId: collection?.id,
      ),
      originalLanguage: work.originalLanguage,
      explicitLanguage:
          explicitLanguage ??
          (series == null ? null : seriesLanguage?.call(series)),
      managedSubtitleDirectory: disc
          ? (await enginePaths.videoSubtitlesDirectory()).path
          : null,
    ),
    reason: null,
  );
}

/// 搜字幕时，文件名以外说得出这个视频是第几季的两样库内事实。
typedef LibrarySubtitleSeasonFacts = ({
  /// 用户给所在目录指定的季号；没有、或逐文件指定过季集为 null。
  int? directorySeason,

  /// 刮削绑到的 (季, 集)；没绑过为 null。
  (int, int)? bound,
});

/// 读 [bookUid] 的 [LibrarySubtitleSeasonFacts]，喂给 `videoSubtitleTerms`。
///
/// 两样各读各的：哪样读不到只是少了那一样，交给 [onReadFailed]，另一样照用——绑定读不到不能连
/// 用户指定的目录季号一起丢掉。
Future<LibrarySubtitleSeasonFacts> librarySubtitleSeasonFacts(
  FushiDatabase database,
  String bookUid, {
  required void Function(Exception error) onReadFailed,
}) async {
  Future<T?> read<T extends Object>(Future<T?> Function() query) async {
    try {
      return await query();
    } on Exception catch (error) {
      onReadFailed(error);
      return null;
    }
  }

  return (
    directorySeason: await read<int>(
      () async => (await assignedDirectorySeasonsOf(database, <VideoBookRow>[
        ?await database.getVideoBookByBookUid(bookUid),
      ]))[bookUid],
    ),
    bound: await read<(int, int)>(
      () async => switch (await libraryVideoEpisodeBinding(database, bookUid)) {
        (:final int season, :final int episode, runtimeMinutes: _) => (
          season,
          episode,
        ),
        null => null,
      },
    ),
  );
}

/// [bookUid] 这个视频文件在刮削落库时绑定的分集：季号、集号、分集时长。一文件绑
/// 多集（双集连播）取最小的那集；没绑定返回 null。
///
/// 这是库里唯一同时覆盖「文件名能解析」与「文件名解析不了」（原盘分集、绝对集号、
/// 手动改绑）的集号来源——展示的集号就是它，字幕按它搜才与用户看到的一致。
///
/// 所在目录指定了季号之后，绑在别的季上的旧绑定不算数（还没来得及重新刮削），返回 null，由调用方
/// 按指定的季号和文件名上的集号来。
Future<({int season, int episode, int? runtimeMinutes})?>
libraryVideoEpisodeBinding(FushiDatabase database, String bookUid) async {
  final VideoFileEpisodeRows rows = await database.getVideoFileEpisodeRows(
    <String>[bookUid],
  );
  if (rows.episodes.isEmpty) return null;
  final Map<int, int> seasonNumbers = <int, int>{
    for (final VideoMetadataSeasonRow s in rows.seasons) s.id: s.seasonNumber,
  };
  final int? assigned = (await assignedDirectorySeasonsOf(
    database,
    <VideoBookRow>[?await database.getVideoBookByBookUid(bookUid)],
  ))[bookUid];
  if (assigned != null) {
    seasonNumbers.removeWhere((int _, int season) => season != assigned);
  }
  VideoEpisodeSlotRow? first;
  for (final VideoEpisodeSlotRow e in rows.episodes) {
    if (!seasonNumbers.containsKey(e.seasonId)) continue;
    if (first == null ||
        seasonNumbers[e.seasonId]! < seasonNumbers[first.seasonId]! ||
        (e.seasonId == first.seasonId &&
            e.episodeNumber < first.episodeNumber)) {
      first = e;
    }
  }
  if (first == null) return null;
  return (
    season: seasonNumbers[first.seasonId]!,
    episode: first.episodeNumber,
    runtimeMinutes: first.runtimeMinutes,
  );
}

/// 补字幕身份 = 库内刮削身份 + 产出这个文件的下载任务确认过的身份（只补缺）。
///
/// 刮削后自动补、下载后缺字幕重试、控制通道补字幕都经这里，三条路对同一个文件
/// 搜的是同一份身份：刮削主源是 TMDB 时库内身份不带 AniList，Jimaku 就找不到
/// 条目（BUG-3926）。规则见 [mergeDownloadConfirmedIdentity]。
///
/// [confirmedIdentities] 由批量调用方建一次、整批共用（见
/// [DownloadConfirmedIdentityResolver]）：逐集新建就是逐集全表扫描下载文件行。
Future<VideoMediaReference> withDownloadConfirmedIdentity(
  DownloadConfirmedIdentityResolver confirmedIdentities, {
  required String videoPath,
  required VideoMediaReference media,
}) async {
  final VideoMediaReference? confirmed = await confirmedIdentities.referenceFor(
    videoPath,
  );
  return confirmed == null
      ? media
      : mergeDownloadConfirmedIdentity(media, confirmed);
}

/// 库里存的主字幕源是否算「已有字幕」、挡住补字幕。null 不挡；`off:`（用户显式关闭）与
/// 外挂文件挡（本机解析不了的文件同样挡：那是用户的选择，不替它换）；内嵌轨选择按
/// [embeddedSelectionBlocks]。
bool subtitleSourceBlocksBackfill(
  StoredSubtitleSource? subtitleSource, {
  bool embeddedSelectionBlocks = true,
}) => switch (subtitleSource) {
  null => false,
  StoredSubtitleNonPath(ref: SubtitleTrackEmbedded()) =>
    embeddedSelectionBlocks,
  StoredSubtitleNonPath() || StoredSubtitleFile() => true,
};

/// 作品的 provider 身份行 → `externalIds`（provider 归一成小写）。同一 provider
/// 有多行（大小写不同的旧行）时**保留首选**：主身份（`isPrimary`）在前，其余按
/// 原顺序，先到先得——与刮削确认的身份优先序一致，不让一条旧的非主身份行把
/// 主身份 id 顶掉（否则字幕会按另一部作品去搜）。
Map<String, String> libraryWorkExternalIds(
  List<VideoMetadataProviderIdentityRow> identities,
) {
  final Map<String, String> ids = <String, String>{};
  for (final VideoMetadataProviderIdentityRow row
      in <VideoMetadataProviderIdentityRow>[
        ...identities.where(
          (VideoMetadataProviderIdentityRow r) => r.isPrimary,
        ),
        ...identities.where(
          (VideoMetadataProviderIdentityRow r) => !r.isPrimary,
        ),
      ]) {
    final String provider = row.provider.trim().toLowerCase();
    final String id = row.externalId.trim();
    if (provider.isEmpty || id.isEmpty) continue;
    ids.putIfAbsent(provider, () => id);
  }
  return ids;
}
