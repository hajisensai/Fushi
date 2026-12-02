part of '../backup_service.dart';

// 包内库与本机之间的路径换算（第 3 批 D2-backup，设计
// `docs/specs/2026-12-01-batch3-single-migration.md` §4.1）。
//
// 库里存逻辑路径（`StoredPath`）以后，恢复 / 合并不再按「源设备的内容根前缀 → 本机根」改写
// 全库（旧 `path_rebase.part.dart` 的五个 rebaser 已删）。`fushi-root://` 的值换设备原样就能
// 解析；剩下三件事都出在「两个库各说各的」：
//
// 1. 格式 1 的包内库存的是**源设备**的绝对路径：按包里记录的源设备根迁到 v183
//    （`AppDatabaseHostContexts.backupBlob(meta.sourceRoots)`，[_migrateBackupBlob]）。
// 2. 随包散文件（导入视频、下载根里的在线漫画）恢复后的落点与原值不同：只改这些值
//    （[_relocatePackedPaths]）。
// 3. `fushi-src://<id>/` 的 id 是各库自己的 `media_sources` 自增 id。行跨库搬动时换成目标库
//    的 id（[_sourcePathTranslator]）：合并时包内库副本 → 本机；覆盖时本机 bak 回灌的设备
//    本地表 → 换进来的库。

/// 打开包内库的开库上下文：恢复、合并、合并预览、清单窥探、复习备料同一个入口
/// （[BackupRestoreService.debugBackupBlobHostContext] 只给测试换）。
DatabaseHostContext _backupBlobContext(StorageRootTable sourceRoots) =>
    BackupRestoreService.debugBackupBlobHostContext?.call(sourceRoots) ??
    AppDatabaseHostContexts.backupBlob(sourceRoots);

/// 包内库迁到当前 schema 后、与路径有关的事实（[_migrateBackupBlob]）。
final class _BackupBlobPaths {
  const _BackupBlobPaths({required this.sources, required this.packed});

  /// 包内库自己的本地来源根：`media_sources.id` → 源设备上的 `root_path`。
  final Map<int, String> sources;

  /// 随包散文件：包内库里的库内路径 → 包内路径（`videos/…`、`download_manga/<bookKey>`），
  /// 已归一成格式 2 的形态（[BackupMeta.externalFiles]）。
  final Map<StoredPath, String> packed;

  /// 随包视频文件的库内路径（合并引擎按它只收能播的本地视频行，TODO-1261）。
  Set<StoredPath> get packedVideos => <StoredPath>{
    for (final MapEntry<StoredPath, String> e in packed.entries)
      if (e.value.startsWith('$_videosPrefix/')) e.key,
  };

  /// 把 [packed] 的键经 [map] 换一遍（包内库的 `fushi-src://` 换成目标库的 id 之后，键要
  /// 跟着换，才与行里的值逐字节相同）。
  _BackupBlobPaths mapKeys(StoredPath Function(StoredPath path) map) =>
      _BackupBlobPaths(
        sources: sources,
        packed: <StoredPath, String>{
          for (final MapEntry<StoredPath, String> e in packed.entries)
            map(e.key): e.value,
        },
      );
}

/// 打开 [dbPath] 上的包内库（解出来的副本）迁到当前 schema——格式 1 的包按**源设备**根做
/// v183（设计 §2.3「备份恢复 / 合并打开包内库」）——并读出 [_BackupBlobPaths]。
///
/// 随包散文件归一成格式 2 的形态：格式 2 直接取 [BackupMeta.externalFiles]；格式 1 的
/// `videoFiles`（源设备绝对路径）用与 v183 **同一个**换算器（同一张源设备根表、同一份库里
/// 定义的根、同一份旧容器提示）换成库内路径，与行里改写出的值逐字节相同；格式 1 不记下载根
/// 漫画，按包里实际带着的 `download_manga/<bookKey>/` 认那几本书的 `extract_dir`。
///
/// 迁移失败照常抛（调用方在任何破坏性动作之前调，抛了本机什么都没动）。
Future<_BackupBlobPaths> _migrateBackupBlob({
  required String dbPath,
  required BackupMeta? meta,
  required Archive archive,
}) async {
  final StorageRootTable sourceRoots =
      meta?.sourceRoots ?? StorageRootTable.none;
  final FushiDatabase db = FushiDatabase.atFile(
    dbPath,
    hostContext: _backupBlobContext(sourceRoots),
  );
  try {
    // 首条语句触发开库与迁移。
    await db.customStatement('PRAGMA user_version');
    final DatabaseDefinedRoots defined = await readDatabaseDefinedRoots(db);
    final Map<StoredPath, String> packed = <StoredPath, String>{};
    if (meta != null && meta.formatVersion >= 2) {
      for (final MapEntry<String, String> e in meta.externalFiles.entries) {
        final StoredPath key;
        try {
          key = StoredPath.parse(e.key);
        } on FormatException catch (error) {
          // 清单坏了一条：这条散文件找不到要改的行，文件照样解出来，行保持原值。
          debugPrint('BackupRestoreService: bad externalFiles key: $error');
          continue;
        }
        packed[key] = e.value;
      }
    } else {
      final StoredPathMapper mapper = buildStoredPathMapper(
        sourceRoots,
        defined,
        legacyHints: AppDatabaseHostContexts.backupBlobLegacyHints,
      );
      for (final MapEntry<String, String> e
          in meta?.videoFiles.entries ?? <MapEntry<String, String>>[]) {
        if (e.key.isEmpty) continue;
        packed[mapper.classify(e.key)] = p.posix.join(_videosPrefix, e.value);
      }
      final Set<String> mangaKeys = _archiveDownloadMangaBookKeys(archive);
      if (mangaKeys.isNotEmpty) {
        for (final EpubBookRow b in await db.getAllEpubBooks()) {
          final StoredPath? extractDir = b.extractDir;
          if (extractDir == null || !mangaKeys.contains(b.bookKey)) continue;
          packed[extractDir] = p.posix.join(_downloadMangaPrefix, b.bookKey);
        }
      }
    }
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    return _BackupBlobPaths(sources: defined.sources, packed: packed);
  } finally {
    await db.close();
  }
}

/// 包里带着书目录的下载根漫画（`download_manga/<bookKey>/…` 的 bookKey）。
Set<String> _archiveDownloadMangaBookKeys(Archive archive) => <String>{
  for (final ArchiveFile f in archive.files)
    if (f.isFile)
      if (BackupRestoreService._firstSegmentUnder(
            f.name.replaceAll(r'\', '/'),
            _downloadMangaPrefix,
          )
          case final String key)
        key,
};

/// `fushi-src://<from 的来源 id>/…` → 目标库的形态：按 [fromSources]（行原来所在库的来源根）
/// 解析成绝对路径，再用目标库的换算器 [to] 重新判根——目标库登记了同一个文件夹的来源时落到
/// 它的 id，否则落进包住它的受管根或 `fushi-ext:`（原样保留绝对路径，与 v182 存绝对路径时
/// 一样无损）。别的形态原样（`fushi-root://` 换设备本来就能解析）。
///
/// 来源 id 在 [fromSources] 里找不到的值原样返回：v183 与运行期只为存在的来源写
/// `fushi-src://`，删来源时它名下的值先改判（`rehomeStoredPathsOfSource`），库里不会有这种值。
StoredPath Function(StoredPath path) _sourcePathTranslator(
  Map<int, String> fromSources,
  StoredPathMapper to,
) {
  final StoredPathMapper from = StoredPathMapper(
    roots: StorageRootTable.none,
    sources: fromSources,
  );
  return (StoredPath path) {
    if (path is! SourcePath) return path;
    final String? absolute = from.tryResolve(path);
    if (absolute == null) return path;
    return to.classify(absolute);
  };
}

/// 本机（[db] 所在的库，加上本宿主登记的受管根）的换算器：行落进 [db] 之后按它判根。
Future<StoredPathMapper> _mapperOf(FushiDatabase db) async =>
    buildStoredPathMapper(
      rootRegistry.hostRoots,
      await readDatabaseDefinedRoots(db),
    );

/// 把 [db] 里 `fushi-src://` 的值经 [translate] 换掉：[tables] 给了时只改这些表的路径列（不改
/// 偏好），否则改全库路径列与路径类偏好（[rewriteAllStoredPaths]）。须在调用方的事务里调。
Future<void> _rewriteSourcePaths(
  FushiDatabase db,
  StoredPath Function(StoredPath path) translate, {
  Set<String>? tables,
}) async {
  if (tables == null) {
    await rewriteAllStoredPaths(db, translate);
    return;
  }
  final PathElementMapper elements = MappingStoredPathElements(translate);
  final StoredPathColumnCounts counts = StoredPathColumnCounts();
  for (final StoredPathColumn spec in kStoredPathColumns) {
    if (!tables.contains(spec.of(db).tableName)) continue;
    final String col = storedPathColumnSql(db, spec).col;
    await rewriteStoredPathColumn(
      db,
      spec,
      where: "instr($col, '${StoredPath.sourcePrefix}') > 0",
      elements: elements,
      counts: counts,
    );
  }
  await refreshMusicTrackPathKeys(db);
}

/// 包内库副本（[db]，已迁到当前 schema）里的 `fushi-src://` 换成本机库（[liveDefined]）的
/// 来源 id，再交给合并引擎 ATTACH：合并按值原样插行（引擎不搬 `media_sources`，来源整数 id
/// 两库互不相干，BUG-5392 同类）。返回换过键的 [paths]。
Future<_BackupBlobPaths> _alignBlobSourcePathsWithLive(
  String blobPath,
  _BackupBlobPaths paths,
  DatabaseDefinedRoots liveDefined,
) async {
  if (paths.sources.isEmpty) return paths;
  final StoredPath Function(StoredPath path) translate = _sourcePathTranslator(
    paths.sources,
    buildStoredPathMapper(rootRegistry.hostRoots, liveDefined),
  );
  final FushiDatabase db = FushiDatabase.atFile(
    blobPath,
    hostContext: AppDatabaseHostContexts.localCopy,
  );
  try {
    await db.transaction(() => _rewriteSourcePaths(db, translate));
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
  return paths.mapKeys(translate);
}

/// 本机库（[dbDirectory]）里定义的根；还没有库（全新安装）时为空。
Future<DatabaseDefinedRoots> _liveDefinedRoots(String dbDirectory) async {
  if (!File(AppStorageArea.mainDatabase.pathUnder(dbDirectory)).existsSync()) {
    return DatabaseDefinedRoots.none;
  }
  final FushiDatabase db = FushiDatabase(
    dbDirectory,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    return await readDatabaseDefinedRoots(db);
  } finally {
    await db.close();
  }
}

/// 随包散文件解到本机之后，把**引用它们的值**改到落点（设计 §4.1：外部文件天然要改写，只改
/// 这些值，不是旧意义上的全库改写）。[targets] 是包内前缀 → 本机落点目录（`videos` →
/// 恢复视频区域、`download_manga` → 本机当前下载根的 manga 域）；没给落点的前缀（该类别没勾 /
/// 调用方不管这类文件）不改。落点按本机写入边界同一个换算（[RootRegistry.toStored]）存。
///
/// 改的是全库路径列与路径类偏好里与键相等的元素（主文件、播放列表各集、打开历史快照……都
/// 跟着走，清单保证覆盖面），一个事务。
Future<void> _relocatePackedPaths({
  required String dbDirectory,
  required Map<StoredPath, String> packed,
  required Map<String, String> targets,
}) async {
  final Map<StoredPath, StoredPath> moves = <StoredPath, StoredPath>{};
  for (final MapEntry<StoredPath, String> e in packed.entries) {
    final String archivePath = e.value.replaceAll(r'\', '/');
    final int slash = archivePath.indexOf('/');
    if (slash <= 0) continue;
    final String? target = targets[archivePath.substring(0, slash)];
    if (target == null) continue;
    final StoredPath landed = rootRegistry.toStored(
      _landedPath(target, archivePath.substring(slash + 1)),
    );
    if (landed != e.key) moves[e.key] = landed;
  }
  if (moves.isEmpty) return;
  final FushiDatabase db = FushiDatabase(
    dbDirectory,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    await db.transaction(
      () => rewriteAllStoredPaths(db, (StoredPath path) => moves[path] ?? path),
    );
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}

/// 包内相对路径 [relative] 在本机落点目录 [targetRoot] 下的绝对路径。与解压时同一套越界校验
/// （`..`、绝对路径、跳出落点目录都拒绝）：清单里的包内路径是不可信数据。
String _landedPath(String targetRoot, String relative) {
  final String normalized = p.posix.normalize(relative);
  if (relative.isEmpty ||
      p.posix.isAbsolute(relative) ||
      normalized == '..' ||
      normalized.startsWith('../')) {
    throw FormatException('Invalid backup archive path: $relative');
  }
  final String target = p.normalize(
    p.joinAll(<String>[targetRoot, ...normalized.split('/')]),
  );
  final String canonicalRoot = p.canonicalize(targetRoot);
  final String canonicalTarget = p.canonicalize(target);
  if (canonicalTarget != canonicalRoot &&
      !p.isWithin(canonicalRoot, canonicalTarget)) {
    throw FormatException('Invalid backup archive path: $relative');
  }
  return target;
}

/// ATTACH 进来的库 [schema] 里的本地来源根（`media_sources` 里 `transport = 'local'`、根是
/// 绝对路径的行：id → root_path），与 [databaseDefinedRootsFrom] 同一判据。
Future<Map<int, String>> _attachedLocalSourceRoots(
  FushiDatabase db,
  String schema,
) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT id, root_path FROM $schema.media_sources '
        "WHERE transport = 'local' AND root_path <> ''",
      )
      .get();
  return <int, String>{
    for (final QueryRow row in rows)
      if (isAbsoluteRootPath(row.read<String>('root_path')))
        row.read<int>('id'): row.read<String>('root_path'),
  };
}
