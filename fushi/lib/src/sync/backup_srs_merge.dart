/// 备份里的复习数据落进本机新代库（G11-4）：合并导入与覆盖还原共用。在备份合并引擎
/// 之外——它要直接拿主库写 `profiles` 行，而引擎只拿门面（`BackupMergeTarget`）。
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_backup_merge.dart'
    show
        SrsBackupLandUnit,
        SrsBackupMergeResult,
        mergeSrsFromBackup,
        srsLocalProfilesOf;
import 'package:fushi_srs/fushi_srs.dart' show SrsCore;

/// 把备份里的复习数据（[units]）按 profile uid / 名字对上本机 profile 落进本机新代库 [localSrs]（铁律 E 新代口径，规则
/// 见 [mergeSrsFromBackup]）：profile 行写主库 [db]。合并导入与覆盖还原（[freshLibrary]：目标是新建的空库）共用这一个
/// 入口。新建的「（备份）」profile 与通用路径一样直接插 profiles 行。[confirmed] 见 [mergeSrsFromBackup]。
Future<List<SrsBackupMergeResult>> mergeSrsIntoLocal({
  required FushiDatabase db,
  required SrsCore localSrs,
  required List<SrsBackupLandUnit> units,
  required bool confirmed,
  bool freshLibrary = false,
}) => mergeSrsFromBackup(
  units: units,
  localProfiles: () => srsLocalProfilesOf(db),
  localSrs: localSrs,
  confirmed: confirmed,
  freshLibrary: freshLibrary,
  nowMs: DateTime.now().millisecondsSinceEpoch,
  createProfile: (String name, String uid) =>
      insertSrsRestoredProfile(db, name: name, uid: uid),
);

/// 插一个 profile 行「[name]」并让它用 uid [uid]（备份复习数据新建的「（备份）」profile），回自增 id。这个 uid 已经
/// 有行时不重复插（覆盖还原的启动恢复会重放），回那一行的 id。
Future<int> insertSrsRestoredProfile(
  FushiDatabase db, {
  required String name,
  required String uid,
}) async {
  final QueryRow? existing = await db
      .customSelect(
        'SELECT id FROM main.profiles WHERE uid = ?',
        variables: <Variable<Object>>[Variable<String>(uid)],
      )
      .getSingleOrNull();
  if (existing != null) return existing.read<int>('id');
  final int now = DateTime.now().millisecondsSinceEpoch;
  await db.customStatement(
    'INSERT INTO main.profiles (name, created_at, updated_at) '
    'VALUES (?, ?, ?)',
    <Object>[name, now, now],
  );
  final int id =
      (await db.customSelect('SELECT last_insert_rowid() AS id').getSingle())
          .read<int>('id');
  await db.adoptProfileUid(id, uid);
  return id;
}
