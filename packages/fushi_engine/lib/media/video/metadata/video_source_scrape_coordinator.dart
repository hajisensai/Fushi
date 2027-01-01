/// 视频来源规范刮削协调器：按作品识别、抓取、写 v77/兼容投影并安全导出 NFO/图片。
library;

export 'package:fushi_engine/media/video/disc/disc_release_set.dart'
    show stripDiscVolumeMarker;
export 'package:fushi_engine/media/video/metadata/video_scrape_episode_linker.dart'
    show discOrdinalEpisodeOverrides;
export 'package:fushi_engine/media/video/metadata/video_scrape_identity_policy.dart'
    show describeVideoScrapeFailure;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:meta/meta.dart';
import 'package:drift/drift.dart' show Value;
import 'package:http/http.dart' as http;
import 'package:fushi_engine/foundation/work_cancel.dart';
import 'package:fushi_engine/media/collections/collection_cover.dart'
    show applyScrapedCollectionCover;
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart'
    show blurayPlaylistLooksEpisodic, kBlurayMaxPlaylistBytes;
import 'package:fushi_engine/media/video/bluray/bluray_playlist.dart'
    show BlurayPlaylist, parseBlurayPlaylist;
import 'package:fushi_engine/media/video/bluray/bluray_episode.dart'
    show isBlurayEpisodePath;
import 'package:fushi_engine/media/video/bluray/bluray_source.dart'
    show isBlurayPlaylistPath;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/media/video/disc/disc_release_set.dart'
    show discPathTitleNames, isDiscVolumeLabel, stripDiscVolumeMarker;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/anidb_file_identity_store.dart';
import 'package:fushi_engine/media/video/metadata/anidb_hash_identity_service.dart';
import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';
import 'package:fushi_engine/media/video/metadata/mal_video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/stored_video_card.dart';
import 'package:fushi_engine/media/video/metadata/tmdb_episode_matcher.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/anidb_video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_asset_downloader.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_work_loader.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_languages.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_merge.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_nfo_builder.dart';
import 'package:fushi_engine/media/video/metadata/video_nfo_reader.dart';
import 'package:fushi_engine/media/video/metadata/video_sidecar_artifact_store.dart';
import 'package:fushi_engine/media/video/metadata/video_sidecar_target_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_sidecar_writer.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/metadata/absolute_episode_alignment.dart'
    show resolveAbsoluteEpisodeOverrides;
import 'package:fushi_engine/media/video/metadata/zero_based_episode_alignment.dart';
import 'package:fushi_engine/media/video/metadata/download_confirmed_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart'
    show hasCanonicalVideoMetadataIdentity;
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/strm_file.dart'
    show lacksLocalMediaFile;
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show isPlaylistManifestPath;
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart'
    show AiChatFailure, kAiCancelledCode;
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_batch_work.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_episode_linker.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_identity_policy.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_cli/fushi_cli.dart' show AiSettlement, withAiSettle;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/video/metadata/anidb_title_catalog.dart';
import 'package:fushi_engine/media/video/metadata/anime_episode_relations.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/cover_file_writer.dart';
import 'package:fushi_engine/media/video/metadata/anime_identity_mapping.dart';
import 'package:fushi_engine/media/video/metadata/anime_offline_identity_resolver.dart';
import 'package:fushi_engine/media/video/scraper/scrape_identifier_words.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart';

class VideoSourceScrapeCoordinator
    implements
        VideoSourceScrapeRunner,
        VideoSourceScrapeInterruptible,
        VideoSourceScrapeManualBinding,
        VideoSourceScrapeEpisodeOrdering,
        VideoSourceScrapeAiIdentify {
  /// 默认装配：哈希服务与离线 id 接力**共用同一份** Fribb 映射表（以前各自
  /// 下载、各解一份 16 MB JSON），并接上 `anidb_file_identities` 持久层（v106）。
  factory VideoSourceScrapeCoordinator({
    required FushiDatabase database,
    required VideoSourceScrapeGlobalConfig config,
    VideoMetadataProviderRegistry? registry,
    VideoMetadataProviderKind? primaryProvider,
    AnidbHashIdentityService? hashIdentityService,
    VideoMetadataAssetDownloader? assetDownloader,
    AnimeIdentityMapping? identityMapping,
    AnimeOfflineIdentityResolver? offlineIdentityResolver,
    bool enableOfflineTitleIndex = false,
    AnimeEpisodeRelationsCatalog? episodeRelations,
    VideoMetadataProviderRegistry Function(String locale)?
    localeRegistryFactory,
    Future<void> Function(VideoScrapedWorkNotice notice)? onWorkScraped,
    AiVideoIdentityAdvisor? aiIdentityAdvisor,
  }) {
    final AnimeIdentityMapping? sharedMapping =
        identityMapping ??
        (enableOfflineTitleIndex ? AnimeIdentityMapping() : null);
    final VideoMetadataProviderRegistry effectiveRegistry =
        registry ?? _createRegistry(config);
    // 集信息首选 AniDB HTTP anime XML（Shoko：一次拿全集播出日），UDP EPISODE 兜底。
    Future<AnidbEpisodeInfo?> episodeInfoFromXml({
      required int animeId,
      required int episodeId,
    }) async {
      final VideoMetadataProvider? provider = effectiveRegistry.provider(
        VideoMetadataProviderKind.anidb,
      );
      if (provider is! AniDbVideoMetadataProvider) return null;
      return provider.episodeInfo(animeId: animeId, episodeId: episodeId);
    }

    return VideoSourceScrapeCoordinator._(
      database: database,
      config: config,
      registry: effectiveRegistry,
      primaryProvider: primaryProvider,
      hashIdentityService: hashIdentityService,
      resolvedHashIdentityService:
          hashIdentityService ??
          AnidbHashIdentityService(
            enabled: config.hashEnabled,
            config: config.anidbUdpConfig,
            mapping: sharedMapping,
            episodeInfoSource: episodeInfoFromXml,
            store: AnidbFileIdentityDatabaseStore(database),
          ),
      assetDownloader: assetDownloader,
      identityMapping: identityMapping,
      resolvedIdentityMapping: sharedMapping,
      offlineIdentityResolver: offlineIdentityResolver,
      enableOfflineTitleIndex: enableOfflineTitleIndex,
      episodeRelations: episodeRelations,
      localeRegistryFactory: localeRegistryFactory,
      onWorkScraped: onWorkScraped,
      aiIdentityAdvisor: aiIdentityAdvisor,
    );
  }

  VideoSourceScrapeCoordinator._({
    required this.database,
    required this.config,
    required VideoMetadataProviderRegistry? registry,
    required VideoMetadataProviderKind? primaryProvider,
    required AnidbHashIdentityService? hashIdentityService,
    required AnidbHashIdentityService resolvedHashIdentityService,
    required VideoMetadataAssetDownloader? assetDownloader,
    required AnimeIdentityMapping? identityMapping,
    required AnimeIdentityMapping? resolvedIdentityMapping,
    required AnimeOfflineIdentityResolver? offlineIdentityResolver,
    required bool enableOfflineTitleIndex,
    required AnimeEpisodeRelationsCatalog? episodeRelations,
    required VideoMetadataProviderRegistry Function(String locale)?
    localeRegistryFactory,
    required this.onWorkScraped,
    required this.aiIdentityAdvisor,
  }) : primaryProvider = primaryProvider ?? config.primaryProvider,
       _localeRegistryFactory =
           localeRegistryFactory ??
           ((String locale) => _createRegistry(config, locale: locale)),
       episodeRelations =
           episodeRelations ??
           (enableOfflineTitleIndex ? AnimeEpisodeRelationsCatalog() : null),
       _ownsEpisodeRelations = episodeRelations == null,
       registry = registry ?? _createRegistry(config),
       assetDownloader = assetDownloader ?? VideoMetadataAssetDownloader(),
       hashIdentityService = resolvedHashIdentityService,
       identityMapping = resolvedIdentityMapping,
       _ownsHashIdentityService = hashIdentityService == null,
       _ownsRegistry = registry == null,
       _ownsAssetDownloader = assetDownloader == null,
       _ownsIdentityMapping = identityMapping == null,
       _store = VideoMetadataDatabaseStore(database) {
    // 离线标题索引与 id 接力都要联网拉数据包（AniDB 标题包 / Fribb 表），所以
    // 默认关闭：只有生产装配点显式打开，或测试注入自己的 resolver，绝不让
    // 单测因为默认构造去下载 20MB 数据。
    this.offlineIdentityResolver =
        offlineIdentityResolver ??
        (enableOfflineTitleIndex
            ? AnimeOfflineIdentityResolver(
                catalog: AniDbTitleCatalog(),
                mapping: this.identityMapping!,
                ownsCatalog: true,
              )
            : null);
  }

  final FushiDatabase database;
  final VideoSourceScrapeGlobalConfig config;
  final VideoMetadataProviderRegistry registry;

  /// 全局默认主源；来源级 `provider_override` 可覆盖，见 [_sourceProvider]。
  final VideoMetadataProviderKind primaryProvider;
  final AnidbHashIdentityService hashIdentityService;
  final bool _ownsHashIdentityService;
  final VideoMetadataAssetDownloader assetDownloader;

  /// 跨站 id 映射（Fribb anime-lists）：TMDB 补充的 id 接力用；null = 不接力。
  final AnimeIdentityMapping? identityMapping;

  /// 离线标题索引阶段（设计稿 A2）：AniDB 标题包唯一精确命中 → Fribb 换 id；
  /// null = 跳过该阶段。
  late final AnimeOfflineIdentityResolver? offlineIdentityResolver;

  /// anime-relations 显式集区间重定向（设计稿 B）；null = 只按季集数累加。
  final AnimeEpisodeRelationsCatalog? episodeRelations;
  final bool _ownsEpisodeRelations;

  /// 库里补齐过的指定（[FushiDatabase.settleVideoEpisodePins]），到那部作品落库为止每轮都说明。
  final Map<String, VideoEpisodePinMove> _repairedPins =
      <String, VideoEpisodePinMove>{};

  /// 合并预处理已识别过的文件（视频路径 → 结果），主循环按文件消费一次即删。
  final Map<String, AnidbHashIdentityResult> _preIdentified =
      <String, AnidbHashIdentityResult>{};
  final bool _ownsRegistry;
  final bool _ownsAssetDownloader;
  final bool _ownsIdentityMapping;
  final VideoMetadataDatabaseStore _store;

  /// 一个作品刮完（规范数据已落库、sidecar 已写）后的通知。
  ///
  /// 刮削本身**不做**字幕：它是全仓唯一解析出规范身份（AniDB/TMDB id + 原名）
  /// 的地方，而字幕搜索的准确率几乎完全取决于身份准不准。把「谁需要字幕」这个
  /// 事实播出去，由消费方（AppModel → VideoSubtitleBackfillService）决定要不要
  /// 补、按什么偏好补——刮削协调器不该长出网络字幕依赖，也不该被字幕失败拖慢。
  ///
  /// 回调抛出的异常会被吞掉并记进本次 run 的 warnings，绝不让补字幕影响刮削结论。
  final Future<void> Function(VideoScrapedWorkNotice notice)? onWorkScraped;

  /// AI 识别顾问；null 或其 [AiVideoIdentityAdvisor.capabilityKey] 为 null = 不启用，
  /// 歧义直接进人工确认 / 待确认（旧行为）。
  ///
  /// 两处参与：resolver 判定 ambiguous 后在已取回的候选里选；查无时给搜索词让
  /// 资料源重搜一轮（重搜结果同样要经 AI 判定达到
  /// [kAiVideoIdentityAutoAcceptConfidence] 才采用）。采用后的绑定 / 写库路径与
  /// 人工确认完全相同。AI 故障不把刮削标失败，但会记 `ai:failed` 运行警告、把作品
  /// 当作临时失败（补刮下轮再试）。
  final AiVideoIdentityAdvisor? aiIdentityAdvisor;

  /// 同一套 AI 配置、同一目录、同一批候选只问一次（键 = 能力键 + 提问
  /// [AiVideoIdentityQuery.cacheKey]）。能力键进键：换了提供商 / 模型必须重问。
  final Map<String, AiVideoIdentityDecision> _aiIdentityCache =
      <String, AiVideoIdentityDecision>{};

  /// 外部 AI 事后给的结论（run id → 作品键 → 结论）：那一趟还没收尾时先记在这里，收尾写
  /// 报告时并进去（[_applyExternalOutcomes]）。
  final Map<int, Map<String, VideoScrapeAiOutcome>> _externalOutcomes =
      <int, Map<String, VideoScrapeAiOutcome>>{};

  /// 本趟 run 里 AI 已经失败过（网络 / 鉴权 / 超时）时记下 run id：同一趟余下的
  /// 作品跳过 AI，免得每条都等满一次请求超时；下一趟 run 照常再试。
  int? _aiIdentityFailedRunId;

  /// 本趟首次 AI 失败是否临时（见 [AiChatFailure.isTransient]）；同趟跳过 AI 的
  /// 余下作品沿用它决定是否撤掉补刮记账。
  bool _aiIdentityFailureTransient = false;

  /// 本趟是「AI 识别」单作品请求：绕过判定缓存强制重问（见 [identifyWorkWithAi]）。
  /// 与 [_activeRunId] 同一个 run 作用域。
  bool _forceFreshAiIdentity = false;

  final Set<int> _interruptedRunIds = <int>{};
  int? _activeRunId;

  /// 本趟刮削的来源级 provider 注册表与资料语言（v99 `metadata_locale`）。
  ///
  /// TMDB provider 的 `language` 是**构造期**参数，来源 locale 与全局不同时不能
  /// 复用同一个实例，所以这一趟临时建一套、跑完关掉。协调器同时只跑一趟
  /// （见 [_activeRunId]，run 生命周期本来就用单字段表达），所以作用域用字段承载
  /// 是与既有设计一致的；null = 跟随全局。每部作品开始时由 [_useLanguage] 定一次。
  VideoMetadataProviderRegistry? _scopedRegistry;
  String? _scopedLocale;

  /// 本趟建过的来源级注册表，按语言；跑完一起关掉。
  final Map<String, VideoMetadataProviderRegistry> _localeRegistries =
      <String, VideoMetadataProviderRegistry>{};

  /// 从这里起按 [locale] 取资料、合并、选图；null = 跟随全局。
  void _useLanguage(String? locale) {
    _scopedLocale = locale;
    _scopedRegistry = locale == null
        ? null
        : _localeRegistries[locale] ??= _localeRegistryFactory(locale);
  }

  /// 建「本趟的 provider 注册表」的工厂。生产装配就是 [_createRegistry]；测试注入
  /// 假工厂来断言这一趟到底拿到了哪个 locale——否则来源级 locale 是否真的传下去，
  /// 只能靠读代码判断。
  final VideoMetadataProviderRegistry Function(String locale)
  _localeRegistryFactory;

  /// 刮削管线内部一律用这个 getter 取 provider，别直接用 [registry]——后者是
  /// 全局 locale 的那套，只留给不写库的手动搜索。
  VideoMetadataProviderRegistry get _registry =>
      _batchRegistry ?? _scopedRegistry ?? registry;

  /// 正在刮的那一部用的资料源：这一批里问过的不再问。
  VideoMetadataProviderRegistry? _batchRegistry;

  /// 本趟刮削的有效资料语言（来源级覆盖 > 全局）。
  String get _locale => _scopedLocale ?? config.locale;

  /// 本趟是否按作品原语言刮（全局资料语言留空且本来源没有显式覆盖，BUG-4056）。
  /// 来源级覆盖一律走 [_scopedLocale]，所以「没有作用域 locale」就是跟随全局。
  bool get _followsOriginal =>
      _scopedLocale == null && config.followsWorkOriginalLanguage;

  /// 合并 / 选图用的资料语言：跟随原语言时取作品原语言（主源给的优先，其次
  /// TMDB 补充源的——MAL 不给原语言），与 provider 请求端按原语言取回的文字和
  /// 图片同源；推不出原语言或不跟随时就是 [_locale]。
  String _localeOf(VideoMetadataWork? work, [VideoMetadataWork? supplement]) {
    if (!_followsOriginal) return _locale;
    return VideoMetadataLanguages.primarySubtagOf(work?.originalLanguage) ??
        VideoMetadataLanguages.primarySubtagOf(supplement?.originalLanguage) ??
        _locale;
  }

  static VideoMetadataProviderRegistry _createRegistry(
    VideoSourceScrapeGlobalConfig config, {
    String? locale,
  }) => VideoMetadataProviderRegistry.production(config, locale: locale);

  /// 对刚完成下载导入的单个作品执行身份受控的刮削。
  ///
  /// [lookup] 来自发现页已确认的身份。MAL/TMDB lookup 锁定本次作品来源；
  /// 用户指定的身份失败时不回退到另一作品。
  /// provider hydration、规范数据库写入、NFO/图片 sidecar 与 run / artifact 审计
  /// 完整复用来源刮削管线。
  Future<SourceScrapeReport> scrapeImportedWork(
    VideoSourceScrapeWork work, {
    required VideoMetadataLookup lookup,
    VideoSourceScrapeCancellationToken? cancellationToken,
    VideoSourceScrapeProgressCallback? onProgress,
  }) => scrapeSource(
    // 下载导入器给的单元恒带来源；无来源的元数据写入目标不该走到真刮这里。
    ArgumentError.checkNotNull(work.source, 'work.source'),
    cancellationToken:
        cancellationToken ?? VideoSourceScrapeCancellationToken(),
    onProgress: onProgress ?? (_) {},
    plannedWorks: <VideoSourceScrapeWork>[work],
    confirmedLookups: <String, VideoMetadataLookup>{work.stableKey: lookup},
    runScope: 'work',
  );

  @override
  Future<List<VideoSourceScrapeConfirmationCandidate>> searchManualCandidates({
    SourceLibraryRow? source,
    required String workTitle,
    String? workStableKey,
    required String query,
    VideoMetadataProviderKind? provider,
    VideoMetadataMediaKind? mediaKind,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <VideoSourceScrapeConfirmationCandidate>[];
    }
    // 作品可能已不在当前计划里（文件改名/移动/删除后标题漂移，BUG-1998）。
    // 搜索只需要「电影还是剧集」这一个参数：拿不到就双形态各搜一次再按身份
    // 去重合并，绝不让只读的候选搜索因为计划回查失败而整个抛异常。
    // [source] 为 null（互联客户端代 host 刮削，7b：本机没有这部作品的来源库）
    // 时同样走双形态搜索，provider 取全局主源。
    final VideoSourceScrapeWork? work = source == null
        ? null
        : await _plannedWorkOrNull(
            source,
            workTitle,
            workStableKey: workStableKey,
          );
    final List<VideoMetadataLookup> explicit = parseExplicitVideoMetadataIds(
      <String>[trimmed],
      fallbackMediaKind:
          mediaKind ??
          (work == null ? VideoMetadataMediaKind.tv : _manualMediaKind(work)),
    );
    final bool identityInput =
        explicit.isNotEmpty ||
        trimmed.contains('://') ||
        RegExp(
          r'^(?:mal|myanimelist|tmdb|anidb|aid)\s*[:=]',
          caseSensitive: false,
        ).hasMatch(trimmed);
    final VideoMetadataProviderKind selected = source == null
        ? primaryProvider
        : await _sourceProvider(source);
    // 用户显式指定资料源时只搜它（不在可选主源白名单里的照样当查无）。
    final List<VideoMetadataProviderKind> chain = provider == null
        ? videoScrapeProviderChain(selected)
        : <VideoMetadataProviderKind>[
            if (kSelectableVideoMetadataProviders.contains(provider)) provider,
          ];
    if (identityInput) {
      final VideoMetadataLookup? lookup = explicit.length == 1
          ? explicit.single
          : null;
      // 手动给的 id 只要是可选生产主源（AniDB / MAL / TMDB）的就直取——与
      // resolver `_acceptsIdentity`、协调器 `acceptsCanonical` 同一判据。
      if (lookup == null ||
          !kSelectableVideoMetadataProviders.contains(lookup.provider) ||
          !RegExp(r'^[0-9]+$').hasMatch(lookup.externalId) ||
          (int.tryParse(lookup.externalId) ?? 0) <= 0) {
        throw const FormatException('Invalid video metadata work ID');
      }
      if (trimmed.contains('://') &&
          !<String>{'http', 'https'}.contains(Uri.tryParse(trimmed)?.scheme)) {
        throw const FormatException('Invalid video metadata work URL');
      }
      final VideoMetadataProvider? idProvider = _manualSearchProvider(
        lookup.provider,
      );
      if (idProvider == null) {
        return const <VideoSourceScrapeConfirmationCandidate>[];
      }
      final VideoMetadataWork? result = await idProvider.fetchWork(lookup);
      return <VideoSourceScrapeConfirmationCandidate>[
        if (result != null)
          VideoSourceScrapeConfirmationCandidate(
            lookup:
                lookup.provider == VideoMetadataProviderKind.bangumi ||
                    lookup.provider == VideoMetadataProviderKind.mal ||
                    lookup.provider == VideoMetadataProviderKind.anidb
                ? VideoMetadataLookup(
                    provider: lookup.provider,
                    externalId: lookup.externalId,
                    mediaKind: result.kind,
                  )
                : lookup,
            work: result,
          ),
      ];
    }
    final List<VideoMetadataMediaKind> kinds = mediaKind != null
        ? <VideoMetadataMediaKind>[mediaKind]
        : work == null
        ? const <VideoMetadataMediaKind>[
            VideoMetadataMediaKind.tv,
            VideoMetadataMediaKind.movie,
          ]
        : <VideoMetadataMediaKind>[_manualMediaKind(work)];
    final List<VideoSourceScrapeConfirmationCandidate> candidates =
        <VideoSourceScrapeConfirmationCandidate>[];
    final Set<String> seenLookups = <String>{};
    for (final VideoMetadataProviderKind providerKind in chain) {
      final VideoMetadataProvider? searchProvider = _manualSearchProvider(
        providerKind,
      );
      if (searchProvider == null) continue;
      try {
        for (final VideoMetadataMediaKind kind in kinds) {
          final List<VideoMetadataWork> results = await searchProvider.search(
            VideoMetadataSearchRequest(title: trimmed, mediaKind: kind),
          );
          for (final VideoMetadataWork candidate in results) {
            if (videoScrapeLookupForCandidate(
                  candidate,
                  searchProvider.providerKind,
                )
                case final VideoMetadataLookup lookup) {
              if (!seenLookups.add(
                '${lookup.provider.name}:${lookup.mediaKind.name}:${lookup.externalId}',
              )) {
                continue;
              }
              candidates.add(
                VideoSourceScrapeConfirmationCandidate(
                  lookup: lookup,
                  work: candidate,
                ),
              );
            }
          }
        }
      } catch (error) {
        if (!_isProviderFailure(error)) rethrow;
        // Any candidates already returned by MAL still require user choice.
        // Only a completely empty/unavailable primary search uses TMDB.
      }
      if (candidates.isNotEmpty) break;
    }
    return candidates;
  }

  @override
  Future<VideoMetadataWork?> fetchWorkForLookup(VideoMetadataLookup lookup) {
    final VideoMetadataProvider? provider = _manualSearchProvider(
      lookup.provider,
    );
    if (provider == null) return Future<VideoMetadataWork?>.value(null);
    return provider.fetchWork(lookup);
  }

  @override
  Future<List<VideoMetadataEpisodeGroupSummary>> listEpisodeGroups(
    VideoMetadataLookup lookup,
  ) {
    final VideoMetadataProvider? provider = _manualSearchProvider(
      lookup.provider,
    );
    if (provider == null || provider is! VideoMetadataEpisodeGroupProvider) {
      return Future<List<VideoMetadataEpisodeGroupSummary>>.value(
        const <VideoMetadataEpisodeGroupSummary>[],
      );
    }
    return (provider as VideoMetadataEpisodeGroupProvider).listEpisodeGroups(
      lookup,
    );
  }

  @override
  Future<SourceScrapeReport> rescrapeWorkWithLookup({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
    required VideoMetadataLookup lookup,
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
  }) async {
    final VideoSourceScrapeWork work = await _plannedWork(
      source,
      workTitle,
      workStableKey: workStableKey,
    );
    // 手动指定与下载导入共用身份受控刮削入口，保留用户选定的来源和作品 ID。
    return scrapeSource(
      source,
      cancellationToken: cancellationToken,
      onProgress: onProgress,
      plannedWorks: <VideoSourceScrapeWork>[work],
      confirmedLookups: <String, VideoMetadataLookup>{work.stableKey: lookup},
      runScope: 'work',
    );
  }

  /// 按库里已落的规范资料重写一部作品的 NFO / 图片 sidecar：**不重新识别、不重拉
  /// 资料**（无头端 `video sidecar write`）。
  ///
  /// 资料取 DB（[loadVideoMetadataWork]），分集绑定取已落库的
  /// `video_metadata_episodes.book_uid`（刮削时 [VideoMetadataDatabaseStore.apply]
  /// 写下的那把键，与当初写 sidecar 用的同一份），落盘走与刮削同一个
  /// [_writeSidecars]——同一套所有权账本、来源级写入策略与覆盖保护。图片仍按 DB 里的
  /// 远端 URL 下载。[replaceOwnArtifacts] 语义同手动指定身份重刮：只换 Fushi 自己写下
  /// 且未被改动过的旧产物。
  ///
  /// 作品不存在返回 null；没有规范身份（扫描器写的 `local` 骨架）或不属于任何已登记的
  /// 本地视频来源抛 [StateError]。
  Future<SourceScrapeReport?> rewriteSidecarsForStoredWork(
    int workId, {
    bool replaceOwnArtifacts = false,
  }) async {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) throw VideoScrapeMaintenanceActiveError();
    try {
      return await _rewriteSidecarsUnlocked(
        workId,
        replaceOwnArtifacts: replaceOwnArtifacts,
      );
    } finally {
      lease.release();
    }
  }

  Future<SourceScrapeReport?> _rewriteSidecarsUnlocked(
    int workId, {
    required bool replaceOwnArtifacts,
  }) async {
    final VideoMetadataWorkRow? row = await database.getVideoMetadataWorkById(
      workId,
    );
    if (row == null) return null;
    final VideoMetadataWork? metadata = await loadVideoMetadataWork(
      database,
      row,
    );
    if (metadata == null) {
      throw StateError('work $workId 还没有刮削身份（扫描器骨架），没有可写的 sidecar');
    }
    SourceLibraryRow? source;
    VideoSourceScrapeWork? localWork;
    for (final SourceLibraryRow candidate in await localVideoScrapeScopes(
      database,
    )) {
      for (final VideoSourceScrapeWork work in await VideoSourceWorkPlanner(
        database,
      ).plan(candidate)) {
        final bool same = row.collectionId != null
            ? work.collection?.id == row.collectionId
            : work.collection == null &&
                  work.members.length == 1 &&
                  work.members.single.bookUid == row.bookUid;
        if (same) {
          source = candidate;
          localWork = work;
          break;
        }
      }
      if (localWork != null) break;
    }
    if (source == null || localWork == null) {
      throw StateError('作品 $workId 不属于任何本机视频来源，也不是无来源本机视频');
    }
    final int sourceId = source.id;
    final Map<int, int> seasonIds = <int, int>{};
    final Map<(int, int), int> episodeIds = <(int, int), int>{};
    final Map<String, (int, int)> episodeOverrides = <String, (int, int)>{};
    for (final (
          :VideoMetadataSeasonRow season,
          :List<VideoMetadataEpisodeRow> episodes,
        )
        in await database.getVideoMetadataSeasonsWithEpisodes(workId)) {
      seasonIds[season.seasonNumber] = season.id;
      for (final VideoMetadataEpisodeRow episode in episodes) {
        episodeIds[(season.seasonNumber, episode.episodeNumber)] = episode.id;
        if (episode.bookUid case final String bookUid) {
          episodeOverrides[bookUid] = (
            season.seasonNumber,
            episode.episodeNumber,
          );
        }
      }
    }
    final _EffectiveSourceSettings settings = _EffectiveSourceSettings.from(
      await database.getVideoSourceScrapeSettings(sourceId),
      config,
      allowProtectedOverwrite: false,
      primaryProvider: primaryProvider,
    );
    final int startedAt = DateTime.now().millisecondsSinceEpoch;
    final int runId = await database.insertVideoSourceScrapeRun(
      VideoSourceScrapeRunsCompanion.insert(
        sourceId: Value<int?>(persistedScrapeSourceId(source)),
        scope: 'sidecar',
        status: 'running',
        provider: Value<String?>(metadata.provider.name),
        phase: const Value<String?>('writingSidecars'),
        startedAt: startedAt,
        updatedAt: startedAt,
      ),
    );
    final List<String> knownSourcePaths = videoScrapeKnownPathsFor(
      source,
      await database.allVideoBooks(),
    );
    try {
      final _SidecarOutcome outcome = await _writeSidecars(
        source: source,
        runId: runId,
        localWork: localWork,
        metadata: metadata,
        persisted: PersistedVideoMetadata(
          workId: workId,
          seasonIds: seasonIds,
          episodeIds: episodeIds,
          episodesByBookUid: const <String, VideoMetadataEpisode>{},
        ),
        knownSourcePaths: knownSourcePaths,
        settings: settings,
        cancellationToken: VideoSourceScrapeCancellationToken(),
        episodeOverrides: episodeOverrides,
        directorySeasons: await AssignedDirectorySeasons.load(database),
        replaceOwnArtifacts: replaceOwnArtifacts,
      );
      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: <int>[sourceId],
        totalWorks: 1,
        succeededWorks: outcome.errors.isEmpty ? 1 : 0,
        failedWorks: outcome.errors.isEmpty ? 0 : 1,
        nfoWritten: outcome.nfoWritten,
        imagesWritten: outcome.imagesWritten,
        protectedArtifacts: outcome.protectedArtifacts,
        unchangedArtifacts: outcome.unchangedArtifacts,
        warnings: List<SourceScrapeIssue>.unmodifiable(outcome.warnings),
        errors: List<SourceScrapeIssue>.unmodifiable(outcome.errors),
      );
      await _finishRun(runId, status: 'completed', report: report);
      return report;
    } catch (error) {
      await _finishRun(
        runId,
        status: 'failed',
        report: SourceScrapeReport(
          sourceIds: <int>[sourceId],
          totalWorks: 1,
          failedWorks: 1,
          errors: <SourceScrapeIssue>[
            SourceScrapeIssue(workTitle: row.title, message: error.toString()),
          ],
        ),
        lastError: error.toString(),
      );
      rethrow;
    }
  }

  @override
  bool get aiIdentityAvailable => aiIdentityAdvisor?.capabilityKey != null;

  @override
  Future<SourceScrapeReport> identifyWorkWithAi({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
  }) async {
    final VideoSourceScrapeWork work = await _plannedWork(
      source,
      workTitle,
      workStableKey: workStableKey,
    );
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) throw VideoScrapeMaintenanceActiveError();
    try {
      return await _asDatabaseWork(
        'video.identifyWorkWithAi',
        cancellationToken,
        () => _scrapeSourceUnlocked(
          source,
          cancellationToken: cancellationToken,
          onProgress: onProgress,
          plannedWorks: <VideoSourceScrapeWork>[work],
          runScope: 'work',
          forceFreshAiIdentity: true,
        ),
      );
    } finally {
      lease.release();
    }
  }

  /// BUG-5387：一次刮削登记成 [database] 的后台工作（换库的生命周期边界）。库开始关
  /// （备份恢复、合并导入、迁移……）时：[cancellationToken] 跟着取消，刮削在下一个阶段
  /// 边界停下；取消之后发出的 SQL 被拦下，旧库里读到的作品 / 视频身份写不进换上来的
  /// 新库。库侧的取消统一翻成 [VideoSourceScrapeCancelled]，任务控制器按「已取消」收尾。
  Future<SourceScrapeReport> _asDatabaseWork(
    String label,
    VideoSourceScrapeCancellationToken cancellationToken,
    Future<SourceScrapeReport> Function() body,
  ) async {
    try {
      return await database.runBackgroundWork<SourceScrapeReport>(label, (
        DatabaseWorkToken work,
      ) async {
        // 刮削结束就注销：库活一整个会话，每次刮削都挂一条回调不注销会无界累积。
        final void Function() unlink = work.onCancelled(
          cancellationToken.cancel,
        );
        try {
          return await runCancellableWork(
            cancellationToken.whenCancelled,
            body,
          );
        } finally {
          unlink();
        }
      });
    } on DatabaseWorkCancelledException {
      throw const VideoSourceScrapeCancelled();
    }
  }

  /// 在刮削工作里等一个不经数据库的操作（用户确认）：库开始关时不再等。
  static Future<T> _guardForDatabaseWork<T>(Future<T> operation) {
    final DatabaseWorkToken? work = DatabaseWorkToken.current;
    return work == null ? operation : work.guard(operation);
  }

  Future<VideoSourceScrapeWork> _plannedWork(
    SourceLibraryRow source,
    String workTitle, {
    String? workStableKey,
  }) async =>
      await _plannedWorkOrNull(
        source,
        workTitle,
        workStableKey: workStableKey,
      ) ??
      (throw VideoSourceScrapeWorkNotFound(workTitle));

  Future<VideoSourceScrapeWork?> _plannedWorkOrNull(
    SourceLibraryRow source,
    String workTitle, {
    String? workStableKey,
  }) async {
    final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
      database,
    ).plan(source);
    final List<VideoSourceScrapeWork> matching = works
        .where(
          (VideoSourceScrapeWork work) => workStableKey != null
              ? work.stableKey == workStableKey
              : work.title == workTitle,
        )
        .toList();
    // 历史记录只有标题，遇同名作品必须拒绝绑定，不能默选第一个。
    if (matching.length > 1) {
      throw VideoSourceScrapeWorkAmbiguous(workTitle);
    }
    return matching.singleOrNull;
  }

  Future<VideoMetadataProviderKind> _sourceProvider(
    SourceLibraryRow source,
  ) async => _EffectiveSourceSettings.from(
    await database.getVideoSourceScrapeSettings(source.id),
    config,
    allowProtectedOverwrite: false,
    primaryProvider: primaryProvider,
  ).provider;

  /// 取一个已配置的来源，手动搜索由上层按主源 → 兜底源顺序调用。
  VideoMetadataProvider? _manualSearchProvider(
    VideoMetadataProviderKind selected,
  ) {
    final VideoMetadataProvider? primary = registry.provider(selected);
    if (primary != null && primary.isAvailable) return primary;
    return null;
  }

  /// 剧集/电影形态由来源计划里的真实成员决定，与 [_resolveWork] 同一判据。
  VideoMetadataMediaKind _manualMediaKind(VideoSourceScrapeWork work) {
    final VideoNameInfo parsed = parseVideoFilename(
      p.basename(storedPathNamingText(work.members.first.videoPath)),
    );
    return videoScrapeLooksEpisodic(work, parsed)
        ? VideoMetadataMediaKind.tv
        : VideoMetadataMediaKind.movie;
  }

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    Map<String, VideoMetadataLookup> confirmedLookups =
        const <String, VideoMetadataLookup>{},
    String runScope = 'source',
  }) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      return Future<SourceScrapeReport>.error(
        VideoScrapeMaintenanceActiveError(),
      );
    }
    return _asDatabaseWork(
      'video.scrapeSource',
      cancellationToken,
      () => _scrapeSourceUnlocked(
        source,
        cancellationToken: cancellationToken,
        onProgress: onProgress,
        onConfirmation: onConfirmation,
        batchContext: batchContext,
        plannedWorks: plannedWorks,
        confirmedLookups: confirmedLookups,
        runScope: runScope,
      ),
    ).whenComplete(lease.release);
  }

  Future<SourceScrapeReport> _scrapeSourceUnlocked(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    Map<String, VideoMetadataLookup> confirmedLookups =
        const <String, VideoMetadataLookup>{},
    String runScope = 'source',
    bool forceFreshAiIdentity = false,
  }) async {
    // 识别结果只在本次用户批次内复用。全部来源时混来源合集共享同一份作品资料，
    // 但每个来源仍独立执行安全 sidecar 落盘；下次用户重刮会创建新 context。
    final VideoSourceScrapeBatchContext effectiveBatch =
        batchContext ?? VideoSourceScrapeBatchContext();
    // 只刮本机视频来源与无来源本机视频；「仅此一次」导入的临时行扫完即删，对它
    // 立项的批次会在行删掉后写 sidecar 记账撞外键（FK 787），它的视频在行删掉后
    // 归无来源范围刮（[isVideoScrapeScope]）。
    if (!isVideoScrapeScope(source)) {
      return SourceScrapeReport(
        sourceIds: <int>[source.id],
        warnings: <SourceScrapeIssue>[
          SourceScrapeIssue.scope(source, message: '只允许刮削已登记的本地视频来源'),
        ],
      );
    }
    final VideoSourceScrapeSettingRow? storedSettings = await database
        .getVideoSourceScrapeSettings(source.id);
    final _EffectiveSourceSettings settings = _EffectiveSourceSettings.from(
      storedSettings,
      config,
      allowProtectedOverwrite: cancellationToken.allowProtectedOverwrite,
      primaryProvider: primaryProvider,
    );
    if (!settings.enabled) {
      return SourceScrapeReport(sourceIds: <int>[source.id]);
    }

    // 来源级资料语言与全局不同 → 这一趟用一套自己的 provider（TMDB 的
    // `language` 只能在构造期给），finally 里关掉。注入进来的 registry 不属于
    // 协调器，永远只读不关（见 [_ownsRegistry]）——这里关的是本方法自己建的那套。
    final String? sourceLocale =
        settings.locale != config.locale ||
            settings.followsOriginalLanguage !=
                config.followsWorkOriginalLanguage
        ? settings.locale
        : null;
    _useLanguage(sourceLocale);

    final int startedAt = DateTime.now().millisecondsSinceEpoch;
    final int runId = await database.insertVideoSourceScrapeRun(
      VideoSourceScrapeRunsCompanion.insert(
        sourceId: Value<int?>(persistedScrapeSourceId(source)),
        scope: runScope,
        status: 'running',
        provider: Value<String?>(settings.provider.name),
        phase: const Value<String?>('planning'),
        startedAt: startedAt,
        updatedAt: startedAt,
      ),
    );
    _activeRunId = runId;
    _forceFreshAiIdentity = forceFreshAiIdentity;

    final List<SourceScrapeIssue> warnings = <SourceScrapeIssue>[];
    final List<SourceScrapeIssue> errors = <SourceScrapeIssue>[];
    int succeeded = 0;
    int failed = 0;
    int pending = 0;
    int nfoWritten = 0;
    int imagesWritten = 0;
    int protectedArtifacts = 0;
    int unchangedArtifacts = 0;
    List<VideoSourceScrapeWork> works = const <VideoSourceScrapeWork>[];
    // 本趟的已确认身份：调用方给的 + 途中按 AniDB 作品拆出来的电影子单元。
    final Map<String, VideoMetadataLookup> lookups =
        <String, VideoMetadataLookup>{...confirmedLookups};
    // 下载任务记下的身份（按 stableKey，首选在前）。它是**自动证据**，不是用户
    // 锁定：与离线索引 / 哈希映射同一档，那家拉不到就换任务里的另一个 id，都不行
    // 再按主源链严格标题搜。曾经并进 [lookups] 当显式身份，一家资料源连不上
    // （Jikan 停摆）就只剩 providerUnavailable，作品永远认不出（BUG-3073）。
    final Map<String, List<VideoMetadataLookup>> downloadEvidence =
        <String, List<VideoMetadataLookup>>{};
    try {
      cancellationToken.throwIfCancelled();
      works =
          plannedWorks ?? await VideoSourceWorkPlanner(database).plan(source);
      // 作品还没有规范身份时才用（资料源临时故障让下载那一轮没刮成时，补刮 /
      // 整源刮削靠它补上）。调用方显式给的身份优先；已有规范身份的作品不动（可能
      // 是用户后来手动改过的绑定）。
      for (final MapEntry<String, List<VideoMetadataLookup>> entry
          in (await downloadConfirmedLookupListsForWorks(
            database,
            works,
          )).entries) {
        if (lookups.containsKey(entry.key)) continue;
        final VideoSourceScrapeWork? work = works
            .where((VideoSourceScrapeWork w) => w.stableKey == entry.key)
            .firstOrNull;
        if (work == null ||
            await hasCanonicalVideoMetadataIdentity(database, work)) {
          continue;
        }
        downloadEvidence[entry.key] = entry.value;
      }
      final List<String> knownSourcePaths = videoScrapeKnownPathsFor(
        source,
        await database.allVideoBooks(),
      );
      await _publish(
        runId,
        onProgress,
        VideoSourceScrapeProgress(
          phase: VideoSourceScrapePhase.planning,
          sourceId: source.id,
          sourceLabel: source.label,
          total: works.length,
        ),
        totalWorks: works.length,
      );

      // 批级快速失败门：询问链上一家都不可用才整批停。已确认 / 已落库的身份
      // 来自任一可选主源都会按那家直取（`acceptsCanonical`），所以链外的可选
      // 主源可用时也放行，让每条作品自己按 resolver 的结构化状态结账。
      final bool hasProvider =
          <VideoMetadataProviderKind>{
            ...videoScrapeProviderChain(settings.provider),
            ...kSelectableVideoMetadataProviders,
          }.any(
            (VideoMetadataProviderKind kind) =>
                _registry.provider(kind)?.isAvailable ?? false,
          );
      if (!hasProvider && works.isNotEmpty) {
        failed = works.length;
        errors.add(
          SourceScrapeIssue.scope(
            source,
            message: videoScrapeIssueNote(
              works,
              VideoScrapePendingCause.providerUnavailable,
              describeVideoScrapeFailure(
                VideoMetadataResolutionStatus.providerUnavailable,
                null,
              ),
            ),
          ),
        );
      }

      // AniDB 明确下发 banned 后整批停手。封禁按客户端 IP 记在服务端、是 endpoint
      // 级的，继续按 3s 一条往下走：每条都注定失败，且每条都在延长封禁。provider
      // 侧已经闩住不再发请求（见 AniDbVideoMetadataProvider.isBanned），这里负责把
      // 「剩下的没做」如实结账成一条可操作说明，而不是让用户对着 N 条一模一样的分
      // 集抓取失败去猜发生了什么。
      final AniDbVideoMetadataProvider? anidb = switch (_registry.provider(
        VideoMetadataProviderKind.anidb,
      )) {
        final AniDbVideoMetadataProvider provider => provider,
        _ => null,
      };
      int startedWorks = 0;

      if (hasProvider && anidb?.isBanned != true) {
        // Shoko：文件身份决定作品归属。散在合集外、哈希指向同一部剧的单文件
        // 单元先合成一个剧集单元再进主循环（BUG-2624）。
        final List<VideoSourceScrapeWork>
        merged = await _mergeStandaloneByAnidbWork(
          works,
          source,
          lookups: lookups,
          warnings: warnings,
          token: cancellationToken,
          onHashProgress: (String path, int bytes, int totalBytes) =>
              onProgress(
                VideoSourceScrapeProgress(
                  phase: VideoSourceScrapePhase.recognizing,
                  sourceId: source.id,
                  sourceLabel: source.label,
                  currentWorkTitle: p.basename(path),
                  current: 0,
                  total: works.length,
                  message:
                      'AniDB ED2K ${p.basename(path)}：$bytes / $totalBytes 字节',
                ),
              ),
          primaryProvider: settings.provider,
        );
        if (!identical(merged, works)) {
          works = merged;
          await _publish(
            runId,
            onProgress,
            VideoSourceScrapeProgress(
              phase: VideoSourceScrapePhase.planning,
              sourceId: source.id,
              sourceLabel: source.label,
              total: works.length,
            ),
            totalWorks: works.length,
          );
        }
      }

      for (
        int index = 0;
        hasProvider && anidb?.isBanned != true && index < works.length;
        index++
      ) {
        startedWorks++;
        cancellationToken.throwIfCancelled();
        final VideoSourceScrapeWork localWork = works[index];
        final int warningsBefore = warnings.length;
        await _publish(
          runId,
          onProgress,
          VideoSourceScrapeProgress(
            phase: VideoSourceScrapePhase.recognizing,
            sourceId: source.id,
            sourceLabel: source.label,
            currentWorkTitle: localWork.title,
            current: index,
            total: works.length,
          ),
          currentWorkTitle: localWork.title,
          processedWorks: index,
          succeededWorks: succeeded,
          failedWorks: failed,
          pendingConfirmations: pending,
        );
        final VideoScrapeBatchWork batchWork =
            effectiveBatch.works[localWork.stableKey] ?? VideoScrapeBatchWork();
        // 单条作品只属于一个来源，不必替后面的来源留着。
        if (localWork.collection != null) {
          effectiveBatch.works[localWork.stableKey] = batchWork;
        }
        try {
          _useLanguage((batchWork.language ??= (locale: sourceLocale)).locale);
          _batchRegistry = batchWork.cached(_scopedRegistry ?? registry);
          final _ResolvedWork resolved = await _resolveWork(
            localWork,
            settings.provider,
            warnings,
            requestedLookup: lookups[localWork.stableKey],
            downloadLookups:
                downloadEvidence[localWork.stableKey] ??
                const <VideoMetadataLookup>[],
            cancellationToken: cancellationToken,
            onHashProgress: (String path, int bytes, int totalBytes) =>
                onProgress(
                  VideoSourceScrapeProgress(
                    phase: VideoSourceScrapePhase.recognizing,
                    sourceId: source.id,
                    sourceLabel: source.label,
                    currentWorkTitle: localWork.title,
                    current: index,
                    total: works.length,
                    message:
                        'AniDB ED2K ${p.basename(path)}：$bytes / $totalBytes 字节',
                  ),
                ),
            batch: batchWork,
            source: source,
            // 用户答过的记下来：落库前发现指定变了要重算一遍，不能为此再问一次。
            onConfirmation: onConfirmation == null
                ? null
                : (VideoSourceScrapeConfirmation confirmation) async {
                    final VideoSourceScrapeConfirmationCandidate? picked =
                        await onConfirmation(confirmation);
                    if (picked != null) {
                      lookups[localWork.stableKey] = picked.lookup;
                    }
                    return picked;
                  },
          );
          if (resolved.pending) {
            // Shoko：文件身份决定作品归属——一个目录里几部剧场版各自是各自的
            // AniDB 作品，就拆成几部电影各自刮（`CrossRef_AniDB_TMDB_Movie`），
            // 不再作为一个「待拆分合集」悬着。子单元插在本单元之后按序处理，
            // 身份由 Fribb 映射给出；合集级残留作品行一并清掉。
            final List<_SplitWork> split = resolved.splitInto;
            if (split.isNotEmpty) {
              works = <VideoSourceScrapeWork>[
                ...works.take(index + 1),
                for (final _SplitWork piece in split) piece.work,
                ...works.skip(index + 1),
              ];
              for (final _SplitWork piece in split) {
                if (piece.lookup case final VideoMetadataLookup lookup) {
                  lookups[piece.work.stableKey] = lookup;
                }
              }
              // 总数变了：run 行与进度条按新的作品数走。
              await _publish(
                runId,
                onProgress,
                VideoSourceScrapeProgress(
                  phase: VideoSourceScrapePhase.recognizing,
                  sourceId: source.id,
                  sourceLabel: source.label,
                  currentWorkTitle: localWork.title,
                  current: index,
                  total: works.length,
                ),
                totalWorks: works.length,
              );
              warnings.add(
                SourceScrapeIssue(
                  workTitle: localWork.title,
                  message:
                      resolved.reason ??
                      '成员分属不同 AniDB 作品，已拆成 ${split.length} 个作品各自刮削。',
                ),
              );
              continue;
            }
            pending++;
            warnings.add(
              SourceScrapeIssue(
                workTitle: localWork.title,
                message: _pendingNote(
                  localWork,
                  resolved,
                  describeVideoScrapeFailure(
                    VideoMetadataResolutionStatus.ambiguous,
                    resolved.reason,
                  ),
                ),
              ),
            );
            continue;
          }
          final VideoMetadataWork? metadata = resolved.metadata;
          if (metadata == null) {
            failed++;
            errors.add(
              SourceScrapeIssue(
                workTitle: localWork.title,
                message: _pendingNote(
                  localWork,
                  resolved,
                  describeVideoScrapeFailure(resolved.status, resolved.reason),
                ),
                providerUnavailable: resolved.transient,
                workKey: localWork.stableKey,
              ),
            );
            continue;
          }

          cancellationToken.throwIfCancelled();
          await _publish(
            runId,
            onProgress,
            VideoSourceScrapeProgress(
              phase: VideoSourceScrapePhase.applying,
              sourceId: source.id,
              sourceLabel: source.label,
              currentWorkTitle: localWork.title,
              current: index,
              total: works.length,
            ),
          );
          final PersistedVideoMetadata persisted = await _store.apply(
            localWork,
            metadata,
            seasonEpisodesAuthoritative: resolved.seasonEpisodesAuthoritative,
            episodeOverrides: resolved.episodeOverrides,
            anidbEpisodeXrefs: resolved.anidbEpisodeXrefs,
            additionalEpisodeBindings: resolved.anidbAdditionalBindings,
            pinPlacements: resolved.pinPlacements,
            directorySeasons: resolved.directorySeasons,
            verifiedBooks: resolved.verifiedBooks,
            tentativeBooks: resolved.tentativeBooks,
            staleBooks: resolved.staleBooks,
            displacedBooks: resolved.displacedBooks,
            replacedBindings: resolved.replacedBindings,
          );
          resolved.pinPlacements.keys.forEach(_repairedPins.remove);
          cancellationToken.throwIfCancelled();
          await _publish(
            runId,
            onProgress,
            VideoSourceScrapeProgress(
              phase: VideoSourceScrapePhase.writingSidecars,
              sourceId: source.id,
              sourceLabel: source.label,
              currentWorkTitle: localWork.title,
              current: index,
              total: works.length,
            ),
          );
          final _SidecarOutcome sidecars = await _writeSidecars(
            source: source,
            runId: runId,
            localWork: localWork,
            metadata: metadata,
            persisted: persisted,
            knownSourcePaths: knownSourcePaths,
            settings: settings,
            cancellationToken: cancellationToken,
            episodeOverrides: resolved.episodeOverrides,
            directorySeasons: resolved.directorySeasons,
            // 只认调用方给的已确认身份（手动指定 / 下载导入），不认途中按 AniDB
            // 拆出来的子单元：前者是「这部就是它」的明确意图，旧产物理应换掉。
            replaceOwnArtifacts: confirmedLookups.containsKey(
              localWork.stableKey,
            ),
          );
          nfoWritten += sidecars.nfoWritten;
          imagesWritten += sidecars.imagesWritten;
          protectedArtifacts += sidecars.protectedArtifacts;
          unchangedArtifacts += sidecars.unchangedArtifacts;
          warnings.addAll(sidecars.warnings);
          errors.addAll(sidecars.errors);
          await _downloadStaffImages(
            localWork,
            metadata,
            warnings,
            cancellationToken,
          );
          succeeded++;
          // 播「这个作品刮完了」。放在 succeeded++ 之后：只有真正刮成功的作品
          // 才值得去补字幕，失败的连身份都不可信。
          final Future<void> Function(VideoScrapedWorkNotice)? notify =
              onWorkScraped;
          if (notify != null) {
            try {
              await notify(
                VideoScrapedWorkNotice(
                  work: localWork,
                  metadata: metadata,
                  episodeOverrides: resolved.episodeOverrides,
                  directorySeasons: resolved.directorySeasons,
                ),
              );
            } on VideoSourceScrapeCancelled {
              rethrow;
            } catch (error) {
              // 补字幕失败绝不影响刮削结论——它是刮削的下游增值，不是前置条件。
              warnings.add(
                SourceScrapeIssue(
                  workTitle: localWork.title,
                  message: '字幕补齐失败：$error',
                ),
              );
            }
          }
        } on VideoEpisodePinsChanged {
          // 取资料期间用户改了季集指定：库还没动过，按新的指定从头重算这一部。
          // 作品还是那一部（可能是用户刚选的），资料重新取。
          effectiveBatch.works[localWork.stableKey] = VideoScrapeBatchWork()
            ..identity = batchWork.identity
            ..language = batchWork.language
            ..nfo = batchWork.nfo;
          warnings.removeRange(warningsBefore, warnings.length);
          startedWorks--;
          index--;
        } on VideoSourceScrapeCancelled {
          rethrow;
        } on NativeLibraryUnavailableError {
          rethrow;
        } catch (error) {
          failed++;
          final bool transient = isTransientVideoMetadataFailure(error);
          errors.add(
            SourceScrapeIssue(
              workTitle: localWork.title,
              message: videoScrapeIssueNote(
                <VideoSourceScrapeWork>[localWork],
                transient
                    ? VideoScrapePendingCause.providerUnavailable
                    : VideoScrapePendingCause.error,
                error.toString(),
              ),
              providerUnavailable: transient,
              workKey: localWork.stableKey,
            ),
          );
        } finally {
          await _updateRunCounts(
            runId,
            processedWorks: index + 1,
            succeededWorks: succeeded,
            failedWorks: failed,
            pendingConfirmations: pending,
          );
        }
      }

      final Duration? banRemaining = anidb?.banRemaining;
      final int skippedByBan = works.length - startedWorks;
      if (banRemaining != null && hasProvider && skippedByBan > 0) {
        failed += skippedByBan;
        errors.add(
          SourceScrapeIssue.scope(
            source,
            message: videoScrapeIssueNote(
              works.skip(startedWorks),
              VideoScrapePendingCause.providerUnavailable,
              'AniDB 已封禁本客户端，本轮剩余 $skippedByBan 个作品全部跳过'
              '（约 ${banRemaining.inHours + 1} 小时后自动恢复）。'
              '封禁期间继续请求只会延长封禁。',
            ),
          ),
        );
      }

      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: <int>[source.id],
        totalWorks: works.length,
        succeededWorks: succeeded,
        failedWorks: failed,
        pendingConfirmations: pending,
        nfoWritten: nfoWritten,
        imagesWritten: imagesWritten,
        protectedArtifacts: protectedArtifacts,
        unchangedArtifacts: unchangedArtifacts,
        warnings: List<SourceScrapeIssue>.unmodifiable(warnings),
        errors: List<SourceScrapeIssue>.unmodifiable(errors),
      );
      cancellationToken.throwIfCancelled();
      await _finishRun(runId, status: 'completed', report: report);
      return report;
    } on VideoSourceScrapeCancelled {
      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: <int>[source.id],
        totalWorks: works.length,
        succeededWorks: succeeded,
        failedWorks: failed,
        pendingConfirmations: pending,
        nfoWritten: nfoWritten,
        imagesWritten: imagesWritten,
        protectedArtifacts: protectedArtifacts,
        unchangedArtifacts: unchangedArtifacts,
        warnings: warnings,
        errors: errors,
        cancelled: true,
      );
      final String status = _interruptedRunIds.contains(runId)
          ? 'interrupted'
          : 'cancelled';
      await _finishRun(runId, status: status, report: report);
      rethrow;
    } catch (error) {
      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: <int>[source.id],
        totalWorks: works.length,
        succeededWorks: succeeded,
        failedWorks: failed + 1,
        pendingConfirmations: pending,
        nfoWritten: nfoWritten,
        imagesWritten: imagesWritten,
        protectedArtifacts: protectedArtifacts,
        unchangedArtifacts: unchangedArtifacts,
        warnings: warnings,
        errors: <SourceScrapeIssue>[
          ...errors,
          SourceScrapeIssue.scope(source, message: error.toString()),
        ],
      );
      await _finishRun(
        runId,
        status: 'failed',
        report: report,
        lastError: error.toString(),
      );
      rethrow;
    } finally {
      if (_activeRunId == runId) _activeRunId = null;
      _forceFreshAiIdentity = false;
      _interruptedRunIds.remove(runId);
      _batchRegistry = null;
      _useLanguage(null);
      for (final VideoMetadataProviderRegistry scoped
          in _localeRegistries.values) {
        scoped.close();
      }
      _localeRegistries.clear();
    }
  }

  Future<_ResolvedWork> _resolveWork(
    VideoSourceScrapeWork localWork,
    VideoMetadataProviderKind selectedProvider,
    List<SourceScrapeIssue> warnings, {
    VideoMetadataLookup? requestedLookup,
    List<VideoMetadataLookup> downloadLookups = const <VideoMetadataLookup>[],
    required VideoSourceScrapeCancellationToken cancellationToken,
    required void Function(String, int, int) onHashProgress,
    required VideoScrapeBatchWork batch,
    required SourceLibraryRow source,
    required VideoSourceScrapeConfirmationCallback? onConfirmation,
  }) async {
    // 用户给目录指定的季号；落库时在事务里核对它们没变过（见 [VideoEpisodePinsChanged]）。
    final AssignedDirectorySeasons directorySeasons =
        await AssignedDirectorySeasons.load(database);
    // 同一批里别的来源已经认出这张卡片是哪一部：不再识别、不再问用户，资料也不再取。它不是用户
    // 这一次指定的，不能拿去否定本地 NFO 或库里的身份——那只看 [requestedLookup]。
    final VideoMetadataLookup? knownLookup = requestedLookup ?? batch.identity;
    final VideoNameInfo parsed = parseVideoFilename(
      p.basename(storedPathNamingText(localWork.members.first.videoPath)),
    );
    // 单文件单元带着已确认身份时，形态跟身份走（`Movie 01.mkv` 这种带序号的
    // 剧场版文件名会被误判成剧集；按 AniDB 作品拆出来的电影子单元就是这样）。
    // 下载任务记下的形态同样是用户入队时确认的。
    final VideoMetadataLookup? kindEvidence =
        knownLookup ?? downloadLookups.firstOrNull;
    VideoMetadataMediaKind kind = !localWork.isEpisodic && kindEvidence != null
        ? kindEvidence.mediaKind
        : videoScrapeLooksEpisodic(localWork, parsed)
        ? VideoMetadataMediaKind.tv
        : VideoMetadataMediaKind.movie;
    VideoScrapeMediaKindSource kindSource = videoScrapeMediaKindSource(
      localWork,
      parsed,
      hasIdentityEvidence: kindEvidence != null,
    );
    // 单标题蓝光盘：文件名是播放列表号（`00001.mpls`），按它解出来的「集号」不是
    // 形态证据。看播放列表本身——串着几段时长相近的正片就是剧集盘（只有「全部
    // 播放」、没有逐集播放列表），否则是电影盘（BUG-4695）。
    if (!localWork.isEpisodic && kindEvidence == null) {
      final VideoMetadataMediaKind? discKind = await _blurayTitleKind(
        rootRegistry.localPathOrEmpty(localWork.members.single.videoPath),
      );
      if (discKind != null) {
        kind = discKind;
        kindSource = VideoScrapeMediaKindSource.discStructure;
      }
    }
    final VideoMetadataWork? readNfo =
        await VideoNfoReader(
          generatedArtifactChecker: DatabaseSidecarGeneratedArtifactChecker(
            database,
          ),
        ).readForPaths(
          directorySeasons: directorySeasons,
          sourceRoot: videoScrapeRootFor(source, <String>[
            for (final VideoBookRow member in localWork.members)
              rootRegistry.localPathOrEmpty(member.videoPath),
          ]),
          fallbackTitle: localWork.title,
          videoPaths: <String>[
            for (final VideoBookRow member in localWork.members)
              rootRegistry.localPathOrEmpty(member.videoPath),
          ],
        );
    final List<VideoMetadataLookup> storedLookups = await _store.lookupsForWork(
      localWork,
    );
    final List<VideoMetadataProviderKind> chain = videoScrapeProviderChain(
      selectedProvider,
    );
    // 「本次确认 / 库内已落 / 本地 NFO」三份身份谁算数，先一次判完；被判无效的 NFO
    // 从这里起当作没有（文件本身照旧按写入保护策略保留）。
    final CanonicalScrapeIdentityDecision canonical =
        evaluateCanonicalScrapeIdentity(
          selectedProvider: selectedProvider,
          kind: kind,
          confirmedLookup: requestedLookup,
          storedPrimary: await _store.primaryLookupForWork(localWork),
          storedLookups: storedLookups,
          nfo: readNfo,
        );
    if (canonical.warningMessage case final String message) {
      warnings.add(
        SourceScrapeIssue(workTitle: localWork.title, message: message),
      );
    }
    final VideoMetadataWork? nfo = canonical.effectiveNfo;
    final List<VideoMetadataLookup> reusableLookups = canonical.reusableLookups;
    final VideoMetadataLookup? canonicalLookup = requestedLookup == null
        ? batch.identity ?? canonical.canonicalLookup
        : canonical.canonicalLookup;
    // 识别词的集偏移先于多季扩展落地：先把本地集号纠正成该剧真实编号，多季
    // 折算才有意义（顺序反过来会拿未纠正的集号去跨季累加）。
    final Map<String, int> identifierOffsets =
        videoScrapeIdentifierEpisodeOffsets(localWork, config.identifierWords);
    // 文件自己的编号，季号带来源；目录上的线索每多一份证据就从这里重新判一次。
    final Map<String, LocalEpisodeKey> fileKeys = videoScrapeFileKeys(
      localWork,
      identifierOffsets,
      directorySeasons,
    );
    // 卡片整个合集共用：别的来源的文件不在这里识别，但它们的指定和核对过的绑定要跟着卡片走。
    final Set<String> cardUids = await _store.pinScope(localWork);
    final Map<String, VideoBookRow> cardBooks = <String, VideoBookRow>{
      for (final VideoBookRow member in localWork.members)
        member.bookUid: member,
    };
    final Set<String> memberUids = cardBooks.keys.toSet();
    cardBooks.addAll(
      await database.videoBooksByUids(cardUids.difference(memberUids)),
    );
    final Map<String, List<ScrapedVideoBinding>> cardBindings = await database
        .getScrapedVideoBindings(cardUids);
    // 用户手动钉死的季集（Shoko `MatchRating.UserVerified`）：最高优先级，
    // AniDB 集级链接与文件名解析都不再动这些成员。
    // 编号是库里现在那张卡片上的；落库时在事务里核对它们没变过（见 [VideoEpisodePinsChanged]）。
    final Map<String, (int, int)> pins = await database.settleVideoEpisodePins(
      cardUids,
      onMoved: _repairedPins.addAll,
    );
    for (final MapEntry<String, (int, int)> pin in pins.entries) {
      final VideoEpisodePinMove? move = _repairedPins[pin.key];
      if (move == null || move.to != pin.value) continue;
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          path: rootRegistry.tryResolveNullable(cardBooks[pin.key]?.videoPath),
          message: videoEpisodePinRepairNote(move),
        ),
      );
    }
    final Set<String> userVerified = pins.keys.toSet();
    // 所在目录指定了季号、自己没有逐文件指定的成员 → 那一季。绑在别的季上的旧结论从这里起不算数。
    final Map<String, int> assignedSeasons = <String, int>{
      for (final MapEntry<String, int> entry
          in directorySeasons.seasonsOf(localWork.members).entries)
        if (!pins.containsKey(entry.key)) entry.key: entry.value,
    };
    final (
      within: Map<String, List<ScrapedVideoBinding>> boundRows,
      outside: Set<VideoBindingSlot> misplacedBindings,
    ) = splitVideoBindingsByAssignedSeason(
      cardBindings,
      assignedSeasons,
    );
    // 换了作品的，旧绑定说的是别的剧。
    final Map<String, List<ScrapedVideoBinding>> storedBindings =
        canonical.changedIdentity
        ? const <String, List<ScrapedVideoBinding>>{}
        : boundRows;
    final (
      season: int? seasonNumber,
      tentative: bool seasonTentative,
    ) = videoScrapeSearchSeason(
      localWork,
      parsed,
      judgeVideoSeasons(
        fileKeys,
        VideoSeasonEvidence(
          localTitle: localWork.title,
          held: heldVideoSeasons(storedBindings),
          pins: pins,
        ),
      ).keys,
      directorySeasons,
    );
    // 识别词（设计稿 C）：用户词表先把字幕组/发布组等噪声块从标题候选里删掉或
    // 改写。改写结果排在原候选之前，原候选保留在后——规则写错时至少还能按原
    // 标题搜到东西，而不是整条识别归零。
    final List<String> candidates = applyScrapeIdentifierWordsToCandidates(
      <String>[
        if (nfo != null) nfo.title,
        ..._titleCandidates(localWork, parsed),
      ],
      config.identifierWords,
    );
    final List<VideoMetadataLookup> identityHints = <VideoMetadataLookup>[
      ?knownLookup,
      ...downloadLookups,
      ...reusableLookups,
      ...videoScrapeLookupsForNfo(nfo),
    ];
    VideoMetadataLookup? tmdbLookupHint = videoScrapeLookupForProvider(
      identityHints,
      VideoMetadataProviderKind.tmdb,
    );
    final List<String> pathHints = <String>[
      for (final VideoBookRow member in localWork.members)
        rootRegistry.localPathOrEmpty(member.videoPath),
    ];
    final bool hasExplicitId = parseExplicitVideoMetadataIds(
      pathHints,
      fallbackMediaKind: kind,
    ).isNotEmpty;
    // 对齐 Shoko：哈希是**文件级第一步**，作品有没有身份都先认文件——新落进
    // 已识别作品的文件照样哈希、落 `anidb_file_identities`（已认过的文件由持久
    // 层直接命中，不重算不重问）。作品级身份的优先级不变：已确认 / 已落库 /
    // NFO / 路径显式 id 在前，哈希只在它们都没有时决定作品是谁（BUG-2586）。
    final VideoScrapeHashEvidence hashEvidence = await _identifyWork(
      localWork,
      warnings,
      cancellationToken,
      onHashProgress,
    );
    cancellationToken.throwIfCancelled();
    final HashScrapeIdentityDecision hashDecision =
        evaluateHashAgainstCanonical(
          work: localWork,
          selectedProvider: selectedProvider,
          kind: kind,
          canonicalLookup: canonicalLookup,
          hasExplicitId: hasExplicitId,
          evidence: hashEvidence,
        );
    final bool hashDecidesIdentity = hashDecision.hashDecidesIdentity;
    // 成员哈希分属多部作品 → 拆分**只在哈希决定身份时**。已确认 / 已落库 / NFO /
    // 路径显式 id 在前（上面的注释就是这条优先级），手动指定的身份不得被哈希
    // 静默换掉——更不能把用户的合集删了拆成 N 个（物语系列 / Fate / 多 cour 番
    // 天然多 aid，用户手动指定一个作品正是想让它们留在一起）。这种情况下保留
    // 身份、不按哈希做集级链接，下面按「哈希与已确认身份打架」报一条说明。
    if (hashEvidence.conflicting && hashDecidesIdentity) {
      final List<_SplitWork> split = await _splitByAnidbWork(
        localWork,
        hashEvidence,
        source,
        primaryProvider: selectedProvider,
      );
      if (split.isNotEmpty) {
        final int movies = split
            .where((_SplitWork s) => s.kind == VideoMetadataMediaKind.movie)
            .length;
        final int shows = split.length - movies;
        return _ResolvedWork(
          pending: true,
          status: VideoMetadataResolutionStatus.ambiguous,
          reason:
              'AniDB 文件哈希识别出 ${split.map((_SplitWork s) => s.animeId).toSet().length} 部不同作品（${split.map((_SplitWork s) => 'aid ${s.animeId}').toSet().join('、')}），'
              '已按 Shoko 方式拆开各自刮削：${movies > 0 ? '$movies 部电影' : ''}${movies > 0 && shows > 0 ? '、' : ''}${shows > 0 ? '$shows 个剧集合集' : ''}。',
          splitInto: split,
        );
      }
      return const _ResolvedWork(
        pending: true,
        pendingCause: VideoScrapePendingCause.hashConflict,
        status: VideoMetadataResolutionStatus.ambiguous,
        reason: 'AniDB 文件哈希识别结果属于不同作品；请拆分合集或手动确认作品。',
      );
    }
    kind = hashDecision.effectiveKind;
    final bool canMapHash = hashDecision.canMapHash;
    final bool hashMappingAmbiguous = hashDecision.hashMappingAmbiguous;
    final bool hashContradictsCanonical = hashDecision.hashContradictsCanonical;
    if (hashDecision.warningMessage case final String message) {
      warnings.add(
        SourceScrapeIssue(workTitle: localWork.title, message: message),
      );
    }
    final VideoMetadataLookup? hashLookup = hashDecision.hashLookup;
    final List<String> searchTitles = <String>[
      if (hashDecidesIdentity && hashEvidence.animeId != null)
        ...hashEvidence.titles
      else
        ...candidates,
    ];
    // 离线标题索引阶段（A2）：没有任何已知身份时，先拿标题去 AniDB 标题包做
    // 唯一精确命中，再经 Fribb 换成链上两家的 id。命中后按 id 直拉，不发搜索。
    AnimeOfflineIdentity? offline;
    if (canMapHash &&
        hashDecidesIdentity &&
        hashLookup == null &&
        !hashMappingAmbiguous) {
      final _OfflineIdentification? identified = await _identifyOffline(
        searchTitles,
        kind,
        warnings,
        localWork,
        primaryProvider: selectedProvider,
        // `片名 - S00E01.mkv` 这类单文件只凭文件名里的序号猜成剧集，而标题在
        // AniDB 只对得上一部电影：序号是弱证据，标题唯一精确命中是强证据
        // （BUG-4696）。反方向不成立：电影关键词 / 没有集号都是电影证据，标题
        // 只对上 TV 本体时改成剧集会把剧场版绑到 TV 上（BUG-2828）。
        adoptOtherKindAsMovie:
            kindSource == VideoScrapeMediaKindSource.fileNameEpisode,
      );
      if (identified != null) {
        offline = identified.identity;
        kind = identified.kind;
      }
    }
    final List<VideoMetadataLookup> offlineLookups = <VideoMetadataLookup>[
      if (offline != null)
        for (final VideoMetadataProviderKind providerKind in chain)
          if (offline.lookupFor(providerKind, kind)
              case final VideoMetadataLookup lookup)
            lookup,
    ];
    if (offline?.tmdbId != null) {
      tmdbLookupHint ??= offline!.lookupFor(
        VideoMetadataProviderKind.tmdb,
        kind,
      );
    }
    // 自动证据：下载任务记下的身份在前（用户入队时确认过），离线索引在后。
    final List<VideoMetadataLookup> automaticLookups = <VideoMetadataLookup>[
      ...downloadLookups,
      ...offlineLookups,
    ];
    final int? searchYear = nfo?.year ?? videoScrapeParsedYear(localWork);
    final int? episodeCount = localWork.isEpisodic
        ? localWork.members.length
        : null;
    final VideoMetadataResolver resolver = VideoMetadataResolver(
      registry: _registry,
    );
    final List<VideoMetadataWork> mappedCandidates = hashMappingAmbiguous
        ? await _fetchMappedMalCandidates(
            hashEvidence,
            kind,
            warnings,
            localWork,
          )
        : const <VideoMetadataWork>[];
    VideoMetadataResolution resolution = mappedCandidates.isNotEmpty
        ? VideoMetadataResolution(
            status: VideoMetadataResolutionStatus.ambiguous,
            providerKind: VideoMetadataProviderKind.mal,
            candidates: mappedCandidates,
            reason:
                'AniDB ${hashEvidence.animeId} 在 anime-lists 映射到多个 MAL 条目（${hashEvidence.mappedMalIds.join('/')}），请确认是哪一个。',
          )
        : await resolver.resolve(
            VideoMetadataResolveRequest(
              selectedProvider: selectedProvider,
              fallbackProvider: videoMetadataFallbackProvider(selectedProvider),
              mediaKind: kind,
              titleCandidates: searchTitles,
              year: searchYear,
              seasonNumber: seasonNumber,
              seasonTentative: seasonTentative,
              episodeCount: episodeCount,
              confirmedLookup:
                  canonicalLookup ?? hashLookup ?? automaticLookups.firstOrNull,
              identityHints: pathHints,
            ),
          );
    if (canonicalLookup == null &&
        hashLookup == null &&
        automaticLookups.isNotEmpty) {
      // 下载身份 / 离线身份是自动证据，不是用户锁定：那家 id 拉不到（Jikan 504、
      // 条目下架）就换下一个 id；都不行才退回严格标题搜索。
      for (
        int index = 1;
        index < automaticLookups.length &&
            !videoScrapeIsUsableResolution(resolution);
        index++
      ) {
        final VideoMetadataLookup lookup = automaticLookups[index];
        resolution = await resolver.resolve(
          VideoMetadataResolveRequest(
            selectedProvider: lookup.provider,
            mediaKind: kind,
            titleCandidates: searchTitles,
            year: searchYear,
            seasonNumber: seasonNumber,
            seasonTentative: seasonTentative,
            episodeCount: episodeCount,
            confirmedLookup: lookup,
          ),
        );
      }
      if (!videoScrapeIsUsableResolution(resolution)) {
        final String evidence = offline != null
            ? '离线标题索引已命中 AniDB ${offline.anidbId}（${offline.matchedTitle}）'
            : '下载任务记下的身份 ${automaticLookups.map((VideoMetadataLookup l) => '${l.provider.name}:${l.externalId}').join(' / ')}';
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            message: '$evidence，但按 id 拉取资料失败（${resolution.reason}）；退回标题搜索。',
          ),
        );
        resolution = await resolver.resolve(
          VideoMetadataResolveRequest(
            selectedProvider: selectedProvider,
            fallbackProvider: videoMetadataFallbackProvider(selectedProvider),
            mediaKind: kind,
            titleCandidates: searchTitles,
            year: searchYear,
            seasonNumber: seasonNumber,
            seasonTentative: seasonTentative,
            episodeCount: episodeCount,
            identityHints: pathHints,
          ),
        );
      }
    }
    if (canonicalLookup == null &&
        hashLookup != null &&
        resolution.status ==
            VideoMetadataResolutionStatus.providerUnavailable) {
      // A hash mapping is automatic evidence, not a user-locked MAL binding.
      // Only the unavailable mapped source may fall back to strict TMDB titles.
      resolution = await resolver.resolve(
        VideoMetadataResolveRequest(
          selectedProvider: VideoMetadataProviderKind.tmdb,
          mediaKind: kind,
          titleCandidates: searchTitles,
          year: nfo?.year ?? videoScrapeParsedYear(localWork),
          seasonNumber: seasonNumber,
          seasonTentative: seasonTentative,
          episodeCount: localWork.isEpisodic ? localWork.members.length : null,
        ),
      );
    }
    // 「搜过但查无」由 resolver 判（见 [VideoMetadataResolution.searchedWithoutResult]）：
    // 不只看 status——显式 id 直取不到也是 notFound，那不是标题搜索的结论；
    // 鉴权失败 / 临时故障（providerUnavailable）是没搜成，换标题重搜只会撞同一个
    // 故障。主源查无 + 兜底源没配置算查无：没配置的源没有发言权。
    if (canonicalLookup == null &&
        hashLookup == null &&
        resolution.searchedWithoutResult) {
      resolution =
          await _resolveWithAiSearchTitles(
            resolver: resolver,
            notFound: resolution,
            localWork: localWork,
            localTitles: candidates,
            selectedProvider: selectedProvider,
            kind: kind,
            seasonNumber: seasonNumber,
            seasonTentative: seasonTentative,
            episodeCount: episodeCount,
            year: searchYear,
            warnings: warnings,
          ) ??
          resolution;
    }
    VideoMetadataWork? resolvedWork = resolution.work;
    VideoMetadataLookup? resolvedLookup = resolution.lookup;
    if (resolution.status == VideoMetadataResolutionStatus.ambiguous) {
      // 候选身份使用每条候选自己的来源：主备两源都只剩待确认候选时它们会被
      // 合并在一起，兜底源的结果必须保留自己的 ID 命名空间。
      final List<VideoSourceScrapeConfirmationCandidate> options =
          <VideoSourceScrapeConfirmationCandidate>[
            for (final VideoMetadataWork candidate in resolution.candidates)
              if (videoScrapeLookupForCandidate(candidate, candidate.provider)
                  case final VideoMetadataLookup lookup)
                VideoSourceScrapeConfirmationCandidate(
                  lookup: lookup,
                  work: candidate,
                ),
          ];
      if (options.isEmpty) {
        return _ResolvedWork(
          pending: true,
          pendingCause: VideoScrapePendingCause.noUsableCandidate,
          candidateCount: resolution.candidates.length,
          reason: resolution.reason,
          status: resolution.status,
        );
      }
      // AI 消解先于人工确认：后台补刮没有确认回调，这里是它唯一能自动收敛
      // 的机会；有回调的前台批次也先问 AI，高置信直接采用，其余照旧弹给用户
      // （AI 的倾向作为「AI 建议」一并带上）。
      final _AiPick ai = await _selectCandidateWithAi(
        localWork: localWork,
        localTitles: candidates,
        seasonNumber: seasonNumber,
        episodeCount: episodeCount,
        year: searchYear,
        options: options,
        warnings: warnings,
      );
      VideoSourceScrapeConfirmationCandidate? selected = ai.adopted;
      final VideoScrapeAiOutcome aiOutcome = ai.outcome;
      if (selected == null) {
        if (onConfirmation == null) {
          return _ResolvedWork(
            pending: true,
            pendingCause: VideoScrapePendingCause.awaitingConfirmation,
            aiOutcome: aiOutcome,
            candidateCount: options.length,
            reason: resolution.reason,
            status: resolution.status,
          );
        }
        // BUG-5387：等用户确认期间库可能要关（备份恢复把界面换成遮罩，用户已没法答）：
        // 不等了，按取消收尾，关库才能继续。
        selected = await _guardForDatabaseWork(
          onConfirmation(
            VideoSourceScrapeConfirmation(
              sourceId: source.id,
              sourceLabel: source.label,
              localWorkTitle: localWork.title,
              candidates: options,
              aiSuggestion: ai.suggestion,
              strictMatches: resolution.strictMatches,
              workStableKey: localWork.stableKey,
            ),
          ),
        );
      }
      if (selected == null) {
        return _ResolvedWork(
          pending: true,
          pendingCause: VideoScrapePendingCause.dismissed,
          aiOutcome: aiOutcome,
          candidateCount: options.length,
          reason: resolution.reason,
          status: resolution.status,
        );
      }
      resolvedWork = selected.work;
      resolvedLookup = selected.lookup;
      if (selected.lookup.provider == VideoMetadataProviderKind.anidb &&
          selected.work.rawPayload?[AniDbVideoMetadataProvider
                  .catalogOnlyPayloadKey] ==
              true) {
        final VideoMetadataProvider? provider = _registry.provider(
          selected.lookup.provider,
        );
        try {
          resolvedWork =
              await provider?.fetchWork(selected.lookup) ?? selected.work;
        } catch (error) {
          warnings.add(
            SourceScrapeIssue(
              workTitle: localWork.title,
              message: 'AniDB 手工确认项详情抓取失败，已保留标题目录摘要：$error',
            ),
          );
        }
      }
    }
    if (resolvedWork == null || resolvedLookup == null) {
      return _ResolvedWork(
        reason: resolution.reason,
        status: resolution.status,
        transient: resolution.transient,
      );
    }

    // 存量 / NFO 带来的 TMDB 交叉引用若与主身份的映射矛盾（命名空间不对），它是
    // 旧 bug 绑错的，丢掉再按映射 / 标题补（BUG-3071）。
    final VideoMetadataLookup? staleTmdbHint = tmdbLookupHint;
    if (staleTmdbHint != null &&
        await _tmdbHintContradictsMapping(staleTmdbHint, resolvedLookup)) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          message:
              '已绑定的 TMDB ${staleTmdbHint.mediaKind.name} '
              '${staleTmdbHint.externalId} 与作品映射的命名空间不符，已丢弃重认',
        ),
      );
      tmdbLookupHint = null;
    }
    // 身份接力：MAL 主身份 + 还没有 TMDB 身份 → 经 Fribb 换 TMDB id，补充按 id 直拉。
    tmdbLookupHint ??= await _tmdbLookupFromMapping(resolvedLookup, kind);
    final _HydratedWork primaryHydration = await _hydrateWork(
      resolvedWork,
      resolvedLookup,
      warnings,
      localWork.title,
    );
    VideoMetadataWork metadata = primaryHydration.metadata;
    if (metadata.provider == VideoMetadataProviderKind.mal &&
        hasIncompleteMalCredits(metadata)) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          message: 'MAL 演职员资料抓取不完整，已保留作品身份和现有资料；将尝试严格匹配 TMDB 补充缺项。',
        ),
      );
    }
    if (metadata.episodeGroupId == null &&
        resolvedLookup.episodeGroupId != null) {
      metadata = metadata.copyWith(
        episodeGroupId: resolvedLookup.episodeGroupId,
      );
    }
    bool seasonEpisodesAuthoritative = primaryHydration.complete;
    // 资料上的名字是第一批能核对季号线索的证据；补充资料、续季条目的名字后面再判一次。
    final VideoMetadataWork primaryWork = metadata;
    final Set<String> indexedTitles = await _indexedSeasonOwners(
      fileKeys,
      metadata,
      resolvedLookup,
    );
    // 文件换过内容的，旧绑定说的是别的内容。换了主源也要判：落库时可能仍是同一部作品。
    final Set<VideoBindingSlot> replaced = <VideoBindingSlot>{
      ...splitVideoBindingsByContent(boundRows, hashEvidence).replaced,
      ...misplacedBindings,
    };
    final Map<String, List<ScrapedVideoBinding>> bindings =
        splitVideoBindingsByContent(storedBindings, hashEvidence).current;
    final Map<String, VideoHeldSeason> held = heldVideoSeasons(
      bindings,
      identities: hashEvidence.identities,
    );
    final Set<String> fileTitles = videoScrapeFileTitles(localWork);
    VideoSeasonJudgement judgeSeasons(List<VideoMetadataWork> resources) =>
        judgeVideoSeasons(
          fileKeys,
          VideoSeasonEvidence(
            localTitle: localWork.title,
            resources: resources,
            indexedTitles: indexedTitles,
            held: held,
            pins: pins,
            fileTitles: fileTitles,
          ),
        );
    // 换了作品的，库里记的是别的剧的条目。
    final StoredVideoCard storedCard = canonical.changedIdentity
        ? const StoredVideoCard()
        : await _store.storedCard(
            localWork,
            // TMDB 一个条目是整部剧，别的资料源一个条目是一季。
            entryProvider: metadata.provider == VideoMetadataProviderKind.tmdb
                ? null
                : resolvedLookup.provider,
          );
    final Map<int, StoredSeasonEntry> storedEntries = storedCard.entries;
    final Map<String, int> locked = lockedVideoSeasons(
      storedBindings,
      held,
      pins,
    );
    // 库里记着主源条目是哪一季的，绑在别的季上的说明不了它是第几季。
    final Set<int> entrySeasons = storedCard.seasonsOf(
      resolvedLookup.externalId,
    );
    final Map<String, int> entryLocked = <String, int>{
      for (final MapEntry<String, int> entry in locked.entries)
        if (entrySeasons.isEmpty || entrySeasons.contains(entry.value))
          entry.key: entry.value,
    };
    final Set<(int, int)> protectedSlots = protectedVideoSlots(
      bindings,
      storedBindings,
      pins,
    );
    // 别的来源的文件绑着的位置：卡片共用，它们的季这一轮也得取到，不然会被当成多余的删掉。
    final Set<(int, int)> otherSlots = <(int, int)>{
      for (final MapEntry<String, List<ScrapedVideoBinding>> entry
          in storedBindings.entries)
        if (!memberUids.contains(entry.key))
          for (final ScrapedVideoBinding row in entry.value)
            (row.season, row.episode),
    };
    final Set<int> boundSeasons = <int>{
      ...locked.values,
      for (final (int season, _) in protectedSlots.followedBy(otherSlots))
        if (season > 0) season,
    };
    _NumberedCard card = await _numberCard(
      localWork: localWork,
      parsed: parsed,
      primary: metadata,
      primaryLookup: resolvedLookup,
      tmdbLookupHint: tmdbLookupHint,
      judged: judgeSeasons(<VideoMetadataWork>[metadata]),
      directorySeasons: directorySeasons,
      identifierOffsets: identifierOffsets,
      storedEntries: storedEntries,
      locked: entryLocked,
      boundSeasons: boundSeasons,
    );
    metadata = card.metadata;
    // 编号时的说明等卡片定下来再插回这里（重编过的卡片只留最后那张的）。
    final int cardNotesAt = warnings.length;
    // Shoko 式 AniDB 集 → TMDB 集链接要用的 TMDB 剧骨架与 en-US / 原语集名：
    // 主源不是 TMDB 时来自补充源，主源就是 TMDB 时就是它自己。
    VideoMetadataWork? tmdbShow;
    bool supplementComplete = true;
    // 补充源这一轮把整部剧都给了：没去问、没认出是哪部、没取全，都说明不了哪一集不存在。
    bool supplementAnswered =
        metadata.provider == VideoMetadataProviderKind.tmdb;
    _SeasonExpansion? expansion = card.expansion;
    Map<String, (int, int)> episodeOverrides = card.overrides;
    final Set<String> anidbLockedMembers = <String>{};
    Map<(int, int), List<String>>? tmdbEpisodeAliases;
    Map<int, TmdbSeasonSlice> cardSlices = const <int, TmdbSeasonSlice>{};
    TmdbCardNumbering? tmdbNumbering;
    if (metadata.provider != VideoMetadataProviderKind.tmdb) {
      final ({int? season, bool tentative}) supplementSeason =
          videoScrapeSearchSeason(
            localWork,
            parsed,
            card.keys,
            directorySeasons,
          );
      final VideoMetadataWork primaryCard = metadata;
      final Set<(int, int)> primaryKeys = _episodeKeysOf(primaryCard);
      final Map<int, TmdbSeasonSlice> primarySlices =
          card.expansion?.tmdbSlices ?? const <int, TmdbSeasonSlice>{};
      // 同号不等于同一集：认不出来的也算主源没有。
      bool inPrimary((int, int) slot) {
        final StoredSlotLocation at = storedCard.locate(
          slot,
          primaryCard,
          slices: primarySlices,
        );
        return at.key != null || (!at.conflict && primaryKeys.contains(slot));
      }

      // Shoko：TMDB 恒为 AniDB 的补充（描述 / 图片 / 集标题源序）；MAL 主源仍按
      // 缺项才补；不许丢的绑定主源里没有那一集，也得去问。
      final bool primaryAlone =
          metadata.provider == VideoMetadataProviderKind.mal &&
          protectedSlots.followedBy(otherSlots).every(inPrimary) &&
          !videoScrapeNeedsTmdbSupplement(
            metadata,
            seasonEpisodesAuthoritative &&
                card.coverage == _SeasonCoverage.complete &&
                (card.expansion?.unresolvedEpisodes.isEmpty ?? true),
          );
      final _TmdbSupplementResult tmdb = primaryAlone
          ? const _TmdbSupplementResult()
          : batch.supplement != null
          ? _TmdbSupplementResult(metadata: batch.supplement!.metadata)
          : await _tmdbSupplement(
              metadata,
              canonical.changedIdentity || canonical.conflictingNfo
                  ? <String>[metadata.title, ...metadata.aliases]
                  : candidates,
              supplementSeason.season,
              warnings,
              localWork.title,
              seasonTentative: supplementSeason.tentative,
              lookupHint: tmdbLookupHint,
              localYear: searchYear,
            );
      supplementComplete = tmdb.complete;
      if (tmdb.complete && !primaryAlone) {
        batch.supplement = (metadata: tmdb.metadata);
      }
      supplementAnswered = tmdb.complete && tmdb.metadata != null;
      tmdbShow = tmdb.metadata;
      if (card.keys.values.any((LocalEpisodeKey key) => key.undecided)) {
        final VideoSeasonJudgement judged = judgeSeasons(<VideoMetadataWork>[
          primaryWork,
          ...?card.expansion?.works,
          ?tmdb.metadata,
        ]);
        if (card.settle(judged.keys) case final _NumberedCard settled) {
          card = settled;
        } else {
          card = await _numberCard(
            localWork: localWork,
            parsed: parsed,
            primary: primaryWork,
            primaryLookup: resolvedLookup,
            tmdbLookupHint: tmdbLookupHint,
            judged: judged,
            directorySeasons: directorySeasons,
            identifierOffsets: identifierOffsets,
            storedEntries: storedEntries,
            locked: entryLocked,
            boundSeasons: boundSeasons,
          );
          metadata = card.metadata;
        }
      }
      expansion = card.expansion;
      episodeOverrides = card.overrides;
      // 补充资料先换算成卡片编号再合并：续作 cour 在 TMDB 里常排在同一季的后半段，
      // 按号直接并会把首季的分集贴到续作上、再把续作自己的集重复追加一遍。
      final Set<(int, int)> claimedTmdbEpisodes = <(int, int)>{};
      List<VideoMetadataEpisode> surplusEpisodes =
          const <VideoMetadataEpisode>[];
      VideoMetadataWork? supplement = tmdb.metadata;
      if (supplement != null &&
          metadata.kind == VideoMetadataMediaKind.tv &&
          supplement.kind == VideoMetadataMediaKind.tv) {
        // 备选排序的剧按分组编号，映射表切片与逐集核对说的都是默认编号，不能用。
        if ((metadata.episodeGroupId ?? supplement.episodeGroupId) == null) {
          cardSlices = await _cardSlices(metadata, expansion, resolvedLookup);
          cardSlices = <int, TmdbSeasonSlice>{
            ...cardSlices,
            ...inferTmdbSeasonSlices(metadata, supplement, cardSlices),
          };
        }
        tmdbNumbering = TmdbCardNumbering(metadata, cardSlices);
        (:supplement, surplus: surplusEpisodes) = holdSurplusEpisodes(
          metadata,
          tmdbNumbering.project(supplement),
        );
      }
      // 有序合并：主源标量独占、补充只填空、集合并集；简介按刮削语言感知
      // （MAL 简介恒英文，zh-CN 用户拿到 TMDB 中文简介时以后者为准）。
      metadata = supplementVideoMetadata(
        metadata,
        supplement,
        preferredLanguage: _localeOf(metadata, tmdb.metadata),
        supplementPart: await _tmdbSupplementPart(
          resolvedLookup,
          tmdb.metadata,
        ),
      );
      // Shoko `MatchAnidbToTmdbEpisodes`：映射表没给切片的季，逐集按标题 +
      // 播出日在 TMDB 里找对应——① MAL 有分集的季用 TMDB 集补空；② MAL 一集
      // 都没有的季用本地文件 AniDB 身份里的集标题核对后按 AniDB 集号落集。
      if (tmdb.metadata != null &&
          metadata.provider != VideoMetadataProviderKind.tmdb &&
          metadata.kind == VideoMetadataMediaKind.tv) {
        final Set<int> sliced = expansion?.tmdbSlices.keys.toSet() ?? <int>{};
        final Map<int, List<TmdbEpisodeMatchSource>> anidbSources =
            collectEmptySeasonAnidbSources(
              localWork,
              hashEvidence,
              episodeOverrides,
              directorySeasons,
              metadata,
              sliced,
            );
        // Shoko 比的是 en-US + 原语集名；只有真要匹配时才按季多拉两种语言。
        final Map<(int, int), List<String>> aliases =
            videoWorkNeedsEpisodeMatch(metadata, sliced) ||
                anidbSources.isNotEmpty
            ? await _tmdbEpisodeAliases(
                tmdb.metadata!,
                warnings,
                localWork.title,
              )
            : const <(int, int), List<String>>{};
        if (aliases.isNotEmpty) tmdbEpisodeAliases = aliases;
        final TmdbEpisodeMatchOutcome enriched =
            enrichSeasonsByTmdbEpisodeMatch(
              metadata,
              tmdb.metadata,
              skipSeasons: sliced,
              preferredLanguage: _localeOf(metadata, tmdb.metadata),
              candidateAliases: aliases,
            );
        metadata = enriched.work;
        claimedTmdbEpisodes.addAll(enriched.claimed);
        noteVideoEpisodeMatches(
          warnings,
          localWork.title,
          enriched.ratings,
          how: '按分集标题与播出日',
        );
        if (anidbSources.isNotEmpty) {
          final TmdbEpisodeMatchOutcome filled =
              fillEmptySeasonsFromEpisodeTitles(
                metadata,
                tmdb.metadata,
                anidbSources,
                candidateAliases: aliases,
              );
          metadata = filled.work;
          claimedTmdbEpisodes.addAll(filled.claimed);
          // 核对通过的成员：本地 (季, 集) 改成 (季, AniDB 集号)。
          for (final VideoBookRow member in localWork.members) {
            final AnidbFileIdentity? identity =
                hashEvidence.identities[member.bookUid];
            final int? epno = anidbIdentityRegularEpisode(identity);
            final (int, int)? key = localEpisodeKeyFor(
              member,
              episodeOverrides,
              directorySeasons,
            )?.key;
            if (epno == null || key == null) continue;
            if (filled.ratings.containsKey((key.$1, epno))) {
              anidbLockedMembers.add(member.bookUid);
              episodeOverrides = <String, (int, int)>{
                ...episodeOverrides,
                member.bookUid: (key.$1, epno),
              };
            }
          }
          noteVideoEpisodeMatches(
            warnings,
            localWork.title,
            filled.ratings,
            how: '按 AniDB 文件身份的集标题',
          );
        }
      }
      if (tmdbNumbering != null) {
        metadata = appendUnclaimedEpisodes(
          metadata,
          surplusEpisodes,
          numbering: tmdbNumbering,
          claimed: claimedTmdbEpisodes,
        );
      }
    }
    warnings.insertAll(cardNotesAt, card.warnings);
    if (card.coverage == _SeasonCoverage.failed) {
      seasonEpisodesAuthoritative = false;
    }
    if (card.coverage != _SeasonCoverage.complete) {
      if (!canonical.changedIdentity) {
        metadata = await _keepStoredSeasonTitles(
          localWork,
          metadata,
          storedCard,
          <int>{
            for (final VideoMetadataSeason season in card.metadata.seasons)
              season.seasonNumber,
          },
        );
      }
    }
    // 卡片里没有一集，只有每个源都答全了才等于它不存在；有一处没取到，库里绑在那一集上的就留在
    // 原处，也不拿不全的资料换算编号。
    final bool absenceKnown =
        primaryHydration.complete &&
        card.coverage == _SeasonCoverage.complete &&
        supplementAnswered;
    // 不许丢的绑定在这张卡片里是哪一集。认不出来、同号的又是别的内容：这一轮说不清那一季，整季不写，
    // 否则别的内容会盖到绑着的那一行上。
    final Map<int, TmdbSeasonSlice> knownSlices = tmdbShow != null
        ? cardSlices
        : expansion?.tmdbSlices ?? const <int, TmdbSeasonSlice>{};
    final Map<(int, int), StoredSlotLocation> located =
        <(int, int), StoredSlotLocation>{
          for (final (int, int) slot in protectedSlots)
            slot: storedCard.locate(slot, metadata, slices: knownSlices),
        };
    // 补充资料里还列着、只是卡片编号里没有它的位置，也不算不存在。
    bool isGone((int, int) slot) =>
        absenceKnown && !storedCard.isListedIn(slot, tmdbShow);
    final Set<int> unclearSeasons = <int>{
      for (final MapEntry<(int, int), StoredSlotLocation> entry
          in located.entries)
        if (entry.value.conflict && !isGone(entry.key)) entry.key.$1,
    };
    keepSeasonsMovingInto(unclearSeasons, <(int, int), (int, int)?>{
      for (final MapEntry<(int, int), StoredSlotLocation> entry
          in located.entries)
        entry.key: entry.value.key,
    });
    if (unclearSeasons.isNotEmpty) {
      seasonEpisodesAuthoritative = false;
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          message:
              '第 ${(unclearSeasons.toList()..sort()).join('、')} 季：已绑定的分集与这一轮资料里'
              '同季号的不是同一季，又认不出它现在的位置；这一季保留原样，没有更新。',
        ),
      );
      metadata = metadata.copyWith(
        seasons: <VideoMetadataSeason>[
          for (final VideoMetadataSeason season in metadata.seasons)
            if (!unclearSeasons.contains(season.seasonNumber)) season,
        ],
      );
    }
    // 指定记的是库里现在那张卡片上的编号；这一轮的卡片换了编号（或第一次刮，指定按的是 TMDB
    // 整季的集号）时换算到同一集的新位置，落库时连同指定行一起改写。
    final Set<(int, int)> numberedKeys = _episodeKeysOf(metadata);
    (int, int)? movedKeyOf((int, int) key) {
      final (int, int)? moved = tmdbNumbering?.cardKeyOf(key.$1, key.$2);
      return moved != null && numberedKeys.contains(moved) ? moved : null;
    }

    (int, int)? currentKeyOf((int, int) key) =>
        numberedKeys.contains(key) ? key : movedKeyOf(key);

    (int, int)? boundKeyOf((int, int) key) {
      final StoredSlotLocation? at = located[key];
      if (at?.key case final (int, int) found
          when numberedKeys.contains(found)) {
        return found;
      }
      // 认出来了却没有它：那一季这一轮不写，留在原处。
      if (at?.key != null || !isGone(key)) return key;
      return at != null && at.conflict ? movedKeyOf(key) : currentKeyOf(key);
    }

    // 指定了却没绑上（那一集被别的指定占着、挪走又挪回）：没有绑定要保，但还是按内容认。
    (int, int)? unboundKeyOf((int, int) key) {
      final (int, int)? found = storedCard
          .locate(key, metadata, slices: knownSlices)
          .key;
      return found != null && numberedKeys.contains(found)
          ? found
          : currentKeyOf(key);
    }

    final Map<String, (int, int)> pinnedKeys = <String, (int, int)>{
      for (final MapEntry<String, (int, int)> pin in pins.entries)
        pin.key:
            (isBoundVideoSlot(storedBindings, pin.key, pin.value)
                ? boundKeyOf(pin.value)
                : unboundKeyOf(pin.value)) ??
            pin.value,
    };
    // 文件自己的 AniDB 身份核对过的绑定：这一轮没有新的核对结果就原样留着（读不到哈希、
    // 查不到 TMDB 时文件名没有资格推翻它）。
    final Map<String, (int, int)> verifiedKeys = <String, (int, int)>{
      for (final MapEntry<String, VideoHeldSeason> entry in held.entries)
        if (entry.value.verified &&
            !pins.containsKey(entry.key) &&
            !anidbLockedMembers.contains(entry.key))
          if (boundKeyOf(entry.value.key) case final (int, int) key
              when key.$1 == (assignedSeasons[entry.key] ?? key.$1))
            entry.key: key,
    };
    episodeOverrides = <String, (int, int)>{
      ...episodeOverrides,
      ...verifiedKeys,
      ...resolveCardEpisodeOverrides(
        metadata: metadata,
        fileKeys: card.keys,
        assigned: <String, (int, int)>{
          for (final String uid in <String>{
            ...card.cardKeyedMembers,
            ...anidbLockedMembers,
          })
            uid: ?episodeOverrides[uid],
          ...verifiedKeys,
          ...pinnedKeys,
        },
        numbering: tmdbNumbering,
        seasonsKnown: card.coverage != _SeasonCoverage.failed,
      ),
    };
    // Shoko 主路径（`MatchAnidbToTmdbEpisodes`）：有 AniDB 文件身份的成员，
    // 它落到哪一集由 AniDB 集（播出日 + 三语集标题）在 TMDB 剧全部季里逐集
    // 对出来决定，文件名解析的季集只是没有身份时的退路。Shoko 里文件名从不
    // 参与识别；这里同理——身份与文件名不符时按身份、记一条说明。
    // 每个有身份的成员都先落一条只带 AniDB 原生身份的交叉引用（无 TMDB 剧也
    // 呈现 AniDB 编号），链接成功的再补评级。
    Map<String, AnidbEpisodeXref> anidbXrefs = <String, AnidbEpisodeXref>{
      for (final MapEntry<String, AnidbFileIdentity> entry
          in hashEvidence.identities.entries)
        if (!hashContradictsCanonical)
          entry.key: AnidbEpisodeXref(
            episodeId: entry.value.episodeId,
            episodeNumber: entry.value.episodeNumber,
          ),
    };
    AnidbAdditionalEpisodeBindings anidbAdditional =
        const <String, Map<(int, int), AnidbEpisodeXref>>{};
    if (metadata.provider == VideoMetadataProviderKind.tmdb) {
      tmdbShow = metadata;
    }
    if (tmdbShow != null &&
        !hashContradictsCanonical &&
        metadata.kind == VideoMetadataMediaKind.tv) {
      // AniDB 主源：来源池 = anime XML 全集（Shoko 用本地 AniDB_Episode 表，
      // 即整部作品的集），文件身份只决定文件绑到哪个 eid；其它主源仍只有有身份
      // 的文件那几集。
      final VideoScrapeAnidbLinkSources allSources =
          metadata.provider == VideoMetadataProviderKind.anidb
          ? await _anidbWorkLinkSources(
              primaryHydration.metadata,
              resolvedLookup,
              localWork,
              hashEvidence,
              warnings,
            )
          : collectAnidbLinkSources(localWork, hashEvidence);
      // Shoko 对 UserVerified：该 AniDB 集不再参与匹配，它钉到的 TMDB 集也从
      // 候选池移除——否则同单元里更靠前的自动链接成员照样能被链到用户钉死的
      // 那一格，落库先到先得时钉死静默丢失。
      final VideoScrapeAnidbLinkSources sources =
          excludeUserVerifiedAnidbSources(
            allSources,
            localWork,
            hashEvidence,
            userVerified,
          );
      final Set<(int, int)> reservedCardKeys = pinnedKeys.values.toSet();
      if (sources.isNotEmpty) {
        tmdbEpisodeAliases ??= await _tmdbEpisodeAliases(
          tmdbShow,
          warnings,
          localWork.title,
        );
        final AnidbEpisodeLinkOutcome linked = linkAnidbEpisodesToTmdb(
          metadata,
          tmdbShow,
          sources.regular,
          specialSources: sources.specials,
          slices: cardSlices,
          candidateAliases: tmdbEpisodeAliases,
          preferredLanguage: _localeOf(metadata, tmdbShow),
          reservedCardKeys: reservedCardKeys,
        );
        metadata = linked.work;
        final VideoScrapeAppliedAnidbLinks applied = applyAnidbEpisodeLinks(
          localWork,
          hashEvidence,
          linked.links,
          linked.specialLinks,
          episodeOverrides,
          directorySeasons,
          warnings,
          skipMembers: userVerified,
        );
        episodeOverrides = applied.overrides;
        anidbXrefs = <String, AnidbEpisodeXref>{...anidbXrefs};
        applied.xrefs.forEach((String uid, AnidbEpisodeXref xref) {
          // 这一轮只能按顺位硬配的，不推翻以前逐集核对上的。
          if (verifiedKeys[uid] case final (int, int) kept
              when !isVerifiedVideoMatchRating(xref.matchRating)) {
            episodeOverrides = <String, (int, int)>{
              ...episodeOverrides,
              uid: kept,
            };
            return;
          }
          anidbXrefs[uid] = xref;
          if (applied.overrides.containsKey(uid)) anidbLockedMembers.add(uid);
        });
        anidbAdditional = applied.additional;
      }
    }
    // 这一轮没有新的核对结果的，身份与评级也照旧；换了编号的跟着文件走。
    for (final String uid in verifiedKeys.keys) {
      if (anidbLockedMembers.contains(uid)) continue;
      final ScrapedVideoBinding row = held[uid]!.binding;
      final AnidbFileIdentity? identity = hashEvidence.identities[uid];
      if (identity?.episodeId ?? row.anidbEpisodeId case final int id) {
        anidbXrefs = <String, AnidbEpisodeXref>{
          ...anidbXrefs,
          uid: AnidbEpisodeXref(
            episodeId: id,
            episodeNumber:
                identity?.episodeNumber ?? row.anidbEpisodeNumber ?? '',
            matchRating: row.rating,
          ),
        };
      }
    }
    // 一文件多集：主集之外核对过的每一集也一样。
    verifiedExtraVideoBindings(bindings, held).forEach((
      String uid,
      List<ScrapedVideoBinding> rows,
    ) {
      if (rows.isEmpty || pins.containsKey(uid)) return;
      final Map<(int, int), AnidbEpisodeXref> extra =
          <(int, int), AnidbEpisodeXref>{...?anidbAdditional[uid]};
      final int? main = anidbXrefs[uid]?.episodeId;
      // 别的来源的文件没有重新识别，主集照旧，不按文件名重排。
      if (!memberUids.contains(uid) && !episodeOverrides.containsKey(uid)) {
        if (held[uid] case final VideoHeldSeason main) {
          if (boundKeyOf(main.key) case final (int, int) key) {
            episodeOverrides = <String, (int, int)>{
              ...episodeOverrides,
              uid: key,
            };
          }
        }
      }
      // 主集确定不在了的，它就只剩其余那几集，不拿文件名编一个主集出来。
      final (int, int)? mainKey =
          memberUids.contains(uid) || episodeOverrides.containsKey(uid)
          ? localEpisodeKeyFor(
              cardBooks[uid]!,
              episodeOverrides,
              directorySeasons,
            )?.key
          : null;
      for (final ScrapedVideoBinding row in rows) {
        final int? id = row.anidbEpisodeId;
        final (int, int)? key = boundKeyOf((row.season, row.episode));
        if (id == null || id == main || key == null || key == mainKey) continue;
        if (key.$1 != (assignedSeasons[uid] ?? key.$1)) continue;
        if (extra.values.any(
          (AnidbEpisodeXref xref) =>
              xref.episodeId == id &&
              isVerifiedVideoMatchRating(xref.matchRating),
        )) {
          continue;
        }
        extra.removeWhere(
          ((int, int) _, AnidbEpisodeXref xref) => xref.episodeId == id,
        );
        extra[key] = AnidbEpisodeXref(
          episodeId: id,
          episodeNumber: row.anidbEpisodeNumber ?? '',
          matchRating: row.rating,
        );
      }
      if (extra.isNotEmpty) {
        anidbAdditional = <String, Map<(int, int), AnidbEpisodeXref>>{
          ...anidbAdditional,
          uid: extra,
        };
      }
    });
    final Set<String> verified = <String>{
      ...anidbLockedMembers,
      ...verifiedKeys.keys,
    };
    final Set<String> zeroBasedLocked = <String>{
      ...card.discMembers,
      ...card.shiftedMembers,
      ...verified,
      ...userVerified,
    };
    final Set<(int, int)> zeroBasedReserved = <(int, int)>{
      for (final String uid in zeroBasedLocked)
        if (episodeOverrides[uid] case final (int, int) key) key,
      ...pinnedKeys.values,
    };
    final Map<String, (int, int)> zeroBasedOverrides =
        resolveZeroBasedEpisodeOverrides(
          members: localWork.members,
          metadata: metadata,
          existingOverrides: episodeOverrides,
          directorySeasons: directorySeasons,
          lockedMembers: zeroBasedLocked,
          reservedKeys: zeroBasedReserved,
        );
    if (zeroBasedOverrides.isNotEmpty) {
      episodeOverrides = <String, (int, int)>{
        ...episodeOverrides,
        ...zeroBasedOverrides,
      };
    }
    if (userVerified.isNotEmpty) {
      episodeOverrides = <String, (int, int)>{
        ...episodeOverrides,
        ...pinnedKeys,
      };
      anidbXrefs = <String, AnidbEpisodeXref>{
        ...anidbXrefs,
        for (final MapEntry<String, AnidbFileIdentity> entry
            in hashEvidence.identities.entries)
          if (userVerified.contains(entry.key))
            entry.key: AnidbEpisodeXref(
              episodeId: entry.value.episodeId,
              episodeNumber: entry.value.episodeNumber,
              matchRating: kUserVerifiedMatchRating,
            ),
      };
      final Map<String, (int, int)> own = <String, (int, int)>{
        for (final MapEntry<String, (int, int)> pin in pinnedKeys.entries)
          if (memberUids.contains(pin.key)) pin.key: pin.value,
      };
      if (own.isNotEmpty) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            message:
                '${own.length} 个文件按用户手动指定的季集绑定（UserVerified），本轮不改：'
                '${own.entries.map((MapEntry<String, (int, int)> e) => '${p.basename(storedPathNamingText(cardBooks[e.key]!.videoPath))} → 第 ${e.value.$1} 季第 ${e.value.$2} 集').join('、')}。',
          ),
        );
      }
    }
    // 全部绑定步骤走完，多季扩展没折算出来的绝对集号仍落不到任何分集，才是真的没解决：
    // 提醒用户，并且这一轮的季集不能当权威（缺的可能是一整季）。
    final Set<(int, int)> cardKeys = _episodeKeysOf(metadata);
    // 这一轮没取到、照旧留在库里的绑定：那几集所在的行不能当成多余的删掉。
    final bool keepsUnseen = <(int, int)>[
      for (final String uid in verifiedKeys.keys) ?episodeOverrides[uid],
      for (final Map<(int, int), AnidbEpisodeXref> extra
          in anidbAdditional.values)
        ...extra.keys,
      for (final MapEntry<String, (int, int)> pin in pinnedKeys.entries)
        if (isBoundVideoSlot(storedBindings, pin.key, pin.value) &&
            !isGone(pin.value))
          pin.value,
    ].any(((int, int) key) => !cardKeys.contains(key));
    if (keepsUnseen) seasonEpisodesAuthoritative = false;
    final List<(int, int)> placedKeys = <(int, int)>[
      for (final VideoBookRow member in localWork.members)
        if (localEpisodeKeyFor(member, episodeOverrides, directorySeasons)?.key
            case final (int, int) key)
          key,
    ];
    if (card.coverage == _SeasonCoverage.uncertain &&
        (tmdbShow == null ||
            !supplementComplete ||
            !placedKeys.every(cardKeys.contains))) {
      seasonEpisodesAuthoritative = false;
    }
    // 主源取全了的季由它说了算，补充源失败不影响；主源没有的季只有补充源知道，它这一轮
    // 没取到，绑在那种季上的文件就没人能说该不该删。
    if (!supplementComplete) {
      final Set<int> primarySeasons = <int>{
        for (final VideoMetadataSeason season in card.metadata.seasons)
          season.seasonNumber,
      };
      if (!placedKeys.every(
        ((int, int) key) => primarySeasons.contains(key.$1),
      )) {
        seasonEpisodesAuthoritative = false;
      }
    }
    if (expansion != null && expansion.unresolvedEpisodes.isNotEmpty) {
      for (final VideoBookRow member in localWork.members) {
        final int? episode = expansion.unresolvedEpisodes[member.bookUid];
        if (episode == null ||
            cardKeys.contains(
              localEpisodeKeyFor(
                member,
                episodeOverrides,
                directorySeasons,
              )?.key,
            )) {
          continue;
        }
        seasonEpisodesAuthoritative = false;
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            path: rootRegistry.tryResolveNullable(member.videoPath),
            message: '绝对集号 $episode 超出已知各季集数或续作集数未知，未自动折算；保留原编号待人工确认。',
          ),
        );
      }
    }
    final Set<String> settled = <String>{
      ...card.discMembers,
      ...verified,
      ...userVerified,
    };
    final Set<String> tentative = <String>{
      for (final MapEntry<String, LocalEpisodeKey> entry in card.keys.entries)
        if (entry.value.undecided && !settled.contains(entry.key)) entry.key,
    };
    final bool seasonsKnown = card.coverage != _SeasonCoverage.failed;
    // 有季没拿到的一轮，换季的结论自己就不可靠，不据此解开旧绑定。
    final Set<String> stale = <String>{
      if (seasonsKnown)
        for (final VideoBookRow member in localWork.members)
          if (tentative.contains(member.bookUid))
            if (localEpisodeKeyFor(
                  member,
                  episodeOverrides,
                  directorySeasons,
                )?.key
                case final (int, int) key
                when !cardKeys.contains(key) &&
                    held[member.bookUid]?.season != key.$1)
              member.bookUid,
    };
    // 目录指定的那一季里没有它那一集：旧绑定在别的季上的也要解开，不等资料取全——用户已经说了
    // 那里不对。连集号都没有的（以前靠文件身份绑上的）没有新位置可说，只解绑。
    final Set<String> misplaced = <String>{
      for (final VideoBindingSlot slot in misplacedBindings) slot.bookUid,
    };
    final Set<String> unnumbered = <String>{};
    final Map<int, List<VideoBookRow>> homeless = <int, List<VideoBookRow>>{};
    if (metadata.kind == VideoMetadataMediaKind.tv) {
      for (final VideoBookRow member in localWork.members) {
        final int? season = assignedSeasons[member.bookUid];
        if (season == null) continue;
        final (int, int)? key = localEpisodeKeyFor(
          member,
          episodeOverrides,
          directorySeasons,
        )?.key;
        if (key != null && cardKeys.contains(key)) continue;
        if (misplaced.contains(member.bookUid)) {
          (key == null ? unnumbered : stale).add(member.bookUid);
        }
        if (key != null && held[member.bookUid]?.key != key) {
          (homeless[season] ??= <VideoBookRow>[]).add(member);
        }
      }
    }
    if (seasonsKnown) {
      for (final MapEntry<int, List<VideoBookRow>> entry in homeless.entries) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            path: rootRegistry.tryResolveNullable(entry.value.first.videoPath),
            message:
                '${entry.value.length} 个文件所在的目录指定为第 ${entry.key} 季，但「${metadata.title}」的资料里'
                '${cardKeys.any(((int, int) key) => key.$1 == entry.key) ? '第 ${entry.key} 季没有对应的分集' : '没有第 ${entry.key} 季'}，未绑定。',
          ),
        );
      }
    }
    if (metadata.kind == VideoMetadataMediaKind.tv) {
      final bool authoritative = seasonEpisodesAuthoritative;
      final Map<String, (int, int)> bound = episodeOverrides;
      final Map<(int, int), VideoBookRow> owners = tentative.isEmpty
          ? const <(int, int), VideoBookRow>{}
          : VideoMetadataDatabaseStore.localEpisodeBooks(
              <VideoBookRow>[
                ...localWork.members,
                for (final String uid in <String>{...userVerified, ...verified})
                  if (!memberUids.contains(uid)) cardBooks[uid]!,
              ],
              bound,
              anidbAdditional,
              directorySeasons: directorySeasons,
              userVerifiedBooks: userVerified,
              verifiedBooks: verified,
              tentativeBooks: tentative,
              incumbents: await _store.boundEpisodes(localWork, metadata),
            );
      warnings.addAll(
        videoSeasonNotes(
          work: localWork,
          title: metadata.title,
          keys: card.keys,
          // 资料没取全的一轮不删旧行，这一轮缺的集可能还在库里绑着。
          boundKeyOf: (VideoBookRow member) {
            final (int, int)? key = localEpisodeKeyFor(
              member,
              bound,
              directorySeasons,
            )?.key;
            if (key == null || cardKeys.contains(key)) return key;
            final (int, int)? before = held[member.bookUid]?.key;
            final String? owner = owners[before]?.bookUid;
            return authoritative ||
                    stale.contains(member.bookUid) ||
                    (owner != null && owner != member.bookUid)
                ? null
                : before;
          },
          yielded: <String>{
            for (final VideoBookRow member in localWork.members)
              if (tentative.contains(member.bookUid))
                if (localEpisodeKeyFor(member, bound, directorySeasons)?.key
                    case final (int, int) key
                    when cardKeys.contains(key) &&
                        owners[key]?.bookUid != member.bookUid)
                  member.bookUid,
          },
          holding: <String>{
            for (final VideoBookRow member in localWork.members)
              if (!tentative.contains(member.bookUid))
                if (owners[localEpisodeKeyFor(
                          member,
                          bound,
                          directorySeasons,
                        )?.key]
                        ?.bookUid
                    case final String owner
                    when owner != member.bookUid && tentative.contains(owner))
                  owner,
          },
          settled: settled,
          seasonsKnown: seasonsKnown,
        ),
      );
      if (!seasonsKnown) {
        warnings.addAll(
          _missingSeasonNotes(
            localWork,
            waiting: <VideoBookRow, int>{
              for (final VideoBookRow member in localWork.members)
                if (!tentative.contains(member.bookUid) &&
                    !held.containsKey(member.bookUid) &&
                    !(expansion?.unresolvedEpisodes.containsKey(
                          member.bookUid,
                        ) ??
                        false))
                  if (localEpisodeKeyFor(member, bound, directorySeasons)?.key
                      case final (int, int) key when !cardKeys.contains(key))
                    member: key.$1,
            },
          ),
        );
      }
    }
    // AniDB 作品 id 由文件哈希直接确立（全部成员都指向同一 anime），不以
    // MAL 映射唯一为前提——那是 MAL 那边的事。唯一不写的情况是它与已确认的
    // MAL 身份明确冲突（上面已报警告）。
    if (hashEvidence.animeId != null && !hashContradictsCanonical) {
      metadata = videoScrapeWithAnidbId(metadata, hashEvidence.animeId!);
    } else if (offline != null &&
        videoScrapeResolvedFromOffline(metadata, offline)) {
      // 离线标题索引定的身份：把 AniDB id 一并落成交叉引用，下次不必再查索引。
      metadata = videoScrapeWithAnidbId(metadata, offline.anidbId);
    }
    metadata = videoScrapePreserveHistoricalIdentities(
      metadata,
      <VideoMetadataLookup>[...reusableLookups, ?requestedLookup],
    );
    metadata = _selectImages(metadata);
    if (nfo ?? batch.nfo case final VideoMetadataWork authority) {
      metadata = mergeNfoAuthority(authority, metadata);
    }
    batch.identity = VideoMetadataLookup(
      provider: resolvedLookup.provider,
      externalId: resolvedLookup.externalId,
      mediaKind: resolvedLookup.mediaKind,
      episodeGroupId: metadata.episodeGroupId ?? resolvedLookup.episodeGroupId,
    );
    batch.nfo = nfo ?? batch.nfo;
    final Map<String, VideoEpisodePinPlacement> pinPlacements =
        <String, VideoEpisodePinPlacement>{
          for (final MapEntry<String, (int, int)> pin in pins.entries)
            pin.key: (pin: pin.value, at: pinnedKeys[pin.key]!),
        };
    return _ResolvedWork(
      metadata: metadata,
      seasonEpisodesAuthoritative: seasonEpisodesAuthoritative,
      episodeOverrides: episodeOverrides,
      anidbEpisodeXrefs: anidbXrefs,
      anidbAdditionalBindings: anidbAdditional,
      pinPlacements: pinPlacements,
      verifiedBooks: verified,
      tentativeBooks: tentative,
      staleBooks: stale,
      directorySeasons: directorySeasons,
      displacedBooks: <String>{
        ...unnumbered,
        for (final MapEntry<String, VideoHeldSeason> entry in held.entries)
          if (entry.value.verified &&
              !memberUids.contains(entry.key) &&
              !pins.containsKey(entry.key) &&
              !verifiedKeys.containsKey(entry.key))
            entry.key,
      },
      replacedBindings: replaced,
    );
  }

  /// 这一轮有季没拿到资料（映射表打不开、缺了库里记着的条目、条目拉取失败），落在那一季、
  /// 以前又没绑过的文件没有分集可绑：[waiting] = 文件 → 它的季，一季一条说明。
  static List<SourceScrapeIssue> _missingSeasonNotes(
    VideoSourceScrapeWork work, {
    required Map<VideoBookRow, int> waiting,
  }) => <SourceScrapeIssue>[
    for (final int season in waiting.values.toSet().toList()..sort())
      SourceScrapeIssue(
        workTitle: work.title,
        path: rootRegistry.tryResolveNullable(
          waiting.entries
              .firstWhere((MapEntry<VideoBookRow, int> e) => e.value == season)
              .key
              .videoPath,
        ),
        message:
            '第 $season 季的资料这一轮没拿到，'
            '${waiting.values.where((int value) => value == season).length} 个新文件暂未绑定；'
            '已绑定的保留，资料恢复后重刮会绑上。',
      ),
  ];

  /// 成员哈希分属不同 AniDB 作品（Shoko：文件身份决定作品归属，一个目录里几部
  /// 作品就是几个 series）→ 按 AniDB 作品拆开各自刮：
  ///  - 电影型（AniDB 动画类型 `Movie`，FILE amask 取得；旧行没类型时看 Fribb
  ///    `isMovie`）→ 每个成员各自一个单文件电影单元（Shoko
  ///    `CrossRef_AniDB_TMDB_Movie`）；
  ///  - 其余（电视剧 / OVA / Web…）→ 每个 AniDB 作品**新建一个播放列表合集**
  ///    收下该组成员，作为 `collection:` 剧集单元刮——剧集作品以合集为锚、一合集
  ///    一部，所以对齐 Shoko 多 series 的方式就是把合集拆成多个。
  /// 原合集：视频成员全被拆走时整个删除（`FushiDatabase.deleteMediaCollection`，
  /// 写合集级墓碑，按文件名归组的重扫不再把它按原名重建）；否则只移走已拆成员
  /// 并清掉合集级作品残留。任一成员没有 AniDB 身份 → 空表（不能猜归属，保持
  /// 原「请拆分合集」待确认）；目录合集不在此路径（计划器不把它当剧集单元）。
  /// 身份按主源顺序给：有唯一 MAL id 用 MAL（TMDB 经映射兜底），否则 TMDB id，
  /// 都没有就让子单元自己按哈希 / 标题走常规识别。
  Future<List<_SplitWork>> _splitByAnidbWork(
    VideoSourceScrapeWork localWork,
    VideoScrapeHashEvidence evidence,
    SourceLibraryRow? source, {
    required VideoMetadataProviderKind primaryProvider,
  }) async {
    final MediaCollectionRow? collection = localWork.collection;
    if (collection == null || collection.sourceFolderPath != null) {
      return const <_SplitWork>[];
    }
    // 按 AniDB 作品分组（保持成员顺序）。
    final Map<int, List<VideoBookRow>> groups = <int, List<VideoBookRow>>{};
    final Map<int, AnidbFileIdentity> identityByAnime =
        <int, AnidbFileIdentity>{};
    for (final VideoBookRow member in localWork.members) {
      final AnidbFileIdentity? identity = evidence.identities[member.bookUid];
      if (identity == null) return const <_SplitWork>[];
      (groups[identity.animeId] ??= <VideoBookRow>[]).add(member);
      identityByAnime.putIfAbsent(identity.animeId, () => identity);
    }
    if (groups.length < 2) return const <_SplitWork>[];

    // 先决定每组形态与身份（不动库）。
    final List<_PlannedSplitGroup> planned = <_PlannedSplitGroup>[
      for (final MapEntry<int, List<VideoBookRow>> group in groups.entries)
        await _planAnidbGroup(
          animeId: group.key,
          members: group.value,
          identity: identityByAnime[group.key]!,
          primaryProvider: primaryProvider,
        ),
    ];

    // 原合集去留：视频成员全部被拆走 → 整删（带墓碑）；否则只移走已拆成员。
    final List<MediaCollectionItemRow> items = await database
        .getCollectionItems(collection.id);
    final Set<String> splitUids = <String>{
      for (final VideoBookRow member in localWork.members) member.bookUid,
    };
    final bool wholeCollection = items.every(
      (MediaCollectionItemRow item) =>
          item.mediaType == MediaKind.video.dbValue &&
          splitUids.contains(item.entryKey),
    );
    if (wholeCollection) {
      // 刮削按 AniDB 作品拆分是自动整理，不是用户拒绝这个分组（不记整理分组键）。
      await database.deleteMediaCollection(collection.id, userIntent: false);
    } else {
      await database
          .removeAllFromCollection(collection.id, <CollectionMemberKey>[
            for (final String uid in splitUids)
              (mediaType: MediaKind.video.dbValue, entryKey: uid),
          ], userIntent: false);
      await _store.removeCollectionOwnedWork(collection.id);
      await database.deleteCollectionScrapeMeta(collection.id);
    }

    final List<_SplitWork> result = <_SplitWork>[];
    for (final _PlannedSplitGroup group in planned) {
      if (group.kind == VideoMetadataMediaKind.movie) {
        for (final VideoBookRow member in group.members) {
          result.add(
            _SplitWork(
              work: VideoSourceScrapeWork(
                source: source,
                title: group.title,
                members: <VideoBookRow>[member],
              ),
              lookup: group.lookup,
              animeId: group.animeId,
              kind: group.kind,
            ),
          );
        }
        continue;
      }
      result.add(
        await _createAnidbEpisodicUnit(group, source, replacing: collection),
      );
    }
    return result;
  }

  /// Shoko：AnimeSeries 只按 AniDB anime id 建一次、多文件复用
  /// （`AnimeSeriesRepository.GetByAnimeID`），文件在哪个目录、叫什么名字与归属
  /// 无关。计划器只按合集成员关系出单元，于是散在合集外的单文件 `book:` 单元哪怕
  /// 哈希全指向同一部剧，也各自成「一集的电视剧」：作品行一集一份、tvshow / season
  /// sidecar 永远写不出（单成员单元证明不了专属根目录）、日志一集四条（BUG-2624）。
  /// 这里在主循环前把它们按 AniDB 作品合成 playlist 合集剧集单元，与
  /// [_splitByAnidbWork] 互为镜像：拆分建合集怎么建，合并就怎么建。
  ///
  /// 只动 **单文件、非电影、没有已确认身份** 的单元：电影一文件一作品是 Shoko 的
  /// `CrossRef_AniDB_TMDB_Movie` 形态，不合；带已确认身份的单元是用户或上一轮
  /// 定过的，不静默改键。哈希识别不了 / 关闭 / 未配置的文件原样留给主循环按既有
  /// 路径处理（那边会打出具体原因）。
  Future<List<VideoSourceScrapeWork>> _mergeStandaloneByAnidbWork(
    List<VideoSourceScrapeWork> works,
    SourceLibraryRow source, {
    required Map<String, VideoMetadataLookup> lookups,
    required List<SourceScrapeIssue> warnings,
    required VideoSourceScrapeCancellationToken token,
    required void Function(String path, int bytes, int totalBytes)
    onHashProgress,
    required VideoMetadataProviderKind primaryProvider,
  }) async {
    _preIdentified.clear();
    if (!hashIdentityService.enabled || !hashIdentityService.isConfigured) {
      return works;
    }
    final Map<int, List<VideoSourceScrapeWork>> byAnime =
        <int, List<VideoSourceScrapeWork>>{};
    final Map<int, AnidbFileIdentity> identityByAnime =
        <int, AnidbFileIdentity>{};
    for (final VideoSourceScrapeWork work in works) {
      if (work.isEpisodic || lookups.containsKey(work.stableKey)) continue;
      // 与主循环同一优先级：已落库 / NFO / 路径显式 id 在哈希之前。这些单元留给
      // 主循环按既有路径处理（哈希照做、但不决定身份、更不改合集归属）。
      if (await _hasAuthoritativeIdentity(work, source)) continue;
      final VideoBookRow member = work.members.single;
      // 没有媒体字节的文件（`.strm` / 清单 / 网络流，见 [_isHashableMediaPath]）
      // 不哈希：原样留给主循环按标题识别，也不进 [_preIdentified]——主循环的
      // [_identifyWork] 同样跳过它，不会指望这里留下结果。
      if (!_isHashableMediaPath(
        rootRegistry.localPathOrEmpty(member.videoPath),
      )) {
        continue;
      }
      token.throwIfCancelled();
      final AnidbHashIdentityResult result = await hashIdentityService
          .identifyFile(
            rootRegistry.localPathOrEmpty(member.videoPath),
            isCancelled: () => token.isCancelled,
            onProgress: (int bytes, int total) => onHashProgress(
              rootRegistry.localPathOrEmpty(member.videoPath),
              bytes,
              total,
            ),
          );
      token.throwIfCancelled();
      if (result.status == AnidbHashIdentityStatus.cancelled) {
        throw const VideoSourceScrapeCancelled();
      }
      // 结果（含未命中 / 失败）留给主循环的 [_identifyWork] 复用：那边负责打
      // 每个文件的识别日志，这里不重复识别、不重复记账。
      _preIdentified[rootRegistry.localPathOrEmpty(member.videoPath)] = result;
      final AnidbFileIdentity? identity = result.identity;
      if (result.status != AnidbHashIdentityStatus.matched ||
          identity == null) {
        continue;
      }
      (byAnime[identity.animeId] ??= <VideoSourceScrapeWork>[]).add(work);
      identityByAnime.putIfAbsent(identity.animeId, () => identity);
    }

    final Map<String, _SplitWork> mergedByFirstKey = <String, _SplitWork>{};
    final Set<String> absorbedKeys = <String>{};
    for (final MapEntry<int, List<VideoSourceScrapeWork>> entry
        in byAnime.entries) {
      if (entry.value.length < 2) continue;
      final List<VideoBookRow> members =
          <VideoBookRow>[
            for (final VideoSourceScrapeWork work in entry.value)
              work.members.single,
          ]..sort(
            (VideoBookRow a, VideoBookRow b) => rootRegistry
                .localPathOrEmpty(a.videoPath)
                .toLowerCase()
                .compareTo(
                  rootRegistry.localPathOrEmpty(b.videoPath).toLowerCase(),
                ),
          );
      final _PlannedSplitGroup group = await _planAnidbGroup(
        animeId: entry.key,
        members: members,
        identity: identityByAnime[entry.key]!,
        primaryProvider: primaryProvider,
      );
      if (group.kind == VideoMetadataMediaKind.movie) continue;
      // 用户删过同名播放列表就不自动重建（BUG-1739 的规矩：非用户显式的合集创建
      // 路径都要问墓碑）。[createMediaCollection] 本身会清墓碑——它是给用户显式
      // 重建用的入口；合并预处理每趟刮削都跑，不问墓碑就是「删除合集（保留条目）
      // → 下一趟又按 AniDB 标题建回来」的死循环，用户视角＝合集删不掉。
      if (await database.hasCollectionDeletionTombstone(
        group.title,
        'playlist',
      )) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: group.title,
            message:
                'AniDB 文件哈希把 ${members.length} 个独立文件识别为同一部作品（aid ${entry.key}，${group.title}），'
                '但同名播放列表合集已被删除过，不自动重建；文件保持独立。要合并请手动新建合集。',
          ),
        );
        continue;
      }
      token.throwIfCancelled();
      final _SplitWork merged = await _createAnidbEpisodicUnit(group, source);
      mergedByFirstKey[entry.value.first.stableKey] = merged;
      for (final VideoSourceScrapeWork work in entry.value) {
        absorbedKeys.add(work.stableKey);
      }
      if (merged.lookup case final VideoMetadataLookup lookup) {
        lookups[merged.work.stableKey] = lookup;
      }
      warnings.add(
        SourceScrapeIssue(
          workTitle: merged.work.title,
          message:
              'AniDB 文件哈希把 ${members.length} 个独立文件识别为同一部作品（aid ${entry.key}，${group.title}），'
              '已按 Shoko 方式合成剧集合集「${merged.work.title}」再刮削。',
        ),
      );
    }
    if (mergedByFirstKey.isEmpty) return works;
    // 合并单元顶替其第一个成员原来的位置，其余被吸收的单元移除；顺序不变。
    return List<VideoSourceScrapeWork>.unmodifiable(<VideoSourceScrapeWork>[
      for (final VideoSourceScrapeWork work in works)
        if (mergedByFirstKey[work.stableKey] case final _SplitWork merged)
          merged.work
        else if (!absorbedKeys.contains(work.stableKey))
          work,
    ]);
  }

  /// 主循环让哈希决定作品身份的前提是「已确认 / 已落库 / NFO / 路径显式 id 都
  /// 没有」（[_resolveWork] 的 `hashDecidesIdentity`）。合并预处理跑在主循环之前，
  /// 必须按同一优先级放行：用户手动确认过的散文件（身份持久在 book 级作品行）若被
  /// 按哈希合进新合集，落库时 `VideoMetadataDatabaseStore.apply` 会把那一行连同
  /// 用户的确认一起删掉——哈希静默换掉了手动指定的身份，正是拆分路径明文禁止的
  /// 事，合并路径没有理由例外。
  Future<bool> _hasAuthoritativeIdentity(
    VideoSourceScrapeWork work,
    SourceLibraryRow source,
  ) async {
    final VideoBookRow member = work.members.single;
    if (parseExplicitVideoMetadataIds(<String>[
      rootRegistry.localPathOrEmpty(member.videoPath),
    ], fallbackMediaKind: VideoMetadataMediaKind.tv).isNotEmpty) {
      return true;
    }
    final List<VideoMetadataLookup> stored = await _store.lookupsForWork(work);
    if (stored.any(
      (VideoMetadataLookup lookup) =>
          kSelectableVideoMetadataProviders.contains(lookup.provider),
    )) {
      return true;
    }
    final VideoMetadataWork? nfo =
        await VideoNfoReader(
          generatedArtifactChecker: DatabaseSidecarGeneratedArtifactChecker(
            database,
          ),
        ).readForPaths(
          sourceRoot: videoScrapeRootFor(source, <String>[
            rootRegistry.localPathOrEmpty(member.videoPath),
          ]),
          fallbackTitle: work.title,
          videoPaths: <String>[rootRegistry.localPathOrEmpty(member.videoPath)],
          // 只看 NFO 里有没有作品身份，不看季集。
          directorySeasons: AssignedDirectorySeasons.none,
        );
    return videoScrapeLookupsForNfo(nfo).isNotEmpty;
  }

  /// 一组哈希同属一部 AniDB 作品的成员 → 形态（电影 / 剧集）+ 身份。
  /// 形态由 AniDB 动画类型决定（FILE amask 取得），旧行没类型时看 Fribb `isMovie`；
  /// 身份按主源顺序给：AniDB 主源直接用 aid；否则有唯一 MAL id 用 MAL，再否则
  /// TMDB id；都没有就让单元自己按哈希 / 标题走常规识别。
  Future<_PlannedSplitGroup> _planAnidbGroup({
    required int animeId,
    required List<VideoBookRow> members,
    required AnidbFileIdentity identity,
    required VideoMetadataProviderKind primaryProvider,
  }) async {
    final AnimeIdentityMapping? mapping = identityMapping;
    final AnimeIdentityEntry? entry = mapping == null
        ? null
        : await mapping.entryForAnidb(animeId);
    final bool isMovie = identity.animeType.isNotEmpty
        ? identity.isMovieType
        : (entry?.isMovie ?? false);
    final VideoMetadataMediaKind kind = isMovie
        ? VideoMetadataMediaKind.movie
        : VideoMetadataMediaKind.tv;
    VideoMetadataLookup? lookup;
    if (primaryProvider == VideoMetadataProviderKind.anidb) {
      lookup = VideoMetadataLookup(
        provider: VideoMetadataProviderKind.anidb,
        externalId: '$animeId',
        mediaKind: kind,
      );
    } else if (entry != null && entry.malIds.length == 1) {
      lookup = VideoMetadataLookup(
        provider: VideoMetadataProviderKind.mal,
        externalId: '${entry.malIds.single}',
        mediaKind: kind,
      );
    } else if (entry?.tmdbIdFor(kind) case final int tmdbId) {
      // 只认 `themoviedb_id` 自己的命名空间：剧场版挂在剧特典季下的 tv id
      // 不能当 /movie 拉（BUG-2828）。
      lookup = VideoMetadataLookup(
        provider: VideoMetadataProviderKind.tmdb,
        externalId: '$tmdbId',
        mediaKind: kind,
      );
    }
    final String title =
        <String>[
              identity.englishTitle,
              identity.romajiTitle,
              identity.kanjiTitle,
              members.first.title,
            ]
            .map((String t) => t.trim())
            .firstWhere(
              (String t) => t.isNotEmpty,
              orElse: () => members.first.title,
            );
    return _PlannedSplitGroup(
      animeId: animeId,
      members: members,
      title: title,
      kind: kind,
      lookup: lookup,
    );
  }

  /// 剧集组 → 新建（撞名时加 AniDB 后缀）播放列表合集收下成员，作为
  /// `collection:` 剧集单元。[replacing] 是拆分时正被拆掉的原合集：与它
  /// 同名不算撞名，它的作品级内容语言跟着成员带到新合集。
  Future<_SplitWork> _createAnidbEpisodicUnit(
    _PlannedSplitGroup group,
    SourceLibraryRow? source, {
    MediaCollectionRow? replacing,
  }) async {
    String name = group.title;
    final MediaCollectionRow? clash = await database
        .getMediaCollectionByNaturalKey(name, 'playlist');
    if (clash != null && clash.id != replacing?.id) {
      name = '$name（AniDB ${group.animeId}）';
    }
    final int newId = await database.createMediaCollection(
      name,
      collectionType: 'playlist',
    );
    await database.addAllToCollection(newId, <CollectionMemberAddition>[
      for (final VideoBookRow member in group.members)
        CollectionMemberAddition.of(MediaKind.video, member.bookUid),
    ], userIntent: false);
    if (replacing != null) {
      await database.carryCollectionContentLanguage(
        targetId: newId,
        source: replacing,
      );
    }
    final MediaCollectionRow row = (await database.getMediaCollectionById(
      newId,
    ))!;
    return _SplitWork(
      work: VideoSourceScrapeWork(
        source: source,
        title: row.name,
        members: group.members,
        collection: row,
      ),
      lookup: group.lookup,
      animeId: group.animeId,
      kind: group.kind,
    );
  }

  static const String _hashDisabledNotice =
      'AniDB 哈希识别已关闭（设置 → 在线服务 → AniDB），本批只按标题识别。';

  /// [path] 能不能拿去算 ED2K 哈希、问 AniDB 文件身份：只有本机真实的媒体文件能。
  /// 网络流（http(s) / rtsp 频道 …）本机没有字节；`.strm` 只是一行流地址、
  /// `.m3u` / `.m3u8` 清单是文本——哈希它们只会拿文本的哈希去撞 AniDB，白白消耗
  /// UDP 限流配额，还在每个文件上留一条「未登记」的误导日志。这些成员一律交给
  /// 标题识别。
  static bool _isHashableMediaPath(String path) =>
      !lacksLocalMediaFile(path) && !isPlaylistManifestPath(path);

  Future<VideoScrapeHashEvidence> _identifyWork(
    VideoSourceScrapeWork work,
    List<SourceScrapeIssue> warnings,
    VideoSourceScrapeCancellationToken token,
    void Function(String, int, int) onProgress,
  ) async {
    // 没有媒体字节的成员（[_isHashableMediaPath]）不哈希、不问 AniDB、不记日志。
    // 全员都是这种（IPTV 频道 / `.strm` 库）时等价于「没有哈希证据」，连「哈希
    // 已关闭 / 未配置」的提示也不出——这一单元本来就没有可哈希的文件。
    final List<VideoBookRow> hashableMembers = <VideoBookRow>[
      for (final VideoBookRow member in work.members)
        if (_isHashableMediaPath(
          rootRegistry.localPathOrEmpty(member.videoPath),
        ))
          member,
    ];
    if (hashableMembers.isEmpty) return const VideoScrapeHashEvidence();
    if (!hashIdentityService.enabled) {
      // 一批只提一次：用户排障时得看得出「没开」和「没配好」不是一回事。
      if (!warnings.any(
        (SourceScrapeIssue issue) => issue.message == _hashDisabledNotice,
      )) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: work.title,
            message: _hashDisabledNotice,
          ),
        );
      }
      return const VideoScrapeHashEvidence();
    }
    if (!hashIdentityService.isConfigured) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: work.title,
          message:
              'AniDB 哈希识别未执行：哈希识别不可用，缺少账号或注册客户端配置。请填写用户名、密码及已注册的 client name/version；继续按标题刮削。',
        ),
      );
      return const VideoScrapeHashEvidence();
    }
    final Set<int> animeIds = <int>{};
    final Set<int> mappedMalIds = <int>{};
    final Set<String> titles = <String>{};
    final Map<String, AnidbFileIdentity> identities =
        <String, AnidbFileIdentity>{};
    final Set<String> unlisted = <String>{};
    for (final VideoBookRow member in hashableMembers) {
      token.throwIfCancelled();
      // 合并预处理（[_mergeStandaloneByAnidbWork]）已经识别过的文件直接复用，
      // 一个文件一批只识别一次；没经过预处理的（合集单元成员）照常现场识别。
      final AnidbHashIdentityResult result =
          _preIdentified.remove(
            rootRegistry.localPathOrEmpty(member.videoPath),
          ) ??
          await hashIdentityService.identifyFile(
            rootRegistry.localPathOrEmpty(member.videoPath),
            isCancelled: () => token.isCancelled,
            onProgress: (int bytes, int total) => onProgress(
              rootRegistry.localPathOrEmpty(member.videoPath),
              bytes,
              total,
            ),
          );
      token.throwIfCancelled();
      if (result.status == AnidbHashIdentityStatus.cancelled) {
        throw const VideoSourceScrapeCancelled();
      }
      final AnidbFileIdentity? identity = result.identity;
      if (result.status == AnidbHashIdentityStatus.matched &&
          identity != null) {
        identities[member.bookUid] = identity;
        animeIds.add(identity.animeId);
        final Set<int> malIds = result.mapping?.malIds ?? const <int>{};
        mappedMalIds.addAll(malIds);
        titles.addAll(
          <String>[
                identity.romajiTitle,
                identity.kanjiTitle,
                identity.englishTitle,
              ]
              .map((String title) => title.trim())
              .where((String title) => title.isNotEmpty),
        );
        final String mappingNote = switch (malIds.length) {
          0 => '文件身份已确定，MAL 元数据映射未确定。',
          1 => 'MAL 作品映射=${malIds.single}。',
          _ => 'MAL 映射候选=${malIds.join('/')}（anime-lists 一对多，待确认）。',
        };
        // Shoko `CrossRef_File_Episode` / `ReleaseInfo.IsCorrupted` 对应的三条
        // 文件级事实：一文件多集、AniDB 标过时、CRC 不符。多集文件的其余集与
        // 主集一样进 TMDB 逐集链接、绑成额外的分集行（v110 一文件多绑定）；
        // 集信息还没问到的只能先记 eid。
        final String fileNotes = <String>[
          if (identity.otherEpisodes.isNotEmpty)
            '本文件还覆盖 AniDB 集 ${identity.otherEpisodes.map((AnidbEpisodeShare s) => '${s.episodeNumber == null ? '' : '${s.episodeNumber} / '}eid ${s.episodeId}（${s.percentage}%）').join('、')}'
                '${identity.hasUnresolvedOtherEpisodes ? '；其余集集信息尚未取到，本轮只绑主集' : '；与主集一并链接 TMDB、同一文件绑多集'}。',
          if (identity.isDeprecated) 'AniDB 已把这份文件标为过时版本（有更新版本或已撤下）。',
          if (identity.crcMatches == false)
            'AniDB 登记的 CRC 与这份文件不符（可能损坏或非官方版本）。',
          if (identity.fileVersion > 1) '文件版本 v${identity.fileVersion}。',
        ].join();
        warnings.add(
          SourceScrapeIssue(
            workTitle: work.title,
            message:
                'AniDB ED2K 文件识别${result.fromStore ? '（已记录，未重算）' : '成功'}：${p.basename(storedPathNamingText(member.videoPath))}; '
                'hash=${result.matchedEd2k ?? result.hash?.ed2k}; fileId=${identity.fileId}; animeId=${identity.animeId}; '
                'episodeId=${identity.episodeId}; episodeNumber=${identity.episodeNumber}'
                '${identity.episodeAirDate == null ? '' : '; aired=${identity.episodeAirDate}'}。'
                '$mappingNote'
                '季集由 AniDB 集在 TMDB 逐集链接决定（Shoko 式），不推断 MAL 集号。'
                '$fileNotes'
                '${result.episodeInfoError == null ? '' : '集播出日补问失败（${result.episodeInfoError}），本轮只按集标题链接。'}',
          ),
        );
      } else if (result.status != AnidbHashIdentityStatus.disabled) {
        if (result.status == AnidbHashIdentityStatus.notFound) {
          unlisted.add(member.bookUid);
        }
        warnings.add(
          SourceScrapeIssue(
            workTitle: work.title,
            message:
                '${p.basename(storedPathNamingText(member.videoPath))}：${_hashFailureReason(result)}'
                '继续严格标题识别。',
          ),
        );
      }
    }
    return VideoScrapeHashEvidence(
      animeId: animeIds.length == 1 ? animeIds.single : null,
      malId: animeIds.length == 1 && mappedMalIds.length == 1
          ? mappedMalIds.single
          : null,
      mappedMalIds: animeIds.length == 1 ? mappedMalIds : const <int>{},
      titles: titles.toList(growable: false),
      // 只有「成员分属不同 AniDB 作品」才是真冲突；MAL 映射一对多由候选确认消解。
      conflicting: animeIds.length > 1,
      identities: identities,
      unlisted: unlisted,
    );
  }

  /// Fribb 一对多：把每个候选 MAL id 按 id 直拉成候选作品；拉不到的跳过（记
  /// 一条说明），全拉不到就退回 AniDB 原生标题搜索。
  Future<List<VideoMetadataWork>> _fetchMappedMalCandidates(
    VideoScrapeHashEvidence evidence,
    VideoMetadataMediaKind kind,
    List<SourceScrapeIssue> warnings,
    VideoSourceScrapeWork work,
  ) async {
    final VideoMetadataProvider? mal = _registry.provider(
      VideoMetadataProviderKind.mal,
    );
    if (mal == null || !mal.isAvailable) return const <VideoMetadataWork>[];
    final List<VideoMetadataWork> candidates = <VideoMetadataWork>[];
    for (final int malId in evidence.mappedMalIds.toList()..sort()) {
      try {
        final VideoMetadataWork? candidate = await mal.fetchWork(
          VideoMetadataLookup(
            provider: VideoMetadataProviderKind.mal,
            externalId: '$malId',
            mediaKind: kind,
          ),
        );
        if (candidate != null) candidates.add(candidate);
      } catch (error) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: work.title,
            message: 'AniDB ${evidence.animeId} 的映射候选 MAL $malId 拉取失败：$error',
          ),
        );
      }
    }
    return candidates;
  }

  /// 离线标题索引阶段：唯一精确命中才返回身份；歧义 / 查无 / 不可用都只记一条
  /// 说明并返回 null，让在线链继续，绝不因离线数据拉不到而判整条失败。
  /// [adoptOtherKindAsMovie]：按剧集查、标题只唯一命中一部电影时，以电影身份
  /// 返回（形态跟着改成电影）；只有调用方的剧集形态仅凭文件名序号时才可打开。
  Future<_OfflineIdentification?> _identifyOffline(
    List<String> titles,
    VideoMetadataMediaKind kind,
    List<SourceScrapeIssue> warnings,
    VideoSourceScrapeWork work, {
    required VideoMetadataProviderKind primaryProvider,
    required bool adoptOtherKindAsMovie,
  }) async {
    final AnimeOfflineIdentityResolver? resolver = offlineIdentityResolver;
    if (resolver == null) return null;
    final AnimeOfflineIdentityResolution resolution = await resolver.resolve(
      titleCandidates: titles,
      mediaKind: kind,
    );
    switch (resolution.status) {
      case AnimeOfflineIdentityStatus.matched:
        final AnimeOfflineIdentity? identity = _usableOfflineIdentity(
          resolution.identity!,
          warnings,
          work,
          primaryProvider: primaryProvider,
        );
        return identity == null ? null : (identity: identity, kind: kind);
      case AnimeOfflineIdentityStatus.onlyOtherKind:
        final AnimeOfflineIdentity? other = resolution.otherKindIdentity;
        if (adoptOtherKindAsMovie &&
            kind == VideoMetadataMediaKind.tv &&
            other != null &&
            other.isMovie) {
          final AnimeOfflineIdentity? identity = _usableOfflineIdentity(
            other,
            warnings,
            work,
            primaryProvider: primaryProvider,
          );
          return identity == null
              ? null
              : (identity: identity, kind: VideoMetadataMediaKind.movie);
        }
        warnings.add(
          SourceScrapeIssue(
            workTitle: work.title,
            message: '离线标题索引只命中另一种形态的条目，不自动改形态（${resolution.reason}）；继续在线标题搜索。',
          ),
        );
        return null;
      case AnimeOfflineIdentityStatus.ambiguous:
        warnings.add(
          SourceScrapeIssue(
            workTitle: work.title,
            message: '离线标题索引有多个同名候选，不自动决定（${resolution.reason}）；继续在线标题搜索。',
          ),
        );
        return null;
      case AnimeOfflineIdentityStatus.unavailable:
        warnings.add(
          SourceScrapeIssue(
            workTitle: work.title,
            message: '离线标题索引不可用（${resolution.reason}）；继续在线标题搜索。',
          ),
        );
        return null;
      case AnimeOfflineIdentityStatus.notFound:
        return null;
    }
  }

  /// 离线命中能否直接当身份用：AniDB 主源下 aid 本身就是主源身份，不要求映射表
  /// 有 MAL/TMDB；其他主源缺跨站 id 时记一条说明并返回 null。
  AnimeOfflineIdentity? _usableOfflineIdentity(
    AnimeOfflineIdentity identity,
    List<SourceScrapeIssue> warnings,
    VideoSourceScrapeWork work, {
    required VideoMetadataProviderKind primaryProvider,
  }) {
    if (identity.hasOnlineIdentity ||
        videoScrapeProviderChain(
          primaryProvider,
        ).contains(VideoMetadataProviderKind.anidb)) {
      return identity;
    }
    warnings.add(
      SourceScrapeIssue(
        workTitle: work.title,
        message:
            '离线标题索引命中 AniDB ${identity.anidbId}（${identity.matchedTitle}），但跨站映射表里没有它的 MAL/TMDB id；继续在线标题搜索。',
      ),
    );
    return null;
  }

  /// 离线标题索引认定与主源条目同属一部剧的线索名字（归一化）。缩写、别的语言的译名资料源
  /// 常常不列，标题索引里有。索引拉不到、有歧义、不是同一部剧的都不算证据。
  Future<Set<String>> _indexedSeasonOwners(
    Map<String, LocalEpisodeKey> fileKeys,
    VideoMetadataWork primary,
    VideoMetadataLookup primaryLookup,
  ) async {
    final AnimeOfflineIdentityResolver? resolver = offlineIdentityResolver;
    if (resolver == null || primary.kind != VideoMetadataMediaKind.tv) {
      return const <String>{};
    }
    final Set<String> names = <String>{
      for (final LocalEpisodeKey key in fileKeys.values)
        for (final VideoSeasonHint hint in key.hints)
          if (hint.title.trim().isNotEmpty) hint.title.trim(),
    };
    if (names.isEmpty) return const <String>{};
    final Set<(String, String)> ids = <(String, String)>{
      (primaryLookup.provider.name, primaryLookup.externalId),
      for (final VideoMetadataId id in primary.ids)
        (id.type.toLowerCase(), id.value),
    };
    if (await _tmdbLookupFromMapping(primaryLookup, primary.kind)
        case final VideoMetadataLookup mapped) {
      ids.add((mapped.provider.name, mapped.externalId));
    }
    final Set<String> owners = <String>{};
    for (final String name in names) {
      final AnimeOfflineIdentity? identity = (await resolver.resolve(
        titleCandidates: <String>[name],
        mediaKind: VideoMetadataMediaKind.tv,
      )).identity;
      if (identity == null) continue;
      if (ids.contains(('anidb', '${identity.anidbId}')) ||
          ids.contains(('mal', '${identity.malId}')) ||
          (identity.tmdbMediaKind == VideoMetadataMediaKind.tv &&
              ids.contains(('tmdb', '${identity.tmdbId}')))) {
        owners.add(TitleNormalizer.normalize(name));
      }
    }
    return owners;
  }

  static Set<(int, int)> _episodeKeysOf(VideoMetadataWork work) => <(int, int)>{
    for (final VideoMetadataSeason season in work.seasons)
      for (final VideoMetadataEpisode episode in season.episodes)
        (season.seasonNumber, episode.episodeNumber),
  };

  /// 按判定好的季号给卡片编号：原盘序 / 识别词 → 多季扩展 → 单条目换到本地季号 → 总集号
  /// 折算。季号线索的结论变了就拿新的 [judged] 重来一遍，所以这里只读主源资料
  /// [primary]，不碰补充。
  Future<_NumberedCard> _numberCard({
    required VideoSourceScrapeWork localWork,
    required VideoNameInfo parsed,
    required VideoMetadataWork primary,
    required VideoMetadataLookup primaryLookup,
    required VideoMetadataLookup? tmdbLookupHint,
    required VideoSeasonJudgement judged,
    required AssignedDirectorySeasons directorySeasons,
    required Map<String, int> identifierOffsets,
    required Map<int, StoredSeasonEntry> storedEntries,
    required Map<String, int> locked,
    required Set<int> boundSeasons,
  }) async {
    final List<SourceScrapeIssue> warnings = <SourceScrapeIssue>[];
    // 按集展开 / 跨盘的原盘作品：集号就是成员在盘合集里的顺序（盘序 × 盘内集序），
    // 成员文件名（`00001.p03.mpls`）不携带集号。识别词偏移照旧可以再盖上去。
    final Map<String, (int, int)> discOverrides = discOrdinalEpisodeOverrides(
      localWork,
      directorySeasons,
    );
    Map<String, LocalEpisodeKey> keys = judged.keys;
    final Map<String, (int, int)> fileKeyOverrides =
        videoScrapeFileKeyOverrides(localWork, keys, directorySeasons);
    final Set<String> shifted = <String>{
      for (final String uid in identifierOffsets.keys)
        if (fileKeyOverrides.containsKey(uid)) uid,
    };
    final Map<String, (int, int)> overrides = <String, (int, int)>{
      ...discOverrides,
      ...fileKeyOverrides,
    };
    final Set<String> cardKeyed = <String>{...discOverrides.keys};
    bool entryMisplaced = false;
    VideoMetadataWork metadata = primary;
    // 多季一张卡（设计稿 B）：MAL 一个 id 只是一季。本地合集含多季（季目录 /
    // 绝对集号）时，用 Fribb 同一 TMDB 剧的季条目序列把各季映射到各自 MAL id
    // 逐季抓分集，绝对集号经 anime-relations 重定向；卡片仍是这一个合集。
    _SeasonExpansion? expansion;
    if ((metadata.provider == VideoMetadataProviderKind.mal ||
            metadata.provider == VideoMetadataProviderKind.anidb) &&
        metadata.kind == VideoMetadataMediaKind.tv &&
        primaryLookup.provider == metadata.provider) {
      expansion = await _expandMalSeasons(
        localWork: localWork,
        primary: metadata,
        primaryLookup: primaryLookup,
        warnings: warnings,
        fileKeys: keys,
        openGroups: judged.open,
        storedEntries: storedEntries,
        boundSeasons: boundSeasons,
      );
      // 扩展只覆盖它真正折算过的成员；其余成员保留识别词纠正后的集号。
      overrides.addAll(expansion.episodeOverrides);
      cardKeyed.addAll(expansion.episodeOverrides.keys);
      keys = <String, LocalEpisodeKey>{
        for (final MapEntry<String, LocalEpisodeKey> entry in keys.entries)
          entry.key: switch (expansion.judgedMembers[entry.key]) {
            final bool asHinted => entry.value.leaveUndecided(
              asHinted ? entry.value.hint!.season : 1,
            ),
            null => entry.value,
          },
      };
      // 映射表下了结论的，展开之前按暂按季号记下的位置作废。
      for (final String uid in expansion.judgedMembers.keys) {
        if (!expansion.episodeOverrides.containsKey(uid) &&
            !discOverrides.containsKey(uid)) {
          overrides[uid] = keys[uid]!.key;
        }
      }
    }
    if (metadata.provider != VideoMetadataProviderKind.tmdb) {
      metadata = videoScrapePreserveTmdbIdentity(metadata, tmdbLookupHint);
      final int? localSeason = videoScrapeEntrySeason(
        localWork,
        parsed,
        keys,
        directorySeasons,
        primary,
        locked: locked,
      );
      final int? knownSeason =
          expansion != null && expansion.primarySeasonNumber == null
          ? _entrySeasonByStored(
              storedEntries,
              primaryLookup,
              localSeason,
              WorkNames(
                main: <List<String>>[
                  <String>[primary.title, ?primary.originalTitle],
                ],
              ),
            )
          : null;
      entryMisplaced = knownSeason != null;
      metadata = remapStandaloneVideoMetadataSeason(
        metadata,
        expansion?.primarySeasonNumber ?? knownSeason ?? localSeason,
      );
      // 多季扩展自己折算总集号；没有扩展的单条目资料源（Bangumi）按它给出的
      // 「条目内集号 ↔ 总集号」对应折算。
      final VideoMetadataSeason? soleSeason = soleRegularSeasonOf(metadata);
      if (expansion == null && soleSeason != null) {
        final Map<String, (int, int)> absolute =
            resolveAbsoluteEpisodeOverrides(
              members: localWork.members,
              season: soleSeason,
              fileKeys: keys,
              skip: <String>{...discOverrides.keys, ...shifted},
            );
        overrides.addAll(absolute);
        cardKeyed.addAll(absolute.keys);
      }
      if (expansion != null && expansion.extraSeasons.isNotEmpty) {
        metadata = metadata.copyWith(
          seasons:
              <VideoMetadataSeason>[
                ...metadata.seasons,
                ...expansion.extraSeasons,
              ]..sort(
                (VideoMetadataSeason a, VideoMetadataSeason b) =>
                    a.seasonNumber.compareTo(b.seasonNumber),
              ),
        );
      }
      if (expansion != null && expansion.extraCredits.isNotEmpty) {
        metadata = metadata.copyWith(
          credits: mergeVideoMetadataCredits(
            metadata.credits,
            expansion.extraCredits,
          ),
        );
      }
    }
    return _NumberedCard(
      metadata: metadata,
      keys: keys,
      overrides: overrides,
      discMembers: discOverrides.keys.toSet(),
      shiftedMembers: shifted,
      cardKeyedMembers: cardKeyed,
      expansion: expansion,
      entryMisplaced: entryMisplaced,
      warnings: warnings,
    );
  }

  /// 多季展开没做成（映射表打不开、还没收录）时，主源条目是第几季只剩「本地写着第几季」可猜。
  /// 上一轮展开成过，库里记着 [localSeason] 是另一个条目的，就不能把主源条目的分集盖上去：返回
  /// 它真正的季号——[videoEntrySeasonOf]，说不出就是最早那个没记条目的季。猜得没错返回 null。
  static int? _entrySeasonByStored(
    Map<int, StoredSeasonEntry> storedEntries,
    VideoMetadataLookup primaryLookup,
    int? localSeason,
    WorkNames names,
  ) {
    final String? stored = storedEntries[localSeason]?.id;
    if (stored == null || stored == primaryLookup.externalId) return null;
    final int? own = videoEntrySeasonOf(
      <int, String?>{
        for (final MapEntry<int, StoredSeasonEntry> entry
            in storedEntries.entries)
          entry.key: entry.value.id,
      },
      primaryLookup.externalId,
      names,
    );
    final List<int> unnamed = <int>[
      for (final MapEntry<int, StoredSeasonEntry> entry
          in storedEntries.entries)
        if (entry.value.id == null) entry.key,
    ];
    return own ?? (unnamed.isNotEmpty ? unnamed.reduce(math.min) : 1);
  }

  /// 主源这一轮没拿到的季（不在 [fetched] 里）只剩补充资料说话：库里已有的集名、播出日仍以
  /// 库里的为准，补充照旧只填空——续作条目一次拉取失败，不该把整季的集名换成另一个源的。库里同号
  /// 的是另一集（卡片换过编号）时不沿用。
  Future<VideoMetadataWork> _keepStoredSeasonTitles(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata,
    StoredVideoCard storedCard,
    Set<int> fetched,
  ) async {
    bool missed(VideoMetadataSeason season) =>
        season.seasonNumber != 0 && !fetched.contains(season.seasonNumber);
    if (!metadata.seasons.any(missed)) return metadata;
    final VideoMetadataWorkRow? row = localWork.collection == null
        ? await database.getVideoMetadataWorkByBook(
            localWork.members.single.bookUid,
          )
        : await database.getVideoMetadataWorkByCollection(
            localWork.collection!.id,
          );
    if (row == null) return metadata;
    final Map<(int, int), VideoMetadataEpisodeRow> stored =
        <(int, int), VideoMetadataEpisodeRow>{
          for (final VideoMetadataSeasonEpisodes season
              in await database.getVideoMetadataSeasonsWithEpisodes(row.id))
            for (final VideoMetadataEpisodeRow episode in season.episodes)
              (season.season.seasonNumber, episode.episodeNumber): episode,
        };
    String? kept(String? value) =>
        value == null || value.trim().isEmpty ? null : value;
    return metadata.copyWith(
      seasons: <VideoMetadataSeason>[
        for (final VideoMetadataSeason season in metadata.seasons)
          if (!missed(season))
            season
          else
            season.copyWith(
              episodes: <VideoMetadataEpisode>[
                for (final VideoMetadataEpisode episode in season.episodes)
                  if (storedCard.isOtherEpisode((
                    season.seasonNumber,
                    episode.episodeNumber,
                  ), episode))
                    episode
                  else
                    episode.copyWith(
                      title: kept(
                        stored[(season.seasonNumber, episode.episodeNumber)]
                            ?.title,
                      ),
                      airDate: kept(
                        stored[(season.seasonNumber, episode.episodeNumber)]
                            ?.airDate,
                      ),
                    ),
              ],
            ),
      ],
    );
  }

  /// 多季一张卡（设计稿 B）。MAL 一个 id = 一季；本地合集出现「非首季的季号」或
  /// 「超过首季集数的绝对集号」时：
  /// 1. Fribb：MAL id → 同一 TMDB 剧 → 该剧全部季条目（按偏移排序 = 本地季序）；
  /// 2. 每个需要的季按各自 MAL id 拉季/集资料并重编到本地季号；
  /// 3. 绝对集号先查 anime-relations 显式表，没有规则再按各季集数累加折算；
  ///    落进多目标、续作集数未知、超出全部已知季 → 不折算，只记说明（Sonarr /
  ///    Taiga：歧义即放弃，交人工）。
  /// 单季作品（没有季号提示、集号不越界）零成本直接返回。
  ///
  /// [openGroups] = 季号线索还没定的目录（[VideoSeasonJudgement.open]）：映射表认识那一季就对
  /// 整组下一个结论（[judgeMappedSeason]），不认识的照 [fileKeys] 里暂按的季号。
  ///
  /// [boundSeasons] = 位置不许动的绑定（[protectedVideoSlots]、[lockedVideoSeasons]）在库里所在
  /// 的季号。库里记着那一季是哪个条目的，文件名看不出来也照样拉回来，否则绑定没有分集可落。没记
  /// 条目的季是补充资料给的，季号是 TMDB 的编号，不是条目序号：留给补充资料，这里不猜。
  Future<_SeasonExpansion> _expandMalSeasons({
    required VideoSourceScrapeWork localWork,
    required VideoMetadataWork primary,
    required VideoMetadataLookup primaryLookup,
    required List<SourceScrapeIssue> warnings,
    required Map<String, LocalEpisodeKey> fileKeys,
    List<OpenSeasonGroup> openGroups = const <OpenSeasonGroup>[],
    Map<int, StoredSeasonEntry> storedEntries =
        const <int, StoredSeasonEntry>{},
    Set<int> boundSeasons = const <int>{},
  }) async {
    const _SeasonExpansion none = _SeasonExpansion();
    // 库里记着 [season] 是另一个条目：上一轮映射表展开成过，这一轮没有它是映射表的问题。
    bool storedElsewhere(int season) => switch (storedEntries[season]?.id) {
      null => false,
      final String id => id != primaryLookup.externalId,
    };
    // 映射表这一轮说不出线索上那一季时，用库里记着的条目与集数下同样的结论（[judgeMappedSeason]）；
    // 库里也没有返回 null。
    bool? judgeByStored(OpenSeasonGroup group) {
      final int season = fileKeys[group.voters.first]!.hint!.season;
      if (!storedElsewhere(season)) return null;
      final int count = storedEntries[season]!.episodes;
      return judgeMappedSeason(
        <int>{
          for (final String uid in group.voters) fileKeys[uid]!.episode,
        }.map((int episode) => count <= 0 || episode <= count),
        contested: group.contested,
      );
    }

    // 映射表整个用不上：[failed] = 打不开；没打不开但库里有它以前给出的季，同样是这一轮缺了。
    _SeasonExpansion withoutMapping({bool failed = false}) {
      final Map<String, bool> judged = <String, bool>{
        for (final OpenSeasonGroup group in openGroups)
          if (judgeByStored(group) case final bool asHinted)
            for (final String uid in group.movable) uid: asHinted,
      };
      final bool lapsed =
          boundSeasons.any(storedElsewhere) ||
          fileKeys.entries.any(
            (MapEntry<String, LocalEpisodeKey> entry) =>
                storedElsewhere(switch (judged[entry.key]) {
                  true => entry.value.hint!.season,
                  false => 1,
                  null => entry.value.season,
                }),
          );
      return _SeasonExpansion(
        judgedMembers: judged,
        coverage: failed || lapsed
            ? _SeasonCoverage.failed
            : _SeasonCoverage.complete,
      );
    }

    final AnimeIdentityMapping? mapping = identityMapping;
    final VideoMetadataProviderKind namespace = primaryLookup.provider;
    if (namespace != VideoMetadataProviderKind.mal &&
        namespace != VideoMetadataProviderKind.anidb) {
      return none;
    }
    final VideoMetadataProvider? provider = _registry.provider(namespace);
    final int? primaryId = int.tryParse(primaryLookup.externalId);
    if (provider == null || primaryId == null) return none;
    if (mapping == null) return withoutMapping();
    // 同一函数服务两套主源命名空间：条目在 MAL 侧要 malIds 唯一，在 AniDB 侧就是
    // anidbId。
    int? idOf(AnimeIdentityEntry entry) =>
        namespace == VideoMetadataProviderKind.mal
        ? (entry.malIds.length == 1 ? entry.malIds.single : null)
        : entry.anidbId;
    final String label = namespace == VideoMetadataProviderKind.mal
        ? 'MAL'
        : 'AniDB';

    // 识别词的集偏移已经先于本步生效：这里看到的集号是纠正后的编号，跨季
    // 折算才不会拿错编号去累加。
    final int primaryCount =
        primary.episodeCount ??
        primary.seasons.firstOrNull?.episodes.length ??
        0;
    final bool anySeasonHint =
        openGroups.isNotEmpty ||
        fileKeys.values.any((LocalEpisodeKey key) => key.season != 1);
    final bool anyBeyond = fileKeys.values.any(
      (LocalEpisodeKey key) =>
          _seasonOf(key) == null &&
          primaryCount > 0 &&
          key.episode > primaryCount,
    );
    final bool anyBoundElsewhere = boundSeasons.any(storedElsewhere);
    if (!anySeasonHint && !anyBeyond && !anyBoundElsewhere) return none;

    final List<AnimeIdentityEntry> seasonEntries;
    int? relationsMalId;
    try {
      final List<AnimeIdentityEntry> own =
          namespace == VideoMetadataProviderKind.mal
          ? await mapping.entriesForMal(primaryId)
          : <AnimeIdentityEntry>[
              if (await mapping.entryForAnidb(primaryId)
                  case final AnimeIdentityEntry entry)
                entry,
            ];
      final Set<int> tmdbIds = <int>{
        for (final AnimeIdentityEntry entry in own)
          if (entry.tmdbId case final int id)
            if (!entry.isMovie) id,
      };
      if (tmdbIds.length != 1) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            message:
                '多季映射：$label $primaryId 在跨站映射表里没有唯一的 TMDB 剧 id，各季无法自动对齐；只保留当前季的分集资料。',
          ),
        );
        return withoutMapping();
      }
      seasonEntries = <AnimeIdentityEntry>[
        for (final AnimeIdentityEntry entry in await mapping.entriesForTmdbTv(
          tmdbIds.single,
        ))
          if (entry.tmdbSeason != 0 && idOf(entry) != null) entry,
      ];
      // anime-relations 显式表按 MAL id 记规则：AniDB 主源时用本条目映到的唯一 MAL。
      relationsMalId = namespace == VideoMetadataProviderKind.mal
          ? primaryId
          : (own.singleOrNull?.malIds.length == 1
                ? own.single.malIds.single
                : null);
    } on Object catch (error) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          message: '多季映射表不可用（$error）；只保留当前季的分集资料。',
        ),
      );
      // 不知道还有哪些季，库里已有的不能当成多余的删掉。
      return withoutMapping(failed: true);
    }
    final int primaryIndex = seasonEntries.indexWhere(
      (AnimeIdentityEntry entry) => idOf(entry) == primaryId,
    );
    if (primaryIndex < 0) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          message: '多季映射：$label $primaryId 不在其 TMDB 剧的季条目序列里，各季无法自动对齐。',
        ),
      );
      return withoutMapping();
    }
    final int primarySeasonNumber = primaryIndex + 1;

    final Map<int, VideoMetadataWork?> worksByIndex = <int, VideoMetadataWork?>{
      primaryIndex: primary,
    };
    VideoMetadataLookup lookupAt(int index) => VideoMetadataLookup(
      provider: namespace,
      externalId: '${idOf(seasonEntries[index])}',
      mediaKind: VideoMetadataMediaKind.tv,
    );
    // 条目在映射表里、资料却拿不到：这一季存在，只是这一轮不知道它有什么。拉取失败与资料源
    // 说没有这个条目（已下架）分开记：后者再刮多少次都一样。
    final Set<int> failedIndexes = <int>{};
    final Set<int> goneIndexes = <int>{};
    Future<VideoMetadataWork?> workAt(int index) async {
      if (worksByIndex.containsKey(index)) return worksByIndex[index];
      VideoMetadataWork? work;
      try {
        work = await provider.fetchWork(lookupAt(index));
        if (work == null) goneIndexes.add(index);
      } on Object catch (error) {
        if (!_isProviderFailure(error)) rethrow;
        failedIndexes.add(index);
      }
      return worksByIndex[index] = work;
    }

    final Map<int, List<VideoMetadataEpisode>> episodesByIndex =
        <int, List<VideoMetadataEpisode>>{};
    Future<List<VideoMetadataEpisode>> episodesAt(int index) async =>
        episodesByIndex[index] ??= await provider.fetchEpisodes(
          lookupAt(index),
          seasonNumber: 1,
        );
    // 条目没写集数（还在播）时已经列出来的集数：只能证明「至少有这么多集」。
    Future<int> listedAt(int index) async {
      if (await workAt(index) == null) return 0;
      try {
        return (await episodesAt(index)).length;
      } on Object catch (error) {
        if (!_isProviderFailure(error)) rethrow;
        failedIndexes.add(index);
        return 0;
      }
    }

    final Map<String, (int, int)> overrides = <String, (int, int)>{};
    final Map<String, int> unresolved = <String, int>{};
    final Set<int> neededIndexes = <int>{};
    // 有季对不齐、或不知道它有多少集。
    bool uncertain = false;
    bool lapsed = false;
    // 「第 S 季第 E 集」先按映射表的 TVDB / TMDB 季号 + 集偏移解析（同一个
    // TVDB 季常常装着多个 MAL cour：Bleach 千年血战篇四个 cour 都是 tvdb S17，
    // 偏移 0/13/26/40）。命中后本地集号减偏移就是那个 cour 的集号。缓存按
    // (季, 集) 去重，同一季一批文件只算一次。
    final Map<(int, int), Future<_MappedSeasonHit?>> seasonHits =
        <(int, int), Future<_MappedSeasonHit?>>{};
    Future<_MappedSeasonHit?> resolveSeasonHint(int season, int episode) =>
        seasonHits[(season, episode)] ??= _resolveMappedSeasonHit(
          seasonEntries,
          season: season,
          episode: episode,
          primaryIndex: primaryIndex,
          primaryCount: primaryCount,
          workAt: workAt,
          warnings: warnings,
          localTitle: localWork.title,
        );
    // 目录线索上的那一季是第几个条目、这个文件的集号落不落得进去；null = 映射表里没有这一季。
    Future<({int? index, bool fits})?> placeHinted(
      int season,
      int episode,
    ) async {
      final _MappedSeasonHit? hit = await _resolveMappedSeasonHit(
        seasonEntries,
        season: season,
        episode: episode,
        primaryIndex: primaryIndex,
        primaryCount: primaryCount,
        workAt: workAt,
        // 只是试一试：没有这一季说明线索不可信，不是映射表有问题。
        warnings: <SourceScrapeIssue>[],
        localTitle: localWork.title,
      );
      if (hit != null) return (index: hit.index, fits: hit.index != null);
      final int index = season - 1;
      if (index < 0 || index >= seasonEntries.length) return null;
      final int count = index == primaryIndex
          ? primaryCount
          : (await workAt(index))?.episodeCount ?? 0;
      return (index: index, fits: count <= 0 || episode <= count);
    }

    // 目录线索的结论：一个目录一次，按线索的记下它是第几个条目。
    final Map<String, bool> judgedMembers = <String, bool>{};
    final Map<String, int> adoptedIndexes = <String, int>{};
    for (final OpenSeasonGroup group in openGroups) {
      final Map<String, ({int? index, bool fits})> places =
          <String, ({int? index, bool fits})>{};
      for (final String uid in group.voters) {
        final LocalEpisodeKey key = fileKeys[uid]!;
        if (await placeHinted(key.hint!.season, key.episode)
            case final ({int? index, bool fits}) place) {
          places[uid] = place;
        }
      }
      if (places.isEmpty) {
        if (judgeByStored(group) case final bool asHinted) {
          for (final String uid in group.movable) {
            judgedMembers[uid] = asHinted;
          }
        }
        continue;
      }
      final bool asHinted = judgeMappedSeason(
        <int, bool>{
          for (final MapEntry<String, ({int? index, bool fits})> place
              in places.entries)
            fileKeys[place.key]!.episode: place.value.fits,
        }.values,
        contested: group.contested,
      );
      for (final String uid in group.movable) {
        judgedMembers[uid] = asHinted;
        if (!asHinted) continue;
        adoptedIndexes[uid] =
            places[uid]?.index ??
            places.values
                .firstWhere((({int? index, bool fits}) place) => place.fits)
                .index!;
      }
    }

    for (final MapEntry<String, LocalEpisodeKey> entry in fileKeys.entries) {
      final int episode = entry.value.episode;
      final int? stated = switch (judgedMembers[entry.key]) {
        true => entry.value.hint!.season,
        false => null,
        null => _seasonOf(entry.value),
      };
      // 键上还是暂按的季号，先换到线索上那一季；集号落得进的下面再换成条目内的集号，落不进的
      // 就停在这里：那一季没有这一集，也不能折算到别的季去和同目录的文件抢。
      if (adoptedIndexes[entry.key] case final int index) {
        overrides[entry.key] = (index + 1, episode);
      }
      // 用户说的是卡片上的第几季，也就是第几个条目；TVDB / TMDB 的季号另有一套，不经过它们。
      if (entry.value.source == VideoSeasonSource.assignedDirectory) {
        final int season = entry.value.season;
        final int index = season - 1;
        overrides[entry.key] = (season, episode);
        if (index == primaryIndex || season <= 0) continue;
        if (index < seasonEntries.length) {
          neededIndexes.add(index);
        } else {
          uncertain = true;
          if (storedElsewhere(season)) lapsed = true;
        }
        continue;
      }
      if (stated case final int season) {
        final _MappedSeasonHit? hit = await resolveSeasonHint(season, episode);
        if (hit != null) {
          if (hit.index == null) {
            // 映射表认识这一季，但集号落不进任何 cour 的范围（续作还没进表）。
            uncertain = true;
            continue;
          }
          final int index = hit.index!;
          overrides[entry.key] = (index + 1, hit.episode);
          if (index != primaryIndex) neededIndexes.add(index);
          continue;
        }
        // 映射表对这一季没有 TVDB / TMDB 季号信息：退回「条目序号 = 本地季序」。
        final int index = season - 1;
        if (index == primaryIndex) continue;
        if (index >= 0 && index < seasonEntries.length) {
          neededIndexes.add(index);
        } else {
          uncertain = true;
          // 库里记着这一季是哪个条目：上一轮的映射表里有，这一轮缺了，不是没有这一季。
          if (storedElsewhere(season)) lapsed = true;
          warnings.add(
            SourceScrapeIssue(
              workTitle: localWork.title,
              message: '第 $season 季超出该剧已知的 ${seasonEntries.length} 季，未自动对齐。',
            ),
          );
        }
        continue;
      }
      if (primaryCount <= 0 || episode <= primaryCount) {
        if (primarySeasonNumber != 1) {
          overrides[entry.key] = (primarySeasonNumber, episode);
        }
        continue;
      }
      // 绝对集号越过当前季：先查显式表，再按各季集数累加。
      (int, int)? target;
      final AnimeEpisodeRelationsCatalog? relations = episodeRelations;
      final int? malId = relationsMalId;
      if (relations != null && malId != null) {
        try {
          final AnimeEpisodeRedirection? redirect = await relations.redirect(
            malId: malId,
            episode: episode,
          );
          if (redirect != null && redirect.malId != malId) {
            final int index = seasonEntries.indexWhere(
              (AnimeIdentityEntry e) => e.malIds.contains(redirect.malId),
            );
            if (index >= 0) target = (index, redirect.episode);
          }
        } on Object {
          // 显式表拉不到就退到累加法；不因为一张表挂了放弃整季。
        }
      }
      if (target == null) {
        int remaining = episode - primaryCount;
        for (
          int index = primaryIndex + 1;
          index < seasonEntries.length;
          index++
        ) {
          final int? count = (await workAt(index))?.episodeCount;
          if (count == null || count <= 0) {
            // 条目没写集数：已经列出来的集里有它就是它。
            if (remaining <= await listedAt(index)) {
              target = (index, remaining);
              break;
            }
            // 后面还有季，但不知道这个文件在不在里面。
            uncertain = true;
            break;
          }
          if (remaining <= count) {
            target = (index, remaining);
            break;
          }
          remaining -= count;
        }
      }
      if (target == null) {
        unresolved[entry.key] = episode;
        continue;
      }
      overrides[entry.key] = (target.$1 + 1, target.$2);
      neededIndexes.add(target.$1);
    }
    for (final int season in boundSeasons.where(storedElsewhere)) {
      // 按条目 id 找，不按季号：映射表里条目的先后会变。
      final int index = seasonEntries.indexWhere(
        (AnimeIdentityEntry entry) =>
            '${idOf(entry)}' == storedEntries[season]!.id,
      );
      if (index >= 0) {
        neededIndexes.add(index);
      } else {
        lapsed = true;
      }
    }

    for (final int index in failedIndexes.difference(neededIndexes)) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          message:
              '第 ${index + 1} 季（$label ${idOf(seasonEntries[index])}）资料拉取失败，绝对集号没法折算到它；已有的分集保留。',
        ),
      );
    }

    final List<VideoMetadataSeason> extra = <VideoMetadataSeason>[];
    final List<VideoMetadataCredit> extraCredits = <VideoMetadataCredit>[];
    for (final int index in neededIndexes.toList()..sort()) {
      if (index == primaryIndex) continue;
      final VideoMetadataWork? work = await workAt(index);
      if (work == null) {
        final bool gone = goneIndexes.contains(index);
        if (gone) uncertain = true;
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            message:
                '第 ${index + 1} 季（$label ${idOf(seasonEntries[index])}）'
                '${gone ? '在资料源里查不到，该季分集只能靠补充资料' : '资料拉取失败，该季分集暂缺'}。',
          ),
        );
        continue;
      }
      // MAL 一个 cour 一个条目，各自只列本 cour 的声优 / 职员；卡片是整部作品，
      // 后续 cour 新登场角色的声优也要进作品级人物表（BUG-2612）。
      extraCredits.addAll(work.credits);
      final VideoMetadataLookup lookup = lookupAt(index);
      List<VideoMetadataSeason> seasons = const <VideoMetadataSeason>[];
      List<VideoMetadataEpisode> episodes = const <VideoMetadataEpisode>[];
      try {
        seasons = await provider.fetchSeasons(lookup);
        episodes = await episodesAt(index);
      } on Object catch (error) {
        if (!_isProviderFailure(error)) rethrow;
        failedIndexes.add(index);
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            message: '第 ${index + 1} 季分集资料抓取失败：$error',
          ),
        );
      }
      final VideoMetadataSeason base =
          seasons.firstOrNull ??
          VideoMetadataSeason(
            seasonNumber: 1,
            title: work.title,
            episodeCount: work.episodeCount,
            ids: work.ids,
          );
      final int seasonNumber = index + 1;
      extra.add(
        base.copyWith(
          seasonNumber: seasonNumber,
          ids: base.ids.isEmpty ? work.ids : base.ids,
          episodeCount:
              base.episodeCount ?? work.episodeCount ?? episodes.length,
          episodes: <VideoMetadataEpisode>[
            for (final VideoMetadataEpisode episode in episodes)
              episode.copyWith(seasonNumber: seasonNumber),
          ],
        ),
      );
    }
    return _SeasonExpansion(
      primarySeasonNumber: primarySeasonNumber,
      extraSeasons: extra,
      extraCredits: extraCredits,
      episodeOverrides: overrides,
      unresolvedEpisodes: unresolved,
      judgedMembers: judgedMembers,
      works: <VideoMetadataWork>[
        for (final MapEntry<int, VideoMetadataWork?> entry
            in worksByIndex.entries)
          if (entry.key != primaryIndex) ?entry.value,
      ],
      coverage: failedIndexes.isNotEmpty || lapsed
          ? _SeasonCoverage.failed
          : uncertain
          ? _SeasonCoverage.uncertain
          : _SeasonCoverage.complete,
      // 全部条目都带上（不只本地出现的季）：MAL 没给集数时，切片终点要靠同一
      // TMDB 季里下一个 cour 的偏移。
      tmdbSlices: <int, TmdbSeasonSlice>{
        for (int index = 0; index < seasonEntries.length; index++)
          if (seasonEntries[index].tmdbSeason case final int tmdbSeason)
            index + 1: (
              tmdbSeason: tmdbSeason,
              offset: seasonEntries[index].tmdbEpisodeOffset ?? 0,
            ),
      },
    );
  }

  /// 文件按第几季处理；没写、或未定又暂按缺省第 1 季的返回 null。
  static int? _seasonOf(LocalEpisodeKey key) =>
      key.statedSeason ??
      (key.undecided && key.season != 1 ? key.season : null);

  /// 把本地「第 [season] 季第 [episode] 集」按映射表解析成「第几个条目的第几集」。
  ///
  /// 候选 = TVDB 季号等于 [season] 的条目（按 tvdb 偏移）∪ TMDB 季号等于
  /// [season] 的条目（按 tmdb 偏移）；同一命名空间内取偏移最大且仍小于集号的
  /// 条目，再用该条目的集数验一次落不落得进去（集数未知视为落得进）。
  /// TVDB 与 TMDB 各自解出不同结果时取 TVDB（Sonarr / Plex 式 `Season NN` 目录
  /// 几乎都是 TVDB 编号）并记一条说明。
  ///
  /// 返回 `null` = 映射表对这一季没有任何季号信息，调用方退回序号法；返回
  /// `index == null` = 映射表认识这一季但集号落不进任何条目（已记警告）。
  static Future<_MappedSeasonHit?> _resolveMappedSeasonHit(
    List<AnimeIdentityEntry> seasonEntries, {
    required int season,
    required int episode,
    required int primaryIndex,
    required int primaryCount,
    required Future<VideoMetadataWork?> Function(int index) workAt,
    required List<SourceScrapeIssue> warnings,
    required String localTitle,
  }) async {
    Future<({int index, int episode})?> resolveIn(
      int? Function(AnimeIdentityEntry entry) seasonOf,
      int? Function(AnimeIdentityEntry entry) offsetOf,
    ) async {
      int? bestIndex;
      int bestOffset = -1;
      for (int index = 0; index < seasonEntries.length; index++) {
        final AnimeIdentityEntry entry = seasonEntries[index];
        if (seasonOf(entry) != season) continue;
        final int offset = offsetOf(entry) ?? 0;
        if (offset < episode && offset > bestOffset) {
          bestOffset = offset;
          bestIndex = index;
        }
      }
      if (bestIndex == null) return null;
      final int local = episode - bestOffset;
      final int count = bestIndex == primaryIndex
          ? primaryCount
          : (await workAt(bestIndex))?.episodeCount ?? 0;
      if (count > 0 && local > count) return null;
      return (index: bestIndex, episode: local);
    }

    final bool known = seasonEntries.any(
      (AnimeIdentityEntry entry) =>
          entry.tvdbSeason == season || entry.tmdbSeason == season,
    );
    if (!known) return null;
    final ({int index, int episode})? tvdb = await resolveIn(
      (AnimeIdentityEntry entry) => entry.tvdbSeason,
      (AnimeIdentityEntry entry) => entry.tvdbEpisodeOffset,
    );
    final ({int index, int episode})? tmdb = await resolveIn(
      (AnimeIdentityEntry entry) => entry.tmdbSeason,
      (AnimeIdentityEntry entry) => entry.tmdbEpisodeOffset,
    );
    final ({int index, int episode})? hit = tvdb ?? tmdb;
    if (hit == null) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localTitle,
          message: '第 $season 季第 $episode 集不在跨站映射表已知的各季集范围内（续作可能尚未入表），未自动对齐。',
        ),
      );
      return const _MappedSeasonHit(index: null, episode: 0);
    }
    if (tvdb != null && tmdb != null && tvdb != tmdb) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localTitle,
          message:
              '第 $season 季第 $episode 集按 TVDB 与 TMDB 编号解出不同的季集，已按 TVDB 编号对齐；若目录按 TMDB 编号请手动确认。',
        ),
      );
    }
    return _MappedSeasonHit(index: hit.index, episode: hit.episode);
  }

  /// 身份接力（Jellyfin `MergeNewData` 的思路）：主源是 MAL 而本地还没有任何
  /// TMDB 身份时，用 Fribb 映射把 MAL id 换成 TMDB 剧/电影 id，让 TMDB 补充按
  /// id 直拉而不是再按标题搜一次（少一次歧义机会，也不吃 TMDB 搜索配额）。
  /// 映射不唯一或拉不到映射表时返回 null，退回原有的标题补充路径。
  Future<VideoMetadataLookup?> _tmdbLookupFromMapping(
    VideoMetadataLookup? resolved,
    VideoMetadataMediaKind kind,
  ) async {
    final List<AnimeIdentityEntry> entries = await _mappingEntries(resolved);
    // 按 TMDB 命名空间取 id，不按作品形态：剧场版的 Fribb 行常是
    // `{tv: N}`（剧的特典季），按形态取会把 tv id 当 /movie 拉（BUG-2828）。
    final Set<int> tmdbIds = <int>{
      for (final AnimeIdentityEntry entry in entries)
        if (entry.tmdbIdFor(kind) case final int id) id,
    };
    if (tmdbIds.length != 1) return null;
    return VideoMetadataLookup(
      provider: VideoMetadataProviderKind.tmdb,
      externalId: '${tmdbIds.single}',
      mediaKind: kind,
    );
  }

  /// TMDB 补充若是主身份所属的**整部剧**（Fribb 行指向剧的第 S≠1 季 / 集偏移
  /// 大于 0 / 剧场版挂在剧的特典季下），返回主身份那一部分自己的年份来源；补充
  /// 就是主身份本身时返回 null。不这么分，AniDB 只有标题目录摘要（没有年份）时
  /// 剧本体的首播年会填进续作季与剧场版（响け！2/3 显示 2015、剧场版显示 1979）。
  Future<VideoMetadataSupplementPart?> _tmdbSupplementPart(
    VideoMetadataLookup? resolved,
    VideoMetadataWork? supplement,
  ) async {
    if (supplement == null) return null;
    final int? supplementId = int.tryParse(
      videoScrapeLookupForCandidate(
            supplement,
            VideoMetadataProviderKind.tmdb,
          )?.externalId ??
          '',
    );
    if (supplementId == null) return null;
    for (final AnimeIdentityEntry entry in await _mappingEntries(resolved)) {
      if (entry.tmdbId != supplementId ||
          entry.tmdbMediaKind != VideoMetadataMediaKind.tv ||
          supplement.kind != VideoMetadataMediaKind.tv) {
        continue;
      }
      final int? season = entry.tmdbSeason;
      final bool part =
          entry.isMovie ||
          (season != null && season != 1) ||
          (entry.tmdbEpisodeOffset ?? 0) > 0;
      if (!part) continue;
      final VideoMetadataSeason? own = entry.isMovie || season == null
          ? null
          : supplement.seasons
                .where((VideoMetadataSeason s) => s.seasonNumber == season)
                .firstOrNull;
      // 同一季里的后半段（集偏移 > 0）不是从这一季开头播的，季的年份 / 首播日
      // 都不一定属于它，留空。
      final bool offset = (entry.tmdbEpisodeOffset ?? 0) > 0;
      return VideoMetadataSupplementPart(
        year: offset ? null : own?.year,
        premiered: offset ? null : own?.airDate,
      );
    }
    return null;
  }

  /// 主身份（MAL / AniDB）在离线映射里的行；没有映射 / 不是这两家 / 查询失败 → 空。
  Future<List<AnimeIdentityEntry>> _mappingEntries(
    VideoMetadataLookup? resolved,
  ) async {
    final AnimeIdentityMapping? mapping = identityMapping;
    if (mapping == null ||
        resolved == null ||
        (resolved.provider != VideoMetadataProviderKind.mal &&
            resolved.provider != VideoMetadataProviderKind.anidb)) {
      return const <AnimeIdentityEntry>[];
    }
    final int? primaryId = int.tryParse(resolved.externalId);
    if (primaryId == null) return const <AnimeIdentityEntry>[];
    try {
      return resolved.provider == VideoMetadataProviderKind.anidb
          ? <AnimeIdentityEntry>[
              if (await mapping.entryForAnidb(primaryId)
                  case final AnimeIdentityEntry entry)
                entry,
            ]
          : await mapping.entriesForMal(primaryId);
    } on Object {
      return const <AnimeIdentityEntry>[];
    }
  }

  /// [hint] 是否与主身份的映射**明确矛盾**：映射说这个 TMDB id 住在另一个命名
  /// 空间（/movie 与 /tv 是两套 id）。
  ///
  /// 存量交叉引用与 NFO 的 TMDB id 不带命名空间（identity 表只存 id），读回来时按
  /// 作品形态还原成 lookup——BUG-2828 修复前绑错的 `tv 62564` 于是以 `/movie/62564`
  /// 的身份回来，且排在映射之前，重刮也改不掉（BUG-3071：リズと青い鳥 重刮仍是
  /// 挪威电影）。只在映射明确给出另一个空间时判矛盾；映射没收这部 / 没给 TMDB 时
  /// 不动它（标题搜到的交叉引用照样可信）。
  Future<bool> _tmdbHintContradictsMapping(
    VideoMetadataLookup hint,
    VideoMetadataLookup? resolved,
  ) async {
    final int? hintId = int.tryParse(hint.externalId);
    if (hint.provider != VideoMetadataProviderKind.tmdb || hintId == null) {
      return false;
    }
    for (final AnimeIdentityEntry entry in await _mappingEntries(resolved)) {
      final VideoMetadataMediaKind? namespace = entry.tmdbMediaKind;
      if (entry.tmdbId == hintId &&
          namespace != null &&
          namespace != hint.mediaKind) {
        return true;
      }
    }
    return false;
  }

  /// Shoko `TmdbSearchService.GetAnimePrequelChainRoot`：沿 MAL Prequel 关系回溯到
  /// 系列根作品（最多 8 跳，环路 / 拉不到即停），返回根作品的标题与别名；
  /// 根就是自己或没有关系能力时为空。
  Future<List<String>> _prequelRootTitles(VideoMetadataWork primary) async {
    final VideoMetadataProvider? provider = _registry.provider(
      VideoMetadataProviderKind.mal,
    );
    final VideoMetadataLookup? start = videoScrapeLookupForCandidate(
      primary,
      VideoMetadataProviderKind.mal,
    );
    if (provider is! VideoMetadataRelationsProvider || start == null) {
      return const <String>[];
    }
    final VideoMetadataRelationsProvider relations =
        provider as VideoMetadataRelationsProvider;
    final Set<String> visited = <String>{start.externalId};
    VideoMetadataLookup current = start;
    try {
      for (int hop = 0; hop < 8; hop++) {
        final List<VideoMetadataLookup> prequels = await relations
            .fetchPrequels(current);
        final VideoMetadataLookup? next = prequels
            .where((VideoMetadataLookup l) => visited.add(l.externalId))
            .firstOrNull;
        if (next == null) break;
        current = next;
      }
      if (current.externalId == start.externalId) return const <String>[];
      final VideoMetadataWork? root = await provider!.fetchWork(current);
      if (root == null) return const <String>[];
      return <String>[
        root.title,
        if (root.originalTitle case final String original) original,
        ...root.aliases,
      ];
    } on Object catch (error) {
      if (!_isProviderFailure(error)) rethrow;
      return const <String>[];
    }
  }

  /// Shoko `TmdbSearchService` 的季打分：每个候选剧取「集数与 MAL 作品集数最接近
  /// 的非特典季」，差值最小者胜；同差值再比该季首播与 MAL 首播 ±3 天。打不出
  /// 唯一赢家返回 null（继续交人工）。
  Future<VideoMetadataWork?> _pickTmdbCandidateBySeason(
    VideoMetadataProvider tmdb,
    List<VideoMetadataWork> candidates,
    VideoMetadataWork primary,
  ) async {
    final int? count = primary.episodeCount;
    if (count == null || count <= 0 || candidates.length > 5) return null;
    final DateTime? premiered = primary.premiered == null
        ? null
        : DateTime.tryParse(primary.premiered!);
    VideoMetadataWork? best;
    int bestDiff = 1 << 30;
    bool bestDateHit = false;
    bool tie = false;
    for (final VideoMetadataWork candidate in candidates) {
      final VideoMetadataLookup? lookup = videoScrapeLookupForCandidate(
        candidate,
        VideoMetadataProviderKind.tmdb,
      );
      if (lookup == null) continue;
      VideoMetadataWork? full;
      try {
        full = await tmdb.fetchWork(lookup);
      } on Object catch (error) {
        if (!_isProviderFailure(error)) rethrow;
      }
      if (full == null) continue;
      int diff = 1 << 30;
      bool dateHit = false;
      for (final VideoMetadataSeason season in full.seasons) {
        if (season.seasonNumber == 0 || season.episodeCount == null) continue;
        final int d = (season.episodeCount! - count).abs();
        final DateTime? aired = season.airDate == null
            ? null
            : DateTime.tryParse(season.airDate!);
        final bool hit =
            premiered != null &&
            aired != null &&
            premiered.difference(aired).inDays.abs() <= 3;
        if (d < diff || (d == diff && hit && !dateHit)) {
          diff = d;
          dateHit = hit;
        }
      }
      if (diff < bestDiff || (diff == bestDiff && dateHit && !bestDateHit)) {
        best = full;
        bestDiff = diff;
        bestDateHit = dateHit;
        tie = false;
      } else if (diff == bestDiff && dateHit == bestDateHit) {
        tie = true;
      }
    }
    return tie || best == null || bestDiff == 1 << 30 ? null : best;
  }

  /// TMDB 剧每个正片季的 en-US / 原语集名（`VideoMetadataEpisodeAliasProvider`）；
  /// 拉不到只记一条说明，匹配退回只比资料语言的集名。
  Future<Map<(int, int), List<String>>> _tmdbEpisodeAliases(
    VideoMetadataWork tmdb,
    List<SourceScrapeIssue> warnings,
    String localTitle,
  ) async {
    final VideoMetadataProvider? provider = _registry.provider(
      VideoMetadataProviderKind.tmdb,
    );
    final String? tmdbId = videoScrapeLookupForCandidate(
      tmdb,
      VideoMetadataProviderKind.tmdb,
    )?.externalId;
    if (provider is! VideoMetadataEpisodeAliasProvider || tmdbId == null) {
      return const <(int, int), List<String>>{};
    }
    final VideoMetadataLookup lookup = VideoMetadataLookup(
      provider: VideoMetadataProviderKind.tmdb,
      externalId: tmdbId,
      mediaKind: VideoMetadataMediaKind.tv,
      episodeGroupId: tmdb.episodeGroupId,
    );
    final Map<(int, int), List<String>> aliases = <(int, int), List<String>>{};
    for (final VideoMetadataSeason season in tmdb.seasons) {
      if (season.seasonNumber == 0 || season.episodes.isEmpty) continue;
      try {
        final Map<int, List<String>> bySeason =
            await (provider as VideoMetadataEpisodeAliasProvider)
                .fetchEpisodeTitleAliases(
                  lookup,
                  seasonNumber: season.seasonNumber,
                );
        for (final MapEntry<int, List<String>> entry in bySeason.entries) {
          aliases[(season.seasonNumber, entry.key)] = entry.value;
        }
      } on Object catch (error) {
        if (!_isProviderFailure(error)) rethrow;
        warnings.add(
          SourceScrapeIssue(
            workTitle: localTitle,
            message:
                'TMDB 第 ${season.seasonNumber} 季多语言集名拉取失败（$error），逐集核对只比资料语言的集名。',
          ),
        );
      }
    }
    return aliases;
  }

  /// 见 [videoScrapeIsAdultContentRating]。
  @visibleForTesting
  static bool isAdultContentRating(String? contentRating) =>
      videoScrapeIsAdultContentRating(contentRating);

  /// AniDB 主源的 Shoko 式来源池：anime XML 里整部作品的正片（季 1）与 `S` 型
  /// 特典（季 0），每集带播出日 + 全部语言集名（provider 的别名能力）；再并上
  /// 文件身份给的集（同集号不重复）。XML 拉不到就退回只用文件身份。
  Future<VideoScrapeAnidbLinkSources> _anidbWorkLinkSources(
    VideoMetadataWork anidbWork,
    VideoMetadataLookup lookup,
    VideoSourceScrapeWork localWork,
    VideoScrapeHashEvidence evidence,
    List<SourceScrapeIssue> warnings,
  ) async {
    final VideoScrapeAnidbLinkSources fromFiles = collectAnidbLinkSources(
      localWork,
      evidence,
    );
    if (lookup.provider != VideoMetadataProviderKind.anidb) return fromFiles;
    final VideoMetadataProvider? provider = _registry.provider(
      VideoMetadataProviderKind.anidb,
    );
    Future<Map<int, List<String>>> aliasesOf(int seasonNumber) async {
      if (provider is! VideoMetadataEpisodeAliasProvider) {
        return const <int, List<String>>{};
      }
      try {
        return await (provider as VideoMetadataEpisodeAliasProvider)
            .fetchEpisodeTitleAliases(lookup, seasonNumber: seasonNumber);
      } on Object catch (error) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            message: 'AniDB 集名别名拉取失败（$error），逐集链接只用资料语言集名。',
          ),
        );
        return const <int, List<String>>{};
      }
    }

    return mergeAnidbWorkLinkSources(fromFiles, <AnidbWorkSeasonTitles>[
      for (final VideoMetadataSeason season in anidbWork.seasons)
        if (season.seasonNumber == 0 || season.seasonNumber == 1)
          (season: season, aliases: await aliasesOf(season.seasonNumber)),
    ]);
  }

  /// 卡片季 → TMDB 切片：多季扩展给的整套；单季卡片时用主 MAL 条目在映射表里
  /// 的 `season.tmdb` / `episode_offset.tmdb` 钉到卡片唯一的正片季上。没有
  /// 映射信息就空表（链接只能靠已带 TMDB id 的卡片集或 TMDB 主源换算）。
  Future<Map<int, TmdbSeasonSlice>> _cardSlices(
    VideoMetadataWork metadata,
    _SeasonExpansion? expansion,
    VideoMetadataLookup lookup,
  ) async {
    // 备选排序下 TMDB 剧的 (季, 集) 是分组编排，Fribb 切片说的是默认编排——两套
    // 编号对不上，切片一律不用（TMDB 主源直用分组 (季, 集)；MAL 主源只能靠已
    // 带 TMDB id 的卡片集换算）。
    if (metadata.episodeGroupId != null) {
      return const <int, TmdbSeasonSlice>{};
    }
    if (expansion != null && expansion.tmdbSlices.isNotEmpty) {
      return expansion.tmdbSlices;
    }
    final AnimeIdentityMapping? mapping = identityMapping;
    final int? primaryId =
        lookup.provider == VideoMetadataProviderKind.mal ||
            lookup.provider == VideoMetadataProviderKind.anidb
        ? int.tryParse(lookup.externalId)
        : null;
    if (mapping == null || primaryId == null) {
      return const <int, TmdbSeasonSlice>{};
    }
    final VideoMetadataSeason? regular = soleRegularSeasonOf(metadata);
    if (regular == null) return const <int, TmdbSeasonSlice>{};
    final List<AnimeIdentityEntry> entries;
    try {
      final List<AnimeIdentityEntry> own =
          lookup.provider == VideoMetadataProviderKind.anidb
          ? <AnimeIdentityEntry>[
              if (await mapping.entryForAnidb(primaryId)
                  case final AnimeIdentityEntry entry)
                entry,
            ]
          : await mapping.entriesForMal(primaryId);
      entries = <AnimeIdentityEntry>[
        for (final AnimeIdentityEntry entry in own)
          if (!entry.isMovie && entry.tmdbSeason != null) entry,
      ];
    } on Object {
      // 映射表拉不到：本步只是换算辅助，链接仍可经卡片已有 TMDB id 落地。
      return const <int, TmdbSeasonSlice>{};
    }
    if (entries.length != 1) return const <int, TmdbSeasonSlice>{};
    return <int, TmdbSeasonSlice>{
      regular.seasonNumber: (
        tmdbSeason: entries.single.tmdbSeason!,
        offset: entries.single.tmdbEpisodeOffset ?? 0,
      ),
    };
  }

  static String _hashFailureReason(AnidbHashIdentityResult result) {
    if (result.status == AnidbHashIdentityStatus.notFound) {
      if (result.missExhausted) {
        return 'ED2K 已计算，AniDB 连续 ${result.missAttempts} 次未收录此文件哈希，不再自动复查。';
      }
      return result.missAttempts > 1
          ? 'ED2K 已计算，但 AniDB 未收录此文件哈希（已复查 ${result.missAttempts} 次，每日再问一次）。'
          : 'ED2K 已计算，但 AniDB 未收录此文件哈希。';
    }
    if (result.error case final AnidbUdpException error) {
      return switch (error.reason) {
        AnidbUdpFailure.authentication => 'AniDB 登录失败，请检查用户名和密码。',
        AnidbUdpFailure.encryption =>
          'AniDB 加密登录失败：请在 AniDB 个人资料里设置 UDP API Key，'
              '并在 设置 → 在线服务 → AniDB 填入同一个 Key。',
        AnidbUdpFailure.unavailable ||
        AnidbUdpFailure.clientOutdated ||
        AnidbUdpFailure.clientBanned => 'AniDB 客户端不可用，请核对注册的客户端名称与版本。',
        AnidbUdpFailure.network =>
          'AniDB UDP 连接失败，请检查 UDP 9000 网络与防火墙；普通 HTTP 代理不能代替 UDP 连接。',
        // 超时 ≠ 封禁（Shoko 同样只重发一次就按超时上报）：本文件跳过、下次扫描
        // 重试；只有连续超时才进入退避，退避窗口内的文件报 backoff。
        AnidbUdpFailure.timeout =>
          'AniDB UDP 请求超时（同一报文已重发一次仍无应答），本文件跳过，下次扫描重试；'
              '持续超时请检查 UDP 9000 端口与防火墙。',
        AnidbUdpFailure.backoff =>
          'AniDB 连续无应答，已退避 ${_blockRemainingLabel()}，本文件下次扫描重试。',
        AnidbUdpFailure.banned || AnidbUdpFailure.maintenance =>
          'AniDB 当前限流或维护，已暂停请求 ${_blockRemainingLabel()}，请稍后重试。',
        _ => 'AniDB 未返回有效文件身份，请检查账号及客户端配置后重试。',
      };
    }
    return '无法完成 AniDB 文件识别，请确认文件可读且未被修改，并检查账号和网络配置。';
  }

  /// 进程级退避 / 封禁剩余时长的人话：`3 分钟` / `40 秒`。
  static String _blockRemainingLabel() {
    final Duration remaining = AnidbUdpFileClient.sharedBlockRemaining;
    if (remaining >= const Duration(minutes: 1)) {
      return '${(remaining.inSeconds / 60).ceil()} 分钟';
    }
    return '${remaining.inSeconds.clamp(1, 59)} 秒';
  }

  static bool _isProviderFailure(Object error) =>
      error is VideoMetadataProviderUnavailable ||
      error is VideoMetadataNetworkException ||
      error is TimeoutException ||
      error is SocketException ||
      error is HttpException ||
      error is TlsException ||
      error is http.ClientException;

  Future<_HydratedWork> _hydrateWork(
    VideoMetadataWork work,
    VideoMetadataLookup lookup,
    List<SourceScrapeIssue> warnings,
    String localTitle,
  ) async {
    final VideoMetadataProvider? provider = _registry.provider(lookup.provider);
    if (provider == null) {
      return _HydratedWork(metadata: work, complete: false);
    }
    if (provider.providerKind == VideoMetadataProviderKind.anidb &&
        work.rawPayload?[AniDbVideoMetadataProvider.catalogOnlyPayloadKey] ==
            true) {
      // 把「为什么」说出来（BUG-2623）：302 身份被拒 / 封禁 / 没配身份 / 传输
      // 失败在用户眼里是四种不同的下一步，吞成一句固定文案谁也查不下去。
      final VideoMetadataProvider asked =
          provider is CachedVideoMetadataProvider ? provider.source : provider;
      final String reason = asked is AniDbVideoMetadataProvider
          ? asked.httpDetailUnavailableReason
          : 'anime XML 未取到';
      warnings.add(
        SourceScrapeIssue(
          workTitle: localTitle,
          message: 'AniDB HTTP 详情不可用（$reason），已保留标题目录摘要且不会把分集标记为完整。',
        ),
      );
      return _HydratedWork(metadata: work, complete: false);
    }
    bool complete = true;
    bool incompleteEpisodeList = false;
    final bool needsCompleteEpisodeList =
        provider.providerKind == VideoMetadataProviderKind.mal ||
        provider.providerKind == VideoMetadataProviderKind.bangumi;
    List<VideoMetadataExtra> extras = work.extras;
    try {
      final List<VideoMetadataExtra> fetched =
          provider is VideoMetadataExtrasProvider
          ? await (provider as VideoMetadataExtrasProvider).fetchExtras(lookup)
          : const <VideoMetadataExtra>[];
      if (fetched.isNotEmpty) extras = fetched;
    } catch (error) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localTitle,
          message: '预告片与花絮抓取失败，作品资料仍已保留：$error',
        ),
      );
    }
    if (work.kind == VideoMetadataMediaKind.movie) {
      return _HydratedWork(
        metadata: work.copyWith(extras: extras),
        complete: true,
      );
    }
    List<VideoMetadataSeason> seasons = work.seasons;
    try {
      final List<VideoMetadataSeason> fetched = await provider.fetchSeasons(
        lookup,
      );
      if (needsCompleteEpisodeList && fetched.isEmpty) {
        incompleteEpisodeList = true;
      }
      if (fetched.isNotEmpty) seasons = fetched;
    } catch (error) {
      complete = false;
      warnings.add(
        SourceScrapeIssue(
          workTitle: localTitle,
          message: '季资料抓取失败，保留作品摘要：$error',
        ),
      );
    }
    final List<VideoMetadataSeason> hydrated = <VideoMetadataSeason>[];
    for (final VideoMetadataSeason season in seasons) {
      List<VideoMetadataEpisode> episodes = season.episodes;
      try {
        final List<VideoMetadataEpisode> fetched = await provider.fetchEpisodes(
          lookup,
          seasonNumber: season.seasonNumber,
        );
        if (needsCompleteEpisodeList && fetched.isEmpty) {
          incompleteEpisodeList = true;
        }
        if (fetched.isNotEmpty) episodes = fetched;
      } catch (error) {
        complete = false;
        warnings.add(
          SourceScrapeIssue(
            workTitle: localTitle,
            message: '第 ${season.seasonNumber} 季分集资料抓取失败：$error',
          ),
        );
      }
      hydrated.add(
        season.copyWith(
          episodes: episodes,
          episodeCount: season.episodeCount ?? episodes.length,
        ),
      );
    }
    if (needsCompleteEpisodeList) {
      final Set<(int, int)> episodeKeys = <(int, int)>{};
      for (final VideoMetadataSeason season in hydrated) {
        final Set<int> seasonEpisodes = <int>{
          for (final VideoMetadataEpisode episode in season.episodes)
            if (episode.episodeNumber > 0 && episode.title.trim().isNotEmpty)
              episode.episodeNumber,
        };
        episodeKeys.addAll(
          seasonEpisodes.map((int episode) => (season.seasonNumber, episode)),
        );
        if (seasonEpisodes.isEmpty ||
            (season.episodeCount != null &&
                seasonEpisodes.length < season.episodeCount!)) {
          incompleteEpisodeList = true;
        }
      }
      if (hydrated.isEmpty ||
          episodeKeys.isEmpty ||
          (work.episodeCount != null &&
              episodeKeys.length < work.episodeCount!)) {
        incompleteEpisodeList = true;
      }
      if (incompleteEpisodeList) {
        complete = false;
        warnings.add(
          SourceScrapeIssue(
            workTitle: localTitle,
            message:
                '${provider.providerKind == VideoMetadataProviderKind.mal ? 'MAL' : 'Bangumi'} 季集资料不完整：实际取得 ${episodeKeys.length} 集'
                '${work.episodeCount == null ? '' : '，作品声明 ${work.episodeCount} 集'}。'
                '保留已有季集记录，并尝试 TMDB 补充；空响应或缺集不作为删除依据。',
          ),
        );
      }
    }
    return _HydratedWork(
      metadata: work.copyWith(seasons: hydrated, extras: extras),
      complete: complete,
    );
  }

  Future<_TmdbSupplementResult> _tmdbSupplement(
    VideoMetadataWork primary,
    List<String> titles,
    int? seasonNumber,
    List<SourceScrapeIssue> warnings,
    String localTitle, {
    bool seasonTentative = false,
    VideoMetadataLookup? lookupHint,
    int? localYear,
  }) async {
    final VideoMetadataProvider? tmdb = _registry.provider(
      VideoMetadataProviderKind.tmdb,
    );
    if (tmdb == null || !tmdb.isAvailable) {
      return const _TmdbSupplementResult();
    }
    final bool incompatibleHint =
        lookupHint != null && lookupHint.mediaKind != primary.kind;
    VideoMetadataLookup? lookup = incompatibleHint ? null : lookupHint;
    for (final VideoMetadataId id in primary.ids) {
      if (id.type.toLowerCase() == 'tmdb') {
        lookup = VideoMetadataLookup(
          provider: VideoMetadataProviderKind.tmdb,
          externalId: id.value,
          mediaKind: primary.kind,
          episodeGroupId: primary.episodeGroupId,
        );
        break;
      }
    }
    if (lookup == null && incompatibleHint) {
      // A persisted/NFO TMDB id belongs to the other TMDB namespace. Do not
      // coerce movie ids into /tv/{id} (or vice versa), and do not silently
      // replace an explicit-but-incompatible binding with a title search.
      return const _TmdbSupplementResult();
    }
    VideoMetadataWork? work;
    try {
      if (lookup != null) {
        work = await tmdb.fetchWork(lookup);
      } else {
        // Shoko `TmdbSearchService`：沿 Prequel 链回溯到根作品，用根作品标题搜
        // （TMDB 一个剧 = 整个系列，cour 标题搜不到）；是续作就不带年份搜
        // （Shoko 的无年份查询变体：多季剧的 first_air_date 早于本季年份，
        // ±1 年的门会把整部剧挡掉）；仍歧义时按「集数最接近的季 + 该季首播
        // ±3 天」打分。
        final List<String> rootTitles = await _prequelRootTitles(primary);
        final List<String> candidates = <String>[
          primary.title,
          ...titles,
          ...rootTitles,
        ];
        final VideoMetadataResolution resolution =
            await VideoMetadataResolver(registry: _registry).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: primary.kind,
                titleCandidates: candidates,
                // 主源没给年份（AniDB HTTP 详情不可用时只有目录摘要）就用本地目录 /
                // NFO 的年份顶上：否则年份门整个放行，同名异片只凭标题就成了精确命中。
                // 本地年份是「这一季」的，TMDB 剧的年份是第一季首播：续作季不拿它当门。
                year: rootTitles.isEmpty
                    ? primary.year ??
                          (primary.kind == VideoMetadataMediaKind.movie ||
                                  (seasonNumber ?? 1) <= 1
                              ? localYear
                              : null)
                    : null,
                seasonNumber: seasonNumber,
                seasonTentative: seasonTentative,
                // Shoko `includeRestricted: anime.IsRestricted`：主源已知成人向才
                // 让 TMDB 搜索放开 include_adult，其它作品维持 TMDB 默认过滤。
                includeAdult: videoScrapeIsAdultContentRating(
                  primary.contentRating,
                ),
              ),
            );
        if (resolution.status == VideoMetadataResolutionStatus.matched) {
          work = resolution.work;
          lookup = resolution.lookup;
        } else if (resolution.transient) {
          // 搜索没发成（网络 / 限流）：不是 TMDB 没有这部。
          return const _TmdbSupplementResult(complete: false);
        } else if (resolution.status ==
            VideoMetadataResolutionStatus.ambiguous) {
          final VideoMetadataWork? scored = await _pickTmdbCandidateBySeason(
            tmdb,
            resolution.candidates,
            primary,
          );
          if (scored != null) {
            work = scored;
            lookup = videoScrapeLookupForCandidate(
              scored,
              VideoMetadataProviderKind.tmdb,
            );
            warnings.add(
              SourceScrapeIssue(
                workTitle: localTitle,
                message:
                    'TMDB 补充源标题歧义（${resolution.candidates.length} 个候选），按集数最接近的季与首播日选了「${scored.title}」。',
              ),
            );
          }
        }
      }
    } catch (error) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localTitle,
          message: 'TMDB 规范身份补充失败，主源资料仍已保留：$error',
        ),
      );
      return const _TmdbSupplementResult(complete: false);
    }
    if (work == null || lookup == null) {
      return const _TmdbSupplementResult();
    }
    try {
      final _HydratedWork hydrated = await _hydrateWork(
        work,
        lookup,
        warnings,
        localTitle,
      );
      return _TmdbSupplementResult(
        metadata: hydrated.metadata,
        complete: hydrated.complete,
      );
    } catch (error) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localTitle,
          message: 'TMDB 季集骨架补充失败，主源资料仍已保留：$error',
        ),
      );
      return _TmdbSupplementResult(metadata: work, complete: false);
    }
  }

  VideoMetadataWork _selectImages(VideoMetadataWork metadata) {
    final List<VideoMetadataImage> primary = <VideoMetadataImage>[
      ...metadata.images,
      for (final VideoMetadataSeason season
          in metadata.seasons) ...<VideoMetadataImage>[
        ...season.images,
        for (final VideoMetadataEpisode episode in season.episodes)
          ...episode.images,
      ],
    ];
    final List<VideoMetadataImage> selected = selectVideoMetadataImages(
      primary: primary,
      // 本趟的有效资料语言（来源级覆盖 > 全局），与 TMDB 请求端的
      // include_image_language 同源——两端必须一致，否则请求回来的图会在选择
      // 阶段被另一套语言序重新排一遍。原语（Shoko `Main` 槽）由 provider 另拉一
      // 次补进候选池，这里同样插进语言序。
      languageOrder: VideoMetadataLanguages(_localeOf(metadata)).imageLanguages,
      mainLanguage: VideoMetadataLanguages.primarySubtagOf(
        metadata.originalLanguage,
      ),
      maxPerKind: config.maxImagesPerKind,
    );
    final List<VideoMetadataSeason> seasons = <VideoMetadataSeason>[
      for (final VideoMetadataSeason season in metadata.seasons)
        season.copyWith(
          images: selected
              .where(
                (VideoMetadataImage image) =>
                    image.seasonNumber == season.seasonNumber &&
                    image.episodeNumber == null,
              )
              .toList(),
          episodes: <VideoMetadataEpisode>[
            for (final VideoMetadataEpisode episode in season.episodes)
              episode.copyWith(
                images: selected
                    .where(
                      (VideoMetadataImage image) =>
                          image.seasonNumber == episode.seasonNumber &&
                          image.episodeNumber == episode.episodeNumber,
                    )
                    .toList(),
              ),
          ],
        ),
    ];
    return metadata.copyWith(
      images: selected
          .where(
            (VideoMetadataImage image) =>
                image.seasonNumber == null && image.episodeNumber == null,
          )
          .toList(),
      seasons: seasons,
    );
  }

  /// 演职员头像落地（Shoko `AutoDownloadStaffImages` / `MaxAutoStaffImages`）：
  /// 开关开着时把作品级演职员的 TMDB 头像下到 `<video_covers>/people/`，回写
  /// `video_metadata_people.profile_path`；已落地的跳过，每部作品最多
  /// [kVideoMetadataMaxStaffImages] 张，失败只记说明不影响刮削结论。
  Future<void> _downloadStaffImages(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata,
    List<SourceScrapeIssue> warnings,
    VideoSourceScrapeCancellationToken cancellationToken,
  ) async {
    if (!config.downloadStaffImages || metadata.credits.isEmpty) return;
    Directory? directory;
    int downloaded = 0;
    final Set<String> seen = <String>{};
    final Map<String, VideoMetadataPersonRow> people = await database
        .getVideoMetadataPeopleByKeys(<String>{
          for (final VideoMetadataCredit credit in metadata.credits)
            VideoMetadataDatabaseStore.personKeyFor(credit.person),
        });
    for (final VideoMetadataCredit credit in metadata.credits) {
      if (downloaded >= kVideoMetadataMaxStaffImages) break;
      final String? url = credit.person.profileUrl?.trim();
      if (url == null || url.isEmpty) continue;
      final String personKey = VideoMetadataDatabaseStore.personKeyFor(
        credit.person,
      );
      if (!seen.add(personKey)) continue;
      final VideoMetadataPersonRow? row = people[personKey];
      if (row == null) continue;
      if (row.profilePath case final StoredPath existing
          when File(rootRegistry.localPathOrEmpty(existing)).existsSync()) {
        downloaded++;
        continue;
      }
      cancellationToken.throwIfCancelled();
      final VideoMetadataDownloadedAsset asset;
      try {
        asset = await assetDownloader.download(url);
      } on VideoSourceScrapeCancelled {
        rethrow;
      } catch (error) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            path: url,
            message: '人物照片下载失败（${credit.person.name}）：$error',
          ),
        );
        continue;
      }
      directory ??= Directory(
        p.join((await enginePaths.videoCoversDirectory()).path, 'people'),
      );
      await directory.create(recursive: true);
      final String safeName = personKey.replaceAll(
        RegExp(r'[^A-Za-z0-9]+'),
        '_',
      );
      // 与所有封面类落盘同一收口（写盘 + 解码缓存驱逐在 writer 里，守卫
      // media_cover_write_guard 不放行裸写）。
      final String destPath = p.join(
        directory.path,
        '$safeName.${asset.extension}',
      );
      try {
        await writeCoverBytesAtomically(bytes: asset.bytes, destPath: destPath);
      } on CoverImageInvalidException catch (error) {
        warnings.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            path: url,
            message: '人物照片不是完整图片，未落地（${credit.person.name}）：$error',
          ),
        );
        continue;
      }
      await database.updateVideoMetadataPersonProfilePath(
        personKey,
        rootRegistry.toStored(destPath),
      );
      downloaded++;
    }
  }

  Future<_SidecarOutcome> _writeSidecars({
    required SourceLibraryRow source,
    required int runId,
    required VideoSourceScrapeWork localWork,
    required VideoMetadataWork metadata,
    required PersistedVideoMetadata persisted,
    required List<String> knownSourcePaths,
    required _EffectiveSourceSettings settings,
    required VideoSourceScrapeCancellationToken cancellationToken,
    required AssignedDirectorySeasons directorySeasons,
    Map<String, (int, int)> episodeOverrides = const <String, (int, int)>{},
    bool replaceOwnArtifacts = false,
  }) async {
    if (!settings.writeNfo && !settings.writeImages) {
      return const _SidecarOutcome();
    }
    final List<SourceScrapeIssue> warnings = <SourceScrapeIssue>[];
    final List<SourceScrapeIssue> errors = <SourceScrapeIssue>[];
    final List<String> memberPaths = <String>[
      for (final VideoBookRow member in localWork.members)
        rootRegistry.localPathOrEmpty(member.videoPath),
    ];
    final String sidecarRoot = videoScrapeRootFor(source, memberPaths);
    // 无来源范围补齐成员所在作品目录的磁盘实况，否则专属目录判定缺前提。
    final List<String> knownWorkPaths = await videoScrapeKnownPathsForWork(
      source,
      knownSourcePaths,
      memberPaths,
    );
    final VideoSidecarLayout layout;
    if (metadata.kind == VideoMetadataMediaKind.movie) {
      layout = VideoSidecarTargetResolver.resolveMovie(
        sourceRoot: sidecarRoot,
        videoPath: rootRegistry.localPathOrEmpty(
          localWork.members.single.videoPath,
        ),
        knownSourceVideoPaths: knownWorkPaths,
      );
    } else {
      final List<VideoEpisodePath> members = <VideoEpisodePath>[];
      for (final VideoBookRow member in localWork.members) {
        final (int, int)? key = localEpisodeKeyFor(
          member,
          episodeOverrides,
          directorySeasons,
        )?.key;
        if (key == null) {
          warnings.add(
            SourceScrapeIssue(
              workTitle: localWork.title,
              path: rootRegistry.tryResolveNullable(member.videoPath),
              message: '无法从文件名确定集号，跳过该分集 sidecar',
            ),
          );
          continue;
        }
        members.add(
          VideoEpisodePath(
            path: rootRegistry.localPathOrEmpty(member.videoPath),
            seasonNumber: key.$1,
            episodeNumber: key.$2,
          ),
        );
      }
      layout = VideoSidecarTargetResolver.resolveTv(
        sourceRoot: sidecarRoot,
        members: members,
        knownSourceVideoPaths: knownWorkPaths,
      );
    }
    warnings.addAll(<SourceScrapeIssue>[
      for (final String warning in layout.warnings)
        SourceScrapeIssue(workTitle: localWork.title, message: warning),
    ]);

    final DatabaseSidecarArtifactStore artifacts = DatabaseSidecarArtifactStore(
      database: database,
      sourceId: persistedScrapeSourceId(source),
      runId: runId,
    );
    final VideoSidecarWriter writer = VideoSidecarWriter(
      sourceRoot: sidecarRoot,
      artifactStore: artifacts,
    );
    final Map<String, _PlannedArtifact> planned = <String, _PlannedArtifact>{};

    void plan({
      required String path,
      required Uint8List bytes,
      required SidecarWritePolicy policy,
      required String kind,
      int? seasonId,
      int? episodeId,
      String? remoteUrl,
    }) {
      // 用户手动指定身份重刮（BUG-2737）：默认「只补缺失」会原样留着旧身份写下的
      // poster / NFO——库页封面与目录里的资料都还是刮错的那部。这里只把
      // missingOnly 升成 overwrite，且**不带**危险覆盖授权：第三方文件与用户改过的
      // Fushi 生成物仍由 writer 的所有权账本保护（protectedExisting /
      // protectedModified），换掉的只有 Fushi 自己写下、未被改动过的旧产物；
      // skip 仍是 skip。
      final bool replaceOwn =
          replaceOwnArtifacts && policy == SidecarWritePolicy.missingOnly;
      final SidecarWritePolicy effectivePolicy = replaceOwn
          ? SidecarWritePolicy.overwrite
          : policy;
      final _PlannedArtifact value = _PlannedArtifact(
        request: SidecarWriteRequest(
          targetPath: path,
          bytes: bytes,
          policy: effectivePolicy,
          allowProtectedOverwrite:
              !replaceOwn && settings.allowExternalOverwrite,
        ),
        context: VideoSidecarArtifactContext(
          artifactKind: kind,
          writePolicy: effectivePolicy.name,
          workId: seasonId == null && episodeId == null
              ? persisted.workId
              : null,
          seasonId: episodeId == null ? seasonId : null,
          episodeId: episodeId,
          fileSize: bytes.length,
          remoteUrl: remoteUrl,
        ),
      );
      planned[_pathKey(path)] = value;
      artifacts.register(path, value.context);
    }

    if (settings.writeNfo) {
      final SidecarWritePolicy policy = settings.nfoPolicy;
      if (layout.work case final VideoSidecarTarget target) {
        plan(
          path: target.nfoPath,
          bytes: VideoNfoBuilder.buildWork(metadata),
          policy: policy,
          kind: 'nfo',
        );
      }
      for (final VideoSidecarTarget target in layout.seasons) {
        final VideoMetadataSeason? season = metadata.seasons
            .where(
              (VideoMetadataSeason value) =>
                  value.seasonNumber == target.seasonNumber,
            )
            .firstOrNull;
        if (season == null) continue;
        plan(
          path: target.nfoPath,
          bytes: VideoNfoBuilder.buildSeason(
            season,
            primaryProvider: metadata.provider,
          ),
          policy: policy,
          kind: 'nfo',
          seasonId: persisted.seasonIds[season.seasonNumber],
        );
      }
      for (final VideoSidecarTarget target in layout.episodes) {
        final VideoMetadataEpisode episode =
            _episode(metadata, target.seasonNumber!, target.episodeNumber!) ??
            VideoMetadataEpisode(
              seasonNumber: target.seasonNumber!,
              episodeNumber: target.episodeNumber!,
              title: '',
            );
        plan(
          path: target.nfoPath,
          bytes: VideoNfoBuilder.buildEpisode(
            episode,
            primaryProvider: metadata.provider,
          ),
          policy: policy,
          kind: 'nfo',
          episodeId: persisted
              .episodeIds[(episode.seasonNumber, episode.episodeNumber)],
        );
      }
    }

    final Map<String, VideoMetadataDownloadedAsset> downloads =
        <String, VideoMetadataDownloadedAsset>{};
    final Map<String, SidecarWriteResult> imageDirectoryFailures =
        <String, SidecarWriteResult>{};
    if (settings.writeImages &&
        settings.imagePolicy != SidecarWritePolicy.skip) {
      // 规范库可以保留多张 backdrop 供应用内轮播，但 MoviePilot/Kodi 的
      // sidecar 命名对同一层级和图种只有一个稳定槽位。只把排序后的首选图
      // 写到媒体目录，避免后续候选覆盖首选图或因扩展名不同留下冲突副本。
      final Set<String> plannedImageSlots = <String>{};
      for (final VideoMetadataImage image in _allImages(metadata)) {
        cancellationToken.throwIfCancelled();
        final List<VideoSidecarTarget> targets = _targetsForImage(
          layout,
          image,
        );
        if (targets.isEmpty) continue;
        final String imageSlot =
            '${image.seasonNumber ?? 'work'}:'
            '${image.episodeNumber ?? 'work'}:${image.kind.name}';
        if (!plannedImageSlots.add(imageSlot)) continue;
        if (!downloads.containsKey(image.url)) {
          // 扩展名未知，但季图片的两个目录、分集无目标的图种都已确定。
          // 下载期间目录可能离线，每次新下载前重查，只记住失败（BUG-6951）。
          final Set<String> directories = <String>{
            for (final VideoSidecarTarget target in targets)
              for (final String path in target.imagePaths(image.kind))
                p.dirname(path),
          };
          for (final String directory in directories) {
            if (imageDirectoryFailures.containsKey(directory)) continue;
            final SidecarWriteResult? failure = await writer.preflightDirectory(
              directory,
            );
            if (failure != null) imageDirectoryFailures[directory] = failure;
          }
          if (directories.every(imageDirectoryFailures.containsKey)) continue;
          cancellationToken.throwIfCancelled();
        }
        VideoMetadataDownloadedAsset asset;
        try {
          asset = downloads[image.url] ??= await assetDownloader.download(
            image.url,
          );
        } catch (error) {
          errors.add(
            SourceScrapeIssue(
              workTitle: localWork.title,
              message: '图片下载失败：$error',
              path: image.url,
            ),
          );
          continue;
        }
        for (final VideoSidecarTarget target in targets) {
          final int? seasonId = image.seasonNumber == null
              ? null
              : persisted.seasonIds[image.seasonNumber!];
          final int? episodeId = image.episodeNumber == null
              ? null
              : persisted.episodeIds[(
                  image.seasonNumber ?? 1,
                  image.episodeNumber!,
                )];
          for (final String path in target.imagePaths(
            image.kind,
            extension: asset.extension,
          )) {
            if (imageDirectoryFailures.containsKey(p.dirname(path))) continue;
            plan(
              path: path,
              bytes: asset.bytes,
              policy: settings.imagePolicy,
              kind: image.kind.name,
              seasonId: seasonId,
              episodeId: episodeId,
              remoteUrl: image.url,
            );
          }
        }
      }
    }

    cancellationToken.throwIfCancelled();
    final SidecarWriteSummary summary = await writer.writeAll(
      planned.values.map((_PlannedArtifact value) => value.request),
    );
    // 较早规划的文件在最终校验也失败时，优先报告具体文件，去掉同因的目录错误。
    if (imageDirectoryFailures.isNotEmpty) {
      for (final SidecarWriteResult result in summary.results) {
        if (!result.isFailure) continue;
        final String directory = p.dirname(result.targetPath);
        final SidecarWriteResult? failure = imageDirectoryFailures[directory];
        if (failure != null &&
            failure.status == result.status &&
            failure.error.toString() == result.error.toString()) {
          imageDirectoryFailures.remove(directory);
        }
      }
    }
    int nfoWritten = 0;
    int imagesWritten = 0;
    int protected = 0;
    final Map<String, String> localPathByUrl = <String, String>{};
    for (final SidecarWriteResult result
        in imageDirectoryFailures.values.followedBy(summary.results)) {
      final _PlannedArtifact? artifact = planned[_pathKey(result.targetPath)];
      final VideoSidecarArtifactContext? context = artifact?.context;
      if (result.didWrite) {
        if (context?.artifactKind == 'nfo') {
          nfoWritten++;
        } else {
          imagesWritten++;
        }
      }
      if (result.status == SidecarWriteStatus.protectedExisting ||
          result.status == SidecarWriteStatus.protectedModified ||
          result.status == SidecarWriteStatus.skippedExisting) {
        protected++;
      }
      if ((result.didWrite || result.status == SidecarWriteStatus.unchanged) &&
          context?.remoteUrl != null) {
        localPathByUrl.putIfAbsent(
          context!.remoteUrl!,
          () => result.targetPath,
        );
      }
      if (result.isFailure || result.artifactStoreError != null) {
        // 所有权登记失败时把真实异常带出去：只有「文件已写入，但所有权记录失败」
        // 一句话，用户和我们都无从判断是 context 没登记、UNIQUE 撞了还是 DB 忙
        // （2026-09-08 用户 Takagi-san Cover Song Collection 三条报错就卡在这里）。
        final Object? detail = result.artifactStoreError ?? result.error;
        final String base =
            result.message ?? result.error?.toString() ?? 'sidecar 写入失败';
        errors.add(
          SourceScrapeIssue(
            workTitle: localWork.title,
            path: result.targetPath,
            message: detail == null || base.contains(detail.toString())
                ? base
                : '$base：$detail',
          ),
        );
      }
    }
    if (localPathByUrl.isNotEmpty) {
      await _store.updateCanonicalImagePaths(
        persisted: persisted,
        metadata: metadata,
        localPathByRemoteUrl: localPathByUrl,
      );
      await _writeLegacyImages(
        localWork,
        metadata,
        localPathByUrl,
        episodeOverrides,
        directorySeasons,
      );
    }
    return _SidecarOutcome(
      nfoWritten: nfoWritten,
      imagesWritten: imagesWritten,
      protectedArtifacts: protected,
      unchangedArtifacts: summary.unchangedCount,
      warnings: warnings,
      errors: errors,
    );
  }

  Future<void> _writeLegacyImages(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata,
    Map<String, String> localPathByUrl,
    Map<String, (int, int)> episodeOverrides,
    AssignedDirectorySeasons directorySeasons,
  ) async {
    final VideoMetadataImage? cover = metadata.images
        .where(
          (VideoMetadataImage image) =>
              image.kind == VideoMetadataImageKind.cover &&
              localPathByUrl.containsKey(image.url),
        )
        .firstOrNull;
    if (cover != null) {
      final String coverPath = localPathByUrl[cover.url]!;
      final DatabaseSidecarGeneratedArtifactChecker generated =
          DatabaseSidecarGeneratedArtifactChecker(database);
      await VideoCoverMutationGate.runExclusive(() async {
        if (localWork.collection case final MediaCollectionRow collection) {
          await applyScrapedCollectionCover(
            database,
            collection.id,
            coverPath,
            generated: generated,
          );
        } else {
          final VideoBookRow planned = localWork.members.single;
          final VideoBookRow? current = await database.getVideoBookByBookUid(
            planned.bookUid,
          );
          if (current != null &&
              (current.coverPath == null ||
                  await generated.isUnmodifiedGeneratedArtifact(
                    rootRegistry.localPathOrEmpty(current.coverPath!),
                  ))) {
            await database.updateVideoBookCover(
              planned.bookUid,
              rootRegistry.toStored(coverPath),
            );
          }
        }
      });
    }

    final List<MediaImagesCompanion> workImages = _legacyImageRows(
      metadata.images,
      localPathByUrl,
      collectionId: localWork.collection?.id,
      bookUid: localWork.collection == null
          ? localWork.members.single.bookUid
          : null,
    );
    if (workImages.isNotEmpty) {
      if (localWork.collection case final MediaCollectionRow collection) {
        await database.replaceMediaImagesForCollection(
          collection.id,
          workImages,
        );
      } else {
        await database.replaceMediaImagesForBook(
          localWork.members.single.bookUid,
          workImages,
        );
      }
    }
    for (final VideoBookRow book in localWork.members) {
      final (int, int)? key = localEpisodeKeyFor(
        book,
        episodeOverrides,
        directorySeasons,
      )?.key;
      if (key == null) continue;
      final VideoMetadataEpisode? episode = _episode(metadata, key.$1, key.$2);
      if (episode == null) continue;
      final List<MediaImagesCompanion> rows = _legacyImageRows(
        episode.images,
        localPathByUrl,
        bookUid: book.bookUid,
      );
      if (rows.isNotEmpty) {
        await database.replaceMediaImagesForBook(book.bookUid, rows);
      }
    }
  }

  static List<MediaImagesCompanion> _legacyImageRows(
    Iterable<VideoMetadataImage> images,
    Map<String, String> localPathByUrl, {
    int? collectionId,
    String? bookUid,
  }) {
    final Map<String, int> positions = <String, int>{};
    final List<MediaImagesCompanion> result = <MediaImagesCompanion>[];
    for (final VideoMetadataImage image in images) {
      final String? path = localPathByUrl[image.url];
      if (path == null || image.kind == VideoMetadataImageKind.cover) continue;
      final MediaImageKind? kind = switch (image.kind) {
        VideoMetadataImageKind.backdrop => MediaImageKind.backdrop,
        VideoMetadataImageKind.logo => MediaImageKind.logo,
        VideoMetadataImageKind.thumb ||
        VideoMetadataImageKind.landscape => MediaImageKind.titleCard,
        _ => null,
      };
      if (kind == null) continue;
      final int position = positions.update(
        kind.dbValue,
        (int value) => value + 1,
        ifAbsent: () => 0,
      );
      if (kind != MediaImageKind.backdrop && position > 0) continue;
      result.add(
        MediaImagesCompanion.insert(
          collectionId: Value<int?>(collectionId),
          bookUid: Value<String?>(bookUid),
          kind: kind.dbValue,
          position: Value<int>(position),
          path: rootRegistry.toStored(path),
          sourceUrl: Value<String?>(image.url),
        ),
      );
    }
    return result;
  }

  static List<VideoSidecarTarget> _targetsForImage(
    VideoSidecarLayout layout,
    VideoMetadataImage image,
  ) {
    if (image.episodeNumber != null) {
      return layout.episodes
          .where(
            (VideoSidecarTarget target) =>
                target.seasonNumber == (image.seasonNumber ?? 1) &&
                target.episodeNumber == image.episodeNumber,
          )
          .toList();
    }
    if (image.seasonNumber != null) {
      return layout.seasons
          .where(
            (VideoSidecarTarget target) =>
                target.seasonNumber == image.seasonNumber,
          )
          .toList();
    }
    return layout.work == null
        ? const <VideoSidecarTarget>[]
        : <VideoSidecarTarget>[layout.work!];
  }

  static Iterable<VideoMetadataImage> _allImages(VideoMetadataWork work) sync* {
    yield* work.images;
    for (final VideoMetadataSeason season in work.seasons) {
      yield* season.images;
      for (final VideoMetadataEpisode episode in season.episodes) {
        yield* episode.images;
      }
    }
  }

  static VideoMetadataEpisode? _episode(
    VideoMetadataWork work,
    int seasonNumber,
    int episodeNumber,
  ) {
    for (final VideoMetadataSeason season in work.seasons) {
      if (season.seasonNumber != seasonNumber) continue;
      for (final VideoMetadataEpisode episode in season.episodes) {
        if (episode.episodeNumber == episodeNumber) return episode;
      }
    }
    return null;
  }

  /// 蓝光盘标题 [videoPath] 的作品形态：读这条播放列表，串着几集就是剧集，否则
  /// 电影。不是蓝光标题、或播放列表读不出来 → null（调用方沿用按文件名的判断）。
  static Future<VideoMetadataMediaKind?> _blurayTitleKind(
    String videoPath,
  ) async {
    if (!isBlurayPlaylistPath(videoPath)) return null;
    // 按集展开出来的分集成员本身就是「剧集盘的一集」。
    if (isBlurayEpisodePath(videoPath)) return VideoMetadataMediaKind.tv;
    try {
      final File file = File(videoPath);
      if (await file.length() > kBlurayMaxPlaylistBytes) return null;
      final BlurayPlaylist? playlist = parseBlurayPlaylist(
        await file.readAsBytes(),
        id: p.basenameWithoutExtension(videoPath),
      );
      if (playlist == null) return null;
      return blurayPlaylistLooksEpisodic(playlist)
          ? VideoMetadataMediaKind.tv
          : VideoMetadataMediaKind.movie;
    } on FileSystemException {
      return null;
    }
  }

  /// 当前可用的 AI 能力键；本趟已失败过时也视为不可用（见 [_aiIdentityFailedRunId]）。
  /// 返回 null 时调用方完全不问 AI，并按 [_skippedAfterAiFailure] 判断是否要记账。
  String? _usableAiCapability() {
    final String? capability = aiIdentityAdvisor?.capabilityKey;
    if (capability == null) return null;
    if (_skippedAfterAiFailure) return null;
    return capability;
  }

  /// 本趟 AI 已经失败过、而顾问本身是配好的：余下作品跳过 AI 的情形。
  bool get _skippedAfterAiFailure {
    final int? runId = _activeRunId;
    return runId != null && _aiIdentityFailedRunId == runId;
  }

  /// AI 请求失败：记一条 `ai:failed` 运行警告。只有临时失败（断网 / 超时 / 限流 /
  /// 5xx）才把作品标成 [SourceScrapeIssue.providerUnavailable]——补刮据此撤掉
  /// 「已尝试」记账、下轮再试；鉴权失败、模型名错、坏回复这类重试也一样的失败
  /// 照常记账，否则每轮补刮都会对整库重问一遍。同一趟余下的作品跳过 AI，
  /// 沿用首次失败的分类。
  void _recordAiFailure(
    VideoSourceScrapeWork localWork,
    List<SourceScrapeIssue> warnings, {
    Object? error,
  }) {
    final int? runId = _activeRunId;
    if (error != null) {
      _aiIdentityFailureTransient = error is AiChatFailure && error.isTransient;
      if (runId != null) _aiIdentityFailedRunId = runId;
    }
    final bool transient = _aiIdentityFailureTransient;
    warnings.add(
      SourceScrapeIssue(
        workTitle: localWork.title,
        message: encodeVideoScrapeAiFailedNote(
          error == null ? 'skipped_after_failure' : _aiFailureText(error),
        ),
        providerUnavailable: transient,
        workKey: localWork.stableKey,
      ),
    );
  }

  /// 失败描述：`AiChatFailure` 只给已脱敏的短码；其它异常只留类型名——它们的
  /// 文案可能带 URL（Gemini 的 key 在 query 里）或响应体，不进运行记录。
  static String _aiFailureText(Object error) =>
      error is AiChatFailure ? error.message : error.runtimeType.toString();

  /// 资料源查无时，让 AI 给出可能的正式标题，按这些标题再搜一轮。
  ///
  /// 重搜到的结果（唯一命中或多候选）**一律**转成待判定候选交回调用方，走同一条
  /// AI 判定 → 门槛 → 人工确认路径：搜索词是 AI 给的，不能让「AI 给的词恰好精确
  /// 命中」绕过判定门槛。没配 AI / AI 没给词 / 重搜仍查无 → null（保留原结论）。
  Future<VideoMetadataResolution?> _resolveWithAiSearchTitles({
    required VideoMetadataResolver resolver,
    required VideoMetadataResolution notFound,
    required VideoSourceScrapeWork localWork,
    required List<String> localTitles,
    required VideoMetadataProviderKind selectedProvider,
    required VideoMetadataMediaKind kind,
    required int? seasonNumber,
    required bool seasonTentative,
    required int? episodeCount,
    required int? year,
    required List<SourceScrapeIssue> warnings,
  }) async {
    final AiVideoIdentityAdvisor? advisor = aiIdentityAdvisor;
    if (advisor == null || advisor.capabilityKey == null) return null;
    if (_usableAiCapability() == null) {
      _recordAiFailure(localWork, warnings);
      return null;
    }
    final List<String> titles;
    try {
      titles = await _askAi(
        localWork,
        null,
        () => advisor.suggestSearchTitles(
          _aiQuery(
            localWork: localWork,
            localTitles: localTitles,
            seasonNumber: seasonNumber,
            episodeCount: episodeCount,
            year: year,
            options: const <VideoSourceScrapeConfirmationCandidate>[],
          ),
        ),
      );
    } catch (error) {
      _throwIfAiCancelled(error);
      // 交给外部 AI 判断的已经随 `aiPending` 交出去，不是一次失败。
      if (!_handedToAgent(error)) {
        _recordAiFailure(localWork, warnings, error: error);
      }
      return null;
    }
    final Set<String> known = <String>{
      for (final String title in localTitles) title.trim().toLowerCase(),
    };
    // AI 只出搜索词：能被读成显式 id（`anidb-123`、站点 URL）的一律丢掉，
    // 否则 resolver 会把它当作权威身份直取，越过「AI 只在候选里选」的边界。
    final List<String> fresh = <String>[
      for (final String title in titles)
        if (!known.contains(title.trim().toLowerCase()) &&
            parseExplicitVideoMetadataIds(<String>[
              title,
            ], fallbackMediaKind: kind).isEmpty)
          title,
    ];
    if (fresh.isEmpty) return null;
    warnings.add(
      SourceScrapeIssue(
        workTitle: localWork.title,
        message: encodeVideoScrapeAiSearchedNote(fresh),
      ),
    );
    final VideoMetadataResolution retried = await resolver.resolve(
      VideoMetadataResolveRequest(
        selectedProvider: selectedProvider,
        fallbackProvider: videoMetadataFallbackProvider(selectedProvider),
        mediaKind: kind,
        titleCandidates: fresh,
        year: year,
        seasonNumber: seasonNumber,
        seasonTentative: seasonTentative,
        episodeCount: episodeCount,
      ),
    );
    final List<VideoMetadataWork> found = <VideoMetadataWork>[
      if (retried.work case final VideoMetadataWork work) work,
      for (final VideoMetadataWork candidate in retried.candidates)
        if (!identical(candidate, retried.work)) candidate,
    ];
    if (found.isEmpty) return null;
    return VideoMetadataResolution(
      status: VideoMetadataResolutionStatus.ambiguous,
      providerKind: retried.providerKind,
      candidates: found,
      reason: notFound.reason,
    );
  }

  static bool _handedToAgent(Object error) =>
      error is AiChatFailure && error.handedToAgent;

  /// 问一次 AI。交给外部 AI 时随 `aiPending` 给出是哪部作品、答案写回哪里；它说「不用认」
  /// 的落成与 AI 没认出来相同的结论。
  /// 刮削被取消时在途的 AI 请求以「已取消」收场：按取消停下，不记成这部作品 AI 失败。
  static void _throwIfAiCancelled(Object error) {
    if (error is AiChatFailure && error.message == kAiCancelledCode) {
      throw const VideoSourceScrapeCancelled();
    }
  }

  Future<T> _askAi<T>(
    VideoSourceScrapeWork localWork,
    AiVideoIdentityQuery? query,
    Future<T> Function() ask,
  ) {
    final int? runId = _activeRunId;
    return withAiSettle(
      (Set<String> _, AiSettlement how) async {
        final String? cacheKey = query == null
            ? null
            : _externalCacheKey(query);
        switch (how) {
          case AiSettlement.written:
            break;
          case AiSettlement.kept:
            if (cacheKey != null) {
              _aiIdentityCache[cacheKey] = const AiVideoIdentityDecision(
                key: null,
                confidence: 0,
              );
            }
            await _externalOutcome(
              runId,
              localWork.stableKey,
              VideoScrapeAiOutcome.declined,
            );
          case AiSettlement.reopened:
            _aiIdentityCache.remove(cacheKey);
            await _externalOutcome(
              runId,
              localWork.stableKey,
              VideoScrapeAiOutcome.unavailable,
            );
        }
        return true;
      },
      () => aiVideoIdentityAskTarget(
        workId: localWork.stableKey,
        title: localWork.title,
      ).run(ask),
    );
  }

  /// 外部 AI 的结论不挂在哪家提供商名下：换成用 API 之后同一问也不再付费。
  static String _externalCacheKey(AiVideoIdentityQuery query) =>
      'external-ai${String.fromCharCode(3)}${query.cacheKey}';

  /// 记下外部 AI 对 [runId] 那一趟里一部作品的结论。先记进内存再改库：收尾那次写入不论排在
  /// 前还是后，总有一边看得到另一边。
  Future<void> _externalOutcome(
    int? runId,
    String workKey,
    VideoScrapeAiOutcome outcome,
  ) async {
    if (runId == null) return;
    (_externalOutcomes[runId] ??= <String, VideoScrapeAiOutcome>{})[workKey] =
        outcome;
    await _applyExternalOutcomes(runId);
  }

  Future<void> _applyExternalOutcomes(int runId) async {
    if (!_externalOutcomes.containsKey(runId)) return;
    await database.transaction(() async {
      final SourceScrapeReport? report = decodeSourceScrapeReport(
        (await database.getVideoSourceScrapeRun(runId))?.summaryJson,
      );
      // 还没收尾：由收尾那次并进去。
      if (report == null) return;
      SourceScrapeReport marked = report;
      _externalOutcomes
          .remove(runId)
          ?.forEach(
            (String key, VideoScrapeAiOutcome outcome) =>
                marked = marked.withAiOutcome(key, outcome),
          );
      await database.updateVideoSourceScrapeRun(
        runId,
        VideoSourceScrapeRunsCompanion(
          summaryJson: Value<String?>(encodeSourceScrapeReport(marked)),
        ),
      );
    });
  }

  AiVideoIdentityQuery _aiQuery({
    required VideoSourceScrapeWork localWork,
    required List<String> localTitles,
    required int? seasonNumber,
    required int? episodeCount,
    required int? year,
    required List<VideoSourceScrapeConfirmationCandidate> options,
  }) => AiVideoIdentityQuery(
    localTitles: localTitles,
    season: seasonNumber,
    episodeCount: episodeCount,
    year: year,
    sampleFileNames: <String>[
      for (final VideoBookRow member in localWork.members)
        p.basename(storedPathNamingText(member.videoPath)),
    ],
    candidates: <AiVideoIdentityCandidate>[
      for (final VideoSourceScrapeConfirmationCandidate option in options)
        AiVideoIdentityCandidate(
          key: videoScrapeAiCandidateKey(option),
          titles: videoScrapeAiCandidateTitles(option.work),
          mediaKind: videoScrapeAiCandidateKind(option.work),
          year: option.work.year,
          episodeCount: option.work.episodeCount,
          synopsis: option.work.plot,
        ),
    ],
    locale: _locale,
  );

  /// 歧义候选交给 AI 选唯一命中。
  ///
  /// 采用条件：顾问配好（能力键非 null）、给出了候选集合内的 key、且置信度达到
  /// [kAiVideoIdentityAutoAcceptConfidence]。每次参与都往 [warnings] 记一条
  /// `ai:*` 标记（见 `video_scrape_ai_identity.dart`），随运行记录落库：采用 =
  /// `ai:matched`，不采用 = `ai:declined`（带置信度与理由），失败 = `ai:failed`。
  /// 不采用但 AI 有倾向时把它作为 [_AiPick.suggestion] 交给人工确认框；
  /// [_AiPick.outcome] 说明 AI 为什么没收敛，随挂起原因落库（见
  /// `video_scrape_pending_note.dart`）。
  Future<_AiPick> _selectCandidateWithAi({
    required VideoSourceScrapeWork localWork,
    required List<String> localTitles,
    required int? seasonNumber,
    required int? episodeCount,
    required int? year,
    required List<VideoSourceScrapeConfirmationCandidate> options,
    required List<SourceScrapeIssue> warnings,
  }) async {
    final AiVideoIdentityAdvisor? advisor = aiIdentityAdvisor;
    if (advisor == null) return _AiPick.unavailable;
    if (advisor.capabilityKey == null) return _AiPick.unassigned;
    final String? capability = _usableAiCapability();
    if (capability == null) {
      _recordAiFailure(localWork, warnings);
      return _AiPick.failed;
    }
    final AiVideoIdentityQuery query = _aiQuery(
      localWork: localWork,
      localTitles: localTitles,
      seasonNumber: seasonNumber,
      episodeCount: episodeCount,
      year: year,
      options: options,
    );
    final String cacheKey =
        '$capability${String.fromCharCode(3)}${query.cacheKey}';
    final AiVideoIdentityDecision decision;
    final AiVideoIdentityDecision? cached = _forceFreshAiIdentity
        ? null
        : _aiIdentityCache[cacheKey] ??
              _aiIdentityCache[_externalCacheKey(query)];
    if (cached != null) {
      decision = cached;
    } else {
      try {
        decision = await _askAi(localWork, query, () => advisor.decide(query));
      } catch (error) {
        _throwIfAiCancelled(error);
        if (_handedToAgent(error)) return _AiPick.unavailable;
        _recordAiFailure(localWork, warnings, error: error);
        return _AiPick.failed;
      }
      _aiIdentityCache[cacheKey] = decision;
    }
    final int index = decision.key == null
        ? -1
        : options.indexWhere(
            (VideoSourceScrapeConfirmationCandidate option) =>
                videoScrapeAiCandidateKey(option) == decision.key,
          );
    if (index >= 0 && decision.isAutoAcceptable) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          message: encodeVideoScrapeAiIdentityNote(decision),
        ),
      );
      return _AiPick(
        adopted: options[index],
        outcome: VideoScrapeAiOutcome.accepted,
      );
    }
    warnings.add(
      SourceScrapeIssue(
        workTitle: localWork.title,
        message: encodeVideoScrapeAiDeclinedNote(decision),
      ),
    );
    return _AiPick(
      outcome: VideoScrapeAiOutcome.declined,
      suggestion: index < 0
          ? null
          : VideoSourceScrapeAiSuggestion(
              candidateIndex: index,
              confidencePercent: decision.confidencePercent,
              reason: decision.reason,
            ),
    );
  }

  /// 作品没刮出身份时写进运行记录的那条 message：原因码 + AI 结果 + 候选数 +
  /// 作品键，原文案整段保留在 `reason=` 里。
  static String _pendingNote(
    VideoSourceScrapeWork localWork,
    _ResolvedWork resolved,
    String message,
  ) => videoScrapeIssueNote(
    <VideoSourceScrapeWork>[localWork],
    resolved.pendingCause ??
        videoScrapeCauseOfStatus(
          status: resolved.status,
          transient: resolved.transient,
        ),
    message,
    aiOutcome: resolved.aiOutcome,
    candidateCount: resolved.candidateCount,
  );

  static List<String> _titleCandidates(
    VideoSourceScrapeWork work,
    VideoNameInfo parsed,
  ) => videoScrapeTitleCandidates(
    workTitle: work.title,
    parsedSeries: parsed.series,
    numberedSeries: parsed.numberedSeries,
    videoPath: rootRegistry.localPathOrEmpty(work.members.first.videoPath),
  );

  Future<void> _publish(
    int runId,
    VideoSourceScrapeProgressCallback callback,
    VideoSourceScrapeProgress progress, {
    int? totalWorks,
    int? processedWorks,
    int? succeededWorks,
    int? failedWorks,
    int? pendingConfirmations,
    String? currentWorkTitle,
  }) async {
    callback(progress);
    await database.updateVideoSourceScrapeRun(
      runId,
      VideoSourceScrapeRunsCompanion(
        phase: Value<String?>(progress.phase.name),
        totalWorks: totalWorks == null
            ? const Value<int>.absent()
            : Value(totalWorks),
        processedWorks: processedWorks == null
            ? const Value<int>.absent()
            : Value(processedWorks),
        succeededWorks: succeededWorks == null
            ? const Value<int>.absent()
            : Value(succeededWorks),
        failedWorks: failedWorks == null
            ? const Value<int>.absent()
            : Value(failedWorks),
        pendingConfirmations: pendingConfirmations == null
            ? const Value<int>.absent()
            : Value(pendingConfirmations),
        currentWorkTitle: currentWorkTitle == null
            ? const Value<String?>.absent()
            : Value<String?>(currentWorkTitle),
        updatedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  Future<void> _updateRunCounts(
    int runId, {
    required int processedWorks,
    required int succeededWorks,
    required int failedWorks,
    required int pendingConfirmations,
  }) => database.updateVideoSourceScrapeRun(
    runId,
    VideoSourceScrapeRunsCompanion(
      processedWorks: Value<int>(processedWorks),
      succeededWorks: Value<int>(succeededWorks),
      failedWorks: Value<int>(failedWorks),
      pendingConfirmations: Value<int>(pendingConfirmations),
      updatedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
    ),
  );

  Future<void> _finishRun(
    int runId, {
    required String status,
    required SourceScrapeReport report,
    String? lastError,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    await database.finishVideoSourceScrapeRun(
      runId,
      VideoSourceScrapeRunsCompanion(
        status: Value<String>(status),
        phase: Value<String?>(status),
        totalWorks: Value<int>(report.totalWorks),
        processedWorks: Value<int>(
          report.succeededWorks +
              report.failedWorks +
              report.pendingConfirmations,
        ),
        succeededWorks: Value<int>(report.succeededWorks),
        failedWorks: Value<int>(report.failedWorks),
        pendingConfirmations: Value<int>(report.pendingConfirmations),
        summaryJson: Value<String?>(_reportJson(report)),
        lastError: Value<String?>(lastError),
        updatedAt: Value<int>(now),
        finishedAt: Value<int?>(now),
      ),
    );
    await _applyExternalOutcomes(runId);
  }

  static String _reportJson(SourceScrapeReport report) =>
      encodeSourceScrapeReport(report);

  @override
  Future<void> markActiveRunInterrupted() async {
    final int? runId = _activeRunId;
    if (runId == null) return;
    _interruptedRunIds.add(runId);
    final int now = DateTime.now().millisecondsSinceEpoch;
    await database.updateVideoSourceScrapeRun(
      runId,
      VideoSourceScrapeRunsCompanion(
        status: const Value<String>('interrupted'),
        phase: const Value<String?>('interrupted'),
        updatedAt: Value<int>(now),
        finishedAt: Value<int?>(now),
      ),
    );
  }

  void close() {
    if (_ownsHashIdentityService) unawaited(hashIdentityService.close());
    if (_ownsRegistry) registry.close();
    if (_ownsAssetDownloader) assetDownloader.close();
    offlineIdentityResolver?.close();
    if (_ownsIdentityMapping) identityMapping?.close();
    if (_ownsEpisodeRelations) episodeRelations?.close();
  }

  static String _pathKey(String value) {
    final String normalized = p.normalize(p.absolute(value));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}

/// 作品识别的标题候选，按文件名、父目录、祖父目录的优先级排列。
///
/// MoviePilot MetaInfoPath 会分别解析文件名、父目录和祖父目录后再合并。
/// 原始目录名通常还带字幕组、全集范围、编码等块，直接拿它请求 provider 会
/// 得到零结果；清洗后的标题必须先进入候选，原值仅保留显式 ID 等兼容信息。
///
/// **文件派生**候选（作品标题 / 文件名解析出的系列名）若只是纯集号标签
/// （`01` / `第01集` / `S01E01`：引擎给不出标题却解出了集号），不进 provider：
/// 它们在 MAL/TMDB 上只能搜出一堆类型合格、标题不符的垃圾候选，把整条识别
/// 污染成「待确认」，还白白消耗 Jikan 配额。**目录名**候选不受此限——目录
/// `86` 是用户手写的番名，不是集号。
///
/// [numberedSeries] 是没去掉末尾裸数字的系列名（`Babylon 5 - 01` 的 `Babylon 5`）：数字可能就在
/// 作品名里，排在去掉数字的前面——作品真叫这个名字时，去掉数字的会先命中另一部。
///
/// 标题尾部的裸年份（`Frieren 2023`）先按年份剥掉（BUG-3192），但片名本身也可能
/// 以年份结尾（`Death Race 2000`），所以紧跟一条不剥年份的完整标题；resolver 搜
/// 这条时不再拿它自己的尾部年份当年份门（[VideoMetadataResolver]，BUG-3266）。
List<String> videoScrapeTitleCandidates({
  required String workTitle,
  required String parsedSeries,
  required String videoPath,
  String? numberedSeries,
}) {
  final List<String> rawValues;
  final String? discRoot = discRootForMemberPath(videoPath);
  if (discRoot != null) {
    rawValues = _discTitleCandidates(workTitle, discRoot);
  } else {
    // 文件名里解析得出作品名的，它就算只是个数字（`[Sub] 86 - 01`）也不是集号标签。
    final String fileTitle = FilenameParser.parse(
      _pathSegmentFromEnd(videoPath, 0),
    ).title;
    rawValues = <String>[
      for (final String value in <String>[
        // 自动归组的合集名就是去掉数字的系列名；用户起的名字仍排最前。
        if (numberedSeries != null &&
            TitleNormalizer.normalize(workTitle) ==
                TitleNormalizer.normalize(parsedSeries))
          numberedSeries,
        workTitle,
        ?numberedSeries,
        parsedSeries,
      ])
        if (value == fileTitle || !isEpisodeLabelTitle(value)) value,
      _pathSegmentFromEnd(videoPath, 1),
      _pathSegmentFromEnd(videoPath, 2),
    ];
  }
  // 清洗标题在前；剥过尾部裸年份的再跟一条不剥年份的完整标题（`Death Race 2000`
  // 这类片名本身以年份结尾，BUG-3266），原值最后。
  final List<String> values = <String>[
    for (final String value in rawValues)
      if (FilenameParser.parse(value)
          case final ParsedMediaName parsed) ...<String>[
        parsed.title,
        if (parsed.titleWithTrailingYear case final String withYear) withYear,
        value,
      ],
  ];
  final Set<String> seen = <String>{};
  return <String>[
    for (final String value in values)
      if (value.trim().isNotEmpty && seen.add(value.trim().toLowerCase()))
        value.trim(),
  ];
}

/// 原盘标题名尾部的序号：多标题盘的 `<盘名> - 02`、特典的 `<盘名> - 00008`。
final RegExp _discTitleOrdinal = RegExp(r'\s+-\s+\d{2,5}$');

/// 去掉原盘标题名尾部的 ` - NN` 序号，得到盘名。
String stripDiscTitleOrdinal(String title) =>
    title.trim().replaceFirst(_discTitleOrdinal, '').trim();

/// 去掉整个名字外面包着的一对书名号 / 引号（`『特別編 …』` → `特別編 …`）。
String _unwrapTitleBrackets(String name) {
  final String trimmed = name.trim();
  if (trimmed.length < 3) return trimmed;
  const Map<String, String> pairs = <String, String>{'『': '』', '「': '」'};
  final String? close = pairs[trimmed[0]];
  if (close == null || !trimmed.endsWith(close)) return trimmed;
  return trimmed.substring(1, trimmed.length - 1).trim();
}

/// 原盘标题（BUG-4695）的标题候选原值。成员是 `<盘根>/BDMV/PLAYLIST/00001.mpls` /
/// `<盘根>/VIDEO_TS/TITLE_01.dvdtitle`：文件名是播放列表号，父 / 祖父目录是
/// `PLAYLIST` / `BDMV`——照散装文件的取法，拿去搜的是这两个词。能当标题的只有：
/// - 盘名（[workTitle] 去掉 ` - NN` 序号，再去掉「上巻 / Disc 1」这类卷标）；
/// - 盘目录名（[discPathTitleNames] 的 `folder`，去卷标）；
/// - 发布目录名（`release`，即多碟套装目录 `[BDMV][K-ON!!][Vol.1-Vol.9 Fin]`）：盘目录
///   只是卷标（`Disc 1`）、或是盘卷标形状（[isDiscVolumeLabel]，`K_ON2_1`）时才取——
///   盘目录是有人起的片名时，它的上一层可能就是整个片库的根，不拿来搜（BUG-6276）。
///
/// 盘名本身是盘卷标形状（没有盘内标题、合集名取自卷标目录的 `K_ON2`）时，发布目录名
/// 排最前：卷标是压盘时的机器标识，资料库里搜不到；有人起的套装目录名才是片名。
List<String> _discTitleCandidates(String workTitle, String discRoot) {
  final String discTitle = stripDiscTitleOrdinal(workTitle);
  final String withoutVolume = stripDiscVolumeMarker(discTitle);
  final List<String> fileDerived = <String>[
    for (final String value in <String>[withoutVolume, discTitle])
      if (!isEpisodeLabelTitle(value)) value,
  ];
  final ({String? folder, String? release}) names = discPathTitleNames(
    discRoot,
  );
  final String? folder = names.folder;
  final List<String> folderDerived = <String>[
    if (folder != null) ...<String>[
      stripDiscVolumeMarker(_unwrapTitleBrackets(folder)),
      folder,
    ],
  ];
  final String? release = folder == null || isDiscVolumeLabel(folder)
      ? names.release
      : null;
  final List<String> releaseDerived = <String>[
    if (release != null) ...<String>[
      stripDiscVolumeMarker(_unwrapTitleBrackets(release)),
      release,
    ],
  ];
  if (isDiscVolumeLabel(withoutVolume)) {
    return <String>[...releaseDerived, ...fileDerived, ...folderDerived];
  }
  return <String>[...fileDerived, ...folderDerived, ...releaseDerived];
}

/// 取路径倒数第 [n] 层目录名（n = 1 是直接父目录）；取不到回空串。
///
/// **不能用 `p.basename(p.dirname(...))`**：`package:path` 顶层函数按**当前平台**
/// 的分隔符解析，Linux 上遇到 `D:\Videos\86\01.mkv` 这种 Windows 风格路径会认成
/// 单段，dirname 给出 `'.'`，于是候选里混进一个字面量点 —— 本机 Windows 全绿、
/// CI Linux 红，正是这条平台差异（develop@60e3964a 的单测门）。
///
/// 这里做的只是**文本切分**（从路径里捞目录名当刮削标题候选），与真实文件系统无关，
/// 所以两种分隔符一律接受，与 `video_filename_parser.dart` 里同款切分保持一致。
String _pathSegmentFromEnd(String path, int n) {
  final List<String> segments = path
      .split(RegExp(r'[\\/]+'))
      .where((String segment) => segment.isNotEmpty && segment != '.')
      .toList();
  final int index = segments.length - 1 - n;
  return index >= 0 ? segments[index] : '';
}

/// 把识别词表应用到一组标题候选：改写结果排在最前，原候选保留在后。
///
/// 规则写错时（比如屏蔽词把整个标题吃掉）原候选仍在，识别不会整条归零。
List<String> applyScrapeIdentifierWordsToCandidates(
  List<String> candidates,
  ScrapeIdentifierWords words,
) {
  if (words.isEmpty) return candidates;
  final List<String> rewritten = <String>[];
  for (final String candidate in candidates) {
    final String next = words.apply(candidate).title.trim();
    if (next.isNotEmpty && next != candidate.trim()) rewritten.add(next);
  }
  if (rewritten.isEmpty) return candidates;
  final Set<String> seen = <String>{};
  return <String>[
    for (final String value in <String>[...rewritten, ...candidates])
      if (value.trim().isNotEmpty && seen.add(value.trim().toLowerCase()))
        value.trim(),
  ];
}

/// 一个字符串是否只是集号标签而非作品标题：规则引擎解不出标题、却解出了集号。
/// 四位数（`1917` 这类年份/片名）不算，避免把纯数字片名误杀。
bool isEpisodeLabelTitle(String value) {
  final String trimmed = value.trim();
  if (trimmed.isEmpty) return false;
  if (RegExp(r'\d{4}').hasMatch(trimmed)) return false;
  final ParsedMediaName parsed = FilenameParser.parse(trimmed);
  return parsed.title.trim().isEmpty && parsed.episode != null;
}

class _EffectiveSourceSettings {
  const _EffectiveSourceSettings({
    required this.enabled,
    required this.provider,
    required this.locale,
    required this.followsOriginalLanguage,
    required this.writeNfo,
    required this.writeImages,
    required this.nfoPolicy,
    required this.imagePolicy,
    required this.allowExternalOverwrite,
  });

  factory _EffectiveSourceSettings.from(
    VideoSourceScrapeSettingRow? row,
    VideoSourceScrapeGlobalConfig config, {
    required bool allowProtectedOverwrite,
    VideoMetadataProviderKind primaryProvider =
        kDefaultVideoMetadataPrimaryProvider,
  }) {
    return _EffectiveSourceSettings(
      enabled: row?.enabled ?? true,
      // 来源级 provider_override：anidb / mal / tmdb 覆盖全局主源；NULL 或历史值
      // （douban / anilist）回落全局默认。
      provider:
          parseSelectableVideoMetadataProvider(row?.providerOverride) ??
          primaryProvider,
      // 来源级 metadata_locale：NULL / 全空白 = 跟随全局。
      locale: switch (row?.metadataLocale?.trim()) {
        final String value when value.isNotEmpty => value,
        _ => config.locale,
      },
      // 来源级显式覆盖 = 用户点名要这种语言，不再跟随作品原语言（BUG-4056）。
      followsOriginalLanguage:
          (row?.metadataLocale?.trim() ?? '').isEmpty &&
          config.followsWorkOriginalLanguage,
      writeNfo: row?.writeNfo ?? true,
      writeImages: row?.writeImages ?? true,
      nfoPolicy: _policy(row?.nfoPolicy),
      imagePolicy: _policy(row?.imagePolicy),
      allowExternalOverwrite:
          (row?.allowExternalOverwrite ?? false) && allowProtectedOverwrite,
    );
  }

  final bool enabled;
  final VideoMetadataProviderKind provider;

  /// 本来源刮削用的资料语言（BCP-47）；已经过「空 → 全局」归一。
  final String locale;

  /// 本来源是否按作品原语言刮（见 [VideoSourceScrapeGlobalConfig.followsWorkOriginalLanguage]）。
  final bool followsOriginalLanguage;
  final bool writeNfo;
  final bool writeImages;
  final SidecarWritePolicy nfoPolicy;
  final SidecarWritePolicy imagePolicy;
  final bool allowExternalOverwrite;

  static SidecarWritePolicy _policy(String? value) =>
      SidecarWritePolicy.values.asNameMap()[value] ??
      SidecarWritePolicy.missingOnly;
}

/// 主源各季这一轮取得全不全，决定库里多出来的季集能不能删。
enum _SeasonCoverage {
  complete,

  /// 有季对不齐、没写集数，或资料源说没有那个条目：再刮一次也一样。每个文件都落到了分集上、
  /// 补充资料又取全了，就按取全算，否则旧的重复空集永远清不掉。
  uncertain,

  /// 有东西拉取失败：这一轮不知道缺什么，一概不删。
  failed,
}

/// [_expandMalSeasons] 的结果：主季在剧内的季号、需要追加的其它季、成员集号覆盖。
class _SeasonExpansion {
  const _SeasonExpansion({
    this.primarySeasonNumber,
    this.extraSeasons = const <VideoMetadataSeason>[],
    this.extraCredits = const <VideoMetadataCredit>[],
    this.episodeOverrides = const <String, (int, int)>{},
    this.unresolvedEpisodes = const <String, int>{},
    this.judgedMembers = const <String, bool>{},
    this.works = const <VideoMetadataWork>[],
    this.coverage = _SeasonCoverage.complete,
    this.tmdbSlices = const <int, TmdbSeasonSlice>{},
  });

  final int? primarySeasonNumber;
  final List<VideoMetadataSeason> extraSeasons;

  /// 其它 cour 条目的人物关系，按主条目的表合并（同人同角色去重、只补空）。
  final List<VideoMetadataCredit> extraCredits;
  final Map<String, (int, int)> episodeOverrides;

  /// `bookUid → 绝对集号`：按各季集数折算不出来的成员。后面的步骤（TMDB 编号换算、AniDB
  /// 链接、用户指定）还可能把它们落到真实分集上，所以是不是问题要等全部步骤走完才知道。
  final Map<String, int> unresolvedEpisodes;

  /// 季号线索未定、映射表下了结论的成员：true = 按线索，false = 按没写季号处理。
  final Map<String, bool> judgedMembers;

  /// 这一轮拿到的其它季条目，它们的名字也是核对季号线索的证据。
  final List<VideoMetadataWork> works;

  final _SeasonCoverage coverage;

  /// 卡片季号 → 该 MAL cour 在 TMDB 剧里的位置（映射表显式给的 `season.tmdb` /
  /// `episode_offset.tmdb`），供 MAL 缺集时按切片从 TMDB 补分集。
  final Map<int, TmdbSeasonSlice> tmdbSlices;
}

/// [VideoSourceScrapeCoordinator._numberCard] 的结果：编好季集号的主源卡片与各文件的位置。
class _NumberedCard {
  const _NumberedCard({
    required this.metadata,
    required this.keys,
    required this.overrides,
    required this.discMembers,
    required this.shiftedMembers,
    required this.cardKeyedMembers,
    required this.expansion,
    required this.entryMisplaced,
    required this.warnings,
  });

  final VideoMetadataWork metadata;

  /// 各文件判定后的键；未定的带着线索，[LocalEpisodeKey.season] 是这张卡片暂按的季号。
  final Map<String, LocalEpisodeKey> keys;
  final Map<String, (int, int)> overrides;

  /// 集号取自盘内顺序的成员。
  final Set<String> discMembers;

  /// 识别词纠正过集号的成员。
  final Set<String> shiftedMembers;

  /// 键已经是卡片编号（不是文件编号）的成员。
  final Set<String> cardKeyedMembers;
  final _SeasonExpansion? expansion;

  /// 本地写着的那一季在库里是另一个条目，这一轮又没能展开：那一季的资料这一轮没有。
  final bool entryMisplaced;

  /// 编号时产生的说明；卡片可能重编一次，只有最后那张的算数。
  final List<SourceScrapeIssue> warnings;

  _SeasonCoverage get coverage => entryMisplaced
      ? _SeasonCoverage.failed
      : expansion?.coverage ?? _SeasonCoverage.complete;

  /// 证据补全后的判定 [judged] 与这张卡片暂按的季号一致时，只换状态不重编；有文件换了季号
  /// 返回 null，要按新判定重编。
  _NumberedCard? settle(Map<String, LocalEpisodeKey> judged) {
    final Map<String, LocalEpisodeKey> next = <String, LocalEpisodeKey>{};
    for (final MapEntry<String, LocalEpisodeKey> entry in keys.entries) {
      final LocalEpisodeKey now = judged[entry.key]!;
      if (now.undecided) {
        next[entry.key] = entry.value;
      } else if (now.season == entry.value.season) {
        next[entry.key] = now;
      } else {
        return null;
      }
    }
    return _NumberedCard(
      metadata: metadata,
      keys: next,
      overrides: overrides,
      discMembers: discMembers,
      shiftedMembers: shiftedMembers,
      cardKeyedMembers: cardKeyedMembers,
      expansion: expansion,
      entryMisplaced: entryMisplaced,
      warnings: warnings,
    );
  }
}

/// 按 AniDB 作品拆出来的一个子单元：单文件电影 `book:` 单元或新建合集的剧集
/// 单元，外加映射表给出的已确认身份（没有就让它自己识别）。
class _SplitWork {
  const _SplitWork({
    required this.work,
    required this.lookup,
    required this.animeId,
    required this.kind,
  });
  final VideoSourceScrapeWork work;
  final VideoMetadataLookup? lookup;
  final int animeId;
  final VideoMetadataMediaKind kind;
}

/// [_splitByAnidbWork] 决定形态后、动库前的一组成员。
class _PlannedSplitGroup {
  const _PlannedSplitGroup({
    required this.animeId,
    required this.members,
    required this.title,
    required this.kind,
    required this.lookup,
  });
  final int animeId;
  final List<VideoBookRow> members;
  final String title;
  final VideoMetadataMediaKind kind;
  final VideoMetadataLookup? lookup;
}

/// [_resolveMappedSeasonHit] 的结果：[index] 为 null 表示映射表认识这一季但
/// 集号落不进任何条目。
class _MappedSeasonHit {
  const _MappedSeasonHit({required this.index, required this.episode});
  final int? index;
  final int episode;
}

/// 一次 AI 选择的结果：[adopted] = 达到门槛被采用的候选；[suggestion] = 没采用
/// 但 AI 有倾向（给人工确认框做提示）；[outcome] = 挂起原因里的 AI 结果。
class _AiPick {
  const _AiPick({required this.outcome, this.adopted, this.suggestion});

  static const _AiPick unavailable = _AiPick(
    outcome: VideoScrapeAiOutcome.unavailable,
  );
  static const _AiPick unassigned = _AiPick(
    outcome: VideoScrapeAiOutcome.unassigned,
  );
  static const _AiPick failed = _AiPick(outcome: VideoScrapeAiOutcome.failed);

  final VideoScrapeAiOutcome outcome;
  final VideoSourceScrapeConfirmationCandidate? adopted;
  final VideoSourceScrapeAiSuggestion? suggestion;
}

class _ResolvedWork {
  const _ResolvedWork({
    this.metadata,
    this.pending = false,
    this.pendingCause,
    this.aiOutcome = VideoScrapeAiOutcome.notAsked,
    this.candidateCount = 0,
    this.reason,
    this.status,
    this.seasonEpisodesAuthoritative = false,
    this.episodeOverrides = const <String, (int, int)>{},
    this.anidbEpisodeXrefs = const <String, AnidbEpisodeXref>{},
    this.anidbAdditionalBindings =
        const <String, Map<(int, int), AnidbEpisodeXref>>{},
    this.splitInto = const <_SplitWork>[],
    this.pinPlacements = const <String, VideoEpisodePinPlacement>{},
    this.verifiedBooks = const <String>{},
    this.tentativeBooks = const <String>{},
    this.staleBooks = const <String>{},
    this.directorySeasons = AssignedDirectorySeasons.none,
    this.displacedBooks = const <String>{},
    this.replacedBindings = const <VideoBindingSlot>{},
    this.transient = false,
  });

  final VideoMetadataWork? metadata;

  /// 挂起 / 没认出来的原因；null 时由 [status] 推（查无 / 源不可用）。
  final VideoScrapePendingCause? pendingCause;

  /// 挂起时 AI 身份消解的结果。
  final VideoScrapeAiOutcome aiOutcome;

  /// 挂起时手里的候选数。
  final int candidateCount;

  /// 见 `VideoMetadataResolution.transient`：失败只因资料源暂时不可用。
  final bool transient;

  /// 用户手动钉死季集（UserVerified）的成员 `bookUid` → 按哪条指定算的、落在哪一集：落库时先
  /// 占位，同键的自动链接 / 文件名解析成员让位。
  final Map<String, VideoEpisodePinPlacement> pinPlacements;

  /// 由文件自己的 AniDB 身份定到那一集的成员 `bookUid`（这一轮对上的，或库里已经核对过的）：
  /// 占位只排在用户指定之后。
  final Set<String> verifiedBooks;

  /// 季号只是暂按的成员 `bookUid`：落库时最后占位，除非那一集原来就是它。
  final Set<String> tentativeBooks;

  /// 季号暂按的那一季换了、新的一季又没有它那一集的成员 `bookUid`：上次绑在旧的一季凭的是已经
  /// 作废的结论，资料没取全（续作的集数对不上）也不留。
  final Set<String> staleBooks;

  /// 这一轮照着算的目录指定。
  final AssignedDirectorySeasons directorySeasons;

  /// 只解绑、不替它另找一集的 `bookUid`：同一张卡片上别的来源的文件里，核对过的那一集确定已经
  /// 不在卡片上的；目录指定了季号、绑在别的季上又没有集号的成员。
  final Set<String> displacedBooks;

  /// 记着旧内容的绑定（[splitVideoBindingsByContent]）：行上的 AniDB 身份与评级不沿用。
  final Set<VideoBindingSlot> replacedBindings;

  /// `pending` 的一种特殊形态：成员分属不同 AniDB 作品，已拆成这些子单元
  /// （电影 / 新合集的剧集），调用方把它们接着刮而不是记一条待确认。
  final List<_SplitWork> splitInto;

  /// 一文件多集：成员 `bookUid` → 额外卡片 (季, 集) → 该集 AniDB 身份。
  final AnidbAdditionalEpisodeBindings anidbAdditionalBindings;

  /// 成员 `bookUid` → 本地 (季, 集)：多季合集逐季映射 / 绝对集号重定向的结果，
  /// 入库、sidecar、旧投影三处共用。
  final Map<String, (int, int)> episodeOverrides;

  /// 成员 `bookUid` → AniDB 集身份（+ TMDB 链接评级），随绑定写到分集行。
  final Map<String, AnidbEpisodeXref> anidbEpisodeXrefs;
  final bool pending;
  final String? reason;

  /// 失败分类。以前只往上传一个英文 `reason` 字符串，UI 因此既分不清「源没配」
  /// 和「没匹配上」，也无法把文案翻成中文；这里把 resolver 的结构化状态保留下来。
  final VideoMetadataResolutionStatus? status;
  final bool seasonEpisodesAuthoritative;
}

class _HydratedWork {
  const _HydratedWork({required this.metadata, required this.complete});

  final VideoMetadataWork metadata;
  final bool complete;
}

class _TmdbSupplementResult {
  const _TmdbSupplementResult({this.metadata, this.complete = true});

  final VideoMetadataWork? metadata;

  /// false = 补充资料没取全（网络失败）。卡片里从补充来的季集这一轮会缺，不能当删除依据。
  final bool complete;
}

class _PlannedArtifact {
  const _PlannedArtifact({required this.request, required this.context});

  final SidecarWriteRequest request;
  final VideoSidecarArtifactContext context;
}

class _SidecarOutcome {
  const _SidecarOutcome({
    this.nfoWritten = 0,
    this.imagesWritten = 0,
    this.protectedArtifacts = 0,
    this.unchangedArtifacts = 0,
    this.warnings = const <SourceScrapeIssue>[],
    this.errors = const <SourceScrapeIssue>[],
  });

  final int nfoWritten;
  final int imagesWritten;
  final int protectedArtifacts;
  final int unchangedArtifacts;
  final List<SourceScrapeIssue> warnings;
  final List<SourceScrapeIssue> errors;
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    final Iterator<T> iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

/// 「一个作品刚刮完」的事实：本地是哪些视频 + 刮出来的规范身份。
///
/// 刻意只带这两样：消费方要什么（补字幕 / 推送通知 / 统计）自己从这两个对象里
/// 取，协调器不预先替它们裁剪。
class VideoScrapedWorkNotice {
  const VideoScrapedWorkNotice({
    required this.work,
    required this.metadata,
    required this.directorySeasons,
    this.episodeOverrides = const <String, (int, int)>{},
  });

  /// 用户给目录指定的季号；[episodeOverrides] 里没有的成员按它定季。
  final AssignedDirectorySeasons directorySeasons;

  /// 本地作品（`work.members` 是这次涉及的 `VideoBookRow`，可能多集）。
  final VideoSourceScrapeWork work;

  /// 刮出来的规范元数据（含 ids / seasons / episodes / runtimeMinutes）。
  final VideoMetadataWork metadata;

  /// 本轮刮削最终生效的分集覆盖（`bookUid -> (season, episode)`），供下游消费方
  /// （如自动补字幕）与分集绑定保持同一套季集口径。
  final Map<String, (int, int)> episodeOverrides;
}

/// 离线标题索引阶段的结论：身份连同它对应的形态。
typedef _OfflineIdentification = ({
  AnimeOfflineIdentity identity,
  VideoMetadataMediaKind kind,
});
