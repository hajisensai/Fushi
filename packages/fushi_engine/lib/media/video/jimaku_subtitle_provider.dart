import 'package:fushi_core/fushi_core.dart' show VideoSubtitlePinProvider;
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_archive.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_source_season.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';

class JimakuVideoSubtitleProvider
    implements VideoSubtitleProvider, VideoSubtitleConnectionWarmup {
  JimakuVideoSubtitleProvider({
    required JimakuClient client,
    this.priority = 100,
    bool closesClient = false,
  }) : _client = client,
       _closesClient = closesClient;

  final JimakuClient _client;
  final bool _closesClient;

  @override
  final int priority;

  @override
  String get id => 'jimaku';

  /// 把发现层的裸 TMDB 数字 id 编码成 Jimaku 的 `tv:<id>` / `movie:<id>`（BUG-1849）。
  ///
  /// TMDB 的电影与剧集是两个独立号段，媒体种类必须一起编码，否则会张冠李戴。
  /// 分类过滤（[JimakuAnimeFilter]）与检索键是正交两件事：这里只负责后者。
  static String? tmdbIdFor(VideoMediaReference? media) {
    final int? tmdbId = media?.tmdbId;
    if (tmdbId == null) return null;
    return jimakuTmdbId(
      movie: media!.mediaKind == VideoMetadataMediaKind.movie,
      tmdbId: tmdbId,
    );
  }

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async {
    // 剧场版前缀（「映画ドラえもん …」）让 Jimaku 的模糊搜索零命中，变体紧跟原词。
    final List<String> fallbacks = jimakuQueryVariants(<String>[
      request.effectiveQuery,
      ...request.alternateTitles,
      if (request.media?.originalTitle != null) request.media!.originalTitle!,
    ]);
    try {
      final VideoSubtitlePinnedEntry? pinned = request.pinnedEntry;
      final List<JimakuEntry> entries;
      if (pinned != null) {
        // 钉选条目：按 id 直取，不按作品身份 / 标题搜（拍板台 design-b3-n1-jimaku-pin）。
        // 条目没了（被站方删 / 合并）如实报 notFound，不退回模糊搜——用户钉它正是因为
        // 自动匹配选错了。
        final JimakuEntry? entry = await _pinnedEntry(pinned);
        if (entry == null) {
          return ProviderBatchResult<VideoSubtitleCandidate>.failure(
            ExternalProviderFailure(
              providerId: 'jimaku',
              operation: 'search',
              kind: ExternalProviderFailureKind.notFound,
              message: 'the pinned Jimaku entry ${pinned.entryId} is gone',
            ),
          );
        }
        entries = <JimakuEntry>[entry];
      } else {
        entries = await _searchEntriesFor(request, fallbacks);
      }
      final List<VideoSubtitleCandidate> candidates =
          <VideoSubtitleCandidate>[];
      final List<ExternalProviderFailure> failures =
          <ExternalProviderFailure>[];
      for (final JimakuEntry entry in entries) {
        // 候选的季号是来源事实，不是请求意图（HBK-AUDIT-049）：只有条目的 AniList id
        // 与请求作品对上时，请求季号才是这个条目的季号；文本 / TMDB 回退搜到的条目
        // 可能是任何一季，只认条目名里的季度记号，再由各文件名覆盖。
        final int? entrySeason = jimakuEntrySeason(entry, request);
        // 电影条目没有「集」：文件名里的「Movie 25」会被当成第 25 集，按集过滤只会
        // 误伤，整季包补列也无从谈起——一次不带集号的列表就是全部。
        final int? episode = entry.flags.movie
            ? null
            : request.effectiveEpisode;
        List<JimakuFile> files;
        final List<JimakuFile> packs;
        // 按集问服务端失败：本条目已拿到的可用候选（本地筛中的单集 + 整季包）照样
        // 交出去，失败如实带回，不继续问后面的条目（失败多半是限流，再问只会更糟）。
        Object? episodeLookupError;
        StackTrace? episodeLookupStack;
        try {
          // 先列一次全表：整季压缩包（BUG-3000 跟进，`Show (01-26).zip` 猜不出单集，
          // 服务端 `?episode=` 会把它滤掉）只能从全表补，这一次省不掉。
          final List<JimakuFile> all = await _client.listFiles(
            entry.id,
            throwOnError: true,
          );
          packs = <JimakuFile>[
            for (final JimakuFile file in all)
              if (file.archiveFormat != null) file,
          ];
          files = episode == null
              ? all
              : <JimakuFile>[
                  for (final JimakuFile file in all)
                    if (file.episode == episode) file,
                ];
          // 集号以服务端为准，本地筛只是省一次往返的快路径。服务端 `?episode=` 用
          // anitomy 解析文件名、认集号**区间**（`Show - 01-02.ass` 同时算第 1、2 集），
          // 还按 anime-relations 把续作连番映射回本季集号（第二季条目里的
          // `Show - 14.ass` 算第 2 集）；本地 [parseSubtitleEpisode] 只取单个集号、
          // 不懂映射。所以本地一条没筛中，或全表的集号有歧义（[jimakuEpisodeNumberingAmbiguous]：
          // 区间 / 解析不出 / 续作里的连番命名）时，再按集问一次服务端，单集结果以
          // 服务端为准并入本地命中——本地有命中就跳过服务端，会把同集另一种编号的
          // 版本（常常正是要的语言）整个漏掉（BUG-5360）。
          if (episode != null &&
              all.any((JimakuFile file) => file.archiveFormat == null) &&
              (files.isEmpty ||
                  jimakuEpisodeNumberingAmbiguous(
                    all,
                    season: entrySeason ?? request.effectiveSeason,
                  ))) {
            try {
              files = <JimakuFile>[
                ...await _client.listFiles(
                  entry.id,
                  episode: episode,
                  throwOnError: true,
                ),
                ...files,
              ];
            } on Object catch (error, stack) {
              episodeLookupError = error;
              episodeLookupStack = stack;
            }
          }
        } on Object catch (error) {
          // 排在最前的条目都没问到 = 整次搜索失败；后面的条目失败（典型是限流）
          // 不该把已经拿到的候选一起丢掉，如实带着失败返回部分结果。
          if (candidates.isEmpty) rethrow;
          failures.add(_jimakuFailure('search', error));
          break;
        }
        final Set<String> seen = <String>{};
        for (final JimakuFile file in <JimakuFile>[...files, ...packs]) {
          final SubtitleArchiveFormat? archive = file.archiveFormat;
          if (!file.isTextSubtitle && archive == null) continue;
          if (!seen.add(file.url)) continue;
          final String language = detectSubtitleLanguage(file.name) ?? '';
          // 压缩包名常不带语言标记：认不出语言的包保留（下载后按包内文件再认），
          // 不能因为「名字里没写 ja」把整季包当成别的语言滤掉。
          if (request.languages.isNotEmpty &&
              !request.languages.contains(language) &&
              !(archive != null && language.isEmpty)) {
            continue;
          }
          candidates.add(
            _JimakuSubtitleCandidate(
              entry: entry,
              file: file,
              language: language,
              season: subtitleSourceFileSeason(
                fileName: file.name,
                entrySeason: entrySeason,
              ),
              providerPriority: priority,
              wantedEpisode: episode,
              // 带集号搜到的单集文件就是这一集：服务端按连番映射回来的
              // `Show - 14.ja.srt` 本地解析是 14，候选若照抄它，下游按候选集号
              // 对集（任务附加字幕、批量）就对不上请求的第 2 集。
              episode: archive == null ? (episode ?? file.episode) : null,
              requestedLanguages: request.languages,
            ),
          );
        }
        if (episodeLookupError != null) {
          if (candidates.isEmpty) {
            // 原样重抛（保留原栈），与本条目在全表那一步失败时的传播一致。
            Error.throwWithStackTrace(episodeLookupError, episodeLookupStack!);
          }
          failures.add(_jimakuFailure('search', episodeLookupError));
          break;
        }
      }
      return ProviderBatchResult<VideoSubtitleCandidate>(
        items: candidates,
        failures: failures,
        successfulProviderCount: 1,
      );
    } on Exception catch (error) {
      return ProviderBatchResult<VideoSubtitleCandidate>.failure(
        _jimakuFailure('search', error),
      );
    }
  }

  /// 钉选条目 → Jimaku 条目；id 不是数字（坏数据）或站上已没有这个条目为 null。
  Future<JimakuEntry?> _pinnedEntry(VideoSubtitlePinnedEntry pinned) async {
    switch (pinned.provider) {
      case VideoSubtitlePinProvider.jimaku:
        final int? id = int.tryParse(pinned.entryId);
        if (id == null) return null;
        return _client.getEntry(id);
    }
  }

  /// 不钉选时按作品身份 / 标题搜条目，只留与作品标题最像的几个。
  Future<List<JimakuEntry>> _searchEntriesFor(
    VideoSubtitleSearchRequest request,
    List<String> fallbacks,
  ) async {
    final List<JimakuEntry> found = await _client.searchEntries(
      anilistId: request.media?.anilistId,
      // 真人剧的权威关联键：AniList 只覆盖动画，没有它就只能拿显示名去模糊碰（BUG-1849）。
      tmdbId: tmdbIdFor(request.media),
      queryFallbacks: fallbacks,
      // Jimaku 的 anime 过滤是硬相等且服务端默认 true：真人剧必须显式 false 才搜得到。
      // 三态由请求方（扩展桥/未来的 UI 开关）经 [_animeFilterFor] 决定——曾经这里
      // 同时传 bool `anime:` 与 animeFilter 两个参数，而分流只看后者，前者传了不生效。
      throwOnError: true,
      animeFilter: _animeFilterFor(request),
    );
    // 泛化回退词一次能搜出几十个条目，逐条列文件会把 25 次/窗口的配额当场打穿
    // （见 [kJimakuMaxEntriesPerSearch]）：只列与作品标题最像的几个。
    return pickJimakuEntriesForTitles(found, fallbacks);
  }

  @override
  /// Jimaku 无下载配额概念，允许为语言标签白下一次。
  @override
  bool get allowsFreeProbeDownload => true;

  @override
  Future<VideoSubtitleDownload> download(
    VideoSubtitleCandidate candidate,
  ) async {
    if (candidate is! _JimakuSubtitleCandidate) {
      throw const ExternalProviderFailure(
        providerId: 'jimaku',
        operation: 'download',
        kind: ExternalProviderFailureKind.unsupported,
        message: 'candidate belongs to another provider',
      );
    }
    try {
      final bytes = await _client.downloadFile(
        candidate.file.url,
        throwOnError: true,
      );
      if (bytes == null || bytes.isEmpty) {
        throw const ExternalProviderFailure(
          providerId: 'jimaku',
          operation: 'download',
          kind: ExternalProviderFailureKind.unavailable,
          message: 'subtitle download failed',
          retryable: true,
        );
      }
      if (!candidate.isArchivePack) {
        return VideoSubtitleDownload(
          bytes: bytes,
          fileName: candidate.file.name,
          language: candidate.language,
        );
      }
      // 整季包：与 SubDL 同一套解包（RAR / 7z 抛 unsupported）。单集按搜索时的集号
      // 从包内挑，挑不出就报错——给第 1 集的字幕等于静默装错；全部文件随下载带回，
      // 合集批量据此逐集拆分。
      final List<ArchivedSubtitle> extracted = extractArchivedSubtitles(
        bytes,
        fallbackFileName: candidate.file.name,
        providerId: 'jimaku',
      );
      // 搜索时无法从包名判断语言，只能解包后执行同一硬过滤。把过滤后的条目交给
      // 批量下载，避免它重新选回被用户明确排除的语言；条目语言优先于包名。
      final List<ArchivedSubtitle> entries = extracted
          .where(
            (ArchivedSubtitle entry) =>
                candidate.requestedLanguages.isEmpty ||
                candidate.requestedLanguages.contains(
                  detectSubtitleLanguage(entry.fileName) ?? candidate.language,
                ),
          )
          .toList();
      final ArchivedSubtitle? picked = pickArchivedSubtitle(
        entries,
        episode: candidate.wantedEpisode,
        fallbackToFirst: false,
      );
      if (picked == null) {
        throw ExternalProviderFailure(
          providerId: 'jimaku',
          operation: kSubtitleArchiveOperation,
          kind: ExternalProviderFailureKind.notFound,
          message: entries.isEmpty
              ? 'Jimaku archive contained no text subtitle'
              : 'Jimaku archive has no file for episode '
                    '${candidate.wantedEpisode}',
        );
      }
      return VideoSubtitleDownload(
        bytes: picked.bytes,
        fileName: picked.fileName,
        language: detectSubtitleLanguage(picked.fileName) ?? candidate.language,
        archiveEntries: entries,
      );
    } on Exception catch (error) {
      throw _jimakuFailure('download', error);
    }
  }

  @override
  Future<void> warmUpConnection() => _client.warmUpConnection();

  @override
  void close() {
    if (_closesClient) _client.close();
  }
}

/// 把发现层的分类映射成 Jimaku 的 `anime` 硬过滤（BUG-1694）。
///
/// anime → 只搜动画；movie/tv → 先真人、空了再动画（[JimakuAnimeFilter.liveActionFirst]）。
/// movie/tv 不是「确证真人」：刮削侧只要没挂 AniDB / AniList id 就落到这两档，而只刮了
/// TMDB 的动画剧场版（哆啦A梦剧场版）照样有动画条目——只搜真人档等于这类片子永远
/// 补不上字幕。真人剧命中时请求数不变。连 media 都没有（纯文本搜索请求）才看请求自带的
/// [VideoSubtitleSearchRequest.anime] 提示，它也没有才两档都试。
///
/// 那个 `anime` 字段此前是**死字段**：声明了、注释写着「只有 Jimaku 消费」，却没有
/// 任何地方读它——扩展桥要表达「用户明说了这是番剧/真人剧」时只能绕开 registry 自己
/// 直连 JimakuClient。接上它，纯文本搜索请求才有办法在没有 media 引用的前提下收敛。
JimakuAnimeFilter _animeFilterFor(VideoSubtitleSearchRequest request) {
  return switch (request.media?.discoveryCategory) {
    VideoDiscoveryCategory.anime => JimakuAnimeFilter.anime,
    VideoDiscoveryCategory.movie ||
    VideoDiscoveryCategory.tv => JimakuAnimeFilter.liveActionFirst,
    null => switch (request.anime) {
      true => JimakuAnimeFilter.anime,
      false => JimakuAnimeFilter.liveAction,
      null => JimakuAnimeFilter.either,
    },
  };
}

/// Jimaku 条目 → 作品身份自述（BUG-3068）。纯函数。
///
/// 种类只认正面证据：`flags.movie` 为真、或 TMDB id 带 `movie:` / `tv:` 号段。
/// `flags.movie` 为假**不**等于剧集——条目没被编辑标记过的电影同样是假。
SubtitleWorkClaim jimakuEntryWorkClaim(JimakuEntry entry) {
  final RegExpMatch? tmdb = RegExp(
    r'^(movie|tv):(\d+)$',
  ).firstMatch(entry.tmdbId?.trim().toLowerCase() ?? '');
  final VideoMetadataMediaKind? tmdbKind = switch (tmdb?.group(1)) {
    'movie' => VideoMetadataMediaKind.movie,
    'tv' => VideoMetadataMediaKind.tv,
    _ => null,
  };
  return SubtitleWorkClaim(
    titles: <String?>[entry.name, entry.japaneseName].nonNulls,
    kind: tmdbKind ?? (entry.flags.movie ? VideoMetadataMediaKind.movie : null),
    anilistId: entry.anilistId,
    tmdbId: tmdbKind == null ? null : int.tryParse(tmdb!.group(2)!),
  );
}

/// Jimaku 条目层面的季号事实（[subtitleSourceEntrySeason]）：条目就是请求钉选的那个
/// （用户亲手认定它属于这部作品），或条目的 AniList id 与请求作品的 AniList id 相等，
/// 才采信请求季号（Jimaku 按季各开条目、各挂 AniList id），否则只看条目名里唯一的季度
/// 记号。纯函数。
int? jimakuEntrySeason(JimakuEntry entry, VideoSubtitleSearchRequest request) {
  final int? requested = request.media?.anilistId;
  final VideoSubtitlePinnedEntry? pinned = request.pinnedEntry;
  return subtitleSourceEntrySeason(
    identityConfirmed:
        (pinned != null &&
            pinned.provider == VideoSubtitlePinProvider.jimaku &&
            pinned.entryId == '${entry.id}') ||
        (requested != null &&
            entry.anilistId != null &&
            entry.anilistId == requested),
    requestedSeason: request.effectiveSeason,
    entryNames: <String?>[entry.name, entry.englishName, entry.japaneseName],
  );
}

/// 条目全表的单集文件集号是否有本地解析认不准的歧义（BUG-5360）。纯函数。
///
/// 本地 [parseSubtitleEpisode] 只取单个集号、不懂续作连番映射；以下任一情形
/// 本地命中都不完整，要再按集问一次服务端：
/// - 有单集文本字幕本地解析不出集号；
/// - 文件名带集号区间（`Show - 01-02.ass`），本地只认得其中一个；
/// - 续作（[season] ≥ 2）里有一组同模板的文件从大于 1 的集号起编——典型是按全系列
///   连番命名（第二季条目里的 `Show - 14.ja.srt` 是第 2 集），与按本季编号的
///   `Show - 02.en.srt` 混在一起时，本地按 2 只筛得中后者。只在续作里看这一条：
///   第一季的编号就是本季编号，零散上传（只传了 15~17 集）不该多花一次配额。
bool jimakuEpisodeNumberingAmbiguous(
  Iterable<JimakuFile> files, {
  required int? season,
}) {
  final Map<String, int> minByTemplate = <String, int>{};
  for (final JimakuFile file in files) {
    if (file.archiveFormat != null || !file.isTextSubtitle) continue;
    final int? parsed = file.episode;
    if (parsed == null) return true;
    for (final RegExpMatch m in _episodeRangePattern.allMatches(file.name)) {
      final int from = int.parse(m.group(1)!);
      final int to = int.parse(m.group(2)!);
      if (to > from) return true;
    }
    final String template = file.name.toLowerCase().replaceAll(
      RegExp(r'\d+'),
      '#',
    );
    final int? seen = minByTemplate[template];
    if (seen == null || parsed < seen) minByTemplate[template] = parsed;
  }
  if (season == null || season < 2) return false;
  return minByTemplate.values.any((int first) => first > 1);
}

/// 紧挨着的集号区间 `01-02` / `01~02` / `01～02`（两侧不带空格，免得把
/// `S3 - 05` 这种季号 + 分隔符 + 集号误认成区间；三位数以内、两侧不连着别的
/// 数字或连字符，避开年份与 `2024-01-02` 这类日期）。
final RegExp _episodeRangePattern = RegExp(
  r'(?<![\d.\-])(\d{1,3})[-~～](\d{1,3})(?![\d\-])',
);

class _JimakuSubtitleCandidate extends VideoSubtitleCandidate {
  _JimakuSubtitleCandidate({
    required this.entry,
    required this.file,
    required String language,
    required int? season,
    required int providerPriority,
    required List<String> requestedLanguages,
    required int? episode,
    this.wantedEpisode,
  }) : requestedLanguages = List<String>.unmodifiable(requestedLanguages),
       super(
         providerId: 'jimaku',
         remoteId: '${entry.id}:${file.name}',
         fileName: file.name,
         language: language,
         providerPriority: providerPriority,
         releaseName: entry.name,
         season: season,
         // 整季包没有单集集号（`(01-26).zip` 会被解析成第 1 集），由调用方传 null，
         // 否则批量会把整包当成第 1 集的字幕。
         episode: episode,
         fileSize: file.size,
         uploadedAtMs: file.lastModifiedMs,
         collectionId: '${entry.id}',
         collectionLabel: entry.name,
         archiveFormat: file.archiveFormat,
         work: jimakuEntryWorkClaim(entry),
       );

  final JimakuEntry entry;
  final JimakuFile file;

  /// 搜索时请求的集号：整季包下载后按它从包内挑文件（null = 没给集号）。
  final int? wantedEpisode;

  /// 显式语言硬过滤：无语言标签的压缩包延迟到解包后按内部文件名判断。
  final List<String> requestedLanguages;
}

ExternalProviderFailure _jimakuFailure(String operation, Object error) {
  if (error is! JimakuRequestException) {
    return ExternalProviderFailure.fromException(
      providerId: 'jimaku',
      operation: operation,
      error: error,
    );
  }
  final int? status = error.statusCode;
  return ExternalProviderFailure(
    providerId: 'jimaku',
    operation: operation,
    kind: switch (status) {
      401 => ExternalProviderFailureKind.unauthorized,
      403 => ExternalProviderFailureKind.forbidden,
      429 => ExternalProviderFailureKind.rateLimited,
      _ =>
        status == null
            ? ExternalProviderFailureKind.invalidResponse
            : ExternalProviderFailureKind.unavailable,
    },
    message: status == null
        ? 'Jimaku returned an invalid response'
        : 'Jimaku returned HTTP $status',
    statusCode: status,
    retryable: status == 429 || (status != null && status >= 500),
  );
}
