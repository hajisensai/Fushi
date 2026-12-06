/// admin API 的整机备份端点（`/api/admin/backups`）：在运行中的 serve 里做快照。
///
/// - `GET  /api/admin/backups`          列出 `<data>/backups/` 里的备份 + 进行中 / 上次失败；
/// - `POST /api/admin/backups`          后台开始一份（正文 `{"documents": false}` 跳过
///                                       documents/），立即回 202 + 文件名；已在跑回 409；复习库正在换代迁移回
///                                       409 `srs_migration_running`（提交点会改名出 `srs4.db`、原位封存 `srs.db`，中途拷
///                                       出来的包可能只有封存的旧库）。备份期间迁移不开始，备份完再判定（`ServerSrs.holdForBackup`）；
/// - `GET  /api/admin/backups/<name>`   下载；
/// - `DELETE /api/admin/backups/<name>` 删除。
///
/// 备份里有配置文件（admin_token / 凭据），所以这组端点只在 admin 面上，不进远端 AI
/// 助手的操作目录（见 admin_ops.dart「不描述」）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';

export 'package:fushi_server/src/admin/admin_endpoints.dart'
    show kAdminBackupsPath;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/backup/server_backup.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_srs.dart'
    show ServerSrs, ServerSrsBackupHold;
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;

/// admin API 生成的备份文件名（[serverBackupFileName] 的形状）；别的名字一律 404，
/// 也就不可能用 `..` 之类走出备份目录。
final RegExp _backupName = RegExp(
  r'^fushi_server-backup-\d{8}-\d{6}(-\d+)?\.zip$',
);

class AdminBackups {
  AdminBackups(this.ctx, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final AdminContext ctx;
  final DateTime Function() _now;

  String? _running;
  Future<void>? _job;
  String? _lastError;

  Directory get _dir => ctx.paths.area(ServerStorageArea.backups);

  /// 进行中的那份（测试用来等它跑完）。
  Future<void>? get pending => _job;

  /// 把备份端点登记进 admin 路由表。
  void register(AdminRouteTable t) {
    t
      ..json(AdminEndpoints.backups, AdminBody.none, (CtlCall c) => _list())
      ..json(
        AdminEndpoints.backupStart,
        AdminBody.lenient,
        (CtlCall c) => _start(c.body),
        // 进行中再发起：先回 409，不先嫌 body 不对。
        beforeBody: (Map<String, String> _) => _inProgress(),
      )
      ..raw(AdminEndpoints.backupDownload, (
        shelf.Request request,
        Map<String, String> params,
      ) async {
        final File? file = _existing(params['name']!);
        if (file == null) return adminResponse(_notFound);
        final String name = params['name']!;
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
        final File? file = _existing(c.params['name']!);
        if (file == null) return _notFound;
        await file.delete();
        return _jsonResponse(const <String, Object?>{'ok': true});
      });
  }

  static const CtlReply _notFound = CtlReply(404, <String, Object?>{
    'error': 'not found',
  });

  /// [name] 那份备份包；不是 admin API 生成的名字、正在写的那份、或文件不在都回 null。
  File? _existing(String name) {
    final File file = File(p.join(_dir.path, name));
    if (!_backupName.hasMatch(name) || name == _running || !file.existsSync()) {
      return null;
    }
    return file;
  }

  Future<CtlReply> _list() async {
    final List<Map<String, Object?>> items = <Map<String, Object?>>[];
    if (_dir.existsSync()) {
      for (final FileSystemEntity e in _dir.listSync()) {
        final String name = p.basename(e.path);
        if (e is! File || !_backupName.hasMatch(name) || name == _running) {
          continue;
        }
        final FileStat st = e.statSync();
        items.add(<String, Object?>{
          'name': name,
          'bytes': st.size,
          'modifiedAt': st.modified.toUtc().toIso8601String(),
        });
      }
    }
    items.sort(
      (Map<String, Object?> a, Map<String, Object?> b) =>
          (b['name']! as String).compareTo(a['name']! as String),
    );
    return _jsonResponse(<String, Object?>{
      'running': _running,
      'lastError': _lastError,
      'items': items,
    });
  }

  /// 有一份正在跑就回 409，否则 null。
  CtlReply? _inProgress() => _running == null
      ? null
      : _jsonResponse(<String, Object?>{
          'error': 'backup in progress',
          'running': _running,
        }, 409);

  Future<CtlReply> _start(Map<String, Object?> body) async {
    // 进程内调用不经 beforeBody，这里同样先判。
    final CtlReply? busy = _inProgress();
    if (busy != null) return busy;
    final Object? docs = body['documents'];
    if (docs != null && docs is! bool) {
      throw const FormatException('documents must be a boolean');
    }
    // 复习库目录在迁移中不一致：拒绝；不在迁移就占住，备份期间不让迁移开始（复习关着 = 没有 ServerSrs，不用占）。
    final ServerSrs? srs = ctx.host.srs;
    final ServerSrsBackupHold? hold = srs?.holdForBackup();
    if (srs != null && hold == null) {
      return _jsonResponse(<String, Object?>{
        'error': 'srs_migration_running',
      }, 409);
    }
    String name = serverBackupFileName(_now());
    for (int i = 2; File(p.join(_dir.path, name)).existsSync(); i++) {
      name = serverBackupFileName(_now()).replaceFirst('.zip', '-$i.zip');
    }
    _running = name;
    _lastError = null;
    _job = _run(name, includeDocuments: docs as bool? ?? true, hold: hold);
    return _jsonResponse(<String, Object?>{'name': name}, 202);
  }

  Future<void> _run(
    String name, {
    required bool includeDocuments,
    required ServerSrsBackupHold? hold,
  }) async {
    try {
      // 备份目录只给属主：里面每份包都含全部凭据。
      await _dir.create(recursive: true);
      await restrictServerBackupPath(_dir.path, '700');
      await createServerBackup(
        db: ctx.db,
        dataDir: ctx.config.dataDir,
        configFile: ctx.configFile,
        output: File(p.join(_dir.path, name)),
        includeDocuments: includeDocuments,
        snapshotSrs: ctx.host.srs?.snapshotFn,
      );
    } on Exception catch (e, stack) {
      _lastError = '$e';
      engineLog.log('AdminBackups.create', e, stack);
    } finally {
      _running = null;
      hold?.release();
    }
  }
}

CtlReply _jsonResponse(Map<String, Object?> body, [int status = 200]) =>
    CtlReply(status, body);
