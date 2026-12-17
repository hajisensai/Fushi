import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/ops/ctl_data_routes.dart';
import 'package:fushi/src/models/app_model.dart';

import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/settings/created_file_undo.dart';

/// 数据：备份 / 同步 / 媒体服务器 / 互联 / 存储的操作描述（spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §4）。
///
/// 路由在 `ctl_data_routes.dart` 的 `buildDataCtlRoutes`。下载任务与订阅已迁到 [OpSpec]
/// （`ctl_download_job_routes.dart` / `ctl_download_subscription_routes.dart`，声明在
/// fushi_cli、实现在 engine，三个宿主共用），这里不写。
///
/// 撤销口径：
/// - 恢复备份**不在恢复前做快照**（`runBackupImportFlowForFile` 直接关库导入并重启），
///   所以是 irreversible；
/// - 立即同步把本机改动推给已配对 / 已配置的后端并拉回对端改动，不可撤回；
/// - 配对 / 吊销 / 忘记 host 涉及对端持有的令牌，本机撤销不回去；
/// - 数据目录迁移会关库搬移并重启，撤销不了。
///
/// 往调用方给的本机路径写文件的操作（`backup.create` 的 `output`、`storage.migrate` 的
/// `path`）参数一律是 [OpParam.writePath]，登记期强制先确认（[validateOpSpec]）。
List<OpDescription> describeDataOps(OpDescribeKit kit) => <OpDescription>[
  // ── 备份 ──────────────────────────────────────────────────────────────
  const OpDescription(
    id: 'backup.list',
    method: 'GET',
    pattern: '/api/admin/backups',
    summary:
        'List Fushi backup archives in a directory with their version and validity.',
    params: <OpParam>[
      OpParam.readPath(
        'dir',
        description: 'Absolute directory path to scan.',
        required: true,
      ),
    ],
  ),
  const OpDescription(
    id: 'backup.info',
    method: 'GET',
    pattern: '/api/admin/backups/info',
    summary:
        'Inspect one backup archive: app / schema version, whether it is newer '
        'than this app, and per-category item counts.',
    params: <OpParam>[
      OpParam.readPath(
        'path',
        description: 'Absolute path of the backup file (from backup.list).',
        required: true,
      ),
    ],
  ),
  OpDescription(
    id: 'backup.create',
    method: 'POST',
    pattern: '/api/admin/backups',
    summary:
        'Create a backup archive (same as Settings › Backup › Export). Never '
        'overwrites an existing file. Undo deletes the archive it created. '
        'With wait=false it packs in the background; poll backup.status. '
        'The archive holds library data and can land anywhere on this device, '
        'so the user confirms the output path first.',
    risk: OpRisk.write,
    confirm: true,
    params: const <OpParam>[
      OpParam.writePath(
        'output',
        description:
            'Absolute output file path, or an existing directory (default '
            'file name is used).',
        required: true,
      ),
      OpParam.boolean(
        'all',
        description: 'Include every category (videos included; can be huge).',
      ),
      OpParam.stringList(
        'categories',
        description:
            'Categories to include instead of the default set: dictionary, '
            'books, audiobooks, fonts, videos, localAudio.',
      ),
      OpParam.stringList(
        'books',
        description:
            'Only back up these books (keys from library.book.list); needs the '
            'books category.',
      ),
      OpParam.stringList(
        'videos',
        description:
            'Only back up these videos (book uids from the video library).',
      ),
      OpParam.boolean(
        'wait',
        description:
            'true (default) = return when the archive is written; false = run '
            'in the background.',
      ),
    ],
    undo: _createdFileUndo(kit),
  ),
  const OpDescription(
    id: 'backup.status',
    method: 'GET',
    pattern: '/api/admin/backups/status',
    summary:
        'Progress of the running backup export and the result of the last '
        'background backup.create.',
  ),
  const OpDescription(
    id: 'backup.restore',
    method: 'POST',
    pattern: '/api/admin/backups/restore',
    summary:
        'Restore a backup archive. Replace overwrites local data; merge keeps '
        'local data and adds the archive content. No snapshot is taken before '
        'restoring, so this cannot be undone; the app restarts afterwards. '
        'Without mode the app shows its own merge / replace dialog.',
    risk: OpRisk.irreversible,
    needsUi: true,
    params: <OpParam>[
      OpParam.readPath(
        'path',
        description: 'Absolute path of the backup file (from backup.list).',
        required: true,
      ),
      OpParam.string(
        'mode',
        description:
            'merge or replace; omit to let the user choose in the app dialog.',
        enumValues: <String>['merge', 'replace'],
      ),
      OpParam.stringList(
        'categories',
        description:
            'Categories to restore (only with mode); default = all present.',
      ),
      OpParam.boolean(
        'importSettings',
        description: 'Also restore app settings (replace mode only).',
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed restoring over local data.',
      ),
    ],
  ),

  // ── 同步 ──────────────────────────────────────────────────────────────
  const OpDescription(
    id: 'sync.status',
    method: 'GET',
    pattern: '/api/admin/sync',
    summary:
        'Sync status: auto-sync switches, whether a sync is running, last full '
        'sweep result, enabled channels and configured backends (no credentials).',
  ),
  const OpDescription(
    id: 'sync.run',
    method: 'POST',
    pattern: '/api/admin/sync/run',
    summary:
        'Sync now (same as Settings › Sync › Sync now): pushes local changes to '
        'the configured cloud backend / paired hosts and pulls theirs. Cannot be '
        'undone. Auth prompts appear in the app; conflicts found mid-sync are '
        'asked in the app unless a conflicts policy is given.',
    risk: OpRisk.irreversible,
    needsUi: true,
    params: <OpParam>[
      OpParam.stringList(
        'channels',
        description:
            'Only these channels (cloud, interconnect; from sync.status); '
            'default = all enabled.',
      ),
      OpParam.string(
        'conflicts',
        description:
            'Resolve mid-sync conflicts without a dialog: keep-local, '
            'keep-remote, newest (later update wins), or ask (resolve nothing '
            'and return the conflict list; implies wait). Omit = ask the user '
            'in the app.',
        enumValues: <String>['keep-local', 'keep-remote', 'newest', 'ask'],
      ),
      OpParam.boolean(
        'wait',
        description: 'true = return the outcome; default returns immediately.',
      ),
    ],
  ),

  // ── 媒体服务器 ──────────────────────────────────────────────────────────
  const OpDescription(
    id: 'mediaserver.list',
    method: 'GET',
    pattern: '/api/admin/media-servers',
    summary:
        'List configured media servers (Jellyfin / Emby / Plex): id, kind, URL '
        'and account name (no tokens).',
  ),
  OpDescription(
    id: 'mediaserver.browse',
    method: 'GET',
    pattern: '/api/admin/media-servers/:id/items',
    summary:
        'Browse a media server: without parent lists its libraries, with parent '
        'lists that node\'s children (paged).',
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Server id or index from mediaserver.list.',
        required: true,
        inPath: true,
      ),
      OpParam.string(
        'parent',
        description: 'Library / folder / series id from a previous browse.',
      ),
      OpParam.integer('start', description: 'Page offset (default 0).'),
      OpParam.integer('limit', description: 'Page size.'),
    ],
  ),
  OpDescription(
    id: 'mediaserver.search',
    method: 'GET',
    pattern: '/api/admin/media-servers/:id/search',
    summary: 'Search a media server by title.',
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Server id or index from mediaserver.list.',
        required: true,
        inPath: true,
      ),
      OpParam.string('q', description: 'Search text.', required: true),
      OpParam.integer('start', description: 'Page offset (default 0).'),
      OpParam.integer('limit', description: 'Page size.'),
    ],
  ),

  // ── 互联 ──────────────────────────────────────────────────────────────
  const OpDescription(
    id: 'peer.list',
    method: 'GET',
    pattern: '/api/admin/peers',
    summary:
        'List interconnect peers: hosts this device connects to as a client, '
        'and devices paired to this device\'s host (tokens only as yes/no).',
  ),
  const OpDescription(
    id: 'peer.host.status',
    method: 'GET',
    pattern: '/api/admin/peers/host',
    summary:
        'Status of this device\'s interconnect host server (running, enabled, '
        'port, paired device count).',
  ),
  OpDescription(
    id: 'peer.host.start',
    method: 'POST',
    pattern: '/api/admin/peers/host/start',
    summary:
        'Start this device\'s interconnect host server (same as the "Enable '
        'host" switch). Undo stops it again if it was not running before.',
    risk: OpRisk.write,
    undo: _hostRunningUndo(kit),
  ),
  OpDescription(
    id: 'peer.host.stop',
    method: 'POST',
    pattern: '/api/admin/peers/host/stop',
    summary:
        'Stop this device\'s interconnect host server and keep it disabled. '
        'Undo starts it again if it was running before.',
    risk: OpRisk.write,
    undo: _hostRunningUndo(kit),
  ),
  const OpDescription(
    id: 'peer.pair',
    method: 'POST',
    pattern: '/api/admin/peers/pair',
    summary:
        'Pair this device with an interconnect host from a fushi://pair link. '
        'The host gets a device token, so this cannot be undone from here. '
        'Links needing a PIN must be paired in the app.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.remoteUrl(
        'link',
        description: 'The fushi://pair link the user provided.',
        required: true,
      ),
      OpParam.userGate(
        'confirm',
        description: 'User checked the link and approved pairing.',
      ),
    ],
  ),
  const OpDescription(
    id: 'peer.pair-link.create',
    method: 'POST',
    pattern: '/api/admin/peers/pair-link',
    summary:
        'Issue a one-time pairing link from this device\'s host (same as the '
        'pairing QR code). The link is a pairing credential; issuing a new one '
        'voids the previous one. The link itself is shown to the user only.',
    risk: OpRisk.irreversible,
    // 票据是一次性配对凭据：只给用户看，不进 LLM 上下文。
    sensitiveResult: true,
  ),
  const OpDescription(
    id: 'peer.pair-link.revoke',
    method: 'DELETE',
    pattern: '/api/admin/peers/pair-link',
    summary:
        'Void the current one-time pairing link and any pairing session '
        'opened with it.',
    risk: OpRisk.irreversible,
  ),
  const OpDescription(
    id: 'peer.client.revoke',
    method: 'DELETE',
    pattern: '/api/admin/peers/clients/:peerId',
    summary:
        'Revoke a device paired to this device\'s host (deletes its token; it '
        'must pair again).',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'peerId',
        description: 'peerId from peer.list clients.',
        required: true,
        inPath: true,
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed revoking the device.',
      ),
    ],
  ),
  const OpDescription(
    id: 'peer.host.forget',
    method: 'DELETE',
    pattern: '/api/admin/peers/hosts/:host',
    summary:
        'Forget a host this device connects to (all its addresses and its '
        'pairing token); pairing again is needed.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      // 只从已存的主机表里删，不请求它。
      OpParam.storedAddress(
        'host',
        description: 'hostId or URL from peer.list hosts.',
        required: true,
        inPath: true,
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed forgetting the host.',
      ),
    ],
  ),

  // ── 存储 ──────────────────────────────────────────────────────────────
  const OpDescription(
    id: 'storage.migrate',
    method: 'POST',
    pattern: '/api/admin/storage/migrate',
    summary:
        'Move the app data directory to a new location (closes the database, '
        'moves every file, restarts the app). dryRun=true only shows the '
        'resolved target paths. Cannot be undone automatically.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.writePath(
        'path',
        description: 'Absolute target directory.',
        required: true,
      ),
      OpParam.boolean(
        'dryRun',
        description: 'Only resolve and validate the target, change nothing.',
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed moving the data directory.',
      ),
    ],
  ),
  const OpDescription(
    id: 'storage.migrate-status',
    method: 'GET',
    pattern: '/api/admin/storage/migrate',
    summary: 'Progress and last result of a data directory migration.',
  ),
  const OpDescription(
    id: 'storage.root',
    method: 'GET',
    pattern: '/api/admin/storage/root',
    summary:
        'Current data directories (documents, support, temp, database) and '
        'whether a custom data root is used.',
  ),
  const OpDescription(
    id: 'storage.usage',
    method: 'GET',
    pattern: '/api/admin/storage/usage',
    summary: 'Disk usage per storage category and the total.',
  ),
];

/// 前台、后台归档都必须持有导出时的内容摘要，旧凭据只有路径或时间时保留文件。
OpUndo _createdFileUndo(OpDescribeKit kit) => OpUndo(
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Map<Object?, Object?> map = result is Map
        ? result
        : const <Object?, Object?>{};
    final Object? path = map['path'];
    return OpUndoRecord(
      payload: <String, Object?>{
        'path': path is String ? path : null,
        'bytes': map['bytes'],
        'modifiedUs': map['modifiedUs'],
        'digest': map['digest'],
        'exportId': map['exportId'],
      },
      after: path is String ? path : null,
    );
  },
  ownedFields: const <String>{'createdArchive'},
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!fields.contains('createdArchive')) {
      return const OpUndoOutcome.superseded();
    }
    final Object? path = payload['path'];
    if (path is! String) return const OpUndoOutcome.failed('没有记录文件路径');
    final AppModel app = kit.context.appModel;
    final Object? lock = app.beginBackupExport();
    if (lock == null) return const OpUndoOutcome.failed('备份或恢复正在进行中');
    try {
      Map<Object?, Object?> expected = payload;
      if (payload['bytes'] == null) {
        final Object? status = await kit.callRoute(
          'GET',
          '/api/admin/backups/status',
        );
        final Object? last = status is Map ? status['last'] : null;
        if (last is! Map ||
            last['state'] != 'completed' ||
            last['path'] != path ||
            payload['exportId'] == null ||
            last['exportId'] != payload['exportId']) {
          return const OpUndoOutcome.superseded('无法确认后台导出文件的身份');
        }
        expected = last;
      }
      final File file = File(path);
      final Object? digest = expected['digest'];
      final FileStat stat = await file.stat();
      if (digest is! String ||
          stat.type != FileSystemEntityType.file ||
          stat.size != expected['bytes'] ||
          stat.modified.microsecondsSinceEpoch != expected['modifiedUs'] ||
          !await removeCreatedFileIfCurrent(file, digest)) {
        return const OpUndoOutcome.superseded('无法确认文件仍是本次导出的归档，已保留');
      }
      return const OpUndoOutcome.done();
    } on FileSystemException catch (error) {
      return OpUndoOutcome.failed(error.toString());
    } finally {
      app.endBackupExport(lock);
    }
  }),
);

/// 互联 host 起停的撤销：执行前记下是否在运行，撤销时回到那个状态；当前状态
/// 已不是这次执行的结果（之后又手动起停过）报 superseded。
OpUndo _hostRunningUndo(OpDescribeKit kit) => kit.snapshotUndo(
  read: (Map<String, String> params) => _hostRunning(kit),
  ownedFields: const <String>{'running'},
  recordExtra: (CtlCall call, Map<String, Object?> before, Object? result) =>
      <String, Object?>{
        'hostRevision': result is Map ? result['hostRevision'] : null,
      },
  restore: ConditionalRestore(
    (Map<String, Object?> payload, Set<String> fields) =>
        restoreHostRunning(kit.context, payload, fields),
  ),
  newValue: (CtlCall call, Object? result) =>
      result is Map ? result['running'] == true : null,
);

Future<bool> _hostRunning(OpDescribeKit kit) async {
  final Object? status = await kit.callRoute('GET', '/api/admin/peers/host');
  return status is Map && status['running'] == true;
}
