import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';

/// LNReader 状态三张表（`lnreader_stores` / `lnreader_plugins` /
/// `lnreader_plugin_storage`，第 3 批 M2b）的唯一读写入口。
///
/// 每个写方法是一条语句或一个事务，只改它负责的那几行——不存在「整份快照写回」，
/// 所以并发的写各改各的行，不会互相盖掉（v182 的 `state.json` 正是死在这上面）。
///
/// 插件存储与插件登记之间**没有外键**：卸载默认保留登录态、重装接回（spec
/// 2026-10-26 §5.2），清数据才删存储行。与 Mihon 源偏好表
/// `manga_source_preferences` 不挂 `manga_extensions` 同一口径。
class LnReaderStateStore {
  LnReaderStateStore(this._db);

  final FushiDatabase _db;

  // ── 读 ───────────────────────────────────────────────────────────────

  /// 仓库，按登记顺序。
  Future<List<LnReaderStore>> readStores() async {
    final List<LnreaderStoreRow> rows =
        await (_db.select(_db.lnreaderStores)
              ..orderBy(<OrderClauseGenerator<$LnreaderStoresTable>>[
                ($LnreaderStoresTable t) => OrderingTerm.asc(t.sortOrder),
                ($LnreaderStoresTable t) => OrderingTerm.asc(t.addedAt),
              ]))
            .get();
    return <LnReaderStore>[
      for (final LnreaderStoreRow row in rows)
        LnReaderStore(indexUrl: row.indexUrl, name: row.name),
    ];
  }

  /// 已装插件，按 [compareLnReaderInstalledPlugins] 排好。
  ///
  /// 排序在 Dart 侧做而不交给 `ORDER BY`：名字平局时 SQLite 的 BINARY 排序比的是
  /// UTF-8 字节序，v182 比的是 [String.compareTo]（UTF-16 码元序），两者在增补平面
  /// 字符上不一致；只留一个比较器就只有一种顺序。
  Future<List<LnReaderInstalledPlugin>> readPlugins() async {
    final List<LnreaderPluginRow> rows = await _db
        .select(_db.lnreaderPlugins)
        .get();
    return <LnReaderInstalledPlugin>[
      for (final LnreaderPluginRow row in rows) _plugin(row),
    ]..sort(compareLnReaderInstalledPlugins);
  }

  /// 按 id 取一个已装插件；没装返回 null。
  Future<LnReaderInstalledPlugin?> plugin(String pluginId) async {
    final LnreaderPluginRow? row =
        await (_db.select(_db.lnreaderPlugins)
              ..where(($LnreaderPluginsTable t) => t.pluginId.equals(pluginId)))
            .getSingleOrNull();
    return row == null ? null : _plugin(row);
  }

  /// 插件的 `@libs/storage`：存储键 → 值。值解不开的键跳过（不会出现：写入的
  /// 都是 `jsonEncode` 的结果——[replaceStorage] 当场编码，[importLegacy] 写读
  /// 旧文件时编码好的文本）。
  Future<Map<String, Object?>> readStorage(String pluginId) async {
    final List<LnreaderPluginStorageRow> rows =
        await (_db.select(_db.lnreaderPluginStorage)..where(
              ($LnreaderPluginStorageTable t) => t.pluginId.equals(pluginId),
            ))
            .get();
    return <String, Object?>{
      for (final LnreaderPluginStorageRow row in rows)
        row.storageKey: jsonDecode(row.valueJson),
    };
  }

  static LnReaderInstalledPlugin _plugin(LnreaderPluginRow row) =>
      LnReaderInstalledPlugin(
        id: row.pluginId,
        name: row.name,
        site: row.site,
        lang: row.lang,
        version: row.version,
        url: row.url,
        iconUrl: row.iconUrl,
        storeUrl: row.storeUrl,
        enabled: row.enabled,
        pinned: row.pinned,
        sortOrder: row.sortOrder,
        installedAt: row.installedAt,
        mergeLineBreaks: row.mergeLineBreaks,
      );

  // ── 仓库 ─────────────────────────────────────────────────────────────

  /// 登记一个仓库，排在最后；已登记过（同地址）是空操作。
  Future<void> addStore({
    required String indexUrl,
    required String name,
    required int addedAt,
  }) => _db.transaction(() async {
    await _db
        .into(_db.lnreaderStores)
        .insert(
          LnreaderStoresCompanion.insert(
            indexUrl: indexUrl,
            name: name,
            sortOrder: await _nextStoreOrder(),
            addedAt: addedAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
  });

  /// 把仓库 [from] 的地址改成 [to]，位置不变。[to] 已是另一条仓库时只删 [from]
  /// （同地址不登记两次）。
  Future<void> replaceStoreUrl({
    required String from,
    required String to,
    required String name,
  }) => _db.transaction(() async {
    if (from != to) {
      final LnreaderStoreRow? clash =
          await (_db.select(_db.lnreaderStores)
                ..where(($LnreaderStoresTable t) => t.indexUrl.equals(to)))
              .getSingleOrNull();
      if (clash != null) {
        await removeStore(from);
        return;
      }
    }
    await (_db.update(
      _db.lnreaderStores,
    )..where(($LnreaderStoresTable t) => t.indexUrl.equals(from))).write(
      LnreaderStoresCompanion(
        indexUrl: Value<String>(to),
        name: Value<String>(name),
      ),
    );
  });

  Future<void> removeStore(String indexUrl) => (_db.delete(
    _db.lnreaderStores,
  )..where(($LnreaderStoresTable t) => t.indexUrl.equals(indexUrl))).go();

  Future<int> _nextStoreOrder() async {
    final Expression<int> max = _db.lnreaderStores.sortOrder.max();
    final int? current =
        await (_db.selectOnly(_db.lnreaderStores)
              ..addColumns(<Expression<Object>>[max]))
            .map((TypedResult r) => r.read(max))
            .getSingle();
    return current == null ? 0 : current + 1;
  }

  // ── 插件 ─────────────────────────────────────────────────────────────

  /// 安装或更新：已装的只换索引元数据（启停 / 置顶 / 排序 / 换行合并 / 安装时刻
  /// 都保留），新装的启用、不置顶、排在最后。
  Future<void> upsertPlugin(
    LnReaderRepoPlugin metadata, {
    required int installedAt,
  }) => _db.transaction(() async {
    final int updated =
        await (_db.update(_db.lnreaderPlugins)..where(
              ($LnreaderPluginsTable t) => t.pluginId.equals(metadata.id),
            ))
            .write(
              LnreaderPluginsCompanion(
                name: Value<String>(metadata.name),
                site: Value<String>(metadata.site),
                lang: Value<String>(metadata.lang),
                version: Value<String>(metadata.version),
                url: Value<String>(metadata.url),
                iconUrl: Value<String>(metadata.iconUrl),
                storeUrl: Value<String>(metadata.storeUrl),
              ),
            );
    if (updated > 0) return;
    await _db
        .into(_db.lnreaderPlugins)
        .insert(
          _pluginCompanion(
            LnReaderInstalledPlugin.fromRepo(
              metadata,
              sortOrder: await _nextPluginOrder(),
              installedAt: installedAt,
            ),
          ),
        );
    await _claimLegacyStemStorage(metadata.id);
  });

  /// 重装接回 v182 卸载时保留的登录态：v182 的存储只按安全文件名
  /// （[lnReaderPluginFileStem]）落盘，导入时没有插件登记可反查，那些行的
  /// plugin_id 是安全名。新装的插件自己还没有存储行、安全名与 id 不同、且安全名
  /// 不是另一个已装插件的 id 时，把安全名下的行认领到 [pluginId] 下（与 v182
  /// 「同安全名即同一份存储」的读写口径一致）。
  Future<void> _claimLegacyStemStorage(String pluginId) async {
    final String stem = lnReaderPluginFileStem(pluginId);
    if (stem == pluginId) return;
    if (await plugin(stem) != null) return;
    final LnreaderPluginStorageRow? own =
        await (_db.select(_db.lnreaderPluginStorage)
              ..where(
                ($LnreaderPluginStorageTable t) => t.pluginId.equals(pluginId),
              )
              ..limit(1))
            .getSingleOrNull();
    if (own != null) return;
    await (_db.update(
      _db.lnreaderPluginStorage,
    )..where(($LnreaderPluginStorageTable t) => t.pluginId.equals(stem))).write(
      LnreaderPluginStorageCompanion(pluginId: Value<String>(pluginId)),
    );
  }

  /// 删插件登记；[clearStorage] 时同一个事务里连存储一起删。
  Future<void> deletePlugin(String pluginId, {required bool clearStorage}) =>
      _db.transaction(() async {
        await (_db.delete(_db.lnreaderPlugins)
              ..where(($LnreaderPluginsTable t) => t.pluginId.equals(pluginId)))
            .go();
        if (clearStorage) await this.clearStorage(pluginId);
      });

  Future<void> setEnabled(String pluginId, bool enabled) => _writePlugin(
    pluginId,
    LnreaderPluginsCompanion(enabled: Value<bool>(enabled)),
  );

  Future<void> setPinned(String pluginId, bool pinned) => _writePlugin(
    pluginId,
    LnreaderPluginsCompanion(pinned: Value<bool>(pinned)),
  );

  Future<void> setMergeLineBreaks(String pluginId, bool merge) => _writePlugin(
    pluginId,
    LnreaderPluginsCompanion(mergeLineBreaks: Value<bool>(merge)),
  );

  /// 按 [orderedIds] 的先后把 `sort_order` 重编成 0..n-1（一个事务）。
  Future<void> renumberPlugins(List<String> orderedIds) =>
      _db.transaction(() async {
        for (int i = 0; i < orderedIds.length; i++) {
          await _writePlugin(
            orderedIds[i],
            LnreaderPluginsCompanion(sortOrder: Value<int>(i)),
          );
        }
      });

  Future<void> _writePlugin(String pluginId, LnreaderPluginsCompanion change) =>
      (_db.update(_db.lnreaderPlugins)
            ..where(($LnreaderPluginsTable t) => t.pluginId.equals(pluginId)))
          .write(change);

  Future<int> _nextPluginOrder() async {
    final Expression<int> max = _db.lnreaderPlugins.sortOrder.max();
    final int? current =
        await (_db.selectOnly(_db.lnreaderPlugins)
              ..addColumns(<Expression<Object>>[max]))
            .map((TypedResult r) => r.read(max))
            .getSingle();
    return current == null ? 0 : current + 1;
  }

  static LnreaderPluginsCompanion _pluginCompanion(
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

  // ── 插件存储 ─────────────────────────────────────────────────────────

  /// 插件交来的是整份存储快照：一个事务删掉旧行、写入新行。
  Future<void> replaceStorage(
    String pluginId,
    Map<String, Object?> data, {
    required int updatedAt,
  }) => _db.transaction(() async {
    await clearStorage(pluginId);
    await _insertStorage(pluginId, <String, String>{
      for (final MapEntry<String, Object?> entry in data.entries)
        entry.key: jsonEncode(entry.value),
    }, updatedAt: updatedAt);
  });

  Future<void> clearStorage(String pluginId) =>
      (_db.delete(_db.lnreaderPluginStorage)..where(
            ($LnreaderPluginStorageTable t) => t.pluginId.equals(pluginId),
          ))
          .go();

  /// [valueJsonByKey]：存储键 → 已编码好的值 JSON 文本。
  Future<void> _insertStorage(
    String pluginId,
    Map<String, String> valueJsonByKey, {
    required int updatedAt,
    InsertMode mode = InsertMode.insert,
  }) => _db.batch((Batch batch) {
    batch.insertAll(_db.lnreaderPluginStorage, <LnreaderPluginStorageCompanion>[
      for (final MapEntry<String, String> entry in valueJsonByKey.entries)
        LnreaderPluginStorageCompanion.insert(
          pluginId: pluginId,
          storageKey: entry.key,
          valueJson: entry.value,
          updatedAt: updatedAt,
        ),
    ], mode: mode);
  });

  // ── v182 导入 ────────────────────────────────────────────────────────

  /// 把旧文件快照写进三张表。调用方（宿主步骤 `m2/lnreader_import`）负责把它和
  /// 账本行放在同一个事务里。已有的行不覆盖（`INSERT OR IGNORE`）：步骤只在账本
  /// 没记完成时跑，而写入口在导入完成前一律被拒，正常不会有已有行。存储表没有
  /// 外键，已卸载插件保留下来的存储照常导入。
  Future<void> importLegacy(
    LnReaderLegacySnapshot snapshot, {
    required int importedAt,
  }) async {
    await _db.batch((Batch batch) {
      batch.insertAll(_db.lnreaderStores, <LnreaderStoresCompanion>[
        for (int i = 0; i < snapshot.stores.length; i++)
          LnreaderStoresCompanion.insert(
            indexUrl: snapshot.stores[i].indexUrl,
            name: snapshot.stores[i].name,
            sortOrder: i,
            addedAt: importedAt,
          ),
      ], mode: InsertMode.insertOrIgnore);
      batch.insertAll(_db.lnreaderPlugins, <LnreaderPluginsCompanion>[
        for (final LnReaderInstalledPlugin plugin in snapshot.plugins)
          _pluginCompanion(plugin),
      ], mode: InsertMode.insertOrIgnore);
    });
    for (final MapEntry<String, Map<String, String>> entry
        in snapshot.storage.entries) {
      await _insertStorage(
        entry.key,
        entry.value,
        updatedAt: importedAt,
        mode: InsertMode.insertOrIgnore,
      );
    }
  }
}

/// 已装插件的唯一顺序：置顶在前，其余按 `sortOrder`，再按名字（[String.compareTo]，
/// 与 v182 `state.json` 时代的排序逐条一致）。
int compareLnReaderInstalledPlugins(
  LnReaderInstalledPlugin a,
  LnReaderInstalledPlugin b,
) {
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  final int order = a.sortOrder.compareTo(b.sortOrder);
  return order != 0 ? order : a.name.compareTo(b.name);
}
