import 'import_section_order.dart';
import 'ledger.dart';

/// `fushi_seek_target_unwrap` 的账。规则说明见
/// `lib/src/rules/seek_landing_guess.dart` 的 `SeekTargetUnwrapRule`。
///
/// 在途 seek 的目标是 fushi_core 的 `SeekTargetMs`，不是 `int`：拿它和位置做算术 /
/// 比较在编译期就写不出来。类型表达不了的只剩一件事——谁能读它唯一的取数出口
/// `SeekTargetMs.issuedPosition`。这条规则逐文件登记每一处读：新增一处就红，要么
/// 改走 `SeekTracker` 的最佳已知位置出口（`reconcile` / `peek` /
/// `bestKnownPosition`），要么在这里写明它为什么只是报位置 / 发命令、不比较。
/// 给 `SeekTracker.reconcile` 喂常量哨兵（在途时它不看实参、直接报目标）或撕下它、
/// 把 `SeekTracker` 的 `livePositionMs` 绑成常量 / `null`（之后 `peek` /
/// `bestKnownPosition` 报出的非哨兵值就是目标），也是一次取数，同记
/// [issuedPositionRead]。最佳已知位置在途时就是目标、又是普通 `int`：同一个库里拿它和
/// 实时位置比，记 [bestKnownVsLive]（账上应为 0；边界见规则说明）。
///
/// 作用域跟着类型走、不跟着 `fushi_seek_landing_guess` 的播放路径作用域走：看得到
/// `SeekTargetMs` 的包（依赖闭包里有 fushi_core）都挂了插件，作用域就是挂了插件的
/// 全部包（[RuleLedger.coversEveryMount]，与 [ImportSectionOrder.packages] 同一份
/// 清单；`test/allowance_table_test.dart` 对齐），取数放在哪个文件都躲不掉。
abstract final class SeekTargetUnwrap {
  static const String ruleName = 'fushi_seek_target_unwrap';

  /// 读 `SeekTargetMs.issuedPosition`（属性读、方法撕下、pattern 解构都算），以及
  /// `SeekTracker.reconcile(<常量>)` / 撕下 `reconcile`。
  static const String issuedPositionRead = 'issuedPositionRead';

  /// 同一个库里，`SeekTracker` 的最佳已知位置（`reconcile` / `peek` /
  /// `bestKnownPosition`，在途时就是目标）与这个 tracker 绑定的实时位置（或喂给
  /// `reconcile` 的位置流值）做关系比较、`==` / `!=`、相减或 `compareTo`。
  static const String bestKnownVsLive = 'bestKnownVsLive';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: ImportSectionOrder.packages,
    kinds: <String>{issuedPositionRead, bestKnownVsLive},
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
      Allowance(
        'fushi/lib/src/media/video/seek_tracker.dart',
        issuedPositionRead,
        1,
        'SeekTracker 自己：reconcile / peek / bestKnownPosition 三个最佳已知位置出口'
            '共用的取数（报位置，不比较；落没落地只听后端回报）',
      ),
      Allowance(
        'fushi/test/media/video/seek_tracker_test.dart',
        issuedPositionRead,
        19,
        'SeekTracker 的单测：以字面量模拟位置流喂给 reconcile（7 处）、以只被写成'
            '字面量的假播放器绑 livePositionMs（12 处），断言在途 / 落地前后调和出的'
            '位置（测的正是这几个出口本身）',
      ),
      Allowance(
        'packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart',
        issuedPositionRead,
        1,
        '有声书协调器的 effectivePosition：在途时对外报目标（文件下标 + 文件内毫秒'
            '两个数，SeekTracker 的 int 出口装不下文件下标），不比较',
      ),
      // ALLOWANCES-END
    ],
    coversEveryMount: true,
  );
}
