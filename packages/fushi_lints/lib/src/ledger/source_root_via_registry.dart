import 'ledger.dart';

/// `fushi_source_root_via_registry` 的账。规则说明见
/// `lib/src/rules/source_root_via_registry.dart`。
///
/// 库里定义的根（来源行的 `transport` / `root_path`）只经 fushi_core 来源表的写入口改
/// （`insertMediaSource` / `relocateMediaSourceRoot` / `deleteMediaSource`，都在事务帧上登记根
/// 变化并刷新根注册表，BUG-5857）。两种写法各一个 kind：
///
/// - [driftKind]：对来源表的 drift 新建 / 整行覆盖 / 删除，以及改行时写 `rootPath` /
///   `transport`（或写入值不是看得见列的 `MediaSourcesCompanion(...)` 字面构造）——只许写入口
///   所在的 [primitiveFile]；
/// - [sqlKind]：字符串里 `INSERT … INTO media_sources` / `REPLACE INTO media_sources` /
///   `DELETE FROM media_sources`，或 `UPDATE media_sources SET …` 里写 `root_path` /
///   `transport` 的裸 SQL。没有豁免。
abstract final class SourceRootViaRegistry {
  static const String ruleName = 'fushi_source_root_via_registry';

  static const String driftKind = 'drift write of media_sources root columns';
  static const String sqlKind = 'raw SQL writing media_sources root columns';

  /// 来源表写入口（`insertMediaSource` / `relocateMediaSourceRoot` /
  /// `deleteMediaSource`）的定义处。
  static const String primitiveFile =
      'packages/fushi_core/lib/src/database/database_library.part.dart';

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: const <String>[
      'fushi/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
    ],
    kinds: const <String>{driftKind, sqlKind},
    allowances: const <Allowance>[],
    uncounted: const <String, List<String>>{
      driftKind: <String>[primitiveFile],
    },
  );
}
