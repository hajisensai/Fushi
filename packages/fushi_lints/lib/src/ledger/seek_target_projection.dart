import 'import_section_order.dart';
import 'ledger.dart';

/// `fushi_seek_target_projection` 的账。规则说明见
/// `lib/src/rules/seek_landing_guess.dart` 的 `SeekTargetProjectionRule`。
///
/// 「在途 seek 的目标」只按 fushi_core 的 `@seekTarget` 标记认（`fushi_seek_landing_guess`
/// 的使用点不沿未标记的返回值展开），所以返回值读了目标的可调用体必须自己声明是什么。
/// 这条声明处检查跟着标记走、不跟着 `fushi_seek_landing_guess` 的播放路径作用域走：
/// 投影 getter / 顶层函数放在作用域外的邻近文件里（`extension on AudioSeekInFlight`）
/// 照样要标。作用域因此是挂了插件的全部包（[RuleLedger.coversEveryMount]，与
/// [ImportSectionOrder.packages] 同一份清单）——看得到 `@seekTarget` 的包（依赖闭包里有
/// fushi_core）都挂了插件，`test/allowance_table_test.dart` 对齐。没有豁免。
abstract final class SeekTargetProjection {
  static const String ruleName = 'fushi_seek_target_projection';

  /// 返回值读了在途目标、却没声明自己是什么的函数 / 方法 / getter，或存进变量 / 字段
  /// 的闭包：标 `@seekTarget`（使用点按目标查）或 `@bestKnownPosition`（目标与实时
  /// 位置二选一的最佳已知位置）。
  static const String unmarkedTargetProjection = 'unmarkedTargetProjection';

  /// 标了 `@bestKnownPosition`、返回值却全部来自在途目标（没有实时位置兜底）：它就是
  /// 目标，应标 `@seekTarget`。
  static const String mislabeledBestKnownPosition =
      'mislabeledBestKnownPosition';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: ImportSectionOrder.packages,
    kinds: <String>{unmarkedTargetProjection, mislabeledBestKnownPosition},
    allowances: <Allowance>[],
    coversEveryMount: true,
  );
}
