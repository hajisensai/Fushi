/// app 当互联 host 时的「代下载」实现（设计 §3.3）：把对端交来的磁链投进**本机**
/// 已经在跑的 `VideoDownloadPipelineService`，与用户在本机下载页手动添加任务走
/// 同一条管线、同一张 `video_download_jobs` 表——所以对端的任务会出现在本机下载
/// 中心的任务列表里，完成后按本机规则入库 / 刮削。
///
/// 与无头服务端 `ServerDownloadHost` 的差别只有「管线 / 后端落点 / 落地源从哪来」：
/// 服务端自己起管线、固定 `<documents>/downloads`；app 这边全是 `AppModel` 已有的
/// 东西，按闭包注入（管线是 fire-and-forget 起来的，host 可能先绑上端口，所以每次
/// 调用都现取而不是构造时快照）。
///
/// 非视频域（小说 / 漫画 / 有声书 / 游戏）也收：下载完经发现导入执行器按域入库。
/// 服务端少游戏（没有游戏库）且接不了 PDF，所以能力位 `kinds` 两边不同，客户端
/// 据此决定投不投。
library;

import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/library/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart'
    show VideoResourceProvider;
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/subscriptions/pipeline_subscription_host.dart';

class AppDownloadHost with PipelineHostDownloadJobs {
  AppDownloadHost({
    required FushiDatabase Function() database,
    required VideoDownloadPipelineService? Function() pipeline,
    required Future<VideoDownloadBackendTarget> Function() backendTarget,
    required String? Function() readyBackend,
    required Future<int?> Function() targetSourceId,
    required VideoResourceRegistry? Function() resourceRegistry,
    required VideoDownloadSubscriptionService? Function() subscriptionService,
    required Future<bool> Function(int sourceId) isManagedVideoSource,
    required List<VideoDownloadPathMapping> Function(String? profileId)
    pathMappings,
    this.discoveryImportSupported = true,
  }) : _isManagedVideoSource = isManagedVideoSource,
       _pathMappings = pathMappings,
       _database = database,
       _pipeline = pipeline,
       _backendTarget = backendTarget,
       _readyBackend = readyBackend,
       _targetSourceId = targetSourceId,
       _resourceRegistry = resourceRegistry,
       _subscriptionService = subscriptionService;

  final FushiDatabase Function() _database;
  final VideoDownloadPipelineService? Function() _pipeline;

  /// 本机当前的后端落点（`DownloadCenterHost.currentVideoDownloadBackendTarget`）。
  final Future<VideoDownloadBackendTarget> Function() _backendTarget;

  /// 就绪的后端名 `embedded` / `qbittorrent`，null = 本机没配好下载后端
  /// （`DownloadCenterHost.readyVideoDownloadBackend`，与下载页「添加任务」同一判据）。
  final String? Function() _readyBackend;

  /// 视频任务的落地来源：用户在本机选的默认受管视频来源；null = 一个都没有。
  final Future<int?> Function() _targetSourceId;
  final VideoResourceRegistry? Function() _resourceRegistry;
  final VideoDownloadSubscriptionService? Function() _subscriptionService;

  /// 编辑订阅时目标库的判据：是不是一个可用的受管视频来源（与下载页目标库下拉同一份）。
  final Future<bool> Function(int sourceId) _isManagedVideoSource;

  /// 后端配置档（任务行 `backendProfileId`）的下载路径映射：没有管线时删任务文件，按
  /// 任务自己那台后端的映射解释它记下的路径（`DownloadCenterHost.downloadPathMappingsForProfile`）。
  final List<VideoDownloadPathMapping> Function(String? profileId)
  _pathMappings;

  /// 本机能否把非视频域下载按域入库（有发现导入执行器）。
  final bool discoveryImportSupported;

  /// 订阅面：互联 `/api/subscriptions`、订阅页按钮与桌面控制通道共用这一份；
  /// 与代下载共享同一组闭包，registry / service 每次现取。
  AppSubscriptionHost get subscriptions => AppSubscriptionHost._(this);

  bool get _supported => _pipeline() != null && _readyBackend() != null;

  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'supported': _supported,
    'backend': _readyBackend() ?? 'none',
    'kinds': <String>[
      'video',
      if (discoveryImportSupported) ...kHostDownloadDiscoveryKinds,
    ],
  };

  @override
  FushiDatabase get jobsDatabase => _database();

  @override
  VideoDownloadPipelineService? get jobsPipeline => _pipeline();

  @override
  Future<String> add(HostDownloadAddRequest request) async {
    final VideoDownloadPipelineService pipeline = requireJobsPipeline;
    if (_readyBackend() == null) {
      throw const VideoDownloadPipelineActionRequired(
        'no torrent backend configured on this host',
      );
    }
    final String? discoveryKind = request.discoveryKind;
    DiscoveryMediaKind? kind;
    if (discoveryKind != null) {
      if (!discoveryImportSupported ||
          !kHostDownloadDiscoveryKinds.contains(discoveryKind)) {
        throw ArgumentError('this host does not import "$discoveryKind"');
      }
      kind = DiscoveryMediaKind.values.byName(discoveryKind);
    }
    int? sourceId = request.targetSourceId;
    if (sourceId != null) {
      // 目标库只对视频任务有意义；给了就必须是一个可用的受管视频来源（与下载页目标库
      // 下拉同一份判据）。
      if (kind != null) {
        throw ArgumentError('a target library only applies to video tasks');
      }
      if (!await _isManagedVideoSource(sourceId)) {
        throw ArgumentError('no such managed video source: $sourceId');
      }
    } else if (kind == null) {
      sourceId = await _targetSourceId();
      if (sourceId == null) {
        throw const VideoDownloadPipelineActionRequired(
          'no managed video source on this host',
        );
      }
    }
    // 后端没配好（[VideoDownloadBackendUnavailable]）原样上抛：操作层的下载域映射表
    // （`downloadCtlFailure`）把它换成 409 `action_required`。
    final VideoDownloadBackendTarget target = await _backendTarget();
    return pipeline.enqueueManual(
      request.toEnqueueRequest(
        backendTarget: target,
        discoveryKind: kind,
        targetSourceId: sourceId,
      ),
    );
  }

  @override
  Future<bool> deleteJob(String jobId, {bool? deleteFiles}) async {
    // [deleteFiles] 是调用方在删除确认框里的显式勾选（BUG-3437），按字面执行。
    // 缺省（旧客户端不带参数）**不删磁盘文件**：host 是用户自己的机器，任务表是本机
    // 全表（含 host 主人自己加的任务），没问过就把主人已经下载好的文件删了是不可接受的。
    // 无头 `fushi_server` 那边整台机器本就是为对端服务的，缺省语义不同。
    final bool effective = deleteFiles ?? false;
    final VideoDownloadPipelineService? pipeline = _pipeline();
    if (pipeline != null) {
      await pipeline.deleteJob(jobId, deleteFiles: effective);
      return effective;
    }
    // 没有管线（下载后端没配好 / 还没起来）：与下载页任务面板同一条退路，只删持久化
    // 任务（与它记下的文件）。
    final FushiDatabase db = _database();
    final VideoDownloadJobRow? job = await db.getVideoDownloadJob(jobId);
    if (job == null) return effective;
    await deletePersistedVideoDownloadJob(
      database: db,
      job: job,
      deleteFiles: effective,
      pathMappings: _pathMappings(job.backendProfileId),
      // 没有管线就问不了后端：任务行记着的种子如实报「可能还在」。
      backendTorrent: kVideoDownloadNoPipelineTorrentFate,
    );
    return effective;
  }
}

/// 每次调用都按当下的 registry / service 重建一份 [PipelineSubscriptionHost]：
/// 它自身无状态（订阅行全在 DB），而 app 的下载 runtime 会随设置变更整体重建，
/// 缓存实例只会拿着一个已 dispose 的 service。registry 没起来时用空 registry
/// 顶上——能力位如实报 supported=false、provider 清单为空，列表 / 启停 / 删除 /
/// 编辑只碰 DB 照常可用。
///
/// 这是本机订阅操作的**唯一入口**：订阅页（`video_download_subscriptions_panel.dart`）、
/// 桌面控制通道与互联 `/api/subscriptions`（engine `subscription_ops.dart` 的同一份操作）
/// 都只调这里，不各自写库，
/// 语义才不会分叉（守卫 `test/ops/ctl_ui_action_facade_coverage_guard_test.dart`）。
class AppSubscriptionHost implements HostSubscriptionHost {
  const AppSubscriptionHost._(this._owner);

  final AppDownloadHost _owner;

  PipelineSubscriptionHost get _delegate => PipelineSubscriptionHost(
    db: _owner._database(),
    registry:
        _owner._resourceRegistry() ??
        VideoResourceRegistry(const <VideoResourceProvider>[]),
    backendTarget: _owner._backendTarget,
    targetSourceId: () async {
      final int? id = await _owner._targetSourceId();
      if (id == null) {
        throw const VideoDownloadPipelineActionRequired(
          'no managed video source on this host',
        );
      }
      return id;
    },
    backendName: _owner._readyBackend() ?? 'none',
    service: _owner._supported ? _owner._subscriptionService() : null,
    releaseSeedsOutsideTarget: _owner
        ._pipeline()
        ?.releaseSubscriptionSeedsOutsideTarget,
    isTargetSource: _owner._isManagedVideoSource,
  );

  @override
  Future<Map<String, Object?>> capability() => _delegate.capability();

  @override
  Future<List<VideoDownloadSubscriptionRow>> list() => _delegate.list();

  @override
  Future<Map<String, Map<String, int>>> itemCounts() => _delegate.itemCounts();

  @override
  Future<T> atomicWrite<T>(
    Future<T> Function(HostSubscriptionHost host) write,
  ) => _delegate.atomicWrite(write);

  @override
  Future<VideoDownloadSubscriptionRow> create(
    HostSubscriptionCreateRequest request, {
    bool insertOnly = false,
  }) => _delegate.create(request, insertOnly: insertOnly);

  @override
  Future<void> setEnabled(String subscriptionId, bool enabled) =>
      _delegate.setEnabled(subscriptionId, enabled);

  @override
  Future<void> checkNow(String? subscriptionId) =>
      _delegate.checkNow(subscriptionId);

  @override
  Future<void> delete(String subscriptionId) =>
      _delegate.delete(subscriptionId);

  @override
  Future<List<VideoDownloadSubscriptionItemRow>> items(String subscriptionId) =>
      _delegate.items(subscriptionId);

  @override
  SubscriptionProviderCatalog providerCatalog() => _delegate.providerCatalog();

  @override
  Future<bool> acceptsTargetSource(int sourceId) =>
      _delegate.acceptsTargetSource(sourceId);

  @override
  Future<VideoDownloadSubscriptionRow> update(
    String subscriptionId,
    VideoDownloadSubscriptionRuleEdit edit,
  ) => _delegate.update(subscriptionId, edit);
}
