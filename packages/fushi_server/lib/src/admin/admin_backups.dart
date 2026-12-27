/// admin API 的整机备份端点（`/api/admin/backups`）：在运行中的 serve 里做快照。
///
/// - `GET  /api/admin/backups`          列出 `<data>/backups/` 里的备份（`kind`：manual / auto / pre_update）+ 进行中 /
///                                       上次手动失败 + 自动备份的计划（`schedule`）与状态（`status`）+ 还原用的路径；
/// - `POST /api/admin/backups`          后台开始一份**手动**备份（永不被自动删；正文 `{"documents": false}` 跳过
///                                       documents/），立即回 202 + 文件名；已在跑（任何来源）回 409；复习库正在换代迁移回
///                                       409 `srs_migration_running`（提交点会改名出 `srs4.db`、原位封存 `srs.db`，中途拷
///                                       出来的包可能只有封存的旧库）。备份期间迁移不开始，备份完再判定（`ServerSrs.holdForBackup`）；
/// - `GET  /api/admin/backups/schedule` 自动备份的计划 + 状态；
/// - `PUT  /api/admin/backups/schedule` 改计划（`interval` / `time` / `documents` / `maxTotalGb`，缺的项不变），写回配置文件；
/// - `POST /api/admin/backups/run`      立即跑一次自动备份（不看到期、不因「没变化」跳过；之后照常修剪），202 / 409；动笔前空间不够 507、估算失败 500；
/// - `GET  /api/admin/backups/<name>`   下载；
/// - `DELETE /api/admin/backups/<name>` 删除（任何来源；正在写的那份 404）。
///
/// `<name>` 只认三种备份文件名（`server_backup_store.dart`），别的一律 404，也就不可能用 `..` 之类走出备份目录。
/// 还原必须停服后用 CLI（`fushi_server backup restore <file> --yes`），这里不提供。
///
/// 端点声明在 admin_endpoints.dart（[AdminEndpoints] 的「备份」一节）。备份里有配置文件（admin_token /
/// 凭据），所以这组端点只在 admin 面上（`exposeToAgent: false`），不进远端 AI 助手的操作目录。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show kNotEnoughSpaceError;
import 'package:fushi_server/src/admin/admin_config_write.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:fushi_server/src/backup/server_backup_service.dart';
import 'package:fushi_server/src/backup/server_backup_store.dart';
import 'package:fushi_server/src/config/server_backup_config.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;

export 'package:fushi_server/src/admin/admin_endpoints.dart'
    show kAdminBackupsPath;

class AdminBackups {
  AdminBackups(this.ctx);

  final AdminContext ctx;

  ServerBackupService get _service => ctx.backups;

  /// 进行中的那份（测试用来等它跑完）。
  Future<void>? get pending => _service.pending;

  /// 把备份端点登记进 admin 路由表。字面路径（`schedule` / `run`）先于 `/:name` 登记：
  /// 路由表按登记顺序取第一条对上的。
  void register(AdminRouteTable t) {
    t
      ..json(AdminEndpoints.backups, AdminBody.none, (CtlCall c) => _list())
      ..json(
        AdminEndpoints.backupStart,
        AdminBody.lenient,
        (CtlCall c) => _startManual(c.body),
        // 进行中再发起：先回 409，不先嫌 body 不对。
        beforeBody: (Map<String, String> _) => _inProgress(),
      )
      ..json(
        AdminEndpoints.backupSchedule,
        AdminBody.none,
        (CtlCall c) => CtlReply(200, _scheduleJson()),
      )
      ..json(
        AdminEndpoints.backupScheduleSet,
        AdminBody.object,
        (CtlCall c) => _putSchedule(c.body),
      )
      ..json(
        AdminEndpoints.backupRun,
        AdminBody.none,
        (CtlCall c) => adminBackupStartedReply(
          _service.startAutomatic(force: true),
          running: _service.running,
        ),
      )
      ..raw(AdminEndpoints.backupDownload, (
        shelf.Request request,
        Map<String, String> params,
      ) async {
        final String name = params['name']!;
        final File? file = _existing(name);
        if (file == null) return adminResponse(_notFound);
        return shelf.Response.ok(
          file.openRead(),
          headers: <String, String>{
            'Content-Type': 'application/zip',
            'Content-Length': '${file.lengthSync()}',
            'Content-Disposition': 'attachment; filename="$name"',
            'Cache-Control': 'no-store',
          },
        );
      })
      ..json(AdminEndpoints.backupDelete, AdminBody.none, (CtlCall c) async {
        final String name = c.params['name']!;
        if (_existing(name) == null || !await _service.delete(name)) {
          return _notFound;
        }
        return const CtlReply(200, <String, Object?>{'ok': true});
      });
  }

  static const CtlReply _notFound = CtlReply(404, <String, Object?>{
    'error': 'not found',
  });

  /// [name] 那份备份包；不是三种备份文件名之一、正在写的那份、或文件不在都回 null。
  File? _existing(String name) {
    final File file = File(p.join(_service.dir.path, name));
    if (!isServerBackupFileName(name) ||
        name == _service.running ||
        !file.existsSync()) {
      return null;
    }
    return file;
  }

  /// 有一份（任何来源）正在跑就回 409，否则 null。
  CtlReply? _inProgress() => _service.running == null
      ? null
      : CtlReply(409, <String, Object?>{
          'error': 'backup in progress',
          'running': _service.running,
        });

  Map<String, Object?> _scheduleJson() => <String, Object?>{
    'schedule': ctx.config.backup.toJson(),
    'status': _service.status.toJson(),
    'running': _service.running,
    'runningKind': _service.runningKind?.wire,
  };

  CtlReply _list() {
    final List<Map<String, Object?>> items = <Map<String, Object?>>[];
    for (final ServerBackupEntry e in _service.list()) {
      final File f = File(p.join(_service.dir.path, e.name));
      DateTime? modified;
      try {
        modified = f.statSync().modified;
      } on FileSystemException {
        modified = null;
      }
      items.add(<String, Object?>{
        ...e.toJson(),
        'modifiedAt': modified?.toUtc().toIso8601String(),
      });
    }
    return CtlReply(200, <String, Object?>{
      ..._scheduleJson(),
      'lastError': _service.lastManualError,
      'items': items,
      // WebUI 拼还原命令用（还原要停服，只能走 CLI）。
      'backupsDir': _service.dir.path,
      'configFile': ctx.configFile.path,
    });
  }

  Future<CtlReply> _startManual(Map<String, Object?> body) {
    final Object? docs = body['documents'];
    if (docs != null && docs is! bool) {
      throw const FormatException('documents must be a boolean');
    }
    return adminBackupStartedReply(
      _service.startManual(includeDocuments: docs as bool? ?? true),
      running: _service.running,
    );
  }

  Future<CtlReply> _putSchedule(Map<String, Object?> body) =>
      adminConfigMutation(() => _putScheduleLocked(body));

  Future<CtlReply> _putScheduleLocked(Map<String, Object?> body) async {
    final ServerBackupConfig current = ctx.config.backup;
    final Object? docs = body['documents'];
    if (docs != null && docs is! bool) {
      throw const FormatException('documents must be a boolean');
    }
    final Object? gb = body['maxTotalGb'];
    if (gb != null && gb is! int) {
      throw const FormatException('maxTotalGb must be an integer');
    }
    final ServerBackupConfig next = current.copyWith(
      interval: ServerBackupInterval.tryParse(body['interval']),
      minuteOfDay: ServerBackupConfig.parseTime(body['time']),
      includeDocuments: docs as bool?,
      maxTotalGb: ServerBackupConfig.parseMaxTotalGb(gb),
    );
    if (next != current) {
      await ctx.updateConfig(ctx.config.copyWith(backup: next));
    }
    return CtlReply(200, _scheduleJson());
  }
}

/// 开始了的备份等它动笔之前的检查（[ServerBackupStart.preflight]）再回包：空间不够 507（Insufficient Storage），
/// 估算本身失败 500（安全的错误码，原文只在日志里），通过才 202——不让调用方以为在写、过一会儿才在列表里看到失败。
/// 没开始的照 [adminBackupStartReply]。
Future<CtlReply> adminBackupStartedReply(
  ServerBackupStart start, {
  required String? running,
}) async {
  final String? early = await start.preflight;
  if (early == kNotEnoughSpaceError) {
    return const CtlReply(507, <String, Object?>{
      'error': kNotEnoughSpaceError,
      'message':
          'Not enough free disk space for this backup; free some space '
          '(or delete old backups) and try again',
    });
  }
  if (early != null) {
    return CtlReply(500, <String, Object?>{
      'error': early,
      'message': 'The backup could not be prepared; see the server log',
    });
  }
  return adminBackupStartReply(start, running: running);
}

/// 「开始一份备份」的回执 → admin 回包（202 / 409 + 原因）。[running] = 正在写的那份（busy 时回给调用方）。
CtlReply adminBackupStartReply(
  ServerBackupStart start, {
  required String? running,
}) {
  switch (start.refusal) {
    case null:
      return CtlReply(202, <String, Object?>{'name': start.name});
    case ServerBackupRefusal.srsMigration:
      return const CtlReply(409, <String, Object?>{
        'error': 'srs_migration_running',
      });
    case ServerBackupRefusal.busy:
      return CtlReply(409, <String, Object?>{
        'error': 'backup in progress',
        'running': running,
      });
    // 「立即跑」是强制的，走不到这两条；照实回，免得哪天换了调用方把「关着 / 没到期」报成「在跑」。
    case ServerBackupRefusal.disabled:
      return const CtlReply(409, <String, Object?>{
        'error': 'automatic_backup_disabled',
      });
    case ServerBackupRefusal.notDue:
      return const CtlReply(409, <String, Object?>{
        'error': 'automatic_backup_not_due',
      });
  }
}
