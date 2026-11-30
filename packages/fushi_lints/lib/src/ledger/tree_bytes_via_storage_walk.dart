import 'ledger.dart';
import 'scratch_root_reach.dart';

/// `fushi_tree_bytes_via_storage_walk` 的账。规则说明见
/// `lib/src/rules/tree_bytes_via_storage_walk.dart`。
///
/// 存量是 2026-11-29 纳入时的盘点，2026-11-30 规则改按数据流认之后重新盘点一次：遍历
/// 时顺带数字节、但目的不是求占用的几处（只减不增，迁走就删行）。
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
      'fushi/lib/src/storage/data_root_migrator.dart',
      sizedWalkKind,
      2,
      '跨盘搬数据根：逐文件复制校验后把已复制的字节数记进进度 / 取证摘要（复制的副产物，不是占用）',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/manga/manga_archive_importer.dart',
      sizedWalkKind,
      1,
      '解包体积预算：边走边累加、超预算立刻中止（防压缩炸弹），不是事后求占用',
    ),
    // ALLOWANCES-END
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // app 与碰得到专属临时根的全部包（lib 与 bin，名单见 scratch_root_reach.dart，都挂了
    // 本插件）。别的包（Flutter 插件包、纯 FFI 包）由
    // fushi/test/storage/storage_usage_snapshot_guard_test.dart 按源码兜住（零容忍）。
    scope: ScratchRootReach.scope,
    kinds: <String>{sizedWalkKind},
    allowances: exemptions,
    uncounted: <String, List<String>>{
      sizedWalkKind: <String>[walkEntry],
    },
  );
}
