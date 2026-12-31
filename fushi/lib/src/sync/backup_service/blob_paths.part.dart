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
//    的 id，只有一个入口 [_rekeyCopySourcePaths]：合并时包内库副本 → 本机；覆盖时本机旧库
//    的回灌副本 → 换进来的库（[_prepareLocalLayer]，所有回灌只读这份副本）；从覆盖前快照
//    恢复书库时快照副本 → 本机（[_alignSnapshotCopyWithLive]，预览与合并同一份）。

/// 打开包内库的开库上下文：恢复、合并、合并预览、清单窥探、复习备料同一个入口，测试也走
/// 这一个生产工厂（不留换上下文的口子，BUG-5807）。
DatabaseHostContext _backupBlobContext(StorageRootTable sourceRoots) =>
    AppDatabaseHostContexts.backupBlob(sourceRoots);

/// 包内库迁到当前 schema 后、与路径有关的事实（[_migrateBackupBlob]）。
final class _BackupBlobPaths {
  const _BackupBlobPaths({required this.sources, required this.packed});

  /// 包内库自己的本地来源根：`media_sources.id` → 源设备上的 `root_path`。
  final Map<int, String> sources;

  /// 随包散文件：包内库里的库内路径 → 包内路径（`videos/…`、`download_manga/<bookKey>`），
  /// 已校验并归一成格式 2 的形态（[BackupMeta.externalFiles]，[_PackedArchivePath]）。
  final Map<StoredPath, _PackedArchivePath> packed;

  /// 随包视频文件的库内路径（合并引擎按它只收能播的本地视频行，TODO-1261）。
  Set<StoredPath> get packedVideos => <StoredPath>{
    for (final MapEntry<StoredPath, _PackedArchivePath> e in packed.entries)
      if (e.value.prefix == _videosPrefix) e.key,
  };

  /// 把 [packed] 的键经 [map] 换一遍（包内库的 `fushi-src://` 换成目标库的 id 之后，键要
  /// 跟着换，才与行里的值逐字节相同）。
  _BackupBlobPaths mapKeys(StoredPath Function(StoredPath path) map) =>
      _BackupBlobPaths(
        sources: sources,
        packed: <StoredPath, _PackedArchivePath>{
          for (final MapEntry<StoredPath, _PackedArchivePath> e
              in packed.entries)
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
/// 格式 1 包内库的本地发音库登记按 v182 → v183 同一份换算改到库目录
/// （[V182LocalAudioCopies]：包里带着或本机 [supportDirectory] 已有这份副本就指库目录里的它；
/// 包里的副本之后直接解进库目录，值与文件一起落地）。格式 2 的包是 v183 写的，值已是库内形态。
///
/// 随包散文件的清单（键与包内路径）在这里一次校验完：坏键、越界的包内路径整包拒绝
/// （[FormatException]）。迁移失败照常抛。调用方在任何破坏性动作之前调，抛了本机什么都没动。
Future<_BackupBlobPaths> _migrateBackupBlob({
  required String dbPath,
  required BackupMeta? meta,
  required Archive archive,
  required String supportDirectory,
}) async {
  final StorageRootTable sourceRoots =
      meta?.sourceRoots ?? StorageRootTable.none;
  final FushiDatabase db = FushiDatabase.openFile(
    dbPath,
    access: _backupAccess,
    hostContext: _backupBlobContext(sourceRoots),
  );
  try {
    // 首条语句触发开库与迁移。
    await db.customStatement('PRAGMA user_version');
    final DatabaseDefinedRoots defined = await readDatabaseDefinedRoots(db);
    final Map<StoredPath, _PackedArchivePath> packed =
        <StoredPath, _PackedArchivePath>{};
    if (meta != null && meta.formatVersion >= 2) {
      for (final MapEntry<String, String> e in meta.externalFiles.entries) {
        // 清单是不可信数据：坏键整包拒绝（此刻还没动本机任何东西），不跳过——跳过的那条
        // 散文件照样解出来，引用它的行却停在源设备的值上。
        packed[StoredPath.parse(e.key)] = _PackedArchivePath.checked(e.value);
      }
    } else {
      await V182LocalAudioCopies.scan(
        Directory(supportDirectory),
        incoming: _archiveLocalAudioCopyNames(archive),
      ).rewritePrefRows(db);
      final StoredPathMapper mapper = buildStoredPathMapper(
        sourceRoots,
        defined,
        legacyHints: AppDatabaseHostContexts.backupBlobLegacyHints,
      );
      for (final MapEntry<String, String> e
          in meta?.videoFiles.entries ?? <MapEntry<String, String>>[]) {
        if (e.key.isEmpty) continue;
        packed[mapper.classify(e.key)] = _PackedArchivePath.checked(
          '$_videosPrefix/${e.value}',
        );
      }
      final Set<String> mangaKeys = _archiveDownloadMangaBookKeys(archive);
      if (mangaKeys.isNotEmpty) {
        for (final EpubBookRow b in await db.getAllEpubBooks()) {
          final StoredPath? extractDir = b.extractDir;
          if (extractDir == null || !mangaKeys.contains(b.bookKey)) continue;
          packed[extractDir] = _PackedArchivePath.checked(
            '$_downloadMangaPrefix/${b.bookKey}',
          );
        }
      }
    }
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    return _BackupBlobPaths(sources: defined.sources, packed: packed);
  } finally {
    await db.close();
  }
}

/// 包里带着的本地发音库副本名（`localAudio/<名>`，只认库文件本身 [kLocalAudioCopyDbName]）。
Set<String> _archiveLocalAudioCopyNames(Archive archive) => <String>{
  for (final ArchiveFile f in archive.files)
    if (f.isFile)
      if (slashPathUnder(_localAudioPrefix, f.name.replaceAll(r'\', '/'))
          case final String base when kLocalAudioCopyDbName.hasMatch(base))
        base,
};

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
/// 来源 id 在 [fromSources] 里找不到的值是契约违背，抛 [StateError]：v183 迁移、运行期与
/// 导出裁剪都只为存在的来源写 `fushi-src://`，删来源（运行期 `deleteMediaSource`、导出裁剪
/// `_stripOrphanUserDataTables`）先把它名下的值改判（[rehomeStoredPathsOfSource]）。原样放过
/// 会让它在目标库解析到同号的另一条来源（另一个文件夹）。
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
    if (absolute == null) {
      throw StateError(
        'Stored path ${path.encode()} names media source ${path.sourceId}, '
        'which this database does not have',
      );
    }
    return to.classify(absolute);
  };
}

/// 一次恢复 / 合并操作看到的本机根：受管根 [hostRoots]（[backupTreeRoots]，这次操作只拼一次，
/// 按树打包 / 恢复与判根、换来源 id 同一份）加上本机库定义的根 [defined]（来源根、下载根）。
final class _LiveRoots {
  const _LiveRoots({required this.hostRoots, required this.defined});

  /// 读 [dbDirectory] 的本机库，根表是 [hostRoots]（调用方这次操作的 [backupTreeRoots]）；
  /// 还没有库（全新安装）时库定义的根为空。
  static Future<_LiveRoots> read(
    String dbDirectory,
    StorageRootTable hostRoots,
  ) async {
    if (!File(
      AppStorageArea.mainDatabase.pathUnder(dbDirectory),
    ).existsSync()) {
      return _LiveRoots(
        hostRoots: hostRoots,
        defined: DatabaseDefinedRoots.none,
      );
    }
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      return await of(db, hostRoots);
    } finally {
      await db.close();
    }
  }

  /// 已打开的本机库 [db] 在根表 [hostRoots] 下的根。
  static Future<_LiveRoots> of(
    FushiDatabase db,
    StorageRootTable hostRoots,
  ) async => _LiveRoots(
    hostRoots: hostRoots,
    defined: await readDatabaseDefinedRoots(db),
  );

  final StorageRootTable hostRoots;
  final DatabaseDefinedRoots defined;

  /// 行落进本机库之后按它判根、解析的换算器。
  StoredPathMapper get mapper => buildStoredPathMapper(hostRoots, defined);
}

/// 行要从库副本 [copyPath] 搬进另一个库时，副本里 `fushi-src://<副本自己的来源 id>/…` 换成
/// 目标库的形态——**换 id 的唯一入口**（包内库副本 → 本机、本机旧库回灌副本 → 换进来的库、
/// 覆盖前快照副本 → 本机）。合并引擎按值原样插行、只映射整数 `source_id` 外键，不碰路径文本
/// 里的 id（来源整数 id 两库互不相干，BUG-5392 同类），所以凡是跨库搬行都得先过这里。
///
/// 副本以本机副本的开库上下文打开（首条语句迁到当前 schema），按**副本自己的**
/// `media_sources` 解析（[_sourcePathTranslator]），再按 [target] 判根：[target] 拿到副本自己
/// 定义的根，返回目标库定义的根（覆盖导入的回灌副本要沿用自己的下载根偏好）；受管根取这次
/// 操作的根表 [hostRoots]。全库路径列与路径类偏好一个事务改完。返回这次用的换算函数（调用方
/// 用它换跟着行走的旁带键，如随包散文件清单）。
///
/// 副本没有来源时也照样过一遍：这时任何 `fushi-src://` 都指向不存在的来源，按契约报错
/// （[_sourcePathTranslator]），不能跳过让它原样进目标库。
Future<StoredPath Function(StoredPath path)> _rekeyCopySourcePaths(
  String copyPath, {
  required StorageRootTable hostRoots,
  required DatabaseDefinedRoots Function(DatabaseDefinedRoots copyDefined)
  target,
}) async {
  final FushiDatabase db = FushiDatabase.openFile(
    copyPath,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.localCopy,
  );
  try {
    final DatabaseDefinedRoots own = await readDatabaseDefinedRoots(db);
    final StoredPath Function(StoredPath path) translate =
        _sourcePathTranslator(
          own.sources,
          buildStoredPathMapper(hostRoots, target(own)),
        );
    await db.transaction(
      () => rewriteAllStoredPaths(
        db,
        translate,
        schemaVersion: kFushiDbSchemaVersion,
      ),
    );
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    return translate;
  } finally {
    await db.close();
  }
}

/// 包内库副本（[blobPath]，已迁到当前 schema）里的 `fushi-src://` 换成本机库（[live]）
/// 的来源 id（[_rekeyCopySourcePaths]），再交给合并引擎 ATTACH。返回换过键的 [paths]。
Future<_BackupBlobPaths> _alignBlobSourcePathsWithLive(
  String blobPath,
  _BackupBlobPaths paths,
  _LiveRoots live,
) async => paths.mapKeys(
  await _rekeyCopySourcePaths(
    blobPath,
    hostRoots: live.hostRoots,
    target: (_) => live.defined,
  ),
);

/// 覆盖前快照的副本 [copyPath]（本机自己的旧库，`pre-restore.bak` 原样）要并回 / 对照本机库
/// （[live]）时，先把它的 `fushi-src://<本机旧来源 id>/…` 换成本机库的形态
/// （[_rekeyCopySourcePaths]）：覆盖之后本机的来源表是换进来的库的，同号 id 可能指另一个文件夹。
/// 返回本机库的换算器——之后判可达性、插行都只看换过之后的值，按本机库解析。
Future<StoredPathMapper> _alignSnapshotCopyWithLive(
  String copyPath,
  _LiveRoots live,
) async {
  await _rekeyCopySourcePaths(
    copyPath,
    hostRoots: live.hostRoots,
    target: (_) => live.defined,
  );
  return live.mapper;
}

/// [mapper] 下 [path] 在本机的路径文本，null / 解析不了为空串（同
/// [RootRegistry.localPathOrEmpty]，只是按指定库判根）。
String _localPathOrEmptyIn(StoredPathMapper mapper, StoredPath? path) =>
    path == null ? '' : mapper.tryResolve(path) ?? '';

/// 随包散文件解到本机之后，把**引用它们的值**改到落点（设计 §4.1：外部文件天然要改写，只改
/// 这些值，不是旧意义上的全库改写）。[targets] 是包内前缀 → 本机落点目录（`videos` →
/// 恢复视频区域、`download_manga` → 本机当前下载根的 manga 域）；没给落点的前缀（该类别没勾 /
/// 调用方不管这类文件）不改。
///
/// 落点按**落进去的这个库**判根（[_LiveRoots]：这次操作的根表 [hostRoots] + 这个库定义的来源根与
/// 下载根），
/// 不用进程里根注册表登记的那一份——覆盖导入时注册表登记的还是换库之前的来源与下载根。
///
/// 改的是全库路径列与路径类偏好里与键相等的元素（主文件、播放列表各集、打开历史快照……都
/// 跟着走，清单保证覆盖面），一个事务。包内路径已在 [_migrateBackupBlob] 校验过。
Future<void> _relocatePackedPaths({
  required String dbDirectory,
  required StorageRootTable hostRoots,
  required Map<StoredPath, _PackedArchivePath> packed,
  required Map<String, String> targets,
}) async {
  if (packed.isEmpty) return;
  final FushiDatabase db = FushiDatabase.open(
    dbDirectory,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    final StoredPathMapper mapper = (await _LiveRoots.of(db, hostRoots)).mapper;
    final Map<StoredPath, StoredPath> moves = <StoredPath, StoredPath>{};
    for (final MapEntry<StoredPath, _PackedArchivePath> e in packed.entries) {
      final String? target = targets[e.value.prefix];
      if (target == null) continue;
      final StoredPath landed = mapper.classify(
        p.joinAll(<String>[target, ...e.value.subpath.split('/')]),
      );
      if (landed != e.key) moves[e.key] = landed;
    }
    if (moves.isEmpty) return;
    await db.transaction(
      () => rewriteAllStoredPaths(
        db,
        (StoredPath path) => moves[path] ?? path,
        schemaVersion: kFushiDbSchemaVersion,
      ),
    );
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}

/// 随包散文件能落的包内前缀（[_relocatePackedPaths] 的 `targets` 键）。
final Set<String> _packedFilePrefixes = <String>{
  _videosPrefix,
  _downloadMangaPrefix,
};

/// 一条随包散文件的包内路径 `<前缀>/<相对路径>`：前缀是 [_packedFilePrefixes] 之一，相对
/// 路径非空、已规范化、落在前缀目录之内。只能经 [_PackedArchivePath.checked] 得到，前缀与
/// 相对路径分开存，之后按前缀分派落点（[_relocatePackedPaths]）不再切字符串。
final class _PackedArchivePath {
  const _PackedArchivePath._(this.prefix, this.subpath);

  /// 校验清单里一条随包散文件的包内路径（不可信数据）：前缀按分隔符边界逐字节认
  /// （[slashPathUnder]），相对路径经 [PathContainment.untrustedTarget]（解压与同步资产包
  /// 同一套越界规则：空、带根、`..` 段、规范化后跳出前缀目录都拒）判在前缀目录之内，且不是
  /// 前缀目录本身。不合格抛 [FormatException]——在 [_migrateBackupBlob] 里，早于任何破坏性
  /// 动作。
  factory _PackedArchivePath.checked(String archivePath) {
    final String slashed = archivePath.replaceAll(r'\', '/');
    for (final String prefix in _packedFilePrefixes) {
      final String? underPrefix = slashPathUnder(prefix, slashed);
      if (underPrefix == null || isRootedPath(underPrefix)) continue;
      final String? target = PathContainment.lexical(
        prefix,
        context: p.posix,
      ).untrustedTarget(underPrefix);
      if (target == null) continue;
      final String? normalized = slashPathUnder(prefix, target);
      if (normalized == null || normalized.isEmpty) continue;
      return _PackedArchivePath._(prefix, normalized);
    }
    throw FormatException('Invalid backup archive path: $archivePath');
  }

  /// 包内前缀（[_videosPrefix] / [_downloadMangaPrefix]）。
  final String prefix;

  /// 前缀目录之下的相对路径（正斜杠、已规范化、非空）。
  final String subpath;

  @override
  bool operator ==(Object other) =>
      other is _PackedArchivePath &&
      other.prefix == prefix &&
      other.subpath == subpath;

  @override
  int get hashCode => Object.hash(prefix, subpath);

  @override
  String toString() => '$prefix/$subpath';
}

/// 覆盖导入：从本机旧库 [sourcePath]（主库换掉之前的那份，与 `pre-restore.bak` 同一份内容）
/// 做出回灌用的工作副本 [localLayerPath]，副本里
/// `fushi-src://<本机旧来源 id>/…` 一次换成换进来的库的形态（[_sourcePathTranslator]：按旧库
/// 的来源根解析，再按换进来的库判根——登记了同一文件夹的落它的 id，否则落受管根或
/// `fushi-ext:`）。之后所有从本机回灌的步骤（设备本地表、设置层、档案、内容注册表偏好、保留
/// 的设备本地偏好、词典表）和启动恢复都只读这份副本，换 id 只有这一处；`pre-restore.bak` 本体
/// 不改，成功后原样留作覆盖前快照。
///
/// 覆盖完成后库里的来源表是换进来的库的（[incomingSources]），下载根偏好是本机的
/// （`download_save_root` 是设备本地键，导出时剔除、导入时从本机回灌），换算器按这个终态拼。
/// 全库路径列与路径类偏好（含 `profile_settings` 快照）都换（[rewriteAllStoredPaths]）。
///
/// 快照不是 SQLite 库（少数低层调用方换的是不透明的测试字节）时原样复制：它没有可回灌的行。
Future<void> _prepareLocalLayer({
  required String sourcePath,
  required String localLayerPath,
  required StorageRootTable hostRoots,
  required Map<int, String> incomingSources,
}) async {
  await BackupRestoreService._deleteDbFileSet(localLayerPath);
  await File(sourcePath).copy(localLayerPath);
  if (!await BackupRestoreService._hasSqliteHeader(localLayerPath)) return;
  await _rekeyCopySourcePaths(
    localLayerPath,
    hostRoots: hostRoots,
    target: (DatabaseDefinedRoots local) => DatabaseDefinedRoots(
      sources: incomingSources,
      downloadSaveRoot: local.downloadSaveRoot,
    ),
  );
}
