import 'package:collection/collection.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show MediaSourceRow, VideoDownloadJobLifecycle;
import 'package:fushi_engine/media/external_provider.dart'
    show ExternalProviderFailure, ProviderBatchResult;
import 'package:fushi_engine/media/torrent/nyaa_resource_provider.dart'
    show preferredNyaaSearchQueries;
import 'package:fushi_engine/media/torrent/torrent_episode_scope.dart';
import 'package:fushi_engine/media/torrent/video_release_language.dart'
    show releaseHasBurnedInSubtitles, releaseIsDubOnly;
import 'package:fushi_engine/media/torrent/video_resource_provider.dart'
    show VideoResourceCandidate, VideoResourceSearchRequest;
import 'package:fushi_engine/media/video/acquisition/video_work_content_language.dart'
    show resolveVideoWorkContentLanguage;
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_service.dart';
import 'package:fushi_engine/media/video/download/video_discovery_selection.dart'
    show VideoDiscoveryDownloadSelection;
import 'package:fushi_engine/media/video/download/video_discovery_submit.dart'
    show enqueueLocalVideoDownload;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show VideoDownloadBackendTarget;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataWork;
import 'package:fushi_engine/sync/downloads/download_failures.dart';

import 'package:fushi/src/media/video/acquisition/app_video_acquisition_assembly.dart'
    show videoDiscoveryScrapeConfig;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/ops/ctl_video_support.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_task_status.dart';

/// 视频发现「搜作品 → 搜资源（种子）→ 入队下载」的操作实现（拍板台 q0otHl9KCO：CLI 与
/// 控制通道补番）。声明在 `packages/fushi_cli/lib/src/ops/specs/video_discovery_ops.dart`
/// （[VideoDiscoveryOps]），这里只 `bind` 实现、门与撤销。
///
/// 每一步都调界面按钮背后的同一个对象，不另写业务逻辑：
/// - 搜作品 = 视频发现页搜索框（[VideoDiscoveryService.load]，`category=anime` 即
///   「下载动画」对话框的搜番）；
/// - 搜资源 = 资源搜索页（[VideoResourceRegistry.search]，Nyaa / 用户 BT 站 / Torznab
///   同一张登记表），每条带挑选所需的信息；集数身份（单集 / 区间 / 整季包）与 `episode` /
///   `pack` 过滤只认 [torrentEpisodeScopeOfTitle]——对话框选种列表的筛选与徽标同一个判据；
/// - 入队 = 资源搜索页 / 「下载动画」对话框的「下载」（[enqueueLocalVideoDownload]，下载
///   管线，任务出现在下载中心）。撤销由同一管线按任务 id 条件取消。
///
/// 门：搜作品要视频模块 + 发现源合规门；搜资源与入队属于下载中心，再加下载中心合规门
/// （[StoreRestrictedCapability.downloads]，iOS 上架构建不提供）与「浏览」模块。
///
/// CLI 侧是 `fushi_cli video discover / resources / get`，以及动画口径的
/// `fushi_cli anime search / torrents / get`（同一组操作）。
List<FushiOp> buildVideoDiscoveryOps(OpDescribeKit kit) {
  final OpGates gates = kit.context.gates;
  final OpGate discovery = allGates(<OpGate>[
    gates.video,
    gates.storeAllows(
      StoreRestrictedCapability.externalDiscovery,
      '本平台构建不提供发现源（商店合规）',
      true,
    ),
  ]);
  final OpGate downloads = allGates(<OpGate>[
    discovery,
    gates.storeAllows(
      StoreRestrictedCapability.downloads,
      '本平台构建不提供下载中心（商店合规）',
      true,
    ),
    gates.module(ModuleId.browse, kBrowseModuleOffMessage),
  ]);
  final _VideoDiscoveryCtl ctl = _VideoDiscoveryCtl(kit.context);
  return mapDownloadFailures(<FushiOp>[
    VideoDiscoveryOps.search.bind(
      availability: discovery,
      handler: ctl.discover,
    ),
    VideoDiscoveryOps.resources.bind(
      availability: downloads,
      handler: ctl.searchResources,
    ),
    VideoDiscoveryOps.acquire.bind(
      availability: downloads,
      handler: ctl.acquire,
      taskStatus: (String id) => opDownloadJobTaskStatus(kit, id),
      undo: opCustomUndo(
        ownedFields: const <String>{'lifecycle'},
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  'jobId': '${_map(result)['jobId']}',
                  'title': _map(result)['title'],
                },
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> ownedFields,
        ) async {
          if (!ownedFields.contains('lifecycle')) {
            return const OpUndoOutcome.superseded();
          }
          if (!downloads().isAvailable) {
            return const OpUndoOutcome.failed('下载中心不可用');
          }
          final VideoDownloadPipelineService? pipeline =
              ctl._downloads.videoDownloadPipelineService;
          if (pipeline == null) return const OpUndoOutcome.failed('本机下载后端不可用');
          final String id = '${payload['jobId']}';
          try {
            // 管线内部按持久任务的生命周期 CAS，不能取消已完成的任务。
            await pipeline.cancelJob(id);
            return const OpUndoOutcome.done();
          } on VideoDownloadPipelineActionRequired catch (error) {
            final String? lifecycle =
                (await pipeline.database.getVideoDownloadJob(id))?.lifecycle;
            if (lifecycle == null ||
                lifecycle == VideoDownloadJobLifecycle.completed) {
              return OpUndoOutcome.superseded(error.message);
            }
            return OpUndoOutcome.failed(error.message);
          }
        }),
        describe: (Map<String, Object?> p) => 'download ${p['jobId']}',
      ),
    ),
  ]);
}

Map<String, Object?> _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : const <String, Object?>{};

/// `video discover` 的作品结果（进程内暂存，id 不透明）。
final ProcessLocalTable<VideoDiscoveryItem> _discoveredWorks =
    ProcessLocalTable<VideoDiscoveryItem>('vw', capacity: 500);

/// `video resources` 的资源候选（进程内暂存，id 不透明），连同作品身份快照与封面一起暂存——
/// 入队时要的正是搜索那一刻的身份（资源搜索页提交时同样带当时的 media）。
final ProcessLocalTable<_ResourceEntry> _discoveredResources =
    ProcessLocalTable<_ResourceEntry>('vr', capacity: 500);

typedef _ResourceEntry = ({
  VideoMediaReference media,
  VideoResourceCandidate resource,
  String? coverUrl,
});

/// AI 资源搜索里一条候选的学习适用性（反馈 nvXct9coD5）。
typedef VideoResourceLearningFit = ({
  VideoResourceCandidate resource,

  /// 标题明写字幕烧进画面（硬字幕 / 内嵌），且烧的不是作品自己的语言。
  bool burnedInSubtitles,

  /// 标题明写只有配音（没写保留原音轨）。
  bool dubOnly,
});

/// 给 AI 的资源列表按学习适用性标注并排序：硬字幕 / 只有配音的发布排到最后（组内保持
/// 索引原顺序），不剔除——用户明说要也能选。判据与资源选择页「只要原语言」过滤同一对
/// 函数（[releaseHasBurnedInSubtitles] / [releaseIsDubOnly]，BUG-3066），[workLanguage]
/// 是作品原语言码，判不出时传 null（按外语作品判）。
///
/// 此前路由只回标题 / 体积 / 做种数，全靠模型读标题自己判断，「简日内嵌」这种硬字幕
/// 资源被当成同等候选推荐给学习者。
List<VideoResourceLearningFit> rankVideoResourcesForLearning(
  List<VideoResourceCandidate> items, {
  String? workLanguage,
}) {
  final List<VideoResourceLearningFit> fits = <VideoResourceLearningFit>[
    for (final VideoResourceCandidate r in items)
      (
        resource: r,
        burnedInSubtitles: releaseHasBurnedInSubtitles(
          r.title,
          workLanguage: workLanguage,
        ),
        dubOnly: releaseIsDubOnly(r.title, workLanguage: workLanguage),
      ),
  ];
  bool unfit(VideoResourceLearningFit f) => f.burnedInSubtitles || f.dubOnly;
  return <VideoResourceLearningFit>[
    ...fits.where((VideoResourceLearningFit f) => !unfit(f)),
    ...fits.where(unfit),
  ];
}

/// 资源的包形态 / 集号过滤（`pack` / `episode` 参数）。判据只有
/// [TorrentEpisodeScope]（对话框选种列表的筛选同一个）。[pack] 是
/// [VideoDiscoveryOps.packScopes] 之一，null 视同 `all`。
bool videoResourceMatchesScope(
  TorrentEpisodeScope scope, {
  int? episode,
  String? pack,
}) {
  final bool packOk = switch (pack) {
    'batch' => scope.isPack,
    'single' => !scope.isPack,
    _ => true,
  };
  return packOk && (episode == null || scope.covers(episode));
}

/// 一条资源的线上形状（不含不透明 id）：挑选所需的全部信息。
Map<String, Object?> videoResourceJson(
  VideoResourceCandidate r, {
  required TorrentEpisodeScope scope,
  required bool burnedInSubtitles,
  required bool dubOnly,
}) => <String, Object?>{
  'title': r.title,
  'provider': r.providerId,
  'size': r.sizeBytes,
  'seeders': r.seeders,
  'leechers': r.leechers,
  'completed': r.completed,
  'resolution': r.resolution,
  'group': r.releaseGroup,
  'trusted': r.trusted,
  'remake': r.remake,
  'published': r.publishedAt?.toIso8601String(),
  'infoHash': r.infoHash,
  'details': r.detailsUrl,
  'pack': scope.isPack,
  'episodes': scope.toJson(),
  'burnedInSubtitles': burnedInSubtitles,
  'dubOnly': dubOnly,
};

class _VideoDiscoveryCtl {
  _VideoDiscoveryCtl(this.context);

  final OpContext context;

  /// 调用时才取（构建路由表时不碰 app 状态）。
  AppModel get appModel => context.appModel;

  PreferencesRepository get _prefs =>
      context.ref.read(preferencesRepositoryProvider);

  DownloadCenterHost get _downloads => context.ref.read(downloadCenterProvider);

  /// 与视频发现页同一装配（[videoDiscoveryScrapeConfig] + 合规门）；每次请求自建、
  /// 用完即关（互联 host 的助手会话同一做法）。
  VideoDiscoveryService _openDiscovery() => VideoDiscoveryService.production(
    videoDiscoveryScrapeConfig(
      _prefs,
      uiLocaleTag: appModel.appLocale.toLanguageTag(),
    ),
    discoveryAvailable: StoreRestrictedCapability.externalDiscovery.isAvailable,
  );

  static List<Map<String, Object?>> _failuresJson(
    List<ExternalProviderFailure> failures,
  ) => <Map<String, Object?>>[
    for (final ExternalProviderFailure f in failures)
      <String, Object?>{'source': f.providerId, 'message': f.message},
  ];

  /// 发现页搜索框同一个 [VideoDiscoveryService.load]。
  Future<Object?> discover(OpArgs args) async {
    final String query = args.requiredText(VideoDiscoveryOps.searchQuery);
    final VideoDiscoveryCategory? category = parseCtlVideoDiscoveryCategory(
      args.text(VideoDiscoveryOps.searchCategory),
    );
    final int page = args.integer(VideoDiscoveryOps.searchPage) ?? 1;
    final VideoDiscoveryService service = _openDiscovery();
    final ProviderBatchResult<VideoDiscoveryPage> result;
    try {
      result = await service.load(
        VideoDiscoveryRequest(category: category, query: query, page: page),
      );
    } finally {
      service.close();
    }
    final List<Map<String, Object?>> works = <Map<String, Object?>>[];
    final Set<String> seen = <String>{};
    for (final VideoDiscoveryPage p in result.items) {
      for (final VideoDiscoveryItem item in p.items) {
        final VideoMediaReference ref = item.reference;
        if (!seen.add(
          '${ref.providerId}:${ref.mediaKind.name}:${ref.mediaId}',
        )) {
          continue;
        }
        works.add(<String, Object?>{
          'id': _discoveredWorks.put(item).value,
          'title': ref.title,
          'originalTitle': ref.originalTitle,
          'year': ref.year,
          'kind': ref.mediaKind.name,
          'category': ref.discoveryCategory.name,
          'provider': ref.providerId,
          'mediaId': ref.mediaId,
          'score': item.score,
          'cover': item.posterUrl,
        });
      }
    }
    return <String, Object?>{
      'query': query,
      'works': works,
      'failures': _failuresJson(result.failures),
    };
  }

  /// 资源搜索页同一个 [VideoResourceRegistry.search]。作品缺拉丁标题时先按详情补齐别名
  /// （BUG-2794，与资源搜索页同一条 `loadDetails` → `withWorkLatinTitles`），默认检索词与
  /// 搜索框首选词同一函数。`episode` / `pack` 只筛结果、不改检索词（对话框选种列表的
  /// 「本集」/「合集 / 单集」筛选同一个口径）。
  Future<Object?> searchResources(OpArgs args) async {
    final String id = args.requiredText(VideoDiscoveryOps.workId);
    final VideoDiscoveryItem? found = _discoveredWorks[id];
    if (found == null) {
      throw CtlFailure.notFound('没有作品 $id（结果只在本次 app 运行内有效，先 video discover）');
    }
    final VideoResourceRegistry registry =
        _downloads.videoResourceRegistry ??
        (throw const CtlFailure.rejected('资源索引还没就绪（浏览 › 下载 里配置下载后端）'));
    final int? episode = args.integer(VideoDiscoveryOps.resourcesEpisode);
    final String? pack = args.text(VideoDiscoveryOps.resourcesPack);
    VideoDiscoveryItem item = found;
    // 详情同时给出作品原语言（判硬字幕 / 配音用，与资源搜索页同一个
    // resolveVideoWorkContentLanguage），所以不论有没有拉丁标题都取一次。
    VideoMetadataWork? work;
    final VideoDiscoveryService service = _openDiscovery();
    try {
      work = await service.loadDetails(item);
      if (!item.reference.hasLatinTitle) {
        item = item.withReference(item.reference.withWorkLatinTitles(work));
      }
    } on Object {
      // 补齐失败照原条目搜（资源搜索页同一姿态）；语言退回按标题文字判。
    } finally {
      service.close();
    }
    final VideoMediaReference media = item.reference;
    final String? workLanguage = resolveVideoWorkContentLanguage(
      work,
      media,
    ).code;
    final String query =
        args.text(VideoDiscoveryOps.resourcesQuery) ??
        preferredNyaaSearchQueries(
          VideoResourceSearchRequest(media: media),
        ).firstOrNull ??
        media.title;
    final ProviderBatchResult<VideoResourceCandidate> result = await registry
        .search(VideoResourceSearchRequest(media: media, query: query));
    final List<Map<String, Object?>> resources = <Map<String, Object?>>[];
    int filteredOut = 0;
    for (final (
          resource: VideoResourceCandidate r,
          :bool burnedInSubtitles,
          :bool dubOnly,
        )
        in rankVideoResourcesForLearning(
          result.items,
          workLanguage: workLanguage,
        )) {
      final TorrentEpisodeScope scope = torrentEpisodeScopeOfTitle(r.title);
      if (!videoResourceMatchesScope(scope, episode: episode, pack: pack)) {
        filteredOut++;
        continue;
      }
      resources.add(<String, Object?>{
        'id': _discoveredResources.put((
          media: media,
          resource: r,
          coverUrl: item.posterUrl,
        )).value,
        ...videoResourceJson(
          r,
          scope: scope,
          burnedInSubtitles: burnedInSubtitles,
          dubOnly: dubOnly,
        ),
      });
    }
    return <String, Object?>{
      'workId': id,
      'title': media.title,
      'query': query,
      'workLanguage': workLanguage,
      'episode': ?episode,
      'pack': ?pack,
      if (filteredOut > 0) 'filteredOut': filteredOut,
      'resources': resources,
      'failures': _failuresJson(result.failures),
    };
  }

  /// 资源搜索页「下载」提交同一个 [enqueueLocalVideoDownload]（后端目标在提交那一刻取，
  /// PR #1021），返回任务 id，之后用 `dl get <jobId>` 查进度。后端没配好 / 要用户先处理、
  /// 已在队列、参数不合格由路由上接的下载域映射表换码（[downloadCtlFailure]，与 `dl add`
  /// 同一套错误码）。
  Future<Object?> acquire(OpArgs args) async {
    final String id = args.requiredText(VideoDiscoveryOps.resourceId);
    final _ResourceEntry? entry = _discoveredResources[id];
    if (entry == null) {
      throw CtlFailure.notFound('没有资源 $id（结果只在本次 app 运行内有效，先 video resources）');
    }
    final VideoDownloadPipelineService pipeline =
        _downloads.videoDownloadPipelineService ??
        (throw const VideoDownloadPipelineActionRequired(
          '本机下载后端没有配好（浏览 › 下载 里配置）',
        ));
    final List<MediaSourceRow> sources = await _downloads
        .getManagedVideoDownloadSources();
    if (sources.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        '没有可用的受管视频来源（先在视频库添加一个本机来源）',
      );
    }
    // 落地来源缺省与资源搜索页初值同一规则：偏好里的默认来源，否则第一个。
    final int? explicit = args.integer(VideoDiscoveryOps.acquireSourceId);
    final int? requested = explicit ?? _prefs.videoDownloadTargetSourceId;
    final MediaSourceRow source =
        sources.firstWhereOrNull((MediaSourceRow s) => s.id == requested) ??
        (explicit != null
            ? (throw CtlFailure.notFound('来源 $explicit 不是可用的受管视频来源'))
            : sources.first);
    final VideoDownloadSubtitlePolicy subtitlePolicy =
        parseCtlVideoSubtitlePolicy(
          args.text(VideoDiscoveryOps.acquireSubtitles),
        );
    final VideoDownloadBackendTarget backend = await _downloads
        .currentVideoDownloadBackendTarget();
    final String jobId = await enqueueLocalVideoDownload(
      pipeline: pipeline,
      coverUrl: entry.coverUrl,
      selection: VideoDiscoveryDownloadSelection(
        media: entry.media,
        resource: entry.resource,
        source: source,
        subtitlePolicy: subtitlePolicy,
      ),
      target: backend,
    );
    return <String, Object?>{
      'jobId': jobId,
      'title': entry.resource.title,
      'work': entry.media.title,
      'sourceId': source.id,
      'source': source.label,
    };
  }
}
