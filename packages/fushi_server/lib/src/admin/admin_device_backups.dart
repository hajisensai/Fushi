/// admin API 的设备备份端点（`/api/admin/device-backups`，自动备份第四期 A，
/// docs/specs/2026-11-25-auto-backup-restore-points.md「Phase 4A」）：已配对设备经互联 WebDAV 复制过来的
/// 定时还原点，落在同步根 `fushi-data/__backups__/<设备键>/<还原点 id>/`（盘上读写见 fushi_core 的
/// [DeviceBackupInbox]）。
///
/// - `GET    /api/admin/device-backups`               按设备分组列出；
/// - `GET    /api/admin/device-backups/<设备>/<id>`   下载那份的 zip（普通的 Fushi 备份包：互联不混淆内容，
///                                                     app 里「导入备份」就能用）；
/// - `DELETE /api/admin/device-backups/<设备>/<id>`   删一份；
/// - `DELETE /api/admin/device-backups/<设备>`        删这台设备的全部。
///
/// 设备键 / id 不合格回 400（不回显值），不存在 / 不完整回 404；多出来的路径段 / 空段不是这组路由（404）。服务端自己从不
/// 删这些副本（D13）：设备按自己的保留规则修剪它写的那些，别的只有管理员在这里删。
///
/// 副本里是设备的整份数据库，所以这组端点只在 admin 面上，不进远端 AI 助手的操作目录（见 admin_ops.dart
/// 「不描述」）。
library;

import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/sync/sync_root_folder.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;

export 'package:fushi_server/src/admin/admin_endpoints.dart'
    show kAdminDeviceBackupsPath;

/// 无头服务端互联 WebDAV 根下的同步根（`fushi-data/`）。互联服务在跑时用它实际的
/// [FushiSyncServer.syncDataDir]；没在跑（关着 / 测试）就按同样的规则算
/// （[ServerPaths.interconnectSyncRoot]）。
String serverInterconnectSyncRoot(
  ServerPaths paths, {
  String? runningSyncDataDir,
}) => runningSyncDataDir == null
    ? paths.interconnectSyncRoot
    : p.join(runningSyncDataDir, kSyncRootFolderName);

/// 下载文件名里只留 `[A-Za-z0-9._-]`：其余字符换成 `-`，连着的并成一个，首尾的 `-` / `.` 去掉。
String deviceBackupFileNamePart(String raw) {
  final String s = raw
      .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');
  return s.length > 48 ? s.substring(0, 48) : s;
}

class AdminDeviceBackups {
  AdminDeviceBackups(this.ctx);

  final AdminContext ctx;

  DeviceBackupInbox get _inbox => DeviceBackupInbox(
    serverInterconnectSyncRoot(
      ctx.paths,
      runningSyncDataDir: ctx.host.syncServer?.syncDataDir,
    ),
    treeBytes: treeBytesSync,
  );

  /// 把设备备份端点登记进 admin 路由表（声明见 admin_endpoints.dart）。
  void register(AdminRouteTable t) {
    t
      ..json(
        AdminEndpoints.deviceBackups,
        AdminBody.none,
        (CtlCall c) => _list(),
      )
      ..raw(AdminEndpoints.deviceBackupDownload, (
        shelf.Request request,
        Map<String, String> params,
      ) async {
        final _Target target = _parse(params['path']!);
        if (target.reply != null) return adminResponse(target.reply!);
        if (target.id == null) return adminResponse(_notFound);
        return _download(_inbox, target.device!, target.id!);
      })
      ..json(AdminEndpoints.deviceBackupDelete, AdminBody.none, (
        CtlCall c,
      ) async {
        final _Target target = _parse(c.params['path']!);
        if (target.reply != null) return target.reply;
        final DeviceBackupInbox inbox = _inbox;
        final bool removed = target.id == null
            ? await inbox.deleteDevice(target.device!)
            : await inbox.deleteCopy(target.device!, target.id!);
        if (!removed) return _deviceNotFound;
        return const CtlReply(200, <String, Object?>{'ok': true});
      });
  }

  /// `<设备键>[/<id>]` 的原文（未解码）→ 设备键与 id；空段 / 多余的段回 404（不是这组路由），
  /// 解不出来或形状不合格回 400（不回显值）。
  static _Target _parse(String raw) {
    final List<String> parts = raw.split('/');
    if (parts.length > 2 || parts.any((String s) => s.isEmpty)) {
      return const _Target.reply(_notFound);
    }
    final List<String> segs = <String>[];
    for (final String s in parts) {
      try {
        segs.add(Uri.decodeComponent(s));
      } on ArgumentError {
        return const _Target.reply(_invalid);
      } on FormatException {
        return const _Target.reply(_invalid);
      }
    }
    final String device = segs.first;
    final String? id = segs.length > 1 ? segs[1] : null;
    // 先按形状拒：解码后带 `/`、`..`、大写之类的一律不进 inbox（它也会再校验一遍）。
    if (!isDeviceBackupKey(device) ||
        (id != null && !isScheduledRestorePointId(id))) {
      return const _Target.reply(_invalid);
    }
    return _Target(device, id);
  }

  CtlReply _list() {
    final DeviceBackupInbox inbox = _inbox;
    final String dataDir = p.normalize(p.absolute(ctx.config.dataDir));
    return CtlReply(200, <String, Object?>{
      // 相对数据目录（不回绝对路径）；不在数据目录下就不给。
      if (p.isWithin(dataDir, inbox.root))
        'root': p.split(p.relative(inbox.root, from: dataDir)).join('/'),
      'devices': <Map<String, Object?>>[
        for (final ReceivedDeviceBackupGroup g in inbox.list()) g.toJson(),
      ],
    });
  }

  shelf.Response _download(DeviceBackupInbox inbox, String device, String id) {
    final ReceivedDeviceBackup? copy = inbox.find(device, id);
    final String? archive = copy?.point.archivePath;
    if (copy == null || archive == null) return adminResponse(_deviceNotFound);
    final File file = File(archive);
    final int length;
    try {
      length = file.lengthSync();
    } on FileSystemException {
      return adminResponse(_deviceNotFound);
    }
    final String name = deviceBackupFileNamePart(copy.point.deviceName ?? '');
    final String fileName = 'fushi-${name.isEmpty ? device : name}-$id.zip';
    return shelf.Response.ok(
      file.openRead(),
      headers: <String, String>{
        'Content-Type': 'application/zip',
        'Content-Length': '$length',
        'Content-Disposition': 'attachment; filename="$fileName"',
        'Cache-Control': 'no-store',
      },
    );
  }
}

/// 解析结果：设备键 + 可选的 id，或者直接要回的错误。
class _Target {
  const _Target(this.device, this.id) : reply = null;
  const _Target.reply(CtlReply this.reply) : device = null, id = null;

  final String? device;
  final String? id;
  final CtlReply? reply;
}

/// 不合格的设备键 / id（不回显值）。
const CtlReply _invalid = CtlReply(400, <String, Object?>{
  'error': 'invalid device backup name',
});

/// 空段 / 多余的段：不是这组路由，与路由表的兜底同为 404。
const CtlReply _notFound = CtlReply(404, <String, Object?>{
  'error': 'not found',
});

/// 形状合格但收件箱里没有（或不完整）。
const CtlReply _deviceNotFound = CtlReply(404, <String, Object?>{
  'error': 'device backup not found',
});
