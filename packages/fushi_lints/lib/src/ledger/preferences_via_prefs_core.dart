import 'ledger.dart';

/// `fushi_preferences_via_prefs_core` 的账。规则说明见
/// `lib/src/rules/preferences_via_prefs_core.dart`。
///
/// 豁免表是 2026-11-29 纳入 lint 时盘点的存量，按「文件 × kind」计数（棘轮：只减不增）。
/// 活连接上的读写已全部改走偏好入口；剩下的都不经过活连接的偏好缓存：迁移期（缓存还
/// 没装载）、另开的库文件（备份导出副本 / 恢复前的导入库 / 合并导入的源库 / 迁移导入），
/// 以及与具体表无关的通用表遍历。
abstract final class PreferencesViaPrefsCore {
  static const String ruleName = 'fushi_preferences_via_prefs_core';

  /// 解析到 drift 为 `preferences` 表生成的访问器（`db.preferences` / 库内裸
  /// `preferences` / `db.managers.preferences`）。
  static const String table = 'table';

  /// 字符串表达式求值后的整串 SQL 以 `preferences` 为表（`FROM` / `JOIN` / `INTO` /
  /// `UPDATE` / `TABLE`，表名前可带 schema 限定）。
  static const String sql = 'sql';

  /// 通用表遍历（`allTables` / `allSchemaEntities`）：不点名也能碰到 `preferences`。
  static const String allTables = 'all-tables';

  /// `PrefsCore.seedRows`：不装载、直接把几行塞进连接缓存（测试夹具专用）。
  static const String seedRows = 'seed-rows';

  /// 引用 `AppModel.isPreferencesReady` / `AppModel.prefsCoreOrNull`：「偏好还没装载」的
  /// 分支点。只有生产上真会在装载前跑到的地方才有额度，理由里写明那条生产路径。
  static const String readyCheck = 'ready-check';

  /// 偏好的单一入口：`FushiDatabase` 的偏好读写 API（`getPref` / `getPrefsByPrefix` /
  /// `setPref` 系 / `putPrefStateRow` / `deletePrefStateRows` / `writePrefRowsDirect` /
  /// 变化信号 `watchPref*`）与 `PrefsCore` 的持久层适配都在这一个文件里。
  static const String entry =
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart';

  static const String _migration = '迁移期（偏好缓存还没装载），按 schema 台阶改表 / 搬行';
  static const String _copyDb = '另开的库文件（不是活连接），完事重启或发快照替换事件';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/anki/anki_view_model.dart',
      readyCheck,
      1,
      'ankiRepositoryProvider：iOS 冷启动由 AnkiMobile 回跳拉起时，main.dart 的 '
          '_recordAnkiMobileMinedNote / _handleAnkiMobileInfoCallback 在 initialise() '
          '完成前就读它',
    ),
    Allowance(
      'fushi/lib/src/migration/migration_importer.dart',
      sql,
      3,
      '迁移导入：drift 连接关闭后用 sqlite3 直写库文件，导入完成后重启',
    ),
    Allowance(
      'fushi/lib/src/models/app_model.dart',
      readyCheck,
      1,
      'mineNoticeFilter：entry point 在装载前就装上 FushiToast 过滤，iOS 冷启动 AnkiMobile '
          '回跳确认送达的制卡提示可能先于装载',
    ),
    Allowance(
      'fushi/lib/src/prefs/pref_providers.dart',
      readyCheck,
      1,
      'prefsCoreProvider：根组件 initState 就订阅「关闭到托盘」（main.dart），装载前为 null',
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge_engine.dart',
      sql,
      16,
      '合并导入：恢复期另开的连接（活连接已关）上与 ATTACH 的源库按行合并，完事重启',
    ),
    Allowance('fushi/lib/src/sync/backup_service.dart', table, 1, _copyDb),
    Allowance('fushi/lib/src/sync/backup_service.dart', sql, 7, _copyDb),
    Allowance(
      'fushi/lib/src/sync/backup_service/restore.part.dart',
      table,
      1,
      _copyDb,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/restore.part.dart',
      sql,
      3,
      _copyDb,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database.dart',
      table,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database.dart',
      sql,
      4,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_check.dart',
      allTables,
      1,
      '库体检后通知全部表已变（只发信号，不读写行）',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_collection_identity.part.dart',
      allTables,
      1,
      '按表名找合集身份迁移的目标表（只用于 updates 通知集合）',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_favorite_sentences.part.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_music_identity.part.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_statistics.part.dart',
      sql,
      2,
      _migration,
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_server/bin/',
      'packages/fushi_audio/lib/',
    ],
    kinds: <String>{table, sql, allTables, seedRows, readyCheck},
    allowances: exemptions,
    uncounted: <String, List<String>>{
      table: <String>[entry],
      sql: <String>[entry],
    },
  );
}
