/// v185（第 7 批）：本批全部持久化变化的**唯一**台阶（v183 / v184 已随 develop 发到 debug 包，
/// 本批不改它们）。各段按依赖顺序跑，每段都可重跑（列 / 表按存在性守卫、触发器同名先删再建、
/// 搬盘与偏好改写各自幂等），中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. DDL（拍板台 `design-b3-n1-jimaku-pin` / `design-b3-n1-play-while-dl` /
///    `design-arch-i5-playlist-reimport`）：
///    - `video_download_jobs.subtitle_pin_json`、`video_download_subscriptions.subtitle_pin_json`
///      ——字幕条目钉选（`VideoDownloadSubtitlePin`）；
///    - `video_download_jobs.imported_early_at`——边下边播的提前入库标记；
///    - 新表 `music_playlist_file_imports`——自动导入歌单的列表文件指纹与导入基线。
///    存量全部 NULL / 空表：没有钉选、没有提前入库过、v185 之前导入的歌单没有基线（不自动覆盖）。
/// 2. 受管文件触发器按当前账本声明重建（`video_books.video_path` / `playlist_json` 加了
///    选择器副本区域的账本声明，拍板台 `design-b3-d3-playlist-ledger`）。
/// 3. 缓存根里的存量选择器副本搬进 `<support>/imported_videos` 并整库改写路径、回填账本
///    （[adoptCachedPickedVideoCopies]）。排在 2 之后：改写在新触发器下入账本队列。
/// 4. 互联配对列表：认领实体化成行上的 hostId、全局回落凭据实体化成行内凭据后删全局键
///    （[materializeInterconnectPairing]，拍板台 `design-b5-host-repair-evidence` c、`pr4751a`）。
///
/// 新列 / 新表没有新索引；台阶收尾的 `_createDeclaredIndexes` 照常按声明建齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../database_host_context.dart';
import '../v183/managed_file_triggers.dart';
import 'pairing_credentials.dart';
import 'picked_video_copies.dart';

/// v185 各段的计数（测试与诊断用）。
final class V185UpgradeReport {
  /// 见类型。
  V185UpgradeReport({required this.pickedCopies, required this.pairing});

  /// 第 3 段。
  final V185PickedCopyReport pickedCopies;

  /// 第 4 段。
  final V185PairingReport pairing;
}

/// 跑 v185（见库文档）。[columnExists] / [tableExists] 是库的存在性探测（从 v78 以前升上来的
/// 库在 v78 用当前表定义建过下载任务表，那时已经带着新列）。
Future<V185UpgradeReport> runV185Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required DatabaseHostContext host,
  required Future<bool> Function(String table, String column) columnExists,
  required Future<bool> Function(String table) tableExists,
}) async {
  if (!await columnExists('video_download_jobs', 'subtitle_pin_json')) {
    await migrator.addColumn(
      db.videoDownloadJobs,
      db.videoDownloadJobs.subtitlePin,
    );
  }
  if (!await columnExists('video_download_jobs', 'imported_early_at')) {
    await migrator.addColumn(
      db.videoDownloadJobs,
      db.videoDownloadJobs.importedEarlyAt,
    );
  }
  if (!await columnExists(
    'video_download_subscriptions',
    'subtitle_pin_json',
  )) {
    await migrator.addColumn(
      db.videoDownloadSubscriptions,
      db.videoDownloadSubscriptions.subtitlePin,
    );
  }
  if (!await tableExists('music_playlist_file_imports')) {
    await migrator.createTable(db.musicPlaylistFileImports);
  }
  await recreateManagedFileTriggers(db, migrator, schemaVersion: 185);
  final V185PickedCopyReport pickedCopies = await adoptCachedPickedVideoCopies(
    db,
    await host.resolveRoots(),
  );
  final V185PairingReport pairing = await db.transaction(
    () => materializeInterconnectPairing(db),
  );
  return V185UpgradeReport(pickedCopies: pickedCopies, pairing: pairing);
}
