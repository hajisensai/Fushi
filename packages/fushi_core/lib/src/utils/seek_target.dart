/// 「在途 seek 的目标」与「最佳已知位置」的类型标记（`fushi_seek_landing_guess` 认它们）。
///
/// seek 落没落地只听播放后端的回报（`SeekTracker`，架构重构 H4）。在途 seek 的目标
/// 只用来**发出 seek** 与**在途期间对外报位置**，不能拿来和位置做算术 / 比较去猜
/// 「到没到」（「位置 >= 目标 − 容差」「|位置 − 目标| < k」「位置 == 目标」）。
///
/// 凡是把在途 seek 的目标投影出来的声明——`SeekRequest.targetMs`、
/// `SeekTracker.inFlightTargetMs`、有声书 `AudioSeekInFlight.fileIndex` /
/// `positionMs`——都带 [seekTarget]。规则**只认标记**：读到带标记声明的值（经局部
/// 变量 / 私有形参 / pattern 解构 / 字段缓存流动的也算）做加减 / 比较一律报出；不沿
/// 未标记的函数 / getter 的返回值展开，也不从返回表达式的形状推断它算不算目标。
///
/// 因此返回值读了目标的函数 / 方法 / getter（含扩展成员、存进变量 / 字段的闭包、
/// 返回闭包的工厂——标记写在外层声明上）必须
/// 自己声明是什么，否则在声明处报（`fushi_seek_target_projection`；它管挂了插件的全部
/// 包，不限播放路径——投影放在哪个文件都一样要标）：
/// - 返回的就是目标（投影 / 改个名字露出去）→ 标 [seekTarget]，使用点照常按目标查；
/// - 「目标或实时位置二选一」的最佳已知位置（`inFlightTargetMs ?? positionMs`：
///   显示、相对 seek 的基准、A-B 端点按它算）→ 标 [bestKnownPosition]，它是位置不是
///   目标，使用点不按目标查。标了 [bestKnownPosition] 的返回值必须有非目标的来源
///   （运行期的实时位置兜底；`?? -1` / `?? 0` 这类常量是哨兵、不算兜底），来源全是
///   目标的会被认成标错、要求改标 [seekTarget]。
///
/// 只是标记，与设计系统 / 运行期行为无关。
library;

/// [seekTarget] 的类型；不对外构造。
final class SeekTarget {
  const SeekTarget._();
}

/// 标在「在途 seek 的目标」字段 / getter / 方法上，见本库说明。
const SeekTarget seekTarget = SeekTarget._();

/// [bestKnownPosition] 的类型；不对外构造。
final class BestKnownPosition {
  const BestKnownPosition._();
}

/// 标在「在途目标或实时位置二选一」的最佳已知位置 getter / 方法上，见本库说明。
const BestKnownPosition bestKnownPosition = BestKnownPosition._();
