import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'package:fushi_core/fushi_core.dart' show LocalAudioReferenceKeys;
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/models/local_audio_library_health.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show kLocalAudioCopyDbName;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/local_audio_db.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
export 'package:fushi_engine/models/local_audio_db_entry.dart';

/// 选中的文件不是一个可用的本地音频源库（不是 Yomitan「本地音频服务器」SQLite，
/// 或库里没有任何音频）。[LocalAudioManager.importFile] 在把文件收进库前抛出，
/// 让上层给用户一句「这不是有效音频数据库」，而不是把没用的 zip / 备份 zip 当成
/// 音频源静默导入成空音频（BUG-779）。
class InvalidLocalAudioDbException implements Exception {
  const InvalidLocalAudioDbException(this.sourcePath);

  final String sourcePath;

  @override
  String toString() =>
      'InvalidLocalAudioDbException: not a usable local audio database '
      '($sourcePath)';
}

/// 本地发音库的登记（偏好 `local_audio_dbs` / `audio_source_configs`）与库副本。
///
/// 复制模式导入的库副本落在库目录 [libraryDirectory]（`<support>/local_audio/`，
/// [EngineStorageArea.localAudioLibraries]，与无头服务端 `LocalAudioLibraryStore` 同一个
/// 落点）；引用模式（BUG-483）指向用户原文件。登记里的 `path` 在库里是逻辑路径，偏好读边界
/// 已按本机的根解析成本机路径——这里拿到的就是文件位置，不再按文件名倒推（第 3 批 D2）。
class LocalAudioManager {
  LocalAudioManager({
    required PreferencesRepository prefsRepo,
    required Directory databaseDirectory,
  }) : _prefsRepo = prefsRepo,
       _databaseDirectory = databaseDirectory,
       _followsWorkSession = true,
       libraryDirectory = Directory(
         EngineStorageArea.localAudioLibraries.pathUnder(
           databaseDirectory.path,
         ),
       );

  LocalAudioManager._global(LocalAudioManager base)
    : _prefsRepo = base._prefsRepo,
      _databaseDirectory = base._databaseDirectory,
      _followsWorkSession = false,
      libraryDirectory = base.libraryDirectory;

  final PreferencesRepository _prefsRepo;

  /// 读写的是不是「此刻生效」的登记：打开着带配置的作品时 = 那部作品的配置
  /// （`WorkProfileScope.wordAudioPrefKeys`）。false = 只看激活配置的全局登记（[global]）。
  final bool _followsWorkSession;

  /// 全局（激活配置）登记的视图：同步收发、按内容删除、启动整理 / 补身份 / 临时引用迁移用它
  /// ——这些操作与本机此刻打开着哪部作品无关，跟着会话写就会把别的设备推来的库登记进那部
  /// 作品的配置里。界面与发音链用本对象自己（跟作品走）。
  ///
  /// 推给原生侧的永远是此刻生效的那份登记，与从哪个视图改的无关。
  late final LocalAudioManager global = _followsWorkSession
      ? LocalAudioManager._global(this)
      : this;

  /// 登记此刻是否由打开着的作品的配置接管（[global] 恒为 false）。
  bool get isWorkSessionScoped =>
      _followsWorkSession &&
      _prefsRepo.core.isOverlaid(LocalAudioReferenceKeys.libraries);

  /// 按本视图的层读写偏好：[use] 必须是同步的（写入在返回 Future 之前就定下了层）。
  T _prefs<T>(T Function(PreferencesRepository prefs) use) =>
      _followsWorkSession
      ? use(_prefsRepo)
      : _prefsRepo.withoutWorkScope(() => use(_prefsRepo));

  /// support 根（跨进程迁移锁在这里）。
  final Directory _databaseDirectory;

  /// 复制模式的库副本目录（[EngineStorageArea.localAudioLibraries]）。
  final Directory libraryDirectory;

  /// 上一次分配的内部副本时间戳。仅用毫秒时间戳做文件名时，连续两次导入若落在
  /// 同一毫秒（在快机器/CI 上很常见）会撞出相同 internalPath → 后一个覆盖前一个，
  /// 两条配置塌成同一 path、身份丢失。这里保证严格单调递增，**毫秒相同也强制 +1**，
  /// 让每次导入的内部文件名唯一（仍是单段数字，匹配 [pruneOrphans] 的命名正则）。
  static int _lastImportStamp = 0;

  // 文件锁覆盖主进程/:popup；进程内文件锁不一定互斥独立句柄，另按目录串行。
  static final Map<String, Future<void>> _migrationQueues =
      <String, Future<void>>{};

  Future<void> _withMigrationLock(Future<void> Function() action) async {
    final String directory = path.canonicalize(
      _databaseDirectory.absolute.path,
    );
    final String key = Platform.isWindows ? directory.toLowerCase() : directory;
    final Future<void> previous = _migrationQueues[key] ?? Future<void>.value();
    final Completer<void> released = Completer<void>();
    _migrationQueues[key] = released.future;
    await previous;
    try {
      if (!await _databaseDirectory.exists()) return;
      final RandomAccessFile lock = await File(
        AppStorageArea.localAudioMigrationLock.pathUnder(directory),
      ).open(mode: FileMode.append);
      bool acquired = false;
      try {
        await lock.lock(FileLock.blockingExclusive);
        acquired = true;
        await action();
      } finally {
        try {
          if (acquired) await lock.unlock();
        } finally {
          await lock.close();
        }
      }
      // 锁文件永久保留：删掉会使等待者与新进程锁住不同 inode。
    } finally {
      released.complete();
      if (identical(_migrationQueues[key], released.future)) {
        _migrationQueues.remove(key);
      }
    }
  }

  /// 内部副本命名（[importFile] 生成、[pruneOrphans] 回收的形状）：
  /// `local_audio_<数字标识>.db`（兼容旧时间戳；新文件附加进程 ID），引擎的唯一声明
  /// [kLocalAudioCopyDbName]。
  static final RegExp _internalCopyNamePattern = kLocalAudioCopyDbName;

  /// 把一个库 entry 转成喂 native 的配置：sourceOrder 只含**启用**的子来源，
  /// 按存储顺序（=优先级）。空 sources → 空 order → native 退回全启用自然序。
  LocalAudioDbConfig _configFor(LocalAudioDbEntry e) => LocalAudioDbConfig(
    path: e.path,
    sourceOrder: e.sources
        .where((LocalAudioSourcePref s) => s.enabled)
        .map((LocalAudioSourcePref s) => s.name)
        .toList(),
  );

  List<LocalAudioDbEntry> get entries => _prefs(_entriesOf);

  static List<LocalAudioDbEntry> _entriesOf(PreferencesRepository prefs) {
    final String raw = prefs.prefOf<String>('local_audio_dbs', '');
    if (raw.isEmpty) {
      final String oldPath = prefs.prefOf<String>('local_audio_db_path', '');
      if (oldPath.isNotEmpty) {
        final String oldName = prefs.prefOf<String>(
          'local_audio_db_display_name',
          '',
        );
        return [LocalAudioDbEntry(path: oldPath, displayName: oldName)];
      }
      return [];
    }
    try {
      final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
      return list
          .map(
            (dynamic e) =>
                LocalAudioDbEntry.fromJson(e as Map<String, dynamic>),
          )
          .toList();
    } catch (e) {
      return [];
    }
  }

  Future<void> setEntries(List<LocalAudioDbEntry> input) =>
      _commitEntries(input);

  Future<void> _commitEntries(
    List<LocalAudioDbEntry> input, {
    Set<String> removedPaths = const <String>{},
  }) async {
    // 唯一的登记写入口顺手补内容身份（拍板 pr3481）：调用方从音频源配置重建
    // 条目时手里没有身份（AudioSourceConfig 不带它），这里从进程内缓存取——
    // [importFile] 刚算过、或启动回填算过的库都在缓存里。只查缓存不扫库，
    // 缓存没有的留给 [backfillContentIds]。
    final List<LocalAudioDbEntry> dbs = <LocalAudioDbEntry>[
      for (final LocalAudioDbEntry e in input)
        isLocalAudioContentId(e.contentId)
            ? e
            : e.copyWith(contentId: cachedLocalAudioContentId(e.path)),
    ];
    // 对端按内容删除、直接移除都不经过 AppModel.setAudioSourceConfigs。
    // 同一次提交摘掉活配置里对应的来源，否则回收会把旧来源当作另一份引用。
    // 操作原始列表：保留未知字段、其他类型、顺序，以及同路径的幸存登记。
    final Map<String, Object> updates = <String, Object>{
      'local_audio_dbs': jsonEncode(dbs.map((e) => e.toJson()).toList()),
      'local_audio_db_path': '',
      'local_audio_db_display_name': '',
    };
    if (removedPaths.isNotEmpty) {
      final Set<String> detached = removedPaths.difference(
        dbs.map((e) => e.path).toSet(),
      );
      final Object? sources = _prefs(
        (PreferencesRepository prefs) =>
            prefs.getPref('audio_source_configs', defaultValue: null),
      );
      if (sources is List<Object?>) {
        final List<Object?> remaining = <Object?>[
          for (final Object? source in sources)
            if (source is! Map<String, dynamic> ||
                source['kind'] != 'localAudio' ||
                !detached.contains(source['path']))
              source,
        ];
        if (remaining.length != sources.length) {
          updates['audio_source_configs'] = remaining;
        }
      }
    }
    await _prefs((PreferencesRepository prefs) => prefs.setPrefs(updates));
    // 改的可能是全局登记而此刻生效的是作品配置那份：推生效的，不推刚写的。
    await TtsChannel.instance.setLocalAudioDbs(
      _entriesOf(_prefsRepo).where((e) => e.enabled).map(_configFor).toList(),
    );
  }

  /// 把旧版本误存的临时引用收进持久库。调用方传本机实际临时目录，并在
  /// native 绑定前等待完成；不能用路径中的 `cache` 字样猜测用户文件归属。
  /// 缺失或不可复制的文件保留原配置供重新选择；不会删除源文件或推送 native。
  Future<void> migrateTemporaryReferences(Directory temporaryDirectory) async {
    final String temporaryRoot = path.canonicalize(temporaryDirectory.path);
    if (!entries.any(
      (LocalAudioDbEntry entry) =>
          entry.path.isNotEmpty &&
          path.isWithin(temporaryRoot, path.canonicalize(entry.path)),
    )) {
      // 正常配置的 warm popup 不应为了已完成的迁移重新读整张偏好表。
      return;
    }
    await _withMigrationLock(() async {
      await _prefsRepo.loadFromDb();
      await _migrateTemporaryReferencesLocked(temporaryDirectory);
    });
  }

  Future<void> _migrateTemporaryReferencesLocked(
    Directory temporaryDirectory,
  ) async {
    // 只取要比对的这几个键的原始编码值，整份偏好快照不交出去。
    final Map<String, String?> expectedRaw = _prefs(
      (PreferencesRepository prefs) => <String, String?>{
        'local_audio_dbs': prefs.prefsSnapshot['local_audio_dbs'],
        'local_audio_db_path': prefs.prefsSnapshot['local_audio_db_path'],
        'local_audio_db_display_name':
            prefs.prefsSnapshot['local_audio_db_display_name'],
        'audio_source_configs': prefs.prefsSnapshot['audio_source_configs'],
      },
    );
    final dynamic storedSources = _prefs<Object?>(
      (PreferencesRepository prefs) =>
          prefs.getPref('audio_source_configs', defaultValue: null),
    );
    final String temporaryRoot = path.canonicalize(temporaryDirectory.path);
    final List<LocalAudioDbEntry> current = entries;
    final Map<String, String> replacements = <String, String>{};
    for (final LocalAudioDbEntry entry in current) {
      if (entry.path.isEmpty ||
          !path.isWithin(temporaryRoot, path.canonicalize(entry.path)) ||
          replacements.containsKey(entry.path)) {
        continue;
      }
      try {
        final LocalAudioDbEntry copied = await importFile(
          entry.path,
          displayName: entry.displayName,
        );
        replacements[entry.path] = copied.path;
      } on Exception catch (error, stack) {
        ErrorLogService.instance.log(
          'LocalAudioManager.migrateTemporaryReferences',
          error,
          stack,
        );
      }
    }
    if (replacements.isEmpty) return;

    final Map<String, dynamic> updates = <String, dynamic>{
      'local_audio_dbs': jsonEncode(
        current
            .map(
              (LocalAudioDbEntry entry) =>
                  entry.copyWith(path: replacements[entry.path]).toJson(),
            )
            .toList(),
      ),
      'local_audio_db_path': '',
      'local_audio_db_display_name': '',
    };
    // 修改存储列表本身，避免 getter 补默认来源、过滤未知字段或改变顺序。
    if (storedSources is List) {
      updates['audio_source_configs'] = storedSources.map((dynamic source) {
        if (source is! Map || source['kind'] != 'localAudio') return source;
        final String? replacement = replacements[source['path']];
        if (replacement == null) return source;
        return <String, dynamic>{
          ...Map<String, dynamic>.from(source),
          'path': replacement,
        };
      }).toList();
    }
    try {
      // 两份路径必须同一事务提交，避免进程退出时一份仍引用缓存。
      await _prefsRepo.compareAndSetPrefs(
        expectedRaw: expectedRaw,
        updates: updates,
      );
    } catch (error, stack) {
      ErrorLogService.instance.log(
        'LocalAudioManager.migrateTemporaryReferences.persist',
        error,
        stack,
      );
      // 回读回滚后的 DB，避免本进程继续绑定复制期间已过期的配置。
      // 已复制的文件留给既有 pruneOrphans 回收，原文件始终保留。
      await _prefsRepo.loadFromDb();
      rethrow;
    }
  }

  /// 登记里的 [path]（偏好读边界已解析成本机路径）在本机有没有一份能用的文件。写了一半 /
  /// 已损坏的不算有：来源列表据此提示重新选择，同步据此用对端那份换掉它（BUG-6481）。
  Future<bool> isAvailable(String path) => hasLocalAudioLibrary(path);

  /// 枚举一个本地音频库内的全部子来源名（「编辑来源」对话框 / CLI）。没读成抛
  /// [LocalAudioUnavailableError]，见 [LocalAudioDb.listSources]。
  Future<List<String>> listSources(String path) =>
      LocalAudioDb.listSources(path);

  /// 该库当前已存的子来源偏好（优先级序 + 逐源启用）；未登记 / 未配置返回空。
  List<LocalAudioSourcePref> sourcesFor(String path) {
    for (final LocalAudioDbEntry e in entries) {
      if (e.path == path) return e.sources;
    }
    return const <LocalAudioSourcePref>[];
  }

  /// 删掉内容身份为 [contentId] 的所有登记（内部副本连文件一起删），返回删掉的条数。
  /// 删除墓碑与互联删除端点只认内容身份（HBK-AUDIT-022）：显示名在各端可以不同，同名的
  /// 可能是另一份库。[contentId] 不是合格身份时什么都不删。
  Future<int> removeByContentId(String contentId) async {
    if (!isLocalAudioContentId(contentId)) return 0;
    final Set<String> paths = <String>{
      for (final LocalAudioDbEntry e in entries)
        if (await resolveLocalAudioContentId(e) == contentId) e.path,
    };
    if (paths.isEmpty) return 0;
    return removeByStoredPaths(paths);
  }

  /// 只改某个库的子来源偏好（优先级序 + 逐源启用），立即持久化并重推 native。
  Future<void> setSourcesFor(
    String path,
    List<LocalAudioSourcePref> prefs,
  ) async {
    final List<LocalAudioDbEntry> dbs = List<LocalAudioDbEntry>.of(entries);
    final int i = dbs.indexWhere((LocalAudioDbEntry e) => e.path == path);
    if (i < 0) return;
    dbs[i] = dbs[i].copyWith(sources: prefs);
    await setEntries(dbs); // setEntries 内已重推 native
  }

  Future<void> toggleEnabled(int index) async {
    final dbs = List<LocalAudioDbEntry>.of(entries);
    if (index < 0 || index >= dbs.length) return;
    dbs[index] = dbs[index].copyWith(enabled: !dbs[index].enabled);
    await setEntries(dbs);
  }

  /// 把外部 [sourcePath] 拷贝进库目录，返回指向内部副本的 entry（默认启用），
  /// 但不写 prefs、不通知 native。持久化交给 setEntries / setAudioSourceConfigs。
  ///
  /// [reference]=true（BUG-483）：跳过 copy，直接返回指向用户原始 [sourcePath] 的
  /// entry，不在 C 盘 AppData / 手机内部存储留副本。false（默认，向后兼容）：复制进
  /// 库目录返回内部副本 entry。
  ///
  /// 调用方必须确保 [sourcePath] 是**用户原始位置的真实路径**（BUG-1667）：安卓
  /// file_picker 回退路径给的是会被系统清掉的 app cache 临时副本，引用它等于引用一个
  /// 随时消失的文件。判据不是平台而是路径出处，见 `pickRealFilePathDetailed` 的
  /// `PickedFilePath.isRealPath`。
  Future<LocalAudioDbEntry> importFile(
    String sourcePath, {
    required String displayName,
    bool reference = false,
  }) async {
    final File sourceFile = File(sourcePath);
    // 源文件不存在不再静默跳过 copy（BUG-446「假成功」根因：旧实现会返回一个指向
    // 空 internalPath 的 entry，导入「成功」却拷不出任何文件）。显式失败抛错，让上层
    // catch 记录真因（路径/选择问题）并把可见反馈带给用户。两种模式共用此校验。
    if (!await sourceFile.exists()) {
      throw FileSystemException(
        'local audio db source file not found',
        sourcePath,
      );
    }
    // BUG-779：导入前校验内容，拒绝「没用的 zip / 备份 zip / 空库」。旧实现只查存在性
    // 就复制并报成功，无效性要等查询时才在 LocalAudioDb 的 catch 里被吞成空音频源。
    // 校验源文件（引用模式指向它、复制模式即将复制它），无效即抛，绝不留内部副本孤儿。
    if (!LocalAudioDb.isUsableAudioSource(sourcePath)) {
      throw InvalidLocalAudioDbException(sourcePath);
    }
    if (reference) {
      // 引用模式（BUG-483）：不复制，直接指向用户原路径。清理逻辑按库目录及副本名
      // 派生「外部引用 = 不删」，原文件天然落在库目录之外故安全。
      return LocalAudioDbEntry(
        path: sourcePath,
        displayName: displayName,
        enabled: true,
        contentId: await computeLocalAudioContentIdInBackground(sourcePath),
      );
    }
    int stamp = DateTime.now().millisecondsSinceEpoch;
    if (stamp <= _lastImportStamp) stamp = _lastImportStamp + 1;
    _lastImportStamp = stamp;
    // Android 主进程与 :popup 可同毫秒复制；数字段附加 pid 隔离两者，
    // 仍满足既有内部副本识别/孤儿清理的 local_audio_\d+.db 契约。
    final String internalName = 'local_audio_$stamp$pid.db';
    final String internalPath = path.join(libraryDirectory.path, internalName);
    try {
      await libraryDirectory.create(recursive: true);
      await sourceFile.copy(internalPath);
    } on FileSystemException catch (e) {
      await _discardPartialCopy(internalPath);
      // copy 失败（磁盘满 / 无写权限 / 目录不存在 / 源被占用）：带上真 errno
      // （FileSystemException.osError）重抛，让上层日志能定位具体系统级原因。
      throw FileSystemException(
        'failed to copy local audio db into store: ${e.message}'
        '${e.osError != null ? ' (${e.osError})' : ''}',
        sourcePath,
        e.osError,
      );
    }
    return LocalAudioDbEntry(
      path: internalPath,
      displayName: displayName,
      enabled: true,
      // 内容身份在导入时就算好（后台 isolate），跨设备同步与导入去重认它。
      contentId: await computeLocalAudioContentIdInBackground(internalPath),
    );
  }

  /// 拷到一半失败留下的副本：几 GB 的残片不等到下次回收孤儿才删。删不掉就留给
  /// [pruneOrphans]，抛给用户的是拷贝失败的原因。
  static Future<void> _discardPartialCopy(String internalPath) async {
    final File partial = File(internalPath);
    try {
      if (await partial.exists()) await partial.delete();
    } on FileSystemException {
      // 见上。
    }
  }

  /// 给没存内容身份的登记条目补写身份（拍板 pr3481；旧版本导入的库都没有）。
  /// 逐库在后台 isolate 扫元数据表，扫完再读一次最新登记、只给仍缺身份且路径
  /// 未变的条目补上，不覆盖期间用户的其它改动；不重推 native（路径没变）。
  /// 返回补写的条数。文件不在本机的条目算不出，跳过。
  Future<int> backfillContentIds() async {
    final Map<String, String> computed = <String, String>{};
    for (final LocalAudioDbEntry e in entries) {
      if (isLocalAudioContentId(e.contentId) || e.path.isEmpty) continue;
      // 启动绑定会在库上后台补索引（持写锁）：等它结束再扫，不和它抢锁。
      await LocalAudioDb.waitForPendingIndexing(e.path);
      final String? id = await computeLocalAudioContentIdInBackground(e.path);
      if (id != null) computed[e.path] = id;
    }
    if (computed.isEmpty) return 0;
    int filled = 0;
    await _withMigrationLock(() async {
      final List<LocalAudioDbEntry> latest = <LocalAudioDbEntry>[
        for (final LocalAudioDbEntry e in entries)
          if (!isLocalAudioContentId(e.contentId) &&
              computed.containsKey(e.path))
            e.copyWith(contentId: computed[e.path])
          else
            e,
      ];
      filled = latest
          .where((LocalAudioDbEntry e) => computed.containsKey(e.path))
          .length;
      await _prefs(
        (PreferencesRepository prefs) => prefs.setPref(
          'local_audio_dbs',
          jsonEncode(latest.map((LocalAudioDbEntry e) => e.toJson()).toList()),
        ),
      );
    });
    return filled;
  }

  /// 删除库目录 [libraryDirectory] 里所有不被 [keepPaths] 引用的本地音频副本文件
  /// （只动 `local_audio_*.db` 及其 -wal/-shm 旁文件）。
  /// 用于回收"拷贝了但从未持久化"的孤儿文件。
  Future<void> pruneOrphans(Iterable<String> keepPaths) async {
    final List<String> requestedKeep = List<String>.of(keepPaths);
    await _withMigrationLock(() async {
      // 等待迁移提交后重新读取；调用者传进来的 keep 列表可能还指向旧缓存。
      await _prefsRepo.loadFromDb();
      await _pruneOrphansLocked(<String>[
        ...requestedKeep,
        ...entries.map((LocalAudioDbEntry entry) => entry.path),
      ]);
    });
  }

  Future<void> _pruneOrphansLocked(Iterable<String> keepPaths) async {
    if (!await libraryDirectory.exists()) return;
    final List<String> candidates = <String>[];
    await for (final FileSystemEntity entity in libraryDirectory.list(
      followLinks: false,
    )) {
      if (entity is File &&
          _internalCopyNamePattern.hasMatch(path.basename(entity.path))) {
        candidates.add(entity.path);
      }
    }
    await _prefsRepo.reclaimAudioCopies(
      directory: libraryDirectory,
      candidates: candidates,
      keep: keepPaths,
      delete: deleteFiles,
    );
  }

  Future<void> _removeCopies(
    List<LocalAudioDbEntry> kept,
    Iterable<String> removed,
  ) async {
    // 先提交登记；失败时仍保留原副本。只核对本次摘掉的路径，不扫其他孤儿。
    await _commitEntries(kept, removedPaths: removed.toSet());
    await _withMigrationLock(
      () => _prefsRepo.reclaimAudioCopies(
        directory: libraryDirectory,
        candidates: removed,
        keep: kept.map((e) => e.path),
        delete: deleteFiles,
      ),
    );
  }

  /// 删除一个本地库的主文件及其 -wal / -shm 旁文件。
  static Future<void> deleteFiles(String dbPath) async {
    if (dbPath.isEmpty) return;
    // 绑定期的后台建索引（LocalAudioDb.ensureIndexes）可能还握着本库的
    // readWrite 句柄；Windows 上删被打开的文件是 errno 32。先等它结束
    // （没有在途任务时立即返回），删除与索引生命周期同步而非撞运气。
    await LocalAudioDb.waitForPendingIndexing(dbPath);
    for (final String suffix in <String>['', '-wal', '-shm']) {
      final File f = File('$dbPath$suffix');
      if (await f.exists()) await f.delete();
    }
  }

  Future<void> add(String sourcePath, {required String displayName}) async {
    final LocalAudioDbEntry entry = await importFile(
      sourcePath,
      displayName: displayName,
    );
    final dbs = List<LocalAudioDbEntry>.of(entries)..add(entry);
    await setEntries(dbs);
  }

  Future<void> remove(int index) async {
    final dbs = List<LocalAudioDbEntry>.of(entries);
    if (index < 0 || index >= dbs.length) return;
    final entry = dbs.removeAt(index);
    await _removeCopies(dbs, <String>[entry.path]);
  }

  /// 移除存储 path 在 [paths] 里的所有条目（内部副本连文件一起删，引用模式的用户
  /// 原文件不动，同 [remove]）。按 path 而不是下标认：调用方算身份期间登记表可能
  /// 已经变了，下标会错位。返回移除的条数。
  Future<int> removeByStoredPaths(Set<String> paths) async {
    final List<LocalAudioDbEntry> kept = <LocalAudioDbEntry>[];
    final List<LocalAudioDbEntry> removed = <LocalAudioDbEntry>[];
    for (final LocalAudioDbEntry e in entries) {
      (paths.contains(e.path) ? removed : kept).add(e);
    }
    if (removed.isEmpty) return 0;
    await _removeCopies(kept, removed.map((e) => e.path));
    return removed.length;
  }

  Future<void> reorder(int oldIndex, int newIndex) async {
    final dbs = List<LocalAudioDbEntry>.of(entries);
    if (oldIndex < 0 || oldIndex >= dbs.length) return;
    if (newIndex < 0 || newIndex > dbs.length) return;
    if (newIndex > oldIndex) newIndex--;
    if (newIndex == oldIndex) return;
    final entry = dbs.removeAt(oldIndex);
    dbs.insert(newIndex, entry);
    await setEntries(dbs);
  }

  /// 把此刻生效的登记（打开着作品时 = 作品配置那份）绑给原生侧。
  Future<void> bindForNativeHandler() async {
    final List<LocalAudioDbEntry> dbs = _entriesOf(_prefsRepo);

    final configs = <LocalAudioDbConfig>[];
    for (final entry in dbs) {
      if (!entry.enabled) continue;
      if (!await File(entry.path).exists()) {
        debugPrint(
          '[fushi-audio] DB missing, retaining source slot: ${entry.path}',
        );
      }
      // BUG-2265: resolver 的 dbIndex 按启用来源计数，缺失项也必须占位；
      // 否则前一个缓存库失效会把后面的正常库错配到其它来源。
      configs.add(_configFor(entry));
    }
    // warm popup 也会重绑定。全关闭/全删除时必须清空旧句柄，不能保留上次状态。
    await TtsChannel.instance.setLocalAudioDbs(configs);
  }
}
