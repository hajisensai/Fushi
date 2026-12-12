/// app 当互联 host 时收到的别的设备的备份（自动备份第五期，docs/specs/2026-11-25-auto-backup-restore-points.md）。
///
/// 手机开着「复制到服务器」时，经通用 WebDAV 把定时还原点写进 host 的同步根
/// `fushi-data/__backups__/<设备键>/<id>/`。app 当 host 时 WebDAV 根是 `<数据根>/sync-data`
/// （`FushiSyncServer.syncDataDir`），所以收件箱的位置是确定的，与 host 此刻开没开无关：关了 host
/// 留下的副本照样能列出、导出、清理。
///
/// 读盘 / 删盘与校验全在 fushi_core 的 [DeviceBackupInbox]（与无头服务端共用），这里只补 app 侧的两件
/// 事：排除本机自己的设备键，以及把目录遍历挪到后台 isolate。不 import AppModel（import 大环守卫），
/// 本机设备键由调用方给。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show
        DeviceBackupInbox,
        ReceivedDeviceBackup,
        ReceivedDeviceBackupGroup,
        runIsolateWithRoots;
import 'package:fushi_engine/storage/storage_tree_walk.dart' show treeBytesSync;
import 'package:fushi_engine/sync/sync_root_folder.dart'
    show kSyncRootFolderName;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/foundation/storage_area.dart'
    show EngineStorageArea, StorageAreaPath;

/// app 当 host 时客户端同步根（`<数据根>/sync-data/fushi-data`）的位置；[databaseDirectory] 是
/// `AppModel.databaseDirectory`。
String appInterconnectSyncRoot(String databaseDirectory) => p.join(
  EngineStorageArea.interconnectSyncData.pathUnder(databaseDirectory),
  kSyncRootFolderName,
);

/// 导出收到的一份备份时的文件名：`fushi-backup-<设备键>-<id>.zip`（带设备键，免得几台设备同一时刻的
/// 备份撞名）。
String receivedDeviceBackupExportFileName(ReceivedDeviceBackup copy) =>
    _exportFileName(copy.deviceKey, copy.id);

String _exportFileName(String deviceKey, String id) =>
    'fushi-backup-$deviceKey-$id.zip';

/// [syncRootDirectory] 下收件箱里除 [ownDeviceKey] 以外的设备分组（同步，给后台 isolate 跑）。
List<ReceivedDeviceBackupGroup> listReceivedDeviceBackupsSync(
  String syncRootDirectory,
  String ownDeviceKey,
) => <ReceivedDeviceBackupGroup>[
  for (final ReceivedDeviceBackupGroup g in DeviceBackupInbox(
    syncRootDirectory,
    treeBytes: treeBytesSync,
  ).list())
    if (g.deviceKey != ownDeviceKey) g,
];

/// 收到的别的设备的备份：列出（排除本机）、取 zip、导出、删一份 / 删一台设备。
class ReceivedDeviceBackups {
  ReceivedDeviceBackups({
    required this.syncRootDirectory,
    required this.ownDeviceKey,
  }) : inbox = DeviceBackupInbox(syncRootDirectory, treeBytes: treeBytesSync);

  /// app 的收件箱：`<databaseDirectory>/sync-data/fushi-data/__backups__`。
  factory ReceivedDeviceBackups.forApp({
    required String databaseDirectory,
    required String ownDeviceKey,
  }) => ReceivedDeviceBackups(
    syncRootDirectory: appInterconnectSyncRoot(databaseDirectory),
    ownDeviceKey: ownDeviceKey,
  );

  /// WebDAV 根下的 `fushi-data/`。
  final String syncRootDirectory;

  /// 本机自己的设备键（`backupDeviceKey`）：不列、不删。
  final String ownDeviceKey;

  final DeviceBackupInbox inbox;

  /// 按设备分组（最新副本新的设备在前），本机自己的键不在里面。目录遍历在后台 isolate 里跑。
  Future<List<ReceivedDeviceBackupGroup>> list() {
    final String root = syncRootDirectory;
    final String own = ownDeviceKey;
    return runIsolateWithRoots(() => listReceivedDeviceBackupsSync(root, own));
  }

  void _checkNotOwn(String deviceKey) {
    if (deviceKey == ownDeviceKey) {
      throw ArgumentError.value(deviceKey, 'device', 'this device');
    }
  }

  /// 那一份的 zip（导出就是把它交给另存为 / 分享面板）；本机的键 / 不合格的键或 id 抛
  /// [ArgumentError]，不存在或不完整返回 null。
  File? archiveOf(String deviceKey, String id) {
    _checkNotOwn(deviceKey);
    return inbox.archiveOf(deviceKey, id);
  }

  /// 把那一份的 zip 复制到本机 [destination]（ctl / CLI 的导出；界面版是把 [archiveOf] 交给另存为 /
  /// 分享面板）。[destination] 是已存在的目录时写成其中的 `fushi-backup-<设备键>-<id>.zip`，否则就是目标
  /// 文件路径（上级目录要已存在）。返回写出的文件；那一份不存在或不完整返回 null。目标已存在抛
  /// [PathExistsException]（不覆盖）；本机的键 / 不合格的键或 id 抛 [ArgumentError]。先写同目录的
  /// `.part` 再改名，中途失败不留半截文件。
  Future<File?> copyArchiveTo(
    String deviceKey,
    String id,
    String destination,
  ) async {
    final File? archive = archiveOf(deviceKey, id);
    if (archive == null) return null;
    final String target = await Directory(destination).exists()
        ? p.join(destination, _exportFileName(deviceKey, id))
        : destination;
    if (await FileSystemEntity.type(target) != FileSystemEntityType.notFound) {
      throw PathExistsException(
        target,
        const OSError('already exists'),
        'export target exists',
      );
    }
    final File partial = File('$target.part');
    try {
      await archive.copy(partial.path);
      return await partial.rename(target);
    } on Object {
      if (await partial.exists()) await partial.delete();
      rethrow;
    }
  }

  /// 删一份（含没写完的）；不存在返回 false。
  Future<bool> deleteCopy(String deviceKey, String id) {
    _checkNotOwn(deviceKey);
    return inbox.deleteCopy(deviceKey, id);
  }

  /// 删一台设备的全部；不存在返回 false。
  Future<bool> deleteDevice(String deviceKey) {
    _checkNotOwn(deviceKey);
    return inbox.deleteDevice(deviceKey);
  }
}
