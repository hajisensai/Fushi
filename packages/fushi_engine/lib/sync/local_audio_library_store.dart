/// 无头服务端的本地音频库登记表（BUG-2815）：把客户端推来的本地音频库（SQLite DB +
/// 子来源偏好 + enabled + displayName）落盘并登记，供其它客户端列出 / 拉取 / 删除
/// ——与服务端对词典包的做法同一形态；服务端给单词发音时也从这里查。
///
/// 登记格式与 app `LocalAudioManager` 逐字节同形：偏好键 `local_audio_dbs`（JSON
/// 数组，元素是 [LocalAudioDbEntry.toJson]；`path` 在库里存逻辑路径文本，偏好读写边界换算，
/// 见 [kLocalAudioDbsPrefKey]），库副本落在库目录（`EngineStorageArea.localAudioLibraries`）下
/// `local_audio_<数字>.db`。同一份数据根被桌面 Fushi 打开时能直接认出这些库。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:fushi_engine/profile/profile_document.dart'
    show kProfileSettingCategoryPref;
import 'package:fushi_core/fushi_core.dart'
    show
        ExternalPath,
        FushiDatabase,
        LocalAudioReferenceKeys,
        PreferenceRow,
        ProfileSettingRow,
        rootRegistry,
        JsonField,
        JsonListOf,
        JsonPathShape,
        JsonPathString,
        PathValueShape,
        PrefKey,
        PrefKeyDef,
        PrefKind,
        PrefPolicy,
        RootedPath,
        SourcePath,
        StoredPath,
        UriPath,
        V182TopLevelRelocation;
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/foundation/storage_area.dart'
    show EngineStorageArea;
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
import 'package:fushi_engine/models/local_audio_library_health.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;

/// 推来的包里的 DB 不是 SQLite 文件（空文件 / zip / 截断）。服务端不装查词
/// 引擎，只做最便宜的头部校验，拒绝把明显无用的文件登记成音频库。
/// 本地发音库清单 `local_audio_dbs` 的值形态：`[{path, displayName, enabled, …}]`，`path` 是
/// 文件引用（第 3 批 D2：库里存逻辑路径文本，偏好读写边界换算）。
const PathValueShape kLocalAudioDbsPathShape = JsonPathShape(
  JsonListOf(JsonField('path', JsonPathString())),
);

/// `local_audio_dbs` 的唯一声明：app（`backupContentPrefKeyDefs`，备份内容通道）与无头服务端
/// （`kFushiServerPrefRegistry`）的登记表都引用它。
final PrefKeyDef kLocalAudioDbsPrefKey = PrefKey.untyped(
  LocalAudioLibraryStore.entriesPrefKey,
  policy: PrefPolicy.profileContent,
  kind: PrefKind.setting,
  pathShape: kLocalAudioDbsPathShape,
);

/// 本地发音库副本（复制模式导入、同步推来的库文件）的文件名 `local_audio_<数字>.db`。两个
/// 宿主的导入都按它命名；库目录里的副本、备份包 `localAudio/` 下的条目、v182 散在 support
/// 顶层的旧副本都按它认。全仓只在这里声明一次（`local_audio_copy_dir_guard_test.dart`）。
final RegExp kLocalAudioCopyDbName = RegExp(r'^local_audio_\d+\.db$');

/// 同 [kLocalAudioCopyDbName]，连同 SQLite 旁文件（`-wal` / `-shm`）：搬、打包、恢复副本时
/// 一起走的那组文件。
final RegExp kLocalAudioCopyFileName = RegExp(
  r'^local_audio_\d+\.db(-wal|-shm)?$',
);

/// 副本名为 [name] 的库在库目录（[EngineStorageArea.localAudioLibraries]）里的逻辑路径。
StoredPath localAudioLibraryCopyPath(String name) {
  const EngineStorageArea area = EngineStorageArea.localAudioLibraries;
  return StoredPath.inRoot(area.root, '${area.relativePath}/$name');
}

/// v183 布局：v182 散在 support 顶层的副本收进库目录（设计 §2.5 H1 / H2）。两个宿主的布局
/// 步骤都搬这一组文件，并在步骤的 `apply` 里经 [relocateV182LocalAudioCopy] 把指向旧副本的值
/// 换成库目录里的逻辑路径（与账本同一个事务）；格式 1 备份包内库迁到 v183 之后、旧版
/// Profile 文档入站同样经它（v183 库段不碰，见 [V182TopLevelRelocation]）。
final V182TopLevelRelocation kV182LocalAudioCopyRelocation =
    V182TopLevelRelocation(
      root: EngineStorageArea.localAudioLibraries.root,
      names: kLocalAudioCopyFileName,
      directory: EngineStorageArea.localAudioLibraries.relativePath,
    );

/// 一个 v182 形态的本地发音库登记路径（已换成逻辑路径）在 v183 里指哪：v182 → v183 这一跳
/// 「按文件名认内部副本」的唯一一份规则（v182 `LocalAudioManager.resolveInternalPath` 与服务端
/// 读登记时的语义），两个宿主的布局步骤与 app 的旧数据入站（旧备份包、旧 Profile 文档）共用。
///
/// 1. support 顶层的副本（[kV182LocalAudioCopyRelocation]）→ 库目录，确定无疑。
/// 2. 别处的值（源设备路径落成 `fushi-ext:`、别的根）文件名是副本名时，v182 读登记时按文件名
///    找本机的副本：本机有这份副本（[hasCopy]）就指库目录里的它；没有而值在本机原处就是个
///    真文件（[existsInPlace]），那是引用模式选中的用户文件（BUG-3269），原样；两处都没有
///    也指库目录（v182 那时也按这个位置报「缺失」，副本之后还原进来就能接上）。
/// 3. 文件名不是副本名：引用模式（BUG-483），原样。
StoredPath relocateV182LocalAudioCopy(
  StoredPath stored, {
  required bool Function(String name) hasCopy,
  required bool Function(StoredPath stored) existsInPlace,
}) {
  final StoredPath relocated = kV182LocalAudioCopyRelocation.relocate(stored);
  if (relocated != stored) return relocated;
  final String name = switch (stored) {
    RootedPath(:final String rel) => rel.split('/').last,
    ExternalPath(:final String absolute) => _basenameAnySeparator(absolute),
    SourcePath(:final String rel) => rel.split('/').last,
    UriPath() => '',
  };
  if (!kLocalAudioCopyDbName.hasMatch(name)) return stored;
  final StoredPath moved = localAudioLibraryCopyPath(name);
  if (stored == moved) return stored;
  if (hasCopy(name)) return moved;
  if (existsInPlace(stored)) return stored;
  return moved;
}

/// 不看宿主平台、`/` 与 `\` 都认的文件名（源设备可能是另一种系统）。
String _basenameAnySeparator(String path) {
  final int cut = path.lastIndexOf('/') > path.lastIndexOf(r'\')
      ? path.lastIndexOf('/')
      : path.lastIndexOf(r'\');
  return cut < 0 ? path : path.substring(cut + 1);
}

class InvalidLocalAudioPackageException implements Exception {
  const InvalidLocalAudioPackageException(this.displayName);

  final String displayName;

  @override
  String toString() =>
      'InvalidLocalAudioPackageException: package "$displayName" does not '
      'carry a SQLite database';
}

/// 活偏好和配置快照中的本地音频引用，包括旧单库路径。
const Set<String> kLocalAudioPathPrefKeys = LocalAudioReferenceKeys.all;

/// 共享副本不属于单一配置。写锁内重读两个表，直到物理回收完毕前，
/// 其他连接不能插入新引用。解析失败向上传播，不把损坏的快照视作空表。
Future<void> reclaimLocalAudioCopies(
  FushiDatabase db, {
  required Directory directory,
  required Iterable<String> candidates,
  required Iterable<String> keep,
  required Future<void> Function(String) delete,
}) async {
  final String root = p.canonicalize(directory.path);
  final Set<String> pending = <String>{
    for (final String file in candidates)
      if (kLocalAudioCopyDbName.hasMatch(p.basename(file)) &&
          p.equals(root, p.canonicalize(p.dirname(file))))
        file,
  };
  if (pending.isEmpty) return;
  final Set<String> retained = <String>{};
  void retain(String value) {
    if (value.isEmpty) return;
    if (StoredPath.isFushiForm(value)) {
      final StoredPath stored = StoredPath.parse(value);
      // 即使此宿主尚未注册根，也能精确识别库内副本的逻辑身份。
      retained.add(stored.encode());
      final String? resolved = rootRegistry.tryResolve(stored);
      if (resolved != null) retained.add(p.canonicalize(resolved));
    } else {
      retained.add(p.canonicalize(value));
    }
  }

  void collect(String key, String raw) {
    if (raw.isEmpty || raw == 'z:') return;
    final String body = raw.startsWith('s:') || raw.startsWith('j:')
        ? raw.substring(2)
        : raw;
    if (body.isEmpty) return;
    if (key == LocalAudioReferenceKeys.legacyPath) {
      retain(body);
      return;
    }
    final Object? list = jsonDecode(body);
    if (list is! List<Object?>) {
      throw const FormatException('Invalid local audio references');
    }
    for (final Object? item in list) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Invalid local audio entry');
      }
      final Object? file = item['path'];
      if (key == LocalAudioReferenceKeys.sources &&
          file == null &&
          item['kind'] != 'localAudio') {
        continue;
      }
      if (file is! String) {
        throw const FormatException('Invalid local audio path');
      }
      retain(file);
    }
  }

  keep.forEach(retain);
  await db.writeLockedTransaction<void>(() async {
    // 需与快照比对同一种库内形态，包括无头端未登记的客户端路径键。
    for (final PreferenceRow row in await db.localAudioReferenceRows()) {
      collect(row.key, row.value);
    }
    for (final ProfileSettingRow row
        in await (db.select(db.profileSettings)..where(
              (t) =>
                  t.category.equals(kProfileSettingCategoryPref) &
                  t.key.isIn(kLocalAudioPathPrefKeys),
            ))
            .get()) {
      collect(row.key, row.value);
    }
    final List<String> reclaimable = <String>[
      for (final String file in pending)
        if (!retained.contains(p.canonicalize(file)) &&
            !retained.contains(
              localAudioLibraryCopyPath(p.basename(file)).encode(),
            ))
          file,
    ];
    if (reclaimable.isEmpty) return;
    await db.flushCommitsToDisk();
    for (final String file in reclaimable) {
      await delete(file);
    }
  });
}

class LocalAudioLibraryStore {
  LocalAudioLibraryStore({
    required PrefStore prefs,
    required FushiDatabase db,
    required Directory databaseDirectory,
  }) : _db = db,
       _prefs = prefs,
       _databaseDirectory = databaseDirectory;

  /// 与 app `LocalAudioManager` 共用的登记偏好键。
  static const String entriesPrefKey = LocalAudioReferenceKeys.libraries;

  static const List<int> _sqliteMagic = <int>[
    0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66, // "SQLite f"
    0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00, // "ormat 3\0"
  ];

  static int _lastStamp = 0;

  final FushiDatabase _db;
  final PrefStore _prefs;
  final Directory _databaseDirectory;

  /// 当前登记的本地音频库（登记顺序 = 优先级序）。`path` 是本机路径：库里存的是逻辑路径，
  /// 数据根搬家 / 备份还原到别的 `data_dir` 后由偏好读边界按当前根解析，不再按文件名倒推。
  List<LocalAudioDbEntry> get entries => _readStored();

  /// 登记一个已解包的本地音频包：把 DB 拷进库目录并追加登记。按**内容身份**
  /// 去重（拍板 pr3481，与 app `importSyncedLocalAudioDb` 同语义）：同一份库换了
  /// 名字也不再登记第二份；名字撞了但内容不同的库换个不撞的名字登记。只有一边
  /// 读不出身份（包里的 DB 损坏 / 已登记的库文件不在）时才退回按 displayName
  /// 认。返回登记是否变了。
  ///
  /// 认出是同一份、但本机那份文件不在或已损坏（[LocalAudioLibraryHealth.needsReplacement]）
  /// 时不算「已有」：用推来的这份原位换掉它，顺序 / 开关 / 子来源都保留（BUG-6481）。推来的
  /// 也是坏的就不换。
  Future<bool> importPackage(LocalAudioPackageContents contents) async {
    final List<LocalAudioDbEntry> stored = _readStored();
    if (!await _isSqliteFile(contents.dbFile)) {
      throw InvalidLocalAudioPackageException(contents.displayName);
    }
    final String? incomingId = isLocalAudioContentId(contents.contentId)
        ? contents.contentId
        : await computeLocalAudioContentIdInBackground(contents.dbFile.path);
    LocalAudioDbEntry? broken;
    for (final LocalAudioDbEntry e in stored) {
      final String? have = await resolveLocalAudioContentId(e);
      if (!isSameLocalAudioLibrary(
        nameA: e.displayName,
        contentIdA: have,
        nameB: contents.displayName,
        contentIdB: incomingId,
      )) {
        continue;
      }
      final LocalAudioLibraryHealth health =
          await probeLocalAudioLibraryInBackground(e.path);
      if (!health.needsReplacement) return false;
      broken ??= e;
    }
    if (broken != null &&
        (await probeLocalAudioLibraryInBackground(
          contents.dbFile.path,
        )).needsReplacement) {
      return false;
    }
    final String displayName = uniqueLocalAudioDisplayName(
      contents.displayName,
      stored.map((LocalAudioDbEntry e) => e.displayName),
    );
    await _databaseDirectory.create(recursive: true);
    // 文件名只要唯一：毫秒相同强制 +1，撞上已有文件（上次进程留下）也跳过。
    int stamp = DateTime.now().millisecondsSinceEpoch;
    if (stamp <= _lastStamp) stamp = _lastStamp + 1;
    String internalPath = p.join(
      _databaseDirectory.path,
      'local_audio_$stamp.db',
    );
    while (await File(internalPath).exists()) {
      stamp++;
      internalPath = p.join(_databaseDirectory.path, 'local_audio_$stamp.db');
    }
    _lastStamp = stamp;
    final List<LocalAudioDbEntry> next = broken == null
        ? <LocalAudioDbEntry>[
            ...stored,
            LocalAudioDbEntry(
              path: internalPath,
              displayName: displayName,
              enabled: contents.enabled,
              sources: contents.sources,
              contentId: incomingId,
            ),
          ]
        : <LocalAudioDbEntry>[
            for (final LocalAudioDbEntry e in stored)
              if (identical(e, broken))
                e.copyWith(path: internalPath, contentId: incomingId)
              else
                e,
          ];
    try {
      await contents.dbFile.copy(internalPath);
      await _writeStored(next);
    } catch (_) {
      // 拷到一半失败 / 登记没落库：副本不留孤儿。
      await _deleteFiles(internalPath);
      rethrow;
    }
    if (broken != null) {
      await _reclaim(<LocalAudioDbEntry>[broken], next);
    }
    return true;
  }

  /// 删除内容身份为 [contentId] 的所有登记，并删掉库目录里的内部副本（含 -wal /
  /// -shm）；库目录之外的路径（外部引用）只摘登记、不动文件。找不到 / [contentId]
  /// 不是合格身份时幂等返回。
  ///
  /// 只按内容身份删（HBK-AUDIT-022）：显示名在各端可以不同，同名的可能是另一份库。
  Future<void> remove(String contentId) async {
    if (!isLocalAudioContentId(contentId)) return;
    final List<LocalAudioDbEntry> stored = _readStored();
    final List<LocalAudioDbEntry> kept = <LocalAudioDbEntry>[];
    final List<LocalAudioDbEntry> removed = <LocalAudioDbEntry>[];
    for (final LocalAudioDbEntry e in stored) {
      final String? id = await resolveLocalAudioContentId(e);
      (id == contentId ? removed : kept).add(e);
    }
    if (removed.isEmpty) return;
    await _writeStored(kept);
    await _reclaim(removed, kept);
  }

  /// 按库文件路径改开关（[enabledByPath] 里没提到的、已不在登记里的都不动）。
  Future<void> setEnabled(Map<String, bool> enabledByPath) async {
    final List<LocalAudioDbEntry> stored = _readStored();
    if (!stored.any(
      (LocalAudioDbEntry e) =>
          (enabledByPath[e.path] ?? e.enabled) != e.enabled,
    )) {
      return;
    }
    await _writeStored(<LocalAudioDbEntry>[
      for (final LocalAudioDbEntry e in stored)
        e.copyWith(enabled: enabledByPath[e.path] ?? e.enabled),
    ]);
  }

  /// 启动时跑一次：给旧版本登记、没存内容身份的库补写身份，并把内容相同的重复
  /// 登记收成一条（保留先登记的那条，删掉后来者的内部副本）。拍板 pr3481 之前
  /// 同步按显示名去重，新旧版本混用时同一份库会在这里登记两份、占两份磁盘。
  /// 返回删掉的重复条数。
  Future<int> normalizeContentIdentities() async {
    final List<LocalAudioDbEntry> stored = _readStored();
    final List<LocalAudioDbEntry> kept = <LocalAudioDbEntry>[];
    final List<LocalAudioDbEntry> duplicates = <LocalAudioDbEntry>[];
    final Set<String> seen = <String>{};
    bool changed = false;
    for (final LocalAudioDbEntry e in stored) {
      final String? id = await resolveLocalAudioContentId(e);
      if (id != null && !seen.add(id)) {
        duplicates.add(e);
        changed = true;
        {
          continue;
        }
      }
      if (id != null && e.contentId != id) {
        kept.add(e.copyWith(contentId: id));
        changed = true;
      } else {
        kept.add(e);
      }
    }
    if (!changed) return 0;
    await _writeStored(kept);
    await _reclaim(duplicates, kept);
    return duplicates.length;
  }

  List<LocalAudioDbEntry> _readStored() {
    final Object? raw = _prefs.getPref(entriesPrefKey, defaultValue: '');
    if (raw is! String || raw.isEmpty) return <LocalAudioDbEntry>[];
    try {
      final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
      return <LocalAudioDbEntry>[
        for (final dynamic e in list)
          LocalAudioDbEntry.fromJson(e as Map<String, dynamic>),
      ];
    } on FormatException {
      return <LocalAudioDbEntry>[];
    } on TypeError {
      return <LocalAudioDbEntry>[];
    }
  }

  Future<void> _writeStored(List<LocalAudioDbEntry> entries) => _prefs.setPref(
    entriesPrefKey,
    jsonEncode(<Map<String, dynamic>>[
      for (final LocalAudioDbEntry e in entries) e.toJson(),
    ]),
  );

  /// [path] 是本存储自己拷进库目录的内部副本（删登记时连文件一起删）；库目录之外的是外部
  /// 引用，只摘登记、不动文件。
  Future<void> _reclaim(
    List<LocalAudioDbEntry> removed,
    List<LocalAudioDbEntry> kept,
  ) => reclaimLocalAudioCopies(
    _db,
    directory: _databaseDirectory,
    candidates: removed.map((e) => e.path),
    keep: kept.map((e) => e.path),
    delete: _deleteFiles,
  );

  static Future<bool> _isSqliteFile(File file) async {
    if (!await file.exists()) return false;
    final RandomAccessFile handle = await file.open();
    try {
      final List<int> head = await handle.read(_sqliteMagic.length);
      if (head.length < _sqliteMagic.length) return false;
      for (int i = 0; i < _sqliteMagic.length; i++) {
        if (head[i] != _sqliteMagic[i]) return false;
      }
      return true;
    } finally {
      await handle.close();
    }
  }

  static Future<void> _deleteFiles(String dbPath) async {
    for (final String suffix in <String>['', '-wal', '-shm']) {
      final File f = File('$dbPath$suffix');
      if (await f.exists()) await f.delete();
    }
  }
}
