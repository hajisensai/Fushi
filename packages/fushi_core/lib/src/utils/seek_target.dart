/// 「在途 seek 的目标」的类型标记（`fushi_seek_landing_guess` 认它）。
///
/// seek 落没落地只听播放后端的回报（`SeekTracker`，架构重构 H4）。在途 seek 的目标
/// 只用来**发出 seek** 与**在途期间对外报位置**，不能拿来和位置做算术 / 比较去猜
/// 「到没到」（「位置 >= 目标 − 容差」「|位置 − 目标| < k」「位置 == 目标」）。
///
/// 凡是把在途 seek 的目标投影出来的声明——`SeekRequest.targetMs`、
/// `SeekTracker.inFlightTargetMs`、有声书 `AudioSeekInFlight.fileIndex` /
/// `positionMs`——都带 [seekTarget]；规则对读到带标记声明的值（经局部变量 / 私有形参
/// 流动的也算）做加减 / 比较一律报出，不再靠「这个读是不是字段」的启发式判断它算
/// 不算「记下的目标」。新增一个对外露出在途目标的字段 / getter 时一并加标记。
///
/// 「目标或实时位置二选一」的有效位置（`reconcile`、`effectivePosition`）不是目标，
/// 不加标记。
///
/// 只是标记，与设计系统 / 运行期行为无关。
library;

/// [seekTarget] 的类型；不对外构造。
final class SeekTarget {
  const SeekTarget._();
}

/// 标在「在途 seek 的目标」字段 / getter 上，见本库说明。
const SeekTarget seekTarget = SeekTarget._();
