import 'ledger.dart';

/// `fushi_storage_write_access` 的账。规则说明见
/// `lib/src/rules/storage_write_access.dart`。
///
/// 产品代码里的**每一个开库点**都在这里有着落：
/// - 受存储只读门约束的开库点（`access: StorageWriteAccess.gated(...)`）不计数——判据
///   只能来自宿主的那一个 `StorageReadonlyAuthority`（kind `authority`，全仓 1 处）；
///   app 里是 `AppModel` 开主库的三条路径（主界面、`:popup`、无界面复习写入引擎）。
///   别的 isolate 接上主库（`FushiSharedConnection.open()`）继承原连接的归属，不是开库点。
/// - 不归只读门的开库点（kind `exempt_open`）逐文件按个数登记，理由写在这里：恢复 /
///   迁移的暂存库、没有只读态的宿主。
/// - 测试专用的构造（`FushiDatabase(...)` / `.atFile` / `.forTesting`）在产品代码里一律
///   报（kind `test_open`，不吃额度）。
abstract final class StorageWriteAccessLedger {
  static const String ruleName = 'fushi_storage_write_access';

  static const String exemptOpen = 'exempt_open';
  static const String testOpen = 'test_open';
  static const String authority = 'authority';
  static const String install = 'install';

  static const String _backup =
      '备份 / 恢复流程：备份暂存副本、待合并的备份库、恢复时主连接已关后独占的库目录'
      '（用户显式发起，只读态下仍要能导出与恢复）';

  static const List<Allowance> allowances = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/models/app_model.dart',
      authority,
      1,
      '宿主的进程级只读判据（唯一出处）',
    ),
    Allowance(
      'fushi/lib/src/models/app_model.dart',
      install,
      1,
      '开主库时把同一个判据装给受管文件写入口',
    ),
    Allowance(
      'fushi/lib/src/storage/data_root_migrator.dart',
      exemptOpen,
      1,
      '数据目录搬家：独占已关的库在新位置上改写路径（迁移临时库）',
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      exemptOpen,
      1,
      _backup,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      exemptOpen,
      10,
      _backup,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/path_rebase.part.dart',
      exemptOpen,
      5,
      _backup,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/restore.part.dart',
      exemptOpen,
      19,
      _backup,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/srs_restore.part.dart',
      exemptOpen,
      2,
      _backup,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      exemptOpen,
      1,
      _backup,
    ),
    Allowance(
      'fushi/tool/pack/export_recommended_pack.dart',
      exemptOpen,
      1,
      '开发工具：在库的拷贝上导出推荐包',
    ),
    Allowance(
      'packages/fushi_server/lib/src/backup/server_backup.dart',
      exemptOpen,
      1,
      '只读 schema 版本的内存探针库',
    ),
    Allowance(
      'packages/fushi_server/lib/src/server_runtime.dart',
      exemptOpen,
      1,
      '无头服务端没有迁移只读态',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      'fushi/lib/',
      'fushi/tool/',
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_server/bin/',
      'packages/fushi_audio/lib/',
    ],
    kinds: <String>{exemptOpen, testOpen, authority, install},
    allowances: allowances,
  );
}
