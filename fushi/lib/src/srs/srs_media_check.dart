/// 媒体检查（只读盘点）的 app 装配：把本机上本库之外、可能还提到复习媒体的来源交给
/// `srsTakeMediaInventory`（fushi_engine `srs_media_inventory.dart`，归类规则在那边）。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show RestorePointDatabase, RestorePointStore;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_inventory.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart'
    show SrsMetaLine, srsFormatMoment;
import 'package:fushi/src/srs/srs_card_tts_audio.dart' show kSrsTtsCachePrefix;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_messages.dart'
    show restorePointKindLabel;
import 'package:fushi/src/sync/auto_backup/restore_point_catalog.dart';

/// 本库之外的来源：待发制卡队列（同步队列）、卡片来源回看的草稿、每一个带复习数据的还原点。
List<SrsMediaSource> srsMediaCheckSources({
  required Directory pendingMines,
  required Directory drafts,
  required Iterable<RestorePointEntry> restorePoints,
  required Directory tempParent,
}) => <SrsMediaSource>[
  SrsMediaJsonDirectorySource(
    SrsMediaKeeper.syncQueue,
    t.srs_media_check_source_pending_mines,
    pendingMines.path,
  ),
  SrsMediaJsonDirectorySource(
    SrsMediaKeeper.draft,
    t.srs_media_check_source_drafts,
    drafts.path,
  ),
  for (final RestorePointEntry e in restorePoints) ...<SrsMediaSource>[
    if (e.point?.rawDatabasePath(RestorePointDatabase.srs)
        case final String path)
      SrsMediaSnapshotSource(_restorePointLabel(e), path),
    if (e.archivePath case final String path)
      SrsMediaArchiveSource(_restorePointLabel(e), path, tempParent),
  ],
];

String _restorePointLabel(RestorePointEntry e) =>
    t.srs_media_check_source_restore_point(
      name: SrsMetaLine.join(<String>[
        restorePointKindLabel(e),
        srsFormatMoment(e.createdAt.millisecondsSinceEpoch),
      ]),
    );

/// [store] 的媒体目录 [mediaRoot] 的盘点。[databaseDirectory] / [backupFolder] = 还原点的默认目录与自定义文件夹。
///
/// 依赖全由调用方（牌组列表页）给：本文件与盘点页不 import provider / AppModel，不进 `lib/` 的大 import 环。
Future<SrsMediaInventory> takeSrsMediaCheck({
  required SrsDbStore store,
  required Directory mediaRoot,
  required String databaseDirectory,
  required String? backupFolder,
}) async {
  final List<RestorePointEntry> points = listRestorePointEntries(
    dbDirectory: databaseDirectory,
    extraRoots: <String>[?backupFolder],
  );
  // 读它们的途中不让保留规则删掉。
  final List<void Function()> holds = <void Function()>[
    for (final RestorePointEntry e in points)
      if (e.point != null) RestorePointStore.hold(e.path),
  ];
  try {
    return await srsTakeMediaInventory(
      store,
      mediaRoot,
      sources: srsMediaCheckSources(
        pendingMines: await AppPaths.areaDirectory(
          EngineStorageArea.pendingMineQueue,
        ),
        drafts: await AppPaths.areaDirectory(AppStorageArea.cardSourceDrafts),
        restorePoints: points,
        tempParent: await AppPaths.sessionTempDirectory(),
      ),
      cachePrefixes: const <String>[kSrsTtsCachePrefix],
      libraryLabel: t.srs_media_check_source_library,
    );
  } finally {
    for (final void Function() release in holds) {
      release();
    }
  }
}
