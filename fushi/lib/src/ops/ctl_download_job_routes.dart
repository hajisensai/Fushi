/// data 域控制通道：下载任务（CLI `fushi_cli dl`，命令见
/// `packages/fushi_cli/lib/src/commands/data_commands.dart`）。
///
/// 声明在 `packages/fushi_cli/lib/src/ops/specs/download_ops.dart`（[DownloadOpMount.app]），
/// 实现与撤销在 engine 的 `download_ops.dart`——无头服务端 admin 与互联 `/api/downloads`
/// 挂的是同一份（架构重构 C3）。这里只注入 app 的任务门面：
///
/// - 本机（[_LocalDownloadFacade]）：管线任务走 [DownloadCenterHost.appDownloadHost]（互联 host 收
///   对端任务、下载页按钮背后的同一个对象），`direct:` 前缀的任务走下载中心的直链队列
///   （[_DirectDownloadFacade]）；新建按目标形态分流（磁链 / 本机 `.torrent` / http 直链），
///   没给 `device` 的磁链 / 种子任务按「下载执行设备」偏好可能落到互联 host；
/// - 互联 host（`device` = hostId / 地址 / 设备名）：[RemoteDownloadOpFacade]。
///
/// 另有只在本机管线上的任务操作（声明见
/// `packages/fushi_cli/lib/src/ops/specs/download_job_ops.dart`）：「改名 / 移动」（CLI
/// `fushi_cli dl relocate <jobId> (--to <目录> | --file <下标> --name <新名>)`，背后是
/// [VideoDownloadPipelineService.relocateJob]）与「边下边播」（CLI
/// `fushi_cli dl import-early <jobId>`，背后是
/// [VideoDownloadPipelineService.importWhileDownloading]），与同一张任务表上的其余操作
/// 同一道下载中心门。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show VideoDownloadJobRow;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/torrent/download_relocate_service.dart'
    show RelocateOutcome, RelocateStatus;
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/sync/downloads/download_failures.dart';
import 'package:fushi_engine/sync/downloads/download_ops.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/discovery/direct_link_download.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi/src/ops/ctl_download_support.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 下载任务操作（路由由 [FushiOp.route] 派生，挂在 `buildDomainOpRoutes` 下）。
List<FushiOp> buildDownloadJobOps(OpContext context) => <FushiOp>[
  ...buildDownloadOps(DownloadOpMount.app, appDownloadOpHost(context)),
  ...buildDownloadJobPipelineOpsFor(
    () => context.appModel.downloadCenter.full.videoDownloadPipelineService,
    availability: context.gates.downloadCenter,
  ),
];

/// app 这一面注入 engine 下载操作的宿主（门面、落点清单、下载中心门）。下载任务操作与
/// 别处新建下载任务的操作（发现页入队的撤销，[downloadJobAddUndo]）用同一份。
DownloadOpHost appDownloadOpHost(OpContext context) => DownloadOpHost(
  facade: (String? device, {required bool forAdd, required bool undoable}) =>
      _facadeFor(context.appModel, device, forAdd: forAdd, undoable: undoable),
  targets: () => ctlDownloadTargets(context.appModel),
  availability: context.gates.downloadCenter,
);

/// 按 `device` 选门面：null / `local` = 本机；其余解析到一台在线、宣告代下载能力的互联
/// host（解析不到 404）。新建任务没给 `device` 时由本机门面按执行设备偏好决定。
/// [undoable]（[DownloadOpHost.facade]）：选中的互联 host 做不到条件撤销就在这里拒绝。
Future<DownloadOpFacade> _facadeFor(
  AppModel appModel,
  String? device, {
  required bool forAdd,
  required bool undoable,
}) async {
  if (device == null || device == 'local') {
    return _LocalDownloadFacade(
      appModel,
      followExecutionPreference: forAdd && device == null,
      undoable: undoable,
    );
  }
  final CtlDownloadDevice resolved = await resolveCtlDownloadDevice(
    appModel,
    device,
  );
  return switch (resolved) {
    CtlDownloadDeviceRemote() => RemoteDownloadOpFacade.forCall(
      resolved,
      undoable: undoable,
    ),
    CtlDownloadDeviceLocal() => _LocalDownloadFacade(
      appModel,
      followExecutionPreference: false,
      undoable: undoable,
    ),
  };
}

/// 本机门面：管线任务 + 直链队列，按任务 id 前缀（`direct:`）分流。
class _LocalDownloadFacade implements DownloadOpFacade {
  _LocalDownloadFacade(
    this._appModel, {
    required this.followExecutionPreference,
    required this.undoable,
  }) : _pipeline = HostDownloadOpFacade(
         _appModel.downloadCenter.full.appDownloadHost,
         device: 'local',
       ),
       _direct = _DirectDownloadFacade(_appModel);

  final AppModel _appModel;

  /// 新建磁链 / 种子任务时按「下载执行设备」偏好（与下载页添加任务同一解析）。
  final bool followExecutionPreference;

  /// 这次调用要撤销凭据：新建任务按偏好落到互联 host 时照样要求它能条件撤销。
  final bool undoable;

  final HostDownloadOpFacade _pipeline;
  final _DirectDownloadFacade _direct;

  /// 新建任务按偏好落到了互联 host：之后的回包（设备名、`remote`）与释放都归它。
  RemoteDownloadOpFacade? _delegate;

  @override
  String get device => _delegate?.device ?? 'local';

  @override
  bool get remote => _delegate != null;

  @override
  Future<Map<String, Object?>> capability() => _pipeline.capability();

  /// 上锁（未解锁）作品的下载照列、照样能管，只遮掉是哪部：任务归进了上锁的合集，或标题就是
  /// 上锁作品的。
  Future<Map<String, Object?> Function(Map<String, Object?> wire)>
  _mask() async {
    final CtlLockedWorks locked = await CtlLockedWorks.load(_appModel.database);
    if (!locked.visibility.hidesAnything) {
      return (Map<String, Object?> wire) => wire;
    }
    final Set<String> hidden = <String>{
      for (final VideoDownloadJobRow row in await _pipeline.host.listJobs())
        if (row.collectionId case final int id
            when locked.visibility.hidesCollection(id))
          row.jobId,
    };
    return (Map<String, Object?> wire) => locked.row(
      wire,
      hidden: hidden.contains(wire['jobId']),
      keep: const <String>{'mediaKind'},
    );
  }

  Future<Map<String, Object?>> _masked(
    Future<Map<String, Object?>> wire,
  ) async => (await _mask())(await wire);

  @override
  Future<List<Map<String, Object?>>> listJobs() async => <Map<String, Object?>>[
    ...await _pipeline.listJobs(),
    // 直链队列（下载页「直链下载」分区）的任务并进同一张表，id 带 `direct:` 前缀。
    ...await _direct.listJobs(),
  ].map(await _mask()).toList();

  @override
  Future<Map<String, Object?>> getJob(String id) =>
      _masked(_isDirect(id) ? _direct.getJob(id) : _pipeline.getJob(id));

  @override
  Future<Map<String, Object?>> details(String id) =>
      _masked(_isDirect(id) ? _direct.details(id) : _pipeline.details(id));

  @override
  Future<List<Map<String, Object?>>> subtitles(String id) async {
    if (_isDirect(id)) return _direct.subtitles(id);
    final bool hidden = (await getJob(id))['locked'] == true;
    final List<Map<String, Object?>> rows = await _pipeline.subtitles(id);
    if (!hidden) return rows;
    final CtlLockedWorks locked = await CtlLockedWorks.load(_appModel.database);
    return <Map<String, Object?>>[
      for (final Map<String, Object?> row in rows)
        locked.row(row, hidden: true, keep: const <String>{'subtitleId'}),
    ];
  }

  @override
  Future<Map<String, Object?>> add(Map<String, Object?> values) async {
    final String target = '${values[DownloadOps.target.name]}';
    final CtlDownloadTargetKind kind = classifyDownloadTarget(target);
    // http(s) 直链只进本机直链队列，不看执行设备偏好。
    if (kind == CtlDownloadTargetKind.url) return _direct.add(values);
    if (followExecutionPreference) {
      final CtlDownloadDevice device = await resolveCtlDownloadDevice(
        _appModel,
        null,
      );
      if (device is CtlDownloadDeviceRemote) {
        final RemoteDownloadOpFacade remoteFacade =
            RemoteDownloadOpFacade.forCall(device, undoable: undoable);
        _delegate = remoteFacade;
        return remoteFacade.add(values);
      }
    }
    final Map<String, Object?> wire = <String, Object?>{...values}
      ..remove(DownloadOps.target.name);
    if (kind == CtlDownloadTargetKind.magnet) {
      wire[DownloadOps.magnetHashOnly.name] = target;
    } else {
      await _readTorrentFile(target, wire);
    }
    return _pipeline.add(wire);
  }

  /// 本机 `.torrent`：读成 base64 交给同一份新建校验；没给标题时取种子里的名字，
  /// 再退到文件名。
  static Future<void> _readTorrentFile(
    String path,
    Map<String, Object?> wire,
  ) async {
    if (!p.isAbsolute(path) || !await File(path).exists()) {
      throw CtlFailure.notFound('种子文件不存在：$path');
    }
    final Uint8List bytes = await File(path).readAsBytes();
    if (wire[DownloadOps.title.name] == null) {
      final String? name;
      try {
        name = inspectTorrentMetainfo(bytes).suggestedName;
      } on TorrentMetainfoException catch (e) {
        throw CtlFailure.badRequest('不是有效的 .torrent 文件：${e.message}');
      }
      wire[DownloadOps.title.name] = name ?? p.basenameWithoutExtension(path);
    }
    wire[DownloadOps.torrent.name] = base64Encode(bytes);
  }

  @override
  Future<void> cancel(String id) =>
      _isDirect(id) ? _direct.cancel(id) : _pipeline.cancel(id);

  @override
  Future<void> retry(String id) =>
      _isDirect(id) ? _direct.retry(id) : _pipeline.retry(id);

  @override
  Future<Map<String, Object?>> resume(String id) =>
      _masked(_isDirect(id) ? _direct.resume(id) : _pipeline.resume(id));

  @override
  Future<Map<String, Object?>> setPriority(String id, int priority) => _masked(
    _isDirect(id)
        ? _direct.setPriority(id, priority)
        : _pipeline.setPriority(id, priority),
  );

  /// 与下载页任务面板「删除」同一路径：本机缺省保留已下载文件（BUG-3437）。
  @override
  Future<DownloadDeleteOutcome> delete(String id, {bool? deleteFiles}) =>
      _isDirect(id)
      ? _direct.delete(id, deleteFiles: deleteFiles)
      : _pipeline.delete(id, deleteFiles: deleteFiles ?? false);

  @override
  Future<void> reopen(String id) =>
      _isDirect(id) ? _direct.reopen(id) : _pipeline.reopen(id);

  @override
  Future<DownloadDeleteOutcome> discard(String id) =>
      _isDirect(id) ? _direct.discard(id) : _pipeline.discard(id);

  @override
  void release() => _delegate?.release();

  static bool _isDirect(String id) => parseDirectDownloadTaskId(id) != null;
}

/// 下载中心的直链队列（与下载页「直链下载」分区同一个实例，`AppModel` 懒建、app 生命周期
/// 常驻）：续传、自动重试、下完按内容类型自动入库。任务 id 带 `direct:` 前缀。
class _DirectDownloadFacade implements DownloadOpFacade {
  _DirectDownloadFacade(this._appModel);

  final AppModel _appModel;

  @override
  String get device => 'local';

  @override
  bool get remote => false;

  /// 不问库开没开：下载操作都要求宿主已就绪（`OpSpec.requiresReady`，入口按
  /// `isInitialised` 判），而 `isInitialised` 只在这一代库开好、偏好装载完后置 true，
  /// 在库开始关的同一个同步段里置 false（`DatabaseSession.onConnectionClosing`），
  /// 所以**进入处理器那一刻**一定有库。处理器之后每个 `await` 之间库仍可能被关
  /// （与原先在这里判库的写法同样存在检查与使用之间的时间差）；要根治须由操作
  /// 分发层在处理器执行期间持有这一代库会话的租约，统一解决，不在单个处理器里各判。
  DiscoveryDownloadQueue get _queue =>
      _appModel.discoveryHost.discoveryDownloadQueue;

  DiscoveryDownloadTask _task(String id) {
    final String taskId = parseDirectDownloadTaskId(id) ?? id;
    final DiscoveryDownloadTask? task = _queue.taskById(taskId);
    if (task != null) return task;
    throw CtlFailure.notFound('没有这个直链任务：$kCtlDirectDownloadIdPrefix$taskId');
  }

  @override
  Future<Map<String, Object?>> capability() async => const <String, Object?>{};

  @override
  Future<List<Map<String, Object?>>> listJobs() async => <Map<String, Object?>>[
    ..._queue.tasks.map(directDownloadTaskToWire),
  ];

  @override
  Future<Map<String, Object?>> getJob(String id) async =>
      directDownloadTaskToWire(_task(id));

  @override
  Future<Map<String, Object?>> details(String id) async =>
      throw const CtlFailure.badRequest('直链任务没有种子详情（dl get 查看进度）');

  @override
  Future<List<Map<String, Object?>>> subtitles(String id) async =>
      throw const CtlFailure.badRequest('直链任务没有字幕');

  @override
  Future<Map<String, Object?>> add(Map<String, Object?> values) async {
    final String target = '${values[DownloadOps.target.name]}';
    final List<String> torrentOnly = <String>[
      if (values[DownloadOps.source.name] != null) '--source',
      if (values[DownloadOps.subtitlePolicy.name] != null) '--subtitles',
      if (values[DownloadOps.files.name] != null) '--files',
      if (values[DownloadOps.addPriority.name] != null) '--priority',
      if (values[DownloadOps.year.name] != null) '--year',
      if (values[DownloadOps.metadataProvider.name] != null) '--provider',
    ];
    if (torrentOnly.isNotEmpty) {
      throw CtlFailure.badRequest(
        'http 直链不支持 ${torrentOnly.join('、')}（只用于磁链 / 种子任务）',
      );
    }
    if (Uri.tryParse(target)?.path.toLowerCase().endsWith('.torrent') ??
        false) {
      throw const CtlFailure.unsupported(
        '种子文件的 http 地址不能当直链下（会把 .torrent 当内容入库）；'
        '先下载种子文件再 dl add 本地 .torrent',
      );
    }
    final Object? mediaKind = values[DownloadOps.appMediaKind.name];
    final DiscoveryMediaKind kind = parseDirectDownloadKind(
      mediaKind is String ? mediaKind : null,
    );
    final Object? title = values[DownloadOps.title.name];
    final DiscoveryResourceItem item;
    try {
      item = buildDirectLinkDiscoveryItem(
        url: target,
        kind: kind,
        title: title is String ? title : null,
      );
    } on FormatException catch (e) {
      throw CtlFailure.badRequest(e.message);
    }
    final DiscoveryDownloadQueue queue = _queue;
    final bool added = queue.enqueue(
      item,
      destinationDir: await _appModel.discoveryHost.discoveryDownloadDirFor(
        kind,
      ),
    );
    final DiscoveryDownloadTask? task = queue.pendingTask(item);
    final String? jobId = task == null
        ? null
        : '$kCtlDirectDownloadIdPrefix${task.taskId}';
    if (!added || jobId == null) {
      throw CtlFailure.conflict('同一地址已在下载队列中${jobId == null ? '' : '：$jobId'}');
    }
    return <String, Object?>{
      ...directDownloadTaskToWire(task!),
      'jobId': jobId,
      'title': item.title,
      'kind': kind.name,
    };
  }

  /// 与下载页直链行「取消」同一入口：`.part` 保留，重试即续传。
  @override
  Future<void> cancel(String id) async => _queue.cancel(_task(id));

  @override
  Future<void> retry(String id) async {
    final DiscoveryDownloadTask task = _task(id);
    if (task.status != DiscoveryDownloadStatus.failed &&
        task.status != DiscoveryDownloadStatus.cancelled) {
      throw CtlFailure.conflict('只有失败 / 已取消的任务能重试（当前：${task.status.name}）');
    }
    _queue.retry(task);
  }

  @override
  Future<Map<String, Object?>> resume(String id) async =>
      throw const CtlFailure.badRequest('直链任务没有暂停态：已取消的直链用 dl retry 续传');

  @override
  Future<Map<String, Object?>> setPriority(String id, int priority) async =>
      throw const CtlFailure.badRequest('直链队列按添加顺序下载，没有优先级');

  /// 与下载页直链行「删除任务」同一入口（[DiscoveryDownloadQueue.remove]）：只摘行，
  /// `.part` 与已入库文件都不动——那边没有「连文件一起删」的语义。
  @override
  Future<DownloadDeleteOutcome> delete(String id, {bool? deleteFiles}) async {
    if (deleteFiles ?? false) {
      throw const CtlFailure.badRequest('直链任务只移除队列行，不支持 --delete-files');
    }
    _queue.remove(_task(id));
    return (
      deletedFiles: false,
      undeletedFiles: const <String>[],
      retainedTorrent: null,
      message: null,
    );
  }

  /// 撤销「取消」：直链没有暂停态，重试即续传。
  @override
  Future<void> reopen(String id) async {
    final DiscoveryDownloadTask task = _task(id);
    if (task.status != DiscoveryDownloadStatus.cancelled) {
      throw const CtlFailure.notFound('任务已被恢复');
    }
    _queue.retry(task);
  }

  /// 撤销「新建」：摘掉队列行（执行中的先掐断连接，[DiscoveryDownloadQueue.remove]）。
  @override
  Future<DownloadDeleteOutcome> discard(String id) async {
    final DiscoveryDownloadTask task = _task(id);
    if (task.status == DiscoveryDownloadStatus.done) {
      throw const CtlFailure.notFound('任务已完成');
    }
    _queue.remove(task);
    return (
      deletedFiles: false,
      undeletedFiles: const <String>[],
      retainedTorrent: null,
      message: null,
    );
  }

  @override
  void release() {}
}

/// 只在本机管线上的任务操作本体（「改名 / 移动」「边下边播」）：管线按回调注入；
/// null = 下载中心还没起（合规与模块门由 [availability] 先挡）。
List<FushiOp> buildDownloadJobPipelineOpsFor(
  VideoDownloadPipelineService? Function() pipeline, {
  OpAvailability Function()? availability,
}) => mapDownloadFailures(<FushiOp>[
  DownloadJobOps.relocate.bind(
    availability: availability,
    handler: (OpArgs args) async {
      final VideoDownloadPipelineService? service = pipeline();
      if (service == null) {
        throw const CtlFailure.unsupported('本机下载中心不可用或还没起来');
      }
      final String id = args.requiredText(DownloadJobOps.id);
      final VideoDownloadJobRelocation request = _relocationOf(args);
      // 管线拒绝（要用户先处理）按下载域的唯一一张表换码（[downloadCtlFailure]）。
      final RelocateOutcome outcome = await service.relocateJob(id, request);
      return switch (outcome.status) {
        RelocateStatus.success => <String, Object?>{
          'id': id,
          'status': 'relocated',
          'newPath': outcome.newPath,
          'libraryRows': outcome.rowsMigrated,
        },
        RelocateStatus.unchanged => <String, Object?>{
          'id': id,
          'status': 'unchanged',
        },
        // 引擎没动：磁盘与库都没变。
        RelocateStatus.engineFailed => throw CtlFailure(
          502,
          'engine_failed',
          '下载引擎没能改名 / 移动，磁盘与库都没动：${outcome.error ?? ''}',
        ),
        // 磁盘已经动了，库还指着旧路径：必须如实报告，不当成功。
        RelocateStatus.libraryFailed => throw CtlFailure(
          500,
          'library_failed',
          '文件已改名 / 移动到 ${outcome.newPath ?? ''}，但库仍指向旧路径：'
              '${outcome.error ?? ''}',
        ),
      };
    },
  ),
  DownloadJobOps.importEarly.bind(
    availability: availability,
    handler: (OpArgs args) async {
      final VideoDownloadPipelineService? service = pipeline();
      if (service == null) {
        throw const CtlFailure.unsupported('本机下载中心不可用或还没起来');
      }
      final String id = args.requiredText(DownloadJobOps.id);
      // 不满足判据、元数据没就绪、整理 / 入库失败都是管线拒绝，按下载域的唯一一张表
      // 换码（[downloadCtlFailure]）。
      final VideoDownloadEarlyImport outcome = await service
          .importWhileDownloading(id);
      return <String, Object?>{
        'id': id,
        'status': switch (outcome) {
          VideoDownloadEarlyImport.imported => 'imported',
          // 请求轮到前已下完：正常整理入库接手，不再提前入库。
          VideoDownloadEarlyImport.downloadFinished => 'downloadFinished',
        },
      };
    },
  ),
]);

/// 参数 → 请求：`moveTo` 与 `fileIndex + name` 恰好给一组。
VideoDownloadJobRelocation _relocationOf(OpArgs args) {
  final String? moveTo = args.text(DownloadJobOps.moveTo);
  final int? fileIndex = args.integer(DownloadJobOps.fileIndex);
  final String? name = args.text(DownloadJobOps.name);
  final bool rename = fileIndex != null || name != null;
  if ((moveTo != null) == rename) {
    throw const CtlFailure.badRequest(
      '要么给 moveTo（移动），要么给 fileIndex + name（改名）',
    );
  }
  if (moveTo != null) {
    // 目标目录由调用方原样给出（CLI 可能连着另一台设备，不替这台设备解析相对路径）：
    // 只认这台设备上的绝对路径。
    if (!p.isAbsolute(moveTo)) {
      throw CtlFailure.badRequest('moveTo 要是这台设备上的绝对路径：$moveTo');
    }
    return VideoDownloadJobMove(p.normalize(moveTo));
  }
  if (fileIndex == null || name == null) {
    throw const CtlFailure.badRequest('改名要同时给 fileIndex 与 name');
  }
  // 当前种子内路径由管线向后端现取：调用方只给下标与新名字。
  return VideoDownloadJobRename(fileIndex: fileIndex, newRelativePath: name);
}
