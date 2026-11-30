/// 还原点与自动备份的操作声明（docs/specs/2026-11-25-auto-backup-restore-points.md）。
/// 实现在 app `fushi/lib/src/ops/ctl_data_routes.dart`（`buildRestorePointOps`），CLI 命令在
/// `commands/data_commands.dart`（`backup points` / `point-restore` / `auto` / `auto-run`），
/// 都引用这里的同一个对象。
library;

import '../fushi_op.dart';
import '../op_spec.dart';

abstract final class RestorePointOps {
  static const OpSpec list = OpSpec(
    id: 'backup.restore-point.list',
    method: 'GET',
    pattern: '/api/admin/restore-points',
    summary:
        'List restore points: pre-update, pre-restore, automatic (scheduled) '
        'and pre-operation points, plus the pre-overwrite snapshot and '
        'database-check copies, with kind, time, size and what each can do.',
  );

  static const OpSpec autoStatus = OpSpec(
    id: 'backup.auto.status',
    method: 'GET',
    pattern: '/api/admin/auto-backup/status',
    summary:
        'Automatic backup settings (interval, time, contents, folder) and the '
        'result of the last run, number of kept points and whether it is '
        'overdue.',
  );

  static const OpSpec autoRun = OpSpec(
    id: 'backup.auto.run',
    method: 'POST',
    pattern: '/api/admin/auto-backup/run',
    summary:
        'Create an automatic backup restore point now (same as Settings › '
        'Automatic backup › Back up now). Undo deletes the point it created.',
    risk: OpRisk.write,
  );

  static const OpParam restoreId = OpParam.string(
    'id',
    description: 'Restore point id (from backup.restore-point.list).',
    required: true,
  );

  static const OpParam restoreMode = OpParam.string(
    'mode',
    description: 'fill or replace.',
    required: true,
    enumValues: <String>['fill', 'replace'],
  );

  static const OpParam restoreConfirm = OpParam.userGate(
    'confirm',
    description: 'User confirmed restoring from this point.',
  );

  static const OpSpec restore = OpSpec(
    id: 'backup.restore-point.restore',
    method: 'POST',
    pattern: '/api/admin/restore-points/restore',
    summary:
        'Restore from a restore point. fill adds back what the current data '
        'is missing and keeps everything else; replace makes the data match '
        'the point (a pre-operation restore point of the current data is '
        'taken first). Both close the database and restart the app.',
    risk: OpRisk.irreversible,
    needsUi: true,
    params: <OpParam>[restoreId, restoreMode, restoreConfirm],
  );
}
