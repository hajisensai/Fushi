import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256File;
import 'package:fushi_core/fushi_core.dart'
    show
        EpubBookRow,
        FushiPairedPeerRow,
        kLegacySchemaBridgeAppVersion,
        kLegacySchemaBridgeReleaseUrl,
        NotEnoughSpaceException,
        ReceivedDeviceBackup,
        ReceivedDeviceBackupGroup,
        isDeviceBackupKey,
        isScheduledRestorePointId,
        kMinSupportedSchemaVersion,
        RestorePoint,
        VideoBookRow;
import 'package:fushi_engine/media/video/video_book_repository.dart'
    show VideoBookRepository;
import 'package:fushi_engine/sync/interconnect_device_name.dart'
    show resolveInterconnectDeviceName;
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi_engine/sync/sync_backend_type.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/downloads/download_execution_target.dart'
    show reconcileDownloadExecutionHostAfterReassign;
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/settings/created_file_undo.dart';
import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_controller.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_schedule.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_settings.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_status.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_actions.dart';
import 'package:fushi/src/sync/auto_backup/received_device_backups.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_catalog.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/backup_archive_name.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/interconnect_link_pairing.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart'
    show withoutInterconnectHost;
import 'package:fushi/src/sync/manual_sync_ui.dart'
    show runManualSyncWithFeedback;
import 'package:fushi/src/sync/sync_conflict_decider.dart'
    show SyncConflictPolicy, SyncConflictPolicyDecider;
import 'package:fushi/src/sync/sync_auto_trigger.dart'
    show
        ManualSyncOutcome,
        SyncAssetChannelScope,
        SyncChannel,
        enabledSyncChannelBackends,
        lastFullSweepOutcome,
        syncAssetChannelScopeOf,
        syncInProgress,
        syncModuleGate;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show
        // 设置页导出的默认分类集是唯一真相源，CLI 复用而不抄一份。
        // ignore: invalid_use_of_visible_for_testing_member
        defaultBackupExportCategories,
        BackupImportMode,
        BackupImportPreset,
        DataRootMigrationPlan,
        DataRootMigrationPrecheckFailure,
        DataRootMigrationRunOutcome,
        interconnectPairFailureMessage,
        planDataRootMigration,
        restorePointUiFlowsFor,
        runBackupImportFlowForFile,
        runDataRootMigration,
        runInterconnectLinkPairingFlow;

/// data 域控制通道路由（CLI 侧命令见 `packages/fushi_cli/lib/src/commands/data_commands.dart`）。
///
/// 每条路由只做「门控 + 参数解析 + 调 app 既有入口 + 白名单出参」，业务都在
/// 原服务里：备份 [BackupService] / [BackupRestoreService]、同步
/// [runManualSyncWithFeedback]、媒体服务器 [MediaServerConfig.buildBrowser]、互联 [FushiSyncServerController]、存储
/// [StorageUsageService]。
List<CtlRoute> buildDataCtlRoutes(OpContext context) {
  final _CtlDataTasks tasks = _CtlDataTasks();
  return <CtlRoute>[
    ..._backupRoutes(context, tasks),
    ..._syncRoutes(context),
    ..._mediaServerRoutes(context),
    ..._peerRoutes(context),
    ..._storageRoutes(context, tasks),
  ];
}

/// 控制通道发起、在后台跑的长任务的最近一次结局（`backup status` /
/// `storage migrate-status` 读）。进度本身在 [AppModel] 上（与 app 内遮罩 / 进度条同一
/// 真相源），这里只补「终端发起的那一次最后怎样了」——任务结束后 app 侧状态会被清掉。
class _CtlDataTasks {
  Map<String, Object?>? lastBackup;
  Map<String, Object?>? lastMigration;
}

/// 破坏性动作在 app 侧的第二道门：body / query 必须带 `confirm: true`。
void _requireConfirm(CtlCall call, String what) {
  if (call.optBool('confirm') != true) {
    throw CtlFailure.badRequest('$what 需要确认（confirm: true）');
  }
}

/// 需要界面（确认框 / 提示）的动作：主窗口带到前台，返回全局 navigator 的 context。
Future<BuildContext> _uiContext(OpContext context) async {
  await context.focusMainWindow();
  final BuildContext? ui = context.navigator?.context;
  if (ui == null || !ui.mounted) {
    throw const CtlFailure.conflict('主界面还没就绪，稍后再试');
  }
  return ui;
}

/// 不能 await 的界面流程（等用户点确认）：在后台跑，异常只进日志，不让它变成
/// 未捕获错误。
void _runDetached(String label, Future<Object?> Function() body) {
  unawaited(
    Future<Object?>.sync(body).catchError((Object error, StackTrace stack) {
      debugPrint('ctl[$label] failed: $error\n$stack');
      return null;
    }),
  );
}

// ── 还原点 / 自动备份（docs/specs/2026-11-25-auto-backup-restore-points.md）──

/// 还原点与自动备份的操作实现（声明见
/// `packages/fushi_cli/lib/src/ops/specs/restore_point_ops.dart`，CLI 是 `fushi_cli backup points` / `received` / `received-export` / `received-delete` /
/// `point-restore` / `auto` / `auto-run`）。
List<FushiOp> buildRestorePointOps(OpContext context) {
  return <FushiOp>[
    // 列出全部还原点（更新前 / 回滚前 / 定时 / 操作前，加覆盖前快照与检查数据库的备份）。
    RestorePointOps.list.bind(
      handler: (OpArgs args) async => <String, Object?>{
        'points': <Map<String, Object?>>[
          for (final RestorePointEntry e in _restorePointEntries(
            context.appModel,
          ))
            _restorePointEntryToWire(e),
        ],
      },
    ),
    // 本机当互联 host 时别的设备复制过来的备份，按设备分组（本机自己的设备键不在里面）。
    RestorePointOps.receivedList.bind(
      handler: (OpArgs args) async {
        final ReceivedDeviceBackups received = await _receivedDeviceBackups(
          context.appModel,
        );
        return <String, Object?>{
          'root': received.inbox.root,
          'devices': <Map<String, Object?>>[
            for (final ReceivedDeviceBackupGroup g in await received.list())
              receivedDeviceBackupGroupToWire(g, received.inbox.root),
          ],
        };
      },
    ),
    // 导出收到的一份备份：把那份 zip 复制到本机给定位置（不覆盖）。与还原点页的导出同一份 zip，界面版
    // 只多一步另存为 / 分享面板。撤销删掉它写出的文件。
    RestorePointOps.receivedExport.bind(
      handler: (OpArgs args) async {
        final String device = args.requiredText(RestorePointOps.receivedDevice);
        final String id = args.requiredText(RestorePointOps.receivedExportId);
        final String to = args.requiredText(RestorePointOps.receivedExportTo);
        // 参数先于 app 校验（键 / id / 路径来自终端）。
        if (!isDeviceBackupKey(device)) {
          throw CtlFailure.badRequest('不是设备键：$device');
        }
        if (!isScheduledRestorePointId(id)) {
          throw CtlFailure.badRequest('不是备份 id：$id');
        }
        if (!p.isAbsolute(to)) {
          throw CtlFailure.badRequest('导出位置要是绝对路径：$to');
        }
        final ReceivedDeviceBackups received = await _receivedDeviceBackups(
          context.appModel,
        );
        final File? written;
        try {
          written = await received.copyArchiveTo(device, id, to);
        } on ArgumentError catch (e) {
          throw CtlFailure.badRequest('${e.name ?? 'device'}：${e.message}');
        } on PathExistsException catch (e) {
          throw CtlFailure.conflict('已存在，不覆盖：${e.path}');
        } on FileSystemException catch (e) {
          throw CtlFailure.rejected('写不进去：${e.path ?? to}（${e.message}）');
        }
        if (written == null) {
          throw CtlFailure.notFound('没有这份备份（或还没传完）：$device/$id');
        }
        // 撤销凭据：写出那一刻的内容摘要（只有要撤销的调用才算，大 zip 不白读一遍）。
        final OpUndoReceipt? receipt = args.undoReceipt;
        if (receipt != null) {
          receipt.data['digest'] = await ffcSha256File(written.path);
        }
        return <String, Object?>{
          'device': device,
          'id': id,
          'path': written.path,
          'bytes': await written.length(),
        };
      },
      undo: _exportedFileUndo(),
    ),
    // 删收到的备份：给了 id 删那一份，否则删那台设备的全部。删了撤销不了，要用户表态。
    RestorePointOps.receivedDelete.bind(
      handler: (OpArgs args) async {
        final String device = args.requiredText(RestorePointOps.receivedDevice);
        final String? id = args.text(RestorePointOps.receivedId);
        // 参数先于 app 校验（键 / id 来自终端）。
        if (!isDeviceBackupKey(device)) {
          throw CtlFailure.badRequest('不是设备键：$device');
        }
        if (id != null && !isScheduledRestorePointId(id)) {
          throw CtlFailure.badRequest('不是备份 id：$id');
        }
        final ReceivedDeviceBackups received = await _receivedDeviceBackups(
          context.appModel,
        );
        final bool deleted;
        try {
          deleted = id == null
              ? await received.deleteDevice(device)
              : await received.deleteCopy(device, id);
        } on ArgumentError catch (e) {
          throw CtlFailure.badRequest('${e.name ?? 'device'}：${e.message}');
        }
        if (!deleted) {
          throw CtlFailure.notFound(
            id == null ? '没有这台设备的备份：$device' : '没有这份备份：$device/$id',
          );
        }
        return <String, Object?>{
          'device': device,
          'id': ?id,
          'deleted': true,
          'message': id == null ? '已删除设备 $device 的全部备份' : '已删除备份 $device/$id',
        };
      },
      gates: <OpParam, OpGateRule>{
        RestorePointOps.receivedConfirm: OpGateRule(
          refusal: () =>
              const CtlFailure.badRequest('删除收到的备份 需要确认（confirm: true）'),
        ),
      },
    ),
    // 自动备份的设置与状态（与设置页状态行同源）。
    RestorePointOps.autoStatus.bind(
      handler: (OpArgs args) async {
        final AppModel appModel = context.appModel;
        final AutoBackupSettings settings = appModel.autoBackup.settings;
        final AutoBackupStatus status = appModel.autoBackup.status.value;
        final List<RestorePoint> kept = appModel.autoBackup.scheduledPoints(
          settings,
        );
        return <String, Object?>{
          'interval': settings.interval.name,
          'preferredMinuteOfDay': ?settings.preferredMinuteOfDay,
          'categories': <String>[
            for (final BackupCategory c in settings.categories) c.name,
          ],
          'srsMedia': settings.includeSrsMedia,
          'folder': appModel.autoBackup.scheduledStore(settings).root,
          'running': appModel.autoBackup.running,
          'lastResult': ?status.lastResult?.name,
          'lastSuccessAt': ?status.lastSuccessMs,
          'lastSuccessBytes': ?status.lastSuccessBytes,
          'lastError': ?status.lastError,
          if (status.missingData.isNotEmpty) 'missingData': status.missingData,
          'overdue': isAutoBackupOverdue(
            settings: settings,
            now: DateTime.now(),
            lastSatisfied: status.lastSatisfied,
          ),
          'kept': kept.length,
          'keptBytes': kept.fold<int>(
            0,
            (int sum, RestorePoint point) => sum + point.totalBytes,
          ),
          // 副本（用户文件夹 / 云端 / 服务器）的复制状态：目标只是短键（不含句柄 / 凭据）。
          'cloudCopies': settings.cloudCopies,
          'serverCopies': settings.serverCopies,
          if (status.mirror.toJson().isNotEmpty)
            'folderCopy': status.mirror.toJson(),
          if (status.cloud.toJson().isNotEmpty)
            'cloudCopy': status.cloud.toJson(),
          if (status.server.toJson().isNotEmpty)
            'serverCopy': status.server.toJson(),
        };
      },
    ),
    // 立即自动备份：与设置页「立即备份」同一个 [AutoBackupController.backUpNow]（不看到期、不因
    // 没变化跳过）。已有备份在跑时 409。撤销删掉它建的那个还原点。
    RestorePointOps.autoRun.bind(
      handler: (OpArgs args) async {
        final AppModel appModel = context.appModel;
        if (appModel.backupExportActive || appModel.autoBackup.running) {
          throw const CtlFailure.conflict('已有一个备份在进行中');
        }
        final AutoBackupOutcome outcome = await appModel.autoBackup.backUpNow();
        if (outcome == AutoBackupOutcome.busy) {
          throw const CtlFailure.conflict('已有一个备份在进行中，或正在恢复数据');
        }
        final AutoBackupStatus status = appModel.autoBackup.status.value;
        if (outcome == AutoBackupOutcome.failed) {
          throw CtlFailure.rejected(
            '自动备份失败：${redactCtlSecrets(status.lastError ?? '')}',
          );
        }
        final RestorePoint? point = outcome == AutoBackupOutcome.created
            ? appModel.autoBackup
                  .scheduledPoints()
                  .where((RestorePoint p) => p.id == status.lastSuccessPointId)
                  .firstOrNull
            : null;
        return <String, Object?>{
          'outcome': outcome.name,
          'id': ?point?.id,
          'path': ?point?.directory,
          'createdAtMs': ?point?.createdAtMs,
          'bytes': ?point?.totalBytes,
        };
      },
      undo: _createdRestorePointUndo(context),
    ),
    // 从还原点恢复：fill = 只补缺合并（已有的行不动），replace = 先拍操作前还原点再整体换回。
    // 两种都关库、走全屏遮罩并重启，与还原点页同一套动作；需要用户表态（与恢复备份同一道门）。
    RestorePointOps.restore.bind(
      handler: (OpArgs args) async {
        final String id = args.requiredText(RestorePointOps.restoreId);
        final String mode = args.requiredText(RestorePointOps.restoreMode);
        final AppModel appModel = context.appModel;
        if (appModel.backupExportActive) {
          throw const CtlFailure.conflict('备份导出进行中，先等它结束');
        }
        final RestorePointEntry? entry = _restorePointEntries(
          appModel,
        ).where((RestorePointEntry e) => e.id == id).firstOrNull;
        if (entry == null) throw CtlFailure.notFound('没有这个还原点：$id');
        if (mode == 'fill') {
          if (!entry.canFillIn) {
            throw const CtlFailure.rejected('这个还原点不能补回内容（版本不兼容或没有主库副本）');
          }
          await _uiContext(context);
          _runDetached(
            'backup.restore-point.fill',
            () => fillInFromRestorePoint(
              appModel,
              entry,
              restorePointUiFlowsFor(appModel),
            ),
          );
        } else {
          // mode 的取值（fill / replace）由声明的 enumValues 在进实现之前校验过。
          if (!entry.canReplace) {
            throw const CtlFailure.rejected('这个还原点不能用来替换（版本不兼容或不是还原点）');
          }
          await _uiContext(context);
          // 查锁、钉住目标点、拍操作前还原点：任何一步不成都在动任何东西之前抛出，同步等到
          // 这一步，失败直接回终端。
          final RestorePointReplaceTicket ticket;
          try {
            ticket = await prepareRestorePointReplace(appModel, entry);
          } on RestorePointBusyException {
            throw const CtlFailure.conflict('备份导出进行中，先等它结束');
          } on NotEnoughSpaceException {
            throw const CtlFailure.rejected(
              '存储空间不够，没拍成替换前的还原点，什么都没替换（not_enough_space）',
            );
          }
          _runDetached(
            'backup.restore-point.replace',
            () => runRestorePointReplace(
              appModel,
              ticket,
              restorePointUiFlowsFor(appModel),
            ),
          );
        }
        return <String, Object?>{
          'ok': true,
          'started': true,
          'id': id,
          'mode': mode,
          'message': '已开始恢复，完成后 app 会自动重启',
        };
      },
      gates: <OpParam, OpGateRule>{
        RestorePointOps.restoreConfirm: OpGateRule(
          refusal: () =>
              const CtlFailure.badRequest('从还原点恢复 需要确认（confirm: true）'),
        ),
      },
    ),
  ];
}

/// 「立即自动备份」的撤销：删掉它建的那个还原点目录（目录已不在 / 不是还原点 = superseded）。
/// 导出收到的备份写出的那个文件：撤销就删掉它。凭据是写出那一刻的内容摘要（处理器写进
/// 回执），删前先原子移走再核验（[removeCreatedFileIfCurrent]）：之后被替换的同名文件、
/// 期间新建的同名文件都保留。
OpUndo _exportedFileUndo() => OpUndo(
  ownedFields: const <String>{'file'},
  record: (OpArgs call, Map<String, Object?> before, Object? result) {
    final Object? path = result is Map ? result['path'] : null;
    return OpUndoRecord(
      payload: <String, Object?>{
        'path': path is String ? path : null,
        'digest': call.undoReceipt?.data['digest'],
      },
      after: path is String ? path : null,
    );
  },
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final Object? path = payload['path'];
    if (path is! String) return const OpUndoOutcome.superseded('这次没有写出文件');
    final Object? digest = payload['digest'];
    if (digest is! String) return const OpUndoOutcome.failed('没有导出文件凭据');
    if (!fields.contains('file')) return const OpUndoOutcome.superseded();
    try {
      return await removeCreatedFileIfCurrent(File(path), digest)
          ? const OpUndoOutcome.done()
          : const OpUndoOutcome.superseded('导出的文件已不在或已改变，已保留');
    } on FileSystemException catch (error) {
      return OpUndoOutcome.failed(error.toString());
    }
  }),
);

OpUndo _createdRestorePointUndo(OpContext context) => OpUndo(
  record: (OpArgs call, Map<String, Object?> before, Object? result) {
    final Object? path = result is Map ? result['path'] : null;
    return OpUndoRecord(
      payload: <String, Object?>{
        'path': path,
        if (result is Map) ...<String, Object?>{
          'id': result['id'],
          'createdAtMs': result['createdAtMs'],
          'bytes': result['bytes'],
        },
      },
      after: path is String ? path : null,
    );
  },
  ownedFields: const <String>{'scheduledRestorePoint'},
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!fields.contains('scheduledRestorePoint')) {
      return const OpUndoOutcome.superseded();
    }
    if (payload['path'] is! String) {
      return const OpUndoOutcome.superseded('这次没有新建还原点');
    }
    final AppModel app = context.appModel;
    final Object? lock = app.beginBackupExport();
    if (lock == null) return const OpUndoOutcome.failed('备份或恢复正在进行中');
    try {
      // 只从当前定时还原点目录重新解析，不接受凭据里的任意目录。
      final RestorePoint? point = app.autoBackup
          .scheduledPoints()
          .where(
            (RestorePoint p) =>
                p.id == payload['id'] &&
                p.directory == payload['path'] &&
                p.createdAtMs == payload['createdAtMs'] &&
                p.totalBytes == payload['bytes'],
          )
          .firstOrNull;
      if (point == null) return const OpUndoOutcome.superseded('还原点已改变');
      app.autoBackup.scheduledStore().delete(point);
      return const OpUndoOutcome.done();
    } finally {
      app.endBackupExport(lock);
    }
  }),
);

// ── 备份 ─────────────────────────────────────────────────────────────

/// 与设置页「导出备份」同一份构造（[AppModel.createBackupService]）：按树打包的内容
/// （词典、书、有声书、字体、游戏封面……）由 [BackupArchiveTree] 从存储区域登记表派生。
BackupService _backupServiceFor(AppModel appModel) =>
    appModel.createBackupService();

/// 还原点一行的 wire 形态（`restore-points` 列表）。
Map<String, Object?> _restorePointEntryToWire(RestorePointEntry e) =>
    <String, Object?>{
      'id': e.id,
      'kind': e.kindName,
      'createdAt': e.createdAt.millisecondsSinceEpoch,
      'bytes': e.sizeBytes,
      'path': e.path,
      'schema': ?e.schema,
      'appVersion': ?e.point?.appVersion,
      'reason': ?e.point?.reason,
      'categories': ?e.point?.categories,
      'srsMedia': ?e.point?.includesSrsMedia,
      'canFillIn': e.canFillIn,
      'canReplace': e.canReplace,
    };

/// 当前的全部还原点（含自定义文件夹里的定时还原点与存量整库副本）。
List<RestorePointEntry> _restorePointEntries(AppModel appModel) {
  final String? folder = appModel.autoBackup.settings.effectiveFolder(
    supportsCustomFolder: autoBackupSupportsCustomFolder,
  );
  return listRestorePointEntries(
    dbDirectory: appModel.databaseDirectory.path,
    extraRoots: <String>[?folder],
  );
}

/// 本机当互联 host 时收到的别的设备的备份（与还原点页「从其他设备收到的备份」同一个收件箱；本机
/// 设备键与写进还原点元数据的同源）。
///
/// 本机设备键查不出来（同步库读不了等）时回 503 + 安全的错误码 `device_identity_unavailable`（原文只进日志）：
/// 不知道哪个是本机就不能保证不列 / 不删本机自己的副本。
Future<ReceivedDeviceBackups> _receivedDeviceBackups(AppModel appModel) async {
  final String ownKey;
  try {
    ownKey = (await appModel.autoBackup.host.deviceIdentity()).id;
  } catch (e, st) {
    debugPrint('ctl[backup.received] device identity unavailable: $e\n$st');
    throw const CtlFailure(
      503,
      'device_identity_unavailable',
      '查不出本机的设备标识，稍后再试',
    );
  }
  return ReceivedDeviceBackups.forApp(
    databaseDirectory: appModel.databaseDirectory.path,
    ownDeviceKey: ownKey,
  );
}

/// 收到的一台设备的 wire 形态：[ReceivedDeviceBackupGroup.toJson] 加上盘上位置。
@visibleForTesting
Map<String, Object?> receivedDeviceBackupGroupToWire(
  ReceivedDeviceBackupGroup group,
  String inboxRoot,
) => <String, Object?>{
  ...group.toJson(),
  'path': p.join(inboxRoot, group.deviceKey),
  'copies': <Map<String, Object?>>[
    for (final ReceivedDeviceBackup c in group.copies)
      <String, Object?>{
        ...c.toJson(),
        'path': c.point.directory,
        'archive': ?c.point.archivePath,
      },
  ],
};

/// ctl 备份导出的类别里去掉「要先升级才能导出」的（[BackupContentSummary.needsUpgrade]，目前只有复习：本机只有协议 3
/// 的复习库、还没迁移成新代时打不开，整份导出会失败）。
///
/// - [categories] 为 null（`all`）或 [named] 为 false（缺省类别）：从要导出的类别里拿掉它们，记进 `skipped`，其余照常；
/// - [named]（调用方显式点名了类别）且点名了要先升级的类别：抛 [CtlFailure.rejected]，不出半份包、也不悄悄少一类。
///
/// 只在要导出的类别里有复习时才调 [summarize]（`needsUpgrade` 只会是复习，别的类别不必为它整机数一遍）。
@visibleForTesting
Future<({Set<BackupCategory>? categories, Set<BackupCategory> skipped})>
dropBackupCategoriesNeedingUpgrade({
  required Set<BackupCategory>? categories,
  required bool named,
  required Future<BackupContentSummary> Function() summarize,
}) async {
  final Set<BackupCategory> requested =
      categories ?? BackupCategory.values.toSet();
  if (!requested.contains(BackupCategory.srs)) {
    return (categories: categories, skipped: const <BackupCategory>{});
  }
  final Set<BackupCategory> blocked = (await summarize()).needsUpgrade
      .intersection(requested);
  if (blocked.isEmpty) {
    return (categories: categories, skipped: const <BackupCategory>{});
  }
  if (named) {
    throw CtlFailure.rejected(
      '这些类别要先在 app 里升级才能备份：'
      '${blocked.map((BackupCategory c) => c.name).join(', ')}'
      '（本机复习库还是旧格式）；不点名它们可以照常备份其余类别',
    );
  }
  return (categories: requested.difference(blocked), skipped: blocked);
}

Future<Map<String, Object?>> _backupFileToWire(File file) async {
  final BackupMeta? meta = await BackupRestoreService.validateBackup(file.path);
  return <String, Object?>{
    'path': file.path,
    'name': p.basename(file.path),
    'bytes': await file.length(),
    'valid': meta != null,
    if (meta != null) ...backupMetaToWire(meta),
  };
}

List<CtlRoute> _backupRoutes(
  OpContext context,
  _CtlDataTasks tasks,
) => <CtlRoute>[
  // 列出某目录下的备份包（文件名口径 = isBackupArchiveName，与存储页 / 导出前
  // 清扫同一判据），逐个读包内 meta。
  CtlRoute.get('/api/admin/backups', (CtlCall call) async {
    final String dir = call.requireString('dir');
    if (!p.isAbsolute(dir)) {
      throw CtlFailure.badRequest('dir 必须是绝对路径：$dir');
    }
    final Directory directory = Directory(dir);
    if (!await directory.exists()) throw CtlFailure.notFound('目录不存在：$dir');
    final List<File> files = <File>[
      await for (final FileSystemEntity e in directory.list(followLinks: false))
        if (e is File && isBackupArchiveName(p.basename(e.path))) e,
    ]..sort((File a, File b) => a.path.compareTo(b.path));
    return <String, Object?>{
      'dir': dir,
      'backups': <Map<String, Object?>>[
        for (final File file in files) await _backupFileToWire(file),
      ],
    };
  }),
  CtlRoute.get('/api/admin/backups/info', (CtlCall call) async {
    final String path = call.requireString('path');
    if (!await File(path).exists()) throw CtlFailure.notFound('文件不存在：$path');
    final BackupMeta? meta = await BackupRestoreService.validateBackup(path);
    if (meta == null) throw const CtlFailure.rejected('不是有效的 Fushi 备份包');
    final BackupContentSummary summary =
        await BackupRestoreService.summarizeBackupFile(path);
    return <String, Object?>{
      'path': path,
      'bytes': await File(path).length(),
      ...backupMetaToWire(meta),
      'newerThanApp': meta.isFromNewerApp(
        context.appModel.database.schemaVersion,
      ),
      'counts': backupSummaryToWire(summary),
    };
  }),
  // 创建备份：与设置页导出同一个 [BackupService.createBackup]，区别只在落点——
  // 设置页先打到临时目录再弹「另存为」，CLI 已经给了路径，直接写过去。
  // `books` / `videos` = 设置页导出框里「只备份选中的书 / 视频」（bookKeys /
  // videoKeys）；`wait: false` 时后台打包，进度与结局用 `backup status` 查。
  CtlRoute.post('/api/admin/backups', (CtlCall call) async {
    final AppModel appModel = context.appModel;
    if (appModel.backupExportActive) {
      throw const CtlFailure.conflict('已有一个备份导出在进行中');
    }
    final BackupService service = _backupServiceFor(appModel);
    final String output = call.requireString('output');
    final String outputPath = resolveBackupOutputPath(
      output,
      isDirectory: await Directory(output).exists(),
      defaultFilename: service.defaultFilename(),
    );
    if (await File(outputPath).exists()) {
      throw CtlFailure.conflict('文件已存在，不覆盖：$outputPath');
    }
    if (!await Directory(p.dirname(outputPath)).exists()) {
      throw CtlFailure.notFound('目录不存在：${p.dirname(outputPath)}');
    }
    final bool all = call.optBool('all') ?? false;
    final Set<BackupCategory>? explicit = parseBackupCategories(
      call.stringList('categories'),
    );
    Set<BackupCategory>? categories = all
        ? null
        // ignore: invalid_use_of_visible_for_testing_member
        : (explicit ?? defaultBackupExportCategories());
    final Set<String> bookKeys = call.stringList('books').toSet();
    final Set<String> videoKeys = call.stringList('videos').toSet();
    if (bookKeys.isNotEmpty &&
        categories != null &&
        !categories.contains(BackupCategory.books)) {
      throw const CtlFailure.badRequest('--book 要和 books 分类一起用');
    }
    if (videoKeys.isNotEmpty &&
        categories != null &&
        !categories.contains(BackupCategory.videos)) {
      // 视频文件不在默认分类里（太大）；点名了视频就是要带上它们。
      if (explicit != null) {
        throw const CtlFailure.badRequest('--video 要和 videos 分类一起用');
      }
      categories = <BackupCategory>{...categories, BackupCategory.videos};
    }
    for (final String key in bookKeys) {
      final EpubBookRow? row = await appModel.database.getEpubBook(key);
      if (row == null) throw CtlFailure.notFound('没有这本书：$key');
    }
    final VideoBookRepository videos = VideoBookRepository(appModel.database);
    for (final String key in videoKeys) {
      final VideoBookRow? row = await videos.getByBookUid(key);
      if (row == null) throw CtlFailure.notFound('没有这个视频：$key');
    }
    // 本机复习库还没升级成新代时（打不开、数不了），缺省 / all 的导出跳过复习、其余照常，与设置页导出框一致；
    // 显式点名 srs 才明确报错（G7-5b 复核）。
    final ({Set<BackupCategory>? categories, Set<BackupCategory> skipped})
    resolved = await dropBackupCategoriesNeedingUpgrade(
      categories: categories,
      named: explicit != null,
      summarize: service.summarizeLiveContent,
    );
    final Set<BackupCategory>? finalCategories = resolved.categories;
    final bool wait = call.optBool('wait') ?? true;
    // 上面的检查与这里之间有 await：拿锁失败（这期间别的导出 / 自动备份拿走了）照样 409。
    final Object? exportLock = appModel.beginBackupExport();
    if (exportLock == null) {
      throw const CtlFailure.conflict('已有一个备份导出在进行中');
    }
    final int exportId = DateTime.now().microsecondsSinceEpoch;
    Future<Map<String, Object?>> export() async {
      final FileStat stat;
      final String digest;
      List<String> skippedDictionaries = const <String>[];
      final BackupMeta meta;
      try {
        meta = await service.createBackup(
          outputPath,
          categories: finalCategories,
          bookKeys: bookKeys.isEmpty ? null : bookKeys,
          videoKeys: videoKeys.isEmpty ? null : videoKeys,
          onProgress: appModel.reportBackupExportProgress,
          onDictionariesSkipped: (List<String> names) =>
              skippedDictionaries = names,
        );
        // 打包服务在写失败时清理半成品。读凭据失败不能删除已经写完的归档。
        final File archive = File(outputPath);
        stat = await archive.stat();
        digest = await ffcSha256File(outputPath);
        final FileStat checked = await archive.stat();
        if (checked.type != FileSystemEntityType.file ||
            checked.size != stat.size ||
            checked.modified != stat.modified) {
          throw const CtlFailure.conflict('导出文件在校验期间被修改，已保留');
        }
      } finally {
        appModel.endBackupExport(exportLock);
      }
      return <String, Object?>{
        'path': outputPath,
        'bytes': stat.size,
        'modifiedUs': stat.modified.microsecondsSinceEpoch,
        'digest': digest,
        'exportId': exportId,
        'categories': finalCategories == null
            ? <String>[
                for (final BackupCategory c in BackupCategory.values) c.name,
              ]
            : <String>[for (final BackupCategory c in finalCategories) c.name],
        if (bookKeys.isNotEmpty) 'books': bookKeys.toList(),
        if (videoKeys.isNotEmpty) 'videos': videoKeys.toList(),
        if (resolved.skipped.isNotEmpty)
          'skippedCategories': <Map<String, Object?>>[
            for (final BackupCategory c in resolved.skipped)
              <String, Object?>{'category': c.name, 'reason': 'needsUpgrade'},
          ],
        'skippedDictionaries': skippedDictionaries,
        ...backupMetaToWire(meta),
      };
    }

    if (wait) return export();
    tasks.lastBackup = <String, Object?>{
      'state': 'running',
      'path': outputPath,
      'startedAt': DateTime.now().millisecondsSinceEpoch,
    };
    _runDetached('backup.create', () async {
      try {
        tasks.lastBackup = <String, Object?>{
          'state': 'completed',
          ...await export(),
        };
      } catch (e) {
        tasks.lastBackup = <String, Object?>{
          'state': 'failed',
          'path': outputPath,
          'error': redactCtlSecrets('$e'),
        };
        rethrow;
      }
      return null;
    });
    return <String, Object?>{
      'ok': true,
      'started': true,
      'exportId': exportId,
      'path': outputPath,
      'message': '已开始打包备份（backup status 查看进度）',
    };
  }),
  // 备份导出进度（与设置页导出共用 AppModel 上的同一个进度源）+ 终端最近一次后台导出的结局。
  CtlRoute.get('/api/admin/backups/status', (CtlCall call) async {
    final AppModel appModel = context.appModel;
    return <String, Object?>{
      'active': appModel.backupExportActive,
      'progress': ?appModel.backupExportProgress.value,
      'last': ?tasks.lastBackup,
    };
  }),
  // 恢复备份：交给 app 既有的导入编排 [runBackupImportFlowForFile]（校验 → 确认框
  // 选覆盖 / 合并与分类 → 关库导入 → 自动重启）。
  //
  // 没给模式：照旧在 app 里弹确认框，由用户选。给了 mode（CLI `--merge` /
  // `--replace`）：以 [BackupImportPreset] 跳过确认框——此时的最终确认就是 CLI 的
  // `--yes` + 这里的 `confirm: true`（与 `dl rm` 等破坏性命令同一套双门），校验 /
  // 版本检查 / 遮罩 / 重启一步不少。预设时版本检查在这里先做一遍，失败直接回
  // 终端，而不是只在 app 里弹一条终端看不到的提示。
  CtlRoute.post('/api/admin/backups/restore', (CtlCall call) async {
    _requireConfirm(call, '恢复备份');
    final String path = call.requireString('path');
    final BackupImportPreset? preset = parseBackupImportPreset(
      mode: call.optString('mode'),
      categories: call.stringList('categories'),
      importSettings: call.optBool('importSettings') ?? false,
    );
    if (!await File(path).exists()) throw CtlFailure.notFound('文件不存在：$path');
    final AppModel appModel = context.appModel;
    if (appModel.backupExportActive) {
      throw const CtlFailure.conflict('备份导出进行中，先等它结束');
    }
    if (preset != null) {
      final BackupMeta? meta = await BackupRestoreService.validateBackup(path);
      if (meta == null) throw const CtlFailure.rejected('不是有效的 Fushi 备份包');
      if (meta.formatVersion > kBackupFormatVersion) {
        throw CtlFailure.rejected(
          '备份来自更新版本的 Fushi（备份格式 ${meta.formatVersion}），先升级 app',
        );
      }
      if (meta.schemaVersion > appModel.database.schemaVersion) {
        throw CtlFailure.rejected(
          '备份来自更新版本的 Fushi（schema ${meta.schemaVersion}），先升级 app',
        );
      }
      if (meta.schemaVersion > 0 &&
          meta.schemaVersion < kMinSupportedSchemaVersion) {
        throw CtlFailure.rejected(
          '备份来自旧版 Hibiki 或早期版本（schema ${meta.schemaVersion}），本版本'
          '已无法直接导入；先装 Fushi v$kLegacySchemaBridgeAppVersion 导入一次再'
          '更新（$kLegacySchemaBridgeReleaseUrl）',
        );
      }
    }
    await _uiContext(context);
    _runDetached(
      'backup.restore',
      () => runBackupImportFlowForFile(
        appModel: appModel,
        filePath: path,
        preset: preset,
      ),
    );
    if (preset == null) {
      return <String, Object?>{
        'ok': true,
        'path': path,
        'message': '已在 Fushi 里打开恢复流程，请在确认框里选择覆盖或合并；完成后 app 会自动重启',
      };
    }
    final bool merge = preset.mode == BackupImportMode.merge;
    return <String, Object?>{
      'ok': true,
      'path': path,
      'mode': merge ? 'merge' : 'replace',
      'message': '已开始${merge ? '合并' : '覆盖'}恢复（进度在 Fushi 里显示），完成后 app 会自动重启',
    };
  }),
];

// ── 云同步 ───────────────────────────────────────────────────────────

List<CtlRoute> _syncRoutes(OpContext context) => <CtlRoute>[
  CtlRoute.get('/api/admin/sync', (CtlCall call) async {
    final SyncRepository repo = SyncRepository(context.appModel.database);
    final SyncBackendType selected = await repo.getBackendType();
    return <String, Object?>{
      // 两条通道各有自动同步开关（反馈 5nWEirdCs2）：autoSync = 云通道，
      // interconnectAutoSync = 互联通道。
      'autoSync': await repo.isAutoSyncEnabled(),
      'interconnectAutoSync': await repo.isInterconnectAutoSyncEnabled(),
      'interconnectEnabled': await repo.isInterconnectEnabled(),
      // 云备份通道总开关（关 = channels 里不出现云通道，凭据保留）。
      'cloudEnabled': await repo.isCloudSyncEnabled(),
      'running': syncInProgress.value,
      'lastFullSweep': syncOutcomeToWire(lastFullSweepOutcome.value),
      // 「立即同步」会跑的通道（与同步编排同一份枚举），`sync run <通道>` 认这些名。
      'channels': (await enabledSyncChannelBackends(
        repo,
      )).map(syncChannelToWire).toList(),
      'backends': <Map<String, Object?>>[
        for (final SyncBackendType type in SyncBackendType.values)
          syncBackendToWire(
            type: type,
            selected: type == selected,
            configured: await repo.hasStoredBackendConfig(type),
          ),
      ],
    };
  }),
  // 与设置页「立即同步」同一入口：缺省云通道 + 互联通道一起跑；`channels` 只跑
  // 指定的通道（[runManualFullSync] 的 onlyChannels）。鉴权失效的提示在 app 里出现。
  // 同步中途的冲突：缺省照旧在 app 里弹窗让用户选；带 `conflicts` 策略（keep-local /
  // keep-remote / newest / ask）时不弹窗，由 [SyncConflictPolicyDecider] 按策略落地，
  // `ask` 什么都不选、把冲突清单返回（并隐含 wait）。
  CtlRoute.post('/api/admin/sync/run', (CtlCall call) async {
    final Set<SyncAssetChannelScope>? only = parseSyncChannelScopes(
      call.stringList('channels'),
    );
    final String? policyRaw = call.optString('conflicts');
    final SyncConflictPolicy? policy = policyRaw == null
        ? null
        : SyncConflictPolicy.tryParse(policyRaw) ??
              (throw CtlFailure.badRequest(
                'conflicts 只能是 ${SyncConflictPolicy.values.map((SyncConflictPolicy p) => p.wire).join(' / ')}：$policyRaw',
              ));
    final SyncConflictPolicyDecider? decider = policy == null
        ? null
        : SyncConflictPolicyDecider(
            policy,
            tempDir: context.appModel.temporaryDirectory,
          );
    // 模块门（同步层唯一真值 [syncModuleGate]）：模块关着不开跑，说清楚原因，而不是
    // 让 detached 模式回一句 started 再静默以 moduleDisabled 收场。
    if (!syncModuleGate.isOpen) {
      throw const CtlFailure.rejected('「同步与备份」模块已关闭，先在设置 → 功能模块里打开');
    }
    if (syncInProgress.value) {
      throw const CtlFailure.conflict('已有同步在进行中');
    }
    final AppModel appModel = context.appModel;
    if (only != null) {
      // 指定了没启用的通道：说清楚，而不是让它静默以「没配置」收场。
      final Set<SyncAssetChannelScope> enabled = <SyncAssetChannelScope>{
        for (final SyncChannel channel in await enabledSyncChannelBackends(
          SyncRepository(appModel.database),
        ))
          syncAssetChannelScopeOf(channel),
      };
      final List<String> missing = <String>[
        for (final SyncAssetChannelScope s in only)
          if (!enabled.contains(s)) s.name,
      ];
      if (missing.isNotEmpty) {
        throw CtlFailure.rejected(
          '这些通道没有启用：${missing.join(', ')}（sync ls 查看可用通道）',
        );
      }
    }
    final BuildContext ui = await _uiContext(context);
    if (!ui.mounted) throw const CtlFailure.conflict('主界面还没就绪，稍后再试');
    final Future<ManualSyncOutcome> run = runManualSyncWithFeedback(
      context: ui,
      appModel: appModel,
      onlyChannels: only,
      conflictDecider: decider,
    );
    if (call.optBool('wait') != true && policy != SyncConflictPolicy.ask) {
      _runDetached('sync.run', () => run);
      return <String, Object?>{
        'ok': true,
        'started': true,
        if (policy != null) 'conflictPolicy': policy.wire,
      };
    }
    final ManualSyncOutcome outcome = await run;
    final bool unresolved = decider?.unresolved.isNotEmpty ?? false;
    return <String, Object?>{
      'ok': outcome == ManualSyncOutcome.completed && !unresolved,
      'outcome': outcome.name,
      'lastFullSweep': syncOutcomeToWire(lastFullSweepOutcome.value),
      if (decider != null) 'conflicts': decider.toJson(),
    };
  }),
];

// ── 媒体服务器 ───────────────────────────────────────────────────────

Future<MediaServerBrowser> _browserFor(OpContext context, String id) async {
  final AppModel appModel = context.appModel;
  final List<MediaServerConfig> configs = await SyncRepository(
    appModel.database,
  ).getMediaServers();
  // 与视频页「媒体服务器」分区同一构造（home_page `_loadMediaServerEntries`）。
  return resolveMediaServerConfig(configs, id).buildBrowser();
}

/// 媒体服务器请求失败：带原因回给终端，但先抹掉 URL 里可能带着的令牌。
Future<T> _mapServerErrors<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on CtlFailure {
    rethrow;
  } catch (e) {
    throw CtlFailure.rejected('媒体服务器请求失败：${redactCtlSecrets('$e')}');
  }
}

List<CtlRoute> _mediaServerRoutes(OpContext context) => <CtlRoute>[
  CtlRoute.get('/api/admin/media-servers', (CtlCall call) async {
    final List<MediaServerConfig> configs = await SyncRepository(
      context.appModel.database,
    ).getMediaServers();
    return <String, Object?>{
      'servers': <Map<String, Object?>>[
        for (int i = 0; i < configs.length; i++)
          mediaServerConfigToWire(configs[i], index: i + 1),
      ],
    };
  }),
  // 无 parent = 媒体库清单；有 parent = 该节点的直接子级（按父级分页）。
  CtlRoute.get('/api/admin/media-servers/:id/items', (CtlCall call) async {
    final MediaServerBrowser browser = await _browserFor(
      context,
      call.params['id']!,
    );
    final String? parent = call.optString('parent');
    if (parent == null) {
      final List<MediaServerLibrary> libraries = await _mapServerErrors(
        browser.listLibraries,
      );
      return <String, Object?>{
        'server': browser.displayName,
        'items': libraries.map(mediaServerLibraryToWire).toList(),
      };
    }
    final MediaServerPage page = await _mapServerErrors(
      () => browser.listChildren(
        parentId: parent,
        startIndex: call.optInt('start') ?? 0,
        limit: call.optInt('limit') ?? kMediaServerPageSize,
      ),
    );
    return <String, Object?>{
      'server': browser.displayName,
      ...mediaServerPageToWire(page),
    };
  }, availability: context.gates.module(ModuleId.video, '视频模块已关闭')),
  CtlRoute.get('/api/admin/media-servers/:id/search', (CtlCall call) async {
    final MediaServerBrowser browser = await _browserFor(
      context,
      call.params['id']!,
    );
    final String query = call.requireString('q');
    final MediaServerPage page = await _mapServerErrors(
      () => browser.search(
        query,
        startIndex: call.optInt('start') ?? 0,
        limit: call.optInt('limit') ?? kMediaServerPageSize,
      ),
    );
    return <String, Object?>{
      'server': browser.displayName,
      'query': query,
      ...mediaServerPageToWire(page),
    };
  }, availability: context.gates.module(ModuleId.video, '视频模块已关闭')),
];

// ── 互联 ─────────────────────────────────────────────────────────────

Future<Map<String, Object?>> _hostStatus(AppModel appModel) async {
  final FushiSyncServerController controller =
      appModel.syncHost.syncServerController;
  final SyncRepository repo = SyncRepository(appModel.database);
  return <String, Object?>{
    'running': controller.isRunning,
    'hostRevision': controller.hostRevision,
    'enabled': await repo.isServerEnabled(),
    'port': controller.boundPort ?? await repo.getServerPort(),
    'pairedPeers': (await appModel.database.getPairedPeers()).length,
  };
}

/// 互联启动前校验与设置首启选项可能等待数据库。最后一次核对与向控制器
/// 提交起停命令之间不让出执行权，在途的命令和「重启后状态相同」也视为冲突。
Future<OpUndoOutcome> restoreHostRunning(
  OpContext context,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final AppModel app = context.appModel;
  final FushiSyncServerController controller =
      app.syncHost.syncServerController;
  final Object? previous = payload['old'];
  if (previous is! bool ||
      !fields.contains('running') ||
      !controller.canRestoreHosting(payload['hostRevision'], payload['new'])) {
    return const OpUndoOutcome.superseded();
  }
  if (previous == payload['new']) return const OpUndoOutcome.done();
  if (previous) {
    final SyncRepository repo = SyncRepository(app.database);
    if (!await repo.isInterconnectEnabled()) {
      return const OpUndoOutcome.superseded('互联已关闭');
    }
    if (!controller.canRestoreHosting(
      payload['hostRevision'],
      payload['new'],
    )) {
      return const OpUndoOutcome.superseded();
    }
    _checkHostingStarted(await controller.start());
  } else {
    await controller.stop(persistDisabled: true);
  }
  return const OpUndoOutcome.done();
}

void _checkHostingStarted(FushiServerStartOutcome outcome) {
  switch (outcome) {
    case FushiServerStarted():
      return;
    case FushiServerPortInUse(:final int port):
      throw CtlFailure.conflict('端口 $port 已被占用');
    case FushiServerStartError(:final String message):
      throw CtlFailure.rejected(redactCtlSecrets(message));
  }
}

List<CtlRoute> _peerRoutes(OpContext context) => <CtlRoute>[
  // 两个方向的对端：本机作为 client 记住的 host 地址，以及已配对到本机 host 的
  // 设备。令牌 / 证书只报「有没有」。
  CtlRoute.get('/api/admin/peers', (CtlCall call) async {
    final AppModel appModel = context.appModel;
    final SyncRepository repo = SyncRepository(appModel.database);
    final List<FushiPairedPeerRow> paired = await appModel.database
        .getPairedPeers();
    return <String, Object?>{
      'hosts': (await repo.getFushiClientUrls())
          .map(peerHostUrlToWire)
          .toList(),
      'clients': <Map<String, Object?>>[
        for (final FushiPairedPeerRow row in paired)
          <String, Object?>{
            'peerId': row.peerId,
            if (row.deviceName != null) 'deviceName': row.deviceName,
            'pairedAt': row.pairedAtMs,
            if (row.lastSeenIp != null) 'lastSeenIp': row.lastSeenIp,
          },
      ],
    };
  }),
  CtlRoute.get('/api/admin/peers/host', (CtlCall call) async {
    return _hostStatus(context.appModel);
  }),
  // 与设置页「启用主机服务」开关同一序列：首次启用的 TLS 默认 → controller.start()。
  CtlRoute.post('/api/admin/peers/host/start', (CtlCall call) async {
    final AppModel appModel = context.appModel;
    final SyncRepository repo = SyncRepository(appModel.database);
    // 两种角色可以并存（拍板台 review-interconnect-role-single-source 选 B）：本机连着别的
    // host 时照样能当 host，不再拒绝。互联总开关关着时主机服务不跑（与设置页「主机服务」
    // 入口随总开关藏起来、启动时不拉起同一个判据），先开总开关。
    if (!await repo.isInterconnectEnabled()) {
      throw const CtlFailure.rejected('互联没有开启：先开互联总开关再启动主机服务');
    }
    await repo.applyFirstHostingTlsDefault();
    final FushiServerStartOutcome outcome = await appModel
        .syncHost
        .syncServerController
        .start();
    _checkHostingStarted(outcome);
    return _hostStatus(appModel);
  }),
  CtlRoute.post('/api/admin/peers/host/stop', (CtlCall call) async {
    final AppModel appModel = context.appModel;
    await appModel.syncHost.syncServerController.stop(persistDisabled: true);
    return _hostStatus(appModel);
  }),
  // 配对链接。缺省经 app 的确认框（链接可能来自任何网页）：拉起
  // [runInterconnectLinkPairingFlow]，结果在 app 里提示。带 `confirm: true`（CLI
  // `--yes`，本机持令牌的操作者已核对过链接）时跳过确认框，直接走同一个
  // [pairWithInterconnectLink] 并把结果回给终端；不带票据、要 PIN 的链接终端输不了
  // PIN，如实报错让用户回 app 配。
  CtlRoute.post('/api/admin/peers/pair', (CtlCall call) async {
    final String raw = call.requireString('link');
    final FushiPairLink? link = FushiPairLink.tryParse(raw);
    if (link == null) {
      throw const CtlFailure.badRequest('不是有效的 fushi://pair 配对链接');
    }
    final AppModel appModel = context.appModel;
    if (call.optBool('confirm') == true) {
      final SyncRepository repo = SyncRepository(appModel.database);
      final InterconnectLinkPairingResult result =
          await pairWithInterconnectLink(
            repo: repo,
            link: link,
            localDeviceName: await resolveInterconnectDeviceName(
              appModel.platformServices.deviceInfo,
            ),
            pinProvider: () async => null,
          );
      switch (result) {
        case InterconnectLinkPaired(
          :final String baseUrl,
          :final String? deviceName,
          :final String? reassignedFromHostId,
        ):
          // 终端不给确认回调：归属冲突时拿到 address_owner_conflict，走不到这里；
          // 保留对称的收尾，免得以后接了确认后漏改偏好。
          if (reassignedFromHostId != null) {
            await reconcileDownloadExecutionHostAfterReassign(
              appModel.prefsRepo,
              await repo.getHostIdentityBook(),
              url: baseUrl,
              previousHostId: reassignedFromHostId,
            );
          }
          return <String, Object?>{
            'ok': true,
            'paired': true,
            'url': baseUrl,
            'hostId': link.hostId,
            'deviceName': ?(deviceName ?? link.deviceName),
            'message': '已配对：${deviceName ?? link.deviceName ?? baseUrl}',
          };
        case InterconnectLinkPairingFailed(:final String reason):
          if (reason == 'cancelled' || reason == 'pin') {
            throw const CtlFailure.rejected(
              '这个链接不带一次性票据，host 要求输入 PIN；终端无法输入，去掉 --yes 在 app 里配对',
            );
          }
          throw CtlFailure.rejected(
            '配对失败（$reason）：${interconnectPairFailureMessage(reason)}',
          );
      }
    }
    final BuildContext ui = await _uiContext(context);
    _runDetached(
      'peers.pair',
      () => runInterconnectLinkPairingFlow(ui, appModel, link),
    );
    return <String, Object?>{
      'ok': true,
      if (link.deviceName != null) 'deviceName': link.deviceName,
      'message': '已在 Fushi 里弹出配对确认，请在 app 里确认',
    };
  }),
  // 本机 host 签发一次性配对链接：与设置页「扫码配对」二维码同一入口
  // [FushiSyncServerController.createPairLink]（重新签发即作废上一张票据）。链接
  // 就是要交给对方设备的东西，所以原样回给终端（二维码里本来也是它）。
  CtlRoute.post('/api/admin/peers/pair-link', (CtlCall call) async {
    final FushiSyncServerController controller =
        context.appModel.syncHost.syncServerController;
    final FushiPairLink? link = await controller.createPairLink();
    if (link == null) {
      throw const CtlFailure.conflict('本机互联 host 没在运行（peer host start）');
    }
    if (link.addresses.isEmpty) {
      // 与二维码窗口同一判据：没有可公布的地址，对方拿到链接也连不上。
      controller.revokePairTicket();
      throw const CtlFailure.rejected(
        '本机 host 没有可公布的地址（只监听本机？在设置 › 互联里开放局域网访问）',
      );
    }
    return <String, Object?>{
      'link': link.toUri(),
      'hostId': link.hostId,
      'deviceName': ?link.deviceName,
      'oneTime': link.hasTicket,
      'addresses': link.addresses.map(pairLinkAddressToWire).toList(),
    };
  }),
  // 作废当前配对票据（= 关掉二维码窗口），凭它开出、还没确认的会话一并作废。
  CtlRoute.delete('/api/admin/peers/pair-link', (CtlCall call) async {
    context.appModel.syncHost.syncServerController.revokePairTicket();
    return const <String, Object?>{'ok': true, 'revoked': true};
  }),
  // 吊销一台已配对到本机 host 的设备：与设置页「移除已配对设备」同一入口
  // [FushiSyncServerController.revokePeer]（删 per-peer token，下一次请求即 401）。
  CtlRoute.delete('/api/admin/peers/clients/:peerId', (CtlCall call) async {
    _requireConfirm(call, '吊销已配对设备');
    final String peerId = call.params['peerId']!;
    final bool revoked = await context.appModel.syncHost.syncServerController
        .revokePeer(peerId);
    if (!revoked) throw CtlFailure.notFound('没有这台已配对设备：$peerId（peer ls 查看）');
    return <String, Object?>{'ok': true, 'peerId': peerId};
  }),
  // 忘记本机作为 client 记住的一台 host：与设置页地址行「删除」同一变换
  // [withoutInterconnectHost]，经 [SyncRepository.updateFushiClientUrls] 串行写库
  // （与后台地址学习、链接配对互斥）。按行上记的 hostId 认：同一 hostId 的全部地址一起删；
  // hostId 在写入前解析好显式传入，解析出的那一行在写入前被地址学习删掉也照删其余地址。
  CtlRoute.delete('/api/admin/peers/hosts/:host', (CtlCall call) async {
    _requireConfirm(call, '忘记 host');
    final SyncRepository repo = SyncRepository(context.appModel.database);
    final ({String url, String? hostId}) target = resolveForgetHost(
      await repo.getFushiClientUrls(),
      call.params['host']!,
    );
    int removed = 0;
    final List<FushiClientUrl> after = await repo.updateFushiClientUrls((
      List<FushiClientUrl> current,
    ) {
      final List<FushiClientUrl> next = withoutInterconnectHost(
        current,
        url: target.url,
        hostId: target.hostId,
      );
      removed = current.length - next.length;
      return next;
    });
    return <String, Object?>{
      'ok': true,
      'url': target.url,
      'hostId': ?target.hostId,
      'removedAddresses': removed,
      'remainingAddresses': after.length,
    };
  }),
];

// ── 存储 ─────────────────────────────────────────────────────────────

List<CtlRoute> _storageRoutes(
  OpContext context,
  _CtlDataTasks tasks,
) => <CtlRoute>[
  // 数据目录迁移：与设置 › 存储「更改位置」同一套 [planDataRootMigration]（解析 +
  // 触发前校验）→ [runDataRootMigration]（关库 → 搬移 → 写位置 → 自动重启）。
  // `dryRun` 只出解析后的两个落点（= 设置页确认框里列的那两行），不动任何东西。
  // 真迁移要 `confirm: true`；它会关掉数据库并在成功后重启 app，所以在后台跑、
  // 立即返回，进度用 GET 查（重启后控制通道换成新进程的）。
  CtlRoute.post('/api/admin/storage/migrate', (CtlCall call) async {
    final String path = call.requireString('path');
    if (!p.isAbsolute(path)) {
      throw CtlFailure.badRequest('目标目录必须是绝对路径：$path');
    }
    final bool dryRun = call.optBool('dryRun') ?? false;
    if (!dryRun) _requireConfirm(call, '迁移数据目录');
    final AppModel appModel = context.appModel;
    if (appModel.dataRootMigrationActive) {
      throw const CtlFailure.conflict('数据目录迁移已在进行中');
    }
    if (appModel.backupExportActive) {
      throw const CtlFailure.conflict('备份导出进行中，先等它结束');
    }
    final DataRootMigrationPlan plan;
    try {
      plan = await planDataRootMigration(appModel: appModel, picked: path);
    } on DataRootMigrationPrecheckFailure catch (e) {
      throw CtlFailure.rejected(e.message);
    }
    final Map<String, Object?> planWire = <String, Object?>{
      'path': path,
      'documentsRoot': plan.target.documentsRoot.path,
      'supportRoot': plan.target.supportRoot.path,
      'defaultLocation': plan.target.isDefaultLocation,
      'fromDocumentsRoot': plan.oldDocumentsRoot,
      'fromSupportRoot': plan.oldSupportRoot,
    };
    if (dryRun) return <String, Object?>{...planWire, 'dryRun': true};
    tasks.lastMigration = <String, Object?>{
      ...planWire,
      'state': 'running',
      'startedAt': DateTime.now().millisecondsSinceEpoch,
    };
    _runDetached('storage.migrate', () async {
      try {
        final DataRootMigrationRunOutcome outcome = await runDataRootMigration(
          appModel: appModel,
          plan: plan,
        );
        tasks.lastMigration = <String, Object?>{
          ...planWire,
          'state': outcome.name,
          if (appModel.dataRootMigrationFailure != null)
            'message': appModel.dataRootMigrationFailure,
        };
      } on DataRootMigrationPrecheckFailure catch (e) {
        tasks.lastMigration = <String, Object?>{
          ...planWire,
          'state': 'failed',
          'message': e.message,
        };
      }
      return null;
    });
    return <String, Object?>{
      ...planWire,
      'ok': true,
      'started': true,
      'message':
          '已开始迁移（app 显示迁移遮罩，数据库已关闭）；成功后 app 会自动重启。'
          '用 storage migrate-status 查进度，重启后 storage root 确认新位置',
    };
  }),
  CtlRoute.get('/api/admin/storage/migrate', (CtlCall call) async {
    final AppModel appModel = context.appModel;
    final ({int copied, int total})? progress =
        appModel.dataRootMigrationProgress;
    return <String, Object?>{
      'active': appModel.dataRootMigrationActive,
      // 跨盘逐文件复制时才有（已复制文件数 / 总文件数）；同盘 rename 瞬时完成、无进度。
      if (progress != null) 'copiedFiles': progress.copied,
      if (progress != null) 'totalFiles': progress.total,
      'failure': ?appModel.dataRootMigrationFailure,
      'last': ?tasks.lastMigration,
    };
  }),
  CtlRoute.get('/api/admin/storage/root', (CtlCall call) async {
    final AppModel appModel = context.appModel;
    final Directory documents = await AppPaths.documentsRootDirectory();
    final Directory defaultDocuments =
        await AppPaths.defaultLocationDocumentsRoot();
    return <String, Object?>{
      'documents': documents.path,
      'support': (await AppPaths.supportRootDirectory()).path,
      'temp': (await AppPaths.tempRootDirectory()).path,
      'database': appModel.databaseDirectory.path,
      'customDataRoot': !p.equals(documents.path, defaultDocuments.path),
    };
  }),
  // 与设置 › 存储页同一个服务、同一份占用快照与所有者接线，只出类目合计
  // （无头服务端的同名路由出同一个形状）。
  CtlRoute.get('/api/admin/storage/usage', (CtlCall call) async {
    final StorageUsageReport report = await StorageUsageService.shared.report(
      owners: StorageUsageActions.forApp(context.appModel, context.ref).owners,
      // 合计不依赖认领：某个所有者这一轮列不出条目时，它的东西照常按
      // 磁盘子项计入所属类目。
      onEnumerateError: (Object e) =>
          debugPrint('[storage] listing failed: $e'),
    );
    return report.toWire();
  }),
];
