/// data 域控制通道：下载任务的执行设备解析、互联 host 上的任务门面
/// （[RemoteDownloadOpFacade]），以及 `dl targets` 的落点清单。
///
/// 下载操作本身（参数、回包、撤销）是 engine `download_ops.dart` 的同一份实现（服务端
/// admin 与互联 `/api/downloads` 也挂它），app 只注入门面：本机的在
/// `ctl_download_job_routes.dart`，互联 host 的在这里——交给互联 host 走对话框远端分支
/// 同一个 [InterconnectDownloadClient]，「执行设备」偏好的解析复用 [resolveDownloadExecution]。
library;

import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/media/downloads/download_execution_target.dart';
import 'package:fushi/src/ops/ctl_download_wire.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show MediaSourceRow;
import 'package:fushi_engine/sync/downloads/download_failures.dart'
    show DownloadUndoUnsupportedByHost;
import 'package:fushi_engine/sync/downloads/download_ops.dart';
import 'package:fushi_engine/sync/host_identity.dart' show HostIdentityBook;
import 'package:fushi_engine/sync/downloads/host_download_host.dart'
    show
        HostDownloadAddRequest,
        hostDownloadAddRequestOf,
        kHostDownloadDeleteFilesParamCapability;

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart'
    show InterconnectHostFailure;
import 'package:fushi/src/sync/interconnect_host_failure_text.dart';
import 'package:fushi/src/sync/interconnect_download_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';

/// 执行设备的解析结果：本机，或某台宣告了代下载能力的互联 host。
sealed class CtlDownloadDevice {
  const CtlDownloadDevice();
}

class CtlDownloadDeviceLocal extends CtlDownloadDevice {
  const CtlDownloadDeviceLocal();
}

class CtlDownloadDeviceRemote extends CtlDownloadDevice {
  const CtlDownloadDeviceRemote(this.target, this.client);

  final HostDownloadTarget target;

  /// 由 [resolveCtlDownloadDevice] 自建、归本结果所有：用完 [release]。
  final InterconnectDownloadClient client;

  /// 用完即调（`try/finally`）：关掉 [client] 的通道与连接。
  void release() => client.close();
}

/// `--device`：缺省按「下载执行设备」偏好（与下载页添加任务同一解析，偏好指向的
/// host 连不上时**不**静默退回本机）；`local` = 本机；其余按 hostId / 地址 / 设备名
/// 在宣告代下载能力的 host 里找。
Future<CtlDownloadDevice> resolveCtlDownloadDevice(
  AppModel appModel,
  String? selector,
) async {
  final SyncRepository repo = SyncRepository(appModel.database);
  final InterconnectDownloadClient client = InterconnectDownloadClient(
    repo: repo,
  );
  // 走 Remote 时 client 交给结果（调用方 release）；其余出口在这里关掉。
  try {
    final CtlDownloadDevice device = await _resolveCtlDownloadDeviceWith(
      appModel,
      repo,
      client,
      selector,
    );
    if (device is! CtlDownloadDeviceRemote) client.close();
    return device;
  } on Object {
    client.close();
    rethrow;
  }
}

Future<CtlDownloadDevice> _resolveCtlDownloadDeviceWith(
  AppModel appModel,
  SyncRepository repo,
  InterconnectDownloadClient client,
  String? selector,
) async {
  if (selector == null) {
    final DownloadExecutionResolution execution =
        await resolveDownloadExecution(appModel, client: client);
    return switch (execution) {
      DownloadExecutionLocal() => const CtlDownloadDeviceLocal(),
      DownloadExecutionRemote(:final HostDownloadTarget target) =>
        CtlDownloadDeviceRemote(target, client),
      DownloadExecutionUnreachable(
        :final String label,
        :final InterconnectHostFailure failure,
        :final int? statusCode,
      ) =>
        throw CtlFailure.conflict(
          '下载执行设备「$label」不可用'
          '（${interconnectHostFailureText(failure, statusCode: statusCode)}）；'
          '用 --device local 改在本机下，或 dl targets 查看可用设备',
        ),
    };
  }
  if (selector == 'local') return const CtlDownloadDeviceLocal();
  final HostDownloadTarget? target = matchDownloadHost(
    await client.probeAll(),
    await repo.getHostIdentityBook(),
    selector,
  );
  if (target == null) {
    throw CtlFailure.notFound(
      '没有可代下载的 host：$selector（dl targets 查看；host 要在线且开了下载后端）',
    );
  }
  return CtlDownloadDeviceRemote(target, client);
}

/// 任务操作的 `device`：null / `local` = 本机任务（返回 null）；其余必须解析到一台
/// 在线、宣告代下载能力的 host。与下载页「远端任务」段同一套客户端。
Future<CtlDownloadDeviceRemote?> resolveCtlRemoteJobDevice(
  AppModel appModel,
  String? selector,
) async {
  if (selector == null || selector == 'local') return null;
  final CtlDownloadDevice device = await resolveCtlDownloadDevice(
    appModel,
    selector,
  );
  return device is CtlDownloadDeviceRemote ? device : null;
}

/// 远端请求失败 → 422（带 host 名，错误先抹凭据）。
Future<T> mapCtlHostErrors<T>(
  HostDownloadTarget target,
  Future<T> Function() body,
) async {
  try {
    return await body();
  } on HostDownloadException catch (e) {
    throw CtlFailure.rejected(
      'host「${target.label}」拒绝了操作：${redactCtlSecrets('$e')}',
    );
  }
}

/// 在远端任务表里找 [jobId]（远端协议没有单条查询，与任务段一样整表拉）。
Future<HostDownloadJob> requireCtlHostJob(
  CtlDownloadDeviceRemote remote,
  String jobId,
) async {
  final List<HostDownloadJob> jobs = await mapCtlHostErrors(
    remote.target,
    () => remote.client.listJobs(remote.target),
  );
  for (final HostDownloadJob job in jobs) {
    if (job.jobId == jobId) return job;
  }
  throw CtlFailure.notFound('host「${remote.target.label}」上没有这个任务：$jobId');
}

/// 互联 host 上的任务门面（`dl … --device <host>`；新建任务时也可能来自「下载执行
/// 设备」偏好）：与下载页「远端任务」段同一套客户端、同一组动作判据。远端代下载协议
/// 只有列表 / 新建（磁链）/ 字幕 / 取消 / 重试 / 删除，继续 / 优先级 / 详情明确拒绝。
/// 门面持有自建的客户端，[release] 时关掉。
class RemoteDownloadOpFacade
    implements DownloadOpFacade, RemoteDownloadRestore {
  @override
  Future<OpUndoOutcome> restoreLifecycle(
    String id,
    DownloadRestoreAction action, {
    int? createdAt,
  }) async {
    if (!_target.conditionalRestore) {
      // 记账时这台 host 还支持、之后被降级：没有条件命令就不撤，不退成「先读再写」。
      return OpUndoOutcome.failed(
        DownloadUndoUnsupportedByHost(_target.label).message,
      );
    }
    final Map<String, dynamic> reply = await mapCtlHostErrors(
      _target,
      () => _client.restore(_target, id, action, createdAt: createdAt),
    );
    final String? message = reply['message'] as String?;
    return switch (reply['restoreStatus']) {
      'done' => OpUndoOutcome.done(message),
      'partial' => OpUndoOutcome.partial(message),
      'superseded' => OpUndoOutcome.superseded(message),
      _ => OpUndoOutcome.failed(message ?? '远端未返回撤销结果'),
    };
  }

  RemoteDownloadOpFacade._(this._remote);

  /// 为一次调用建门面。[undoable]（[DownloadOpHost.facade]）：这次调用要撤销凭据，而
  /// 这台 host 没有条件撤销命令（能力位 `conditionalRestore` 缺失的旧版本）时在这里拒绝
  /// ——任何请求发出之前——并关掉 [remote] 的连接。
  factory RemoteDownloadOpFacade.forCall(
    CtlDownloadDeviceRemote remote, {
    required bool undoable,
  }) {
    if (undoable && !remote.target.conditionalRestore) {
      remote.release();
      throw DownloadUndoUnsupportedByHost(remote.target.label);
    }
    return RemoteDownloadOpFacade._(remote);
  }

  final CtlDownloadDeviceRemote _remote;

  HostDownloadTarget get _target => _remote.target;
  InterconnectDownloadClient get _client => _remote.client;

  @override
  String get device => _target.label;

  @override
  bool get remote => true;

  static const CtlFailure _localOnly = CtlFailure.badRequest(
    '互联 host 上的任务只支持 ls / get / subtitles / cancel / retry / rm'
    '（远端协议没有这项操作）',
  );

  Future<HostDownloadJob> _job(String id) => requireCtlHostJob(_remote, id);

  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'supported': true,
    'backend': _target.backend,
    'kinds': _target.kinds,
    kHostDownloadDeleteFilesParamCapability: _target.deleteFilesParam,
  };

  @override
  Future<List<Map<String, Object?>>> listJobs() async => <Map<String, Object?>>[
    for (final HostDownloadJob job in await mapCtlHostErrors(
      _target,
      () => _client.listJobs(_target),
    ))
      hostDownloadJobToWire(job, device: _target.label),
  ];

  @override
  Future<Map<String, Object?>> getJob(String id) async =>
      hostDownloadJobToWire(await _job(id), device: _target.label);

  @override
  Future<Map<String, Object?>> details(String id) => throw _localOnly;

  @override
  Future<List<Map<String, Object?>>> subtitles(String id) async {
    await _job(id);
    return mapCtlHostErrors(_target, () => _client.subtitles(_target, id));
  }

  /// 与对话框远端分支同一入口：host 只收磁链（不收 `.torrent`、目标库、优先级、字幕
  /// 策略、作品身份——远端协议客户端没有这几项，硬塞只会被静默丢掉）。
  @override
  Future<Map<String, Object?>> add(Map<String, Object?> values) async {
    final String target = '${values[DownloadOps.target.name]}';
    switch (classifyDownloadTarget(target)) {
      case CtlDownloadTargetKind.url:
        throw const CtlFailure.badRequest('http 直链只能在本机下（直链队列不经互联 host）');
      case CtlDownloadTargetKind.torrentFile:
        throw CtlFailure.badRequest(
          '交给互联 host「${_target.label}」只能用磁链（.torrent 用 --device local 在本机下）',
        );
      case CtlDownloadTargetKind.magnet:
        break;
    }
    final List<String> unsupported = <String>[
      if (values[DownloadOps.source.name] != null) '--source',
      if (values[DownloadOps.addPriority.name] != null) '--priority',
      if (values[DownloadOps.subtitlePolicy.name] != null) '--subtitles',
      if (values[DownloadOps.year.name] != null) '--year',
      if (values[DownloadOps.metadataProvider.name] != null)
        '--provider / --external-id',
    ];
    if (unsupported.isNotEmpty) {
      throw CtlFailure.badRequest(
        '交给互联 host 的任务不支持 ${unsupported.join('、')}（由 host 按它的默认值处理）',
      );
    }
    final HostDownloadAddRequest request = hostDownloadAddRequestOf(
      <String, Object?>{...values, DownloadOps.magnetHashOnly.name: target}
        ..remove(DownloadOps.target.name),
    );
    if (!_target.supportsKind(request.discoveryKind)) {
      throw CtlFailure.rejected(
        'host「${_target.label}」不收这类内容：${request.discoveryKind}',
      );
    }
    final String jobId;
    try {
      jobId = await _client.addMagnet(
        _target,
        magnetUri: target,
        title: request.title,
        mediaKind: request.mediaKind,
        discoveryKind: request.discoveryKind,
      );
    } on HostDownloadException catch (e) {
      throw CtlFailure.rejected(
        'host「${_target.label}」拒绝了任务：${redactCtlSecrets('$e')}',
      );
    }
    return <String, Object?>{'jobId': jobId, 'title': request.title};
  }

  /// 远端任务卡同一判据：只有未结束的任务有「取消」。
  @override
  Future<void> cancel(String id) async {
    final HostDownloadJob job = await _job(id);
    if (hostDownloadJobFinished(job)) {
      throw CtlFailure.conflict('任务已结束，不能取消（当前：${job.lifecycle}）');
    }
    await mapCtlHostErrors(_target, () => _client.cancel(_target, id));
  }

  @override
  Future<void> retry(String id) async {
    final HostDownloadJob job = await _job(id);
    if (!hostDownloadJobRetryable(job)) {
      throw CtlFailure.conflict('只有失败 / 需要处理的任务能重试（当前：${job.lifecycle}）');
    }
    await mapCtlHostErrors(_target, () => _client.retry(_target, id));
  }

  @override
  Future<Map<String, Object?>> resume(String id) => throw _localOnly;

  @override
  Future<Map<String, Object?>> setPriority(String id, int priority) =>
      throw _localOnly;

  /// 远端任务卡同一判据：只有已结束的任务有「删除」。host 宣告 deleteFilesParam 时
  /// `--delete-files` 按字面生效（不给 = 保留文件，与下载页勾选框同义，BUG-3437）；老 host
  /// 不认这个参数，给了就明确拒绝，不给则按它的历史缺省。
  @override
  Future<DownloadDeleteOutcome> delete(String id, {bool? deleteFiles}) async {
    final bool wanted = deleteFiles ?? false;
    final bool supported = _target.deleteFilesParam;
    if (wanted && !supported) {
      throw CtlFailure.rejected(
        'host「${_target.label}」版本较旧，不支持选择是否删除文件（--delete-files）；'
        '不加这个参数时按它的缺省处理：Fushi app 当 host 保留文件、无头 fushi_server 连数据一起删',
      );
    }
    final HostDownloadJob job = await _job(id);
    if (!hostDownloadJobFinished(job)) {
      throw CtlFailure.conflict('任务还没结束，先 dl cancel（当前：${job.lifecycle}）');
    }
    final DownloadDeleteOutcome reply = await mapCtlHostErrors(
      _target,
      () => _client.delete(_target, id, deleteFiles: supported ? wanted : null),
    );
    // host 删了任务但有遗留（文件被占用没删掉 BUG-5864 / 种子没能从它的下载后端
    // 摘掉）：原样转述它的回包。
    if (!downloadDeleteOutcomeComplete(reply)) return reply;
    return (
      // 老 host：删不删由它决定、这里分不出是哪种 → null，如实说明。
      deletedFiles: supported ? wanted : null,
      undeletedFiles: const <String>[],
      retainedTorrent: null,
      message: supported
          ? '已删除 host「${_target.label}」上的任务'
                '${wanted ? '，并删除了已下载文件' : '，已下载文件保留'}'
          : '已删除 host「${_target.label}」上的任务。这台 host 版本较旧，'
                '文件去留由它决定：Fushi app 当 host 保留文件，无头 fushi_server 连下载数据一起删除',
    );
  }

  /// 远端协议没有暂停态：撤销「取消」= 重试（host 续传）。
  @override
  Future<void> reopen(String id) =>
      mapCtlHostErrors(_target, () => _client.retry(_target, id));

  @override
  Future<DownloadDeleteOutcome> discard(String id) async {
    final HostDownloadJob job = await _job(id);
    if (!hostDownloadJobFinished(job)) {
      await mapCtlHostErrors(_target, () => _client.cancel(_target, id));
    }
    final bool supported = _target.deleteFilesParam;
    return mapCtlHostErrors(
      _target,
      () => _client.delete(_target, id, deleteFiles: supported ? true : null),
    );
  }

  @override
  void release() => _remote.release();
}

/// `dl targets`：视频任务可投的目标库 + 当前执行设备偏好 + 在线且能代下载的 host。
Future<Map<String, Object?>> ctlDownloadTargets(AppModel appModel) async {
  final SyncRepository repo = SyncRepository(appModel.database);
  final HostIdentityBook<FushiClientUrl> paired = await repo
      .getHostIdentityBook();
  final List<MediaSourceRow> sources = await appModel.downloadCenter
      .getManagedVideoDownloadSources();
  final int? defaultId =
      (await appModel.downloadCenter.full.defaultVideoDownloadSource())?.id;
  final String executionUrl = appModel.prefsRepo.downloadExecutionHostUrl;
  final InterconnectDownloadClient client = InterconnectDownloadClient(
    repo: repo,
  );
  final List<HostDownloadTarget> hosts;
  try {
    hosts = await client.probeAll();
  } finally {
    client.close();
  }
  return <String, Object?>{
    'localBackend':
        appModel.downloadCenter.full.readyVideoDownloadBackend ?? 'none',
    'executionDevice': executionUrl.isEmpty ? 'local' : executionUrl,
    'sources': <Map<String, Object?>>[
      for (final MediaSourceRow s in sources)
        downloadSourceToWire(s, isDefault: s.id == defaultId),
    ],
    'hosts': <Map<String, Object?>>[
      for (final HostDownloadTarget h in hosts) downloadHostToWire(h, paired),
    ],
  };
}
