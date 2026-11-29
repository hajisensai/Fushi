import 'ledger.dart';

/// `fushi_tree_bytes_via_storage_walk` 的账。规则说明见
/// `lib/src/rules/tree_bytes_via_storage_walk.dart`。
///
/// 存量是 2026-11-29 纳入时的盘点：遍历时顺带数字节、但目的不是求占用的两处（只减不
/// 增，迁走就删行）。
abstract final class TreeBytesWalks {
  static const String ruleName = 'fushi_tree_bytes_via_storage_walk';

  /// 「递归列目录 + 把文件大小累加成一个数」这一类命中的 kind。
  static const String sizedWalkKind = 'sizedRecursiveWalk';

  /// 全仓唯一的占用遍历实现（fushi_engine `storage_tree_walk.dart`）。
  static const String walkEntry =
      'packages/fushi_engine/lib/storage/storage_tree_walk.dart';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/media/manga/audio/manga_audio_package_import.dart',
      sizedWalkKind,
      1,
      '校验有声包的一卷：逐文件算摘要，字节数与清单比对（完整性校验，不是占用）',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/manga/manga_archive_importer.dart',
      sizedWalkKind,
      1,
      '解包体积预算：边走边累加、超预算立刻中止（防压缩炸弹），不是事后求占用',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // app 与挂了本插件的四个包（lib 与 bin）。没挂插件的包由
    // fushi/test/storage/storage_usage_snapshot_guard_test.dart 按源码兜住（零容忍）。
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_server/bin/',
      'packages/fushi_core/lib/',
      'packages/fushi_audio/lib/',
    ],
    kinds: <String>{sizedWalkKind},
    allowances: exemptions,
    uncounted: <String, List<String>>{
      sizedWalkKind: <String>[walkEntry],
    },
  );
}
