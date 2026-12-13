/// 互联 host 上设备备份命名空间（`fushi-data/__backups__/<设备键>/…`，自动备份第 4 期 A）的写入边界：
/// 设备键怎么从设备 id 推出来（设备端写目录名、host 认写入方用同一个函数），哪些 WebDAV 写落在这个
/// 命名空间里、该归哪台设备，以及每台设备在 host 上最多占多少。
///
/// 规则（docs/specs/2026-11-25-auto-backup-restore-points.md「Phase 4 decisions」）：
/// - 已配对设备只能写 / 删**自己的**设备目录（`backupDeviceKey(它配对时报的设备 id)`）；别的设备目录、
///   命名空间本身、以及它的上级（同步根、WebDAV 根）一律拒绝删除。共享口令与 `legacy-` 行认不出是哪台
///   设备，在这个命名空间里什么都不能写。读（PROPFIND / GET / HEAD）不限：设备可以把别的设备的副本取回。
/// - 每台设备的目录总量有上限（[kDeviceBackupQuotaBytes]）：写入前按目录现有占用 + 这次的字节判，
///   超了回 507，写到一半超了也中止并删掉临时文件。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_core/fushi_core.dart' show kDeviceBackupsNamespace;
import 'package:fushi_engine/sync/sync_root_folder.dart';
import 'package:path/path.dart' as p;

/// 写进还原点 / 副本元数据、云端 / 服务器设备子目录名的设备键：同步设备 id 的 sha1 前 16 位（副本在共用
/// 文件夹 / 云端 / 服务器，原始 id 不露出去；同一台设备永远同一个键）。互联 host 用同一个函数从已配对设备
/// 的 peerId（= 它配对时报的同步设备 id）推出它能写的目录。
String backupDeviceKey(String rawDeviceId) =>
    sha1.convert(utf8.encode(rawDeviceId)).toString().substring(0, 16);

/// 每台设备在 host 上的设备备份目录最多占多少字节（5 GiB）。设备端自己的保留上限更小
/// （`kRestorePointScheduledRetention` 1 GiB，最新一份永远留），这个上限只挡出了问题 / 被攻破的设备把
/// host 的盘写满。
const int kDeviceBackupQuotaBytes = 5 * 1024 * 1024 * 1024;

/// 一次 WebDAV 写的目标相对设备备份命名空间的位置。
sealed class DeviceBackupWriteTarget {
  const DeviceBackupWriteTarget();
}

/// 与命名空间无关（不在里面，也不是它的上级）。
final class OutsideDeviceBackups extends DeviceBackupWriteTarget {
  const OutsideDeviceBackups();
}

/// 命名空间的上级（WebDAV 根、同步根）或命名空间本身：删它等于删所有设备的备份。
final class DeviceBackupsContainer extends DeviceBackupWriteTarget {
  const DeviceBackupsContainer({required this.isNamespace});

  /// 正好是 `__backups__` 本身（建它无害，删它不行）。
  final bool isNamespace;
}

/// 某台设备的目录或它里面的东西。
final class DeviceBackupSlot extends DeviceBackupWriteTarget {
  const DeviceBackupSlot({required this.deviceKey, required this.slotRelative});

  /// 路径里的设备目录名（原样，大小写不改）。
  final String deviceKey;

  /// 设备目录相对 WebDAV 根（同步数据目录）的路径段，给量占用用。
  final List<String> slotRelative;
}

/// [relativeSegments]：写入目标相对 WebDAV 根（host 的同步数据目录）的路径段，已经规整过（没有 `.` /
/// `..`）。命名空间的两段按不分大小写比：大小写不敏感的盘上 `FUSHI-DATA/__BACKUPS__` 就是同一个目录，
/// 不能借大小写绕过。
DeviceBackupWriteTarget classifyDeviceBackupWrite(
  List<String> relativeSegments,
) {
  final List<String> prefix = <String>[
    kSyncRootFolderName,
    kDeviceBackupsNamespace,
  ];
  final List<String> segs = <String>[
    for (final String s in relativeSegments)
      if (s.isNotEmpty && s != '.') s,
  ];
  final int common = segs.length < prefix.length ? segs.length : prefix.length;
  for (int i = 0; i < common; i++) {
    if (segs[i].toLowerCase() != prefix[i].toLowerCase()) {
      return const OutsideDeviceBackups();
    }
  }
  if (segs.length <= prefix.length) {
    return DeviceBackupsContainer(isNamespace: segs.length == prefix.length);
  }
  return DeviceBackupSlot(
    deviceKey: segs[prefix.length],
    slotRelative: segs.sublist(0, prefix.length + 1),
  );
}

/// [fsPath] 相对 [root] 的路径段（都已规整，[fsPath] 在 [root] 之内）。
List<String> deviceBackupRelativeSegments(String root, String fsPath) {
  if (p.equals(root, fsPath)) return const <String>[];
  return p.split(p.relative(fsPath, from: root));
}
