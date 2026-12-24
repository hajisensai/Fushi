import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// v182 及以前版本留在 `<数据根>/lnreader/` 的 JSON 状态：一次性读出来，交给宿主
/// 步骤 `m2/lnreader_import` 一个事务写进 `lnreader_*` 三张表（第 3 批设计
/// §3.10）。此后这些文件不再被任何代码读写；本文件在下一个正式版连同改名留底的
/// `*.imported-v183` 一起删除。
///
/// 只认「上一个正式版 v182」写出的形态：`state.json`（`stores` / `installed` /
/// `legacyBuiltinStoreMigrated`）与 `storage/<插件 id 的安全文件名>.json`。

/// 旧 `state.json` 里「旧内置仓库迁移已做过」的标记键（v182 持久化名，冻结）。
const String kLnReaderLegacyStoreMigratedKey = 'legacyBuiltinStoreMigrated';

/// 导入完成后 `state.json` / `storage/` 改成的留底名后缀（保留到下一个正式版）。
const String kLnReaderImportedSuffix = '.imported-v183';

/// 旧内置仓库的迁移判据（纯函数）：
///
/// - 已迁移过（[migrated]）→ 原样返回（用户迁移后自己删掉的不塞回来）；
/// - 有已装插件的来源仓库是 [legacyUrl]、而用户仓库里还没有它 → 把它补成一条
///   **普通的**用户仓库（排第一，与旧内置位置一致），已装插件因此继续能检查更新；
/// - 从没装过官方插件 → 不补。
///
/// 只在导入时跑一次：导入之后仓库表就是唯一真相，不再需要「迁移已做」标记。
List<LnReaderStore> migrateLegacyBuiltinLnReaderStore({
  required List<LnReaderStore> stores,
  required List<LnReaderInstalledPlugin> installed,
  required String legacyUrl,
  required bool migrated,
}) {
  if (migrated) return stores;
  if (stores.any((LnReaderStore store) => store.indexUrl == legacyUrl)) {
    return stores;
  }
  final bool used = installed.any(
    (LnReaderInstalledPlugin plugin) => plugin.storeUrl == legacyUrl,
  );
  if (!used) return stores;
  return <LnReaderStore>[
    LnReaderStore(indexUrl: legacyUrl, name: 'LNReader'),
    ...stores,
  ];
}

/// 插件 id 落盘文件名的安全形态（只留安全字符，杜绝 `../`）。插件源码
/// `plugins/<安全名>.js` 仍用它；旧 `storage/<安全名>.json` 靠它反查插件 id。
String lnReaderPluginFileStem(String pluginId) =>
    pluginId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_').replaceAll('..', '_');

/// 从旧文件读出的全部 LNReader 状态。
@immutable
class LnReaderLegacySnapshot {
  const LnReaderLegacySnapshot({
    required this.stores,
    required this.plugins,
    required this.storage,
    required this.unreadable,
    this.storageWithoutPlugin = const <String>[],
  });

  /// 仓库，按旧文件里的顺序（导入时顺序号即下标）；已按 indexUrl 去重。
  final List<LnReaderStore> stores;

  /// 已装插件；已按 id 去重。
  final List<LnReaderInstalledPlugin> plugins;

  /// 插件 id → 存储键 → 值的 JSON 文本（`lnreader_plugin_storage.value_json`
  /// 原样写入）。含已卸载但保留了存储的插件。编码在读旧文件（步骤的 prepare）
  /// 时就做完：编码不了的值（溢出成无穷大的数字）在这里记进 [unreadable]，
  /// 导入事务只写现成字符串，不会再半路抛 `Error`。
  final Map<String, Map<String, String>> storage;

  /// 没能原样导入的内容（相对 LNReader 根）：内容不是 JSON 对象、因而没导入的
  /// 文件名（`state.json`、`storage/<名>.json`）；存储文件里值编码不了、因而没
  /// 导入的键（`storage/<名>.json:<键>`）；`state.json` 是对象但项 / 字段
  /// 类型不对的位置——`state.json:<键>` 不是数组、`state.json:<键>[<下标>]` 整项
  /// 没导入、`state.json:<键>[<下标>].<字段>` 该字段按缺省值导入。读不出来（IO
  /// 失败）不在这里：那会让整步失败、下次启动重跑。原文件随改名留底保留。
  final List<String> unreadable;

  /// [storage] 里没有对应已装插件的条目（卸载后保留的登录态）。v182 只按安全文件名
  /// 落盘，这些条目的 plugin_id 是安全名；重装时由
  /// `LnReaderStateStore.upsertPlugin` 认领到真实 id 下。只进账本诊断。
  final List<String> storageWithoutPlugin;

  bool get isEmpty => stores.isEmpty && plugins.isEmpty && storage.isEmpty;

  /// 写进账本 `detail_json` 的计数（只写不读）。
  Map<String, Object?> toDetail() => <String, Object?>{
    'stores': stores.length,
    'plugins': plugins.length,
    'storagePlugins': storage.length,
    'storageKeys': storage.values.fold<int>(
      0,
      (int sum, Map<String, String> entries) => sum + entries.length,
    ),
    if (unreadable.isNotEmpty) 'unreadable': unreadable,
    if (storageWithoutPlugin.isNotEmpty)
      'storageWithoutPlugin': storageWithoutPlugin,
  };
}

File _stateFile(Directory root) => File(p.join(root.path, 'state.json'));

Directory _storageDirectory(Directory root) =>
    Directory(p.join(root.path, 'storage'));

/// 读旧文件。没有任何旧文件（全新安装 / 从没用过小说源）返回空快照。
///
/// **读不出来（IO 失败：占用、权限、磁盘错误）就抛**：文件多半完好，步骤不完成，
/// 下次启动从头再跑。内容不是 JSON 对象的文件（v182 的读盘会把它改名留底、按空
/// 起）照旧不拖垮导入：记进 [LnReaderLegacySnapshot.unreadable]，原文件随
/// [retireLnReaderLegacyFiles] 的改名留底保留。旧文件是不可信输入，内容再怪
/// （字段类型不对、数组变对象）也**不抛**：解析只做类型检查不做类型断言，
/// 对不上的同样记进 unreadable——这里抛出的 `Error` 会绕过宿主步骤的失败策略、
/// 拖垮整个初始化。
///
/// [legacyBuiltinStoreUrl] 是旧版内置仓库的地址（在线小说源的实现给出）；本构建不带
/// 在线小说源（iOS 商店版）时为 null，不补那条仓库登记，其余照导。
Future<LnReaderLegacySnapshot> readLnReaderLegacyState(
  Directory root, {
  String? legacyBuiltinStoreUrl,
}) async {
  final List<String> unreadable = <String>[];
  final File stateFile = _stateFile(root);
  Map<String, Object?> state = <String, Object?>{};
  if (await stateFile.exists()) {
    final Map<String, Object?>? decoded = _decodeObject(
      await stateFile.readAsBytes(),
    );
    if (decoded == null) {
      unreadable.add('state.json');
    } else {
      state = decoded;
    }
  }

  // `state.json` 是对象但里面的项 / 字段类型不对，与坏文件同一口径：不抛，
  // 记进 unreadable（`state.json:<键>[<下标>]` 整项没导入，
  // `state.json:<键>[<下标>].<字段>` 该字段按缺省值导入），其余照导。
  List<Object?> list(String key) {
    final Object? value = state[key];
    if (value is List<Object?>) return value;
    if (value != null) unreadable.add('state.json:$key');
    return const <Object?>[];
  }

  final Set<String> storeUrls = <String>{};
  final List<LnReaderStore> stored = <LnReaderStore>[];
  final List<Object?> rawStores = list('stores');
  for (int i = 0; i < rawStores.length; i++) {
    final LnReaderStore? store = LnReaderStore.tryFromJson(
      rawStores[i],
      malformed: (String field) =>
          unreadable.add('state.json:stores[$i].$field'),
    );
    if (store == null) {
      unreadable.add('state.json:stores[$i]');
    } else if (storeUrls.add(store.indexUrl)) {
      stored.add(store);
    }
  }
  final Set<String> pluginIds = <String>{};
  final List<LnReaderInstalledPlugin> plugins = <LnReaderInstalledPlugin>[];
  final List<Object?> rawInstalled = list('installed');
  for (int i = 0; i < rawInstalled.length; i++) {
    final LnReaderInstalledPlugin? plugin = LnReaderInstalledPlugin.tryFromJson(
      rawInstalled[i],
      malformed: (String field) =>
          unreadable.add('state.json:installed[$i].$field'),
    );
    if (plugin == null) {
      unreadable.add('state.json:installed[$i]');
    } else if (pluginIds.add(plugin.id)) {
      plugins.add(plugin);
    }
  }
  final Object? migrated = state[kLnReaderLegacyStoreMigratedKey];
  if (migrated != null && migrated is! bool) {
    unreadable.add('state.json:$kLnReaderLegacyStoreMigratedKey');
  }
  final List<LnReaderStore> stores = legacyBuiltinStoreUrl == null
      ? stored
      : migrateLegacyBuiltinLnReaderStore(
          stores: stored,
          installed: plugins,
          legacyUrl: legacyBuiltinStoreUrl,
          migrated: migrated == true,
        );

  // 安全文件名 → 插件 id：已装插件按它反查；卸载后保留下来的存储（卸载默认留
  // 登录态）没有登记可查，安全名就是它的 id（插件 id 实际都是安全字符）。
  final Map<String, String> idByStem = <String, String>{
    for (final LnReaderInstalledPlugin plugin in plugins)
      lnReaderPluginFileStem(plugin.id): plugin.id,
  };
  final Map<String, Map<String, String>> storage =
      <String, Map<String, String>>{};
  final List<String> storageWithoutPlugin = <String>[];
  final Directory storageDir = _storageDirectory(root);
  if (await storageDir.exists()) {
    // 只认存储本体 `<安全名>.json`：v182 的坏文件留底与写到一半的 `.part`
    // 都不是存储（判据见 [parseLnReaderLegacyStorageFileName]）。
    final List<(File, String)> files =
        <(File, String)>[
          await for (final FileSystemEntity entity in storageDir.list())
            if (entity is File)
              if (parseLnReaderLegacyStorageFileName(p.basename(entity.path))
                  case LnReaderLegacyStorageFile(
                    kind: LnReaderLegacyStorageFileKind.live,
                    :final String stem,
                  ))
                (entity, stem),
        ]..sort(
          ((File, String) a, (File, String) b) =>
              a.$1.path.compareTo(b.$1.path),
        );
    for (final (File file, String stem) in files) {
      final String name = p.basename(file.path);
      final Map<String, Object?>? decoded = _decodeObject(
        await file.readAsBytes(),
      );
      if (decoded == null) {
        unreadable.add('storage/$name');
        continue;
      }
      final Map<String, String> values = <String, String>{};
      for (final MapEntry<String, Object?> entry in decoded.entries) {
        if (_isJsonEncodable(entry.value)) {
          values[entry.key] = jsonEncode(entry.value);
        } else {
          unreadable.add('storage/$name:${entry.key}');
        }
      }
      if (values.isEmpty) continue;
      final String? id = idByStem[stem];
      if (id == null) storageWithoutPlugin.add(stem);
      storage[id ?? stem] = values;
    }
  }

  return LnReaderLegacySnapshot(
    stores: List<LnReaderStore>.unmodifiable(stores),
    plugins: List<LnReaderInstalledPlugin>.unmodifiable(plugins),
    storage: Map<String, Map<String, String>>.unmodifiable(storage),
    unreadable: List<String>.unmodifiable(unreadable),
    storageWithoutPlugin: List<String>.unmodifiable(storageWithoutPlugin),
  );
}

/// 内容是 JSON 对象就返回它，否则（坏 UTF-8 / 坏 JSON / 不是对象）返回 null。
Map<String, Object?>? _decodeObject(List<int> bytes) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  return <String, Object?>{
    for (final MapEntry<Object?, Object?> entry in decoded.entries)
      entry.key.toString(): entry.value,
  };
}

/// [value]（`jsonDecode` 的产物：null / bool / num / String / List / Map）能不能
/// 原样 `jsonEncode` 回去。唯一编码不了的是溢出成无穷大的数字（`1e400`），
/// `jsonEncode` 遇到它抛 [JsonUnsupportedObjectError]（`Error`，不是
/// `Exception`）——在读旧文件时先查掉，不让它拖到导入事务里。
bool _isJsonEncodable(Object? value) => switch (value) {
  final num number => number.isFinite,
  final List<Object?> list => list.every(_isJsonEncodable),
  final Map<Object?, Object?> map => map.values.every(_isJsonEncodable),
  _ => true,
};

/// v182 在 `storage/` 下给一个插件留下的文件的种类。
enum LnReaderLegacyStorageFileKind {
  /// 存储本体 `<安全名>.json`。
  live,

  /// v182 读盘遇坏文件时的改名留底 `<安全名>.json.corrupt-<毫秒时间戳>`
  /// （v182 `LnReaderManager._quarantine`）。
  corruptBackup,

  /// v182 写盘崩溃残留的临时文件：`<安全名>.json.<序号>.part`（v182
  /// `_writeFile` 的 `${target.path}.${++_tempSeq}.part`），更早版本是
  /// `<安全名>.json.part`。内容是 flush 过的完整存储，同一份 token。
  partialWrite,
}

/// [parseLnReaderLegacyStorageFileName] 的结果：属于安全名 [stem] 的插件。
@immutable
class LnReaderLegacyStorageFile {
  const LnReaderLegacyStorageFile({required this.stem, required this.kind});

  final String stem;
  final LnReaderLegacyStorageFileKind kind;
}

/// v182 留在 `storage/` 下的文件名的**唯一判据**：是某插件的存储副本就返回它
/// 属于哪个安全名、是哪一种，否则 null。读旧存储（只认
/// [LnReaderLegacyStorageFileKind.live]）与「清除数据」删副本
/// （[purgeLnReaderLegacyStorageCopies]，三种都删）都从这里派生。
///
/// 安全名唯一：后缀（`.corrupt-<数字>` / `[.<数字>].part`）里没有 `.json`，
/// 所以名字里最后一个 `.json` 就是安全名的边界——别的插件的存储（安全名以本
/// 插件安全名为前缀，如 `a.json.corrupt-x.json` 的安全名是 `a.json.corrupt-x`）
/// 不会被认成本插件的副本。
LnReaderLegacyStorageFile? parseLnReaderLegacyStorageFileName(String name) {
  final RegExpMatch? match = _legacyStorageFileName.firstMatch(name);
  if (match == null) return null;
  final String stem = match.group(1)!;
  final LnReaderLegacyStorageFileKind kind = match.group(2) != null
      ? LnReaderLegacyStorageFileKind.corruptBackup
      : match.group(3) != null
      ? LnReaderLegacyStorageFileKind.partialWrite
      : LnReaderLegacyStorageFileKind.live;
  return LnReaderLegacyStorageFile(stem: stem, kind: kind);
}

final RegExp _legacyStorageFileName = RegExp(
  r'^(.+)\.json(?:(\.corrupt-\d+)|((?:\.\d+)?\.part))?$',
);

/// 导入事务提交之后调：`state.json` → `state.json.imported-v183`、`storage/` →
/// `storage.imported-v183`（保留到下一个正式版，回滚时改回原名即可）。
///
/// 账本已经写了「完成」，此后没有任何代码再读这些文件；改名失败（被占用）只
/// 意味着旧文件原名留在盘上，不影响数据，所以由调用方记日志、不让步骤失败。
Future<void> retireLnReaderLegacyFiles(Directory root) async {
  final File stateFile = _stateFile(root);
  if (await stateFile.exists()) {
    await stateFile.rename('${stateFile.path}$kLnReaderImportedSuffix');
  }
  final Directory storageDir = _storageDirectory(root);
  if (await storageDir.exists()) {
    await storageDir.rename('${storageDir.path}$kLnReaderImportedSuffix');
  }
}

/// 删掉某插件留在盘上的**全部** v182 存储副本：`storage/`（改名没成功时旧文件
/// 原名留着）与 `storage.imported-v183/`（导入后的改名留底）下
/// [parseLnReaderLegacyStorageFileName] 认作该插件的全部文件（存储本体、坏文件
/// 留底、写盘崩溃残留的 `.part`）。入库之后没有代码再往这两个目录写文件，盘上
/// 只可能有 v182 留下的这三种。
///
/// 这些副本里是与 `lnreader_plugin_storage` 行同一份登录态 / token：「清除数据」
/// （`LnReaderStateStore.clearStorage` 删行）**必须**同时调它，否则 token 会在
/// 盘上再留一个发版周期（v182 `_deleteStorage` 的不变量）。只认 [pluginId] 的
/// 安全名精确匹配——别的插件的副本（安全名恰好以它为前缀）不受影响。删除失败抛
/// [FileSystemException]，由调用方当成「清除失败」交给用户重试。
Future<void> purgeLnReaderLegacyStorageCopies(
  Directory root,
  String pluginId,
) async {
  final String stem = lnReaderPluginFileStem(pluginId);
  for (final Directory dir in <Directory>[
    _storageDirectory(root),
    Directory('${_storageDirectory(root).path}$kLnReaderImportedSuffix'),
  ]) {
    if (!await dir.exists()) continue;
    final List<File> targets = <File>[
      await for (final FileSystemEntity entity in dir.list())
        if (entity is File &&
            parseLnReaderLegacyStorageFileName(p.basename(entity.path))?.stem ==
                stem)
          entity,
    ];
    for (final File target in targets) {
      await target.delete();
    }
  }
}

/// 已装插件 → 表行。
LnreaderPluginsCompanion lnReaderPluginCompanion(
  LnReaderInstalledPlugin plugin,
) => LnreaderPluginsCompanion.insert(
  pluginId: plugin.id,
  name: plugin.name,
  site: plugin.site,
  lang: plugin.lang,
  version: plugin.version,
  url: plugin.url,
  iconUrl: plugin.iconUrl,
  storeUrl: plugin.storeUrl,
  enabled: plugin.enabled,
  pinned: plugin.pinned,
  sortOrder: plugin.sortOrder,
  installedAt: plugin.installedAt,
  mergeLineBreaks: Value<bool>(plugin.mergeLineBreaks),
);

/// 写一个插件的存储行。[valueJsonByKey]：存储键 → 已编码好的值 JSON 文本。
Future<void> insertLnReaderPluginStorage(
  FushiDatabase db,
  String pluginId,
  Map<String, String> valueJsonByKey, {
  required int updatedAt,
  InsertMode mode = InsertMode.insert,
}) => db.batch((Batch batch) {
  batch.insertAll(db.lnreaderPluginStorage, <LnreaderPluginStorageCompanion>[
    for (final MapEntry<String, String> entry in valueJsonByKey.entries)
      LnreaderPluginStorageCompanion.insert(
        pluginId: pluginId,
        storageKey: entry.key,
        valueJson: entry.value,
        updatedAt: updatedAt,
      ),
  ], mode: mode);
});

/// 把旧文件快照写进三张表。调用方（宿主步骤 `m2/lnreader_import`）负责把它和
/// 账本行放在同一个事务里。已有的行不覆盖（`INSERT OR IGNORE`）：步骤只在账本
/// 没记完成时跑，而写入口在导入完成前一律被拒，正常不会有已有行。存储表没有
/// 外键，已卸载插件保留下来的存储照常导入。
Future<void> importLnReaderLegacySnapshot(
  FushiDatabase db,
  LnReaderLegacySnapshot snapshot, {
  required int importedAt,
}) async {
  await db.batch((Batch batch) {
    batch.insertAll(db.lnreaderStores, <LnreaderStoresCompanion>[
      for (int i = 0; i < snapshot.stores.length; i++)
        LnreaderStoresCompanion.insert(
          indexUrl: snapshot.stores[i].indexUrl,
          name: snapshot.stores[i].name,
          sortOrder: i,
          addedAt: importedAt,
        ),
    ], mode: InsertMode.insertOrIgnore);
    batch.insertAll(db.lnreaderPlugins, <LnreaderPluginsCompanion>[
      for (final LnReaderInstalledPlugin plugin in snapshot.plugins)
        lnReaderPluginCompanion(plugin),
    ], mode: InsertMode.insertOrIgnore);
  });
  for (final MapEntry<String, Map<String, String>> entry
      in snapshot.storage.entries) {
    await insertLnReaderPluginStorage(
      db,
      entry.key,
      entry.value,
      updatedAt: importedAt,
      mode: InsertMode.insertOrIgnore,
    );
  }
}

/// 宿主步骤 `m2/lnreader_import`（第 3 批设计 §2.5 文件步骤的崩溃纪律，由
/// [HostStepRunner] 执行——启动表与 LNReader 面的重试走同一个执行器）：
///
/// 1. [prepare]：库事务之外读旧文件（IO 失败抛，步骤不完成）；
/// 2. [apply]：在执行器开的、带账本行的**同一个库事务**里写三张表；
/// 3. [finish]：事务提交之后把旧文件改名留底（幂等：已改过名就什么都不做）。
///
/// 中途崩溃：1、2 之间或 2 回滚——账本没写、旧文件原样，下次整步重做；2 提交之后、
/// 3 之前——账本已完成，下次启动执行器补调 [finish]。
final class LnReaderLegacyImportStep extends FileHostStep {
  LnReaderLegacyImportStep({
    required this.root,
    this.legacyBuiltinStoreUrl,
    int Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch),
       super(V183HostStepId.m2LnreaderImport);

  /// `<support>/lnreader`。
  final Directory root;

  /// 见 [readLnReaderLegacyState]。
  final String? legacyBuiltinStoreUrl;
  final int Function() _clock;

  /// 读旧文件的 IO 失败不拖住启动：LNReader 面据「账本没写」显示「状态读取失败」，
  /// 经 [HostStepRunner.runStep] 原地重跑本步骤。
  @override
  HostStepFailurePolicy get failurePolicy =>
      HostStepFailurePolicy.retryByConsumer;

  /// [prepare] 读出的快照，[apply] 用完即弃。
  LnReaderLegacySnapshot? _snapshot;

  @override
  Future<void> prepare() async {
    _snapshot = await readLnReaderLegacyState(
      root,
      legacyBuiltinStoreUrl: legacyBuiltinStoreUrl,
    );
  }

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    final LnReaderLegacySnapshot? snapshot = _snapshot;
    if (snapshot == null) {
      throw StateError('LnReaderLegacyImportStep.apply before prepare');
    }
    await importLnReaderLegacySnapshot(db, snapshot, importedAt: _clock());
    return snapshot.toDetail();
  }

  /// 改名失败只记日志：数据已在库里，账本已完成，此后没有代码再读旧文件；下次启动
  /// 执行器会再调一次。
  @override
  Future<void> finish() async {
    _snapshot = null;
    try {
      await retireLnReaderLegacyFiles(root);
    } on FileSystemException catch (error, stack) {
      ErrorLogService.instance.log(
        'LnReaderLegacyImportStep.finish',
        error,
        stack,
      );
    }
  }
}
