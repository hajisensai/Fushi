/// 在途 seek 的目标（架构重构 H4）。
///
/// seek 落没落地只听播放后端的回报（`SeekTracker`）。在途 seek 的目标只用来**发出
/// seek** 与**在途期间对外报位置**，不能拿来和位置做算术 / 比较去猜「到没到」
/// （「位置 >= 目标 − 容差」「|位置 − 目标| < k」「位置 == 目标」）。
///
/// 这条边界写在类型里：在途目标是 [SeekTargetMs]，不是 `int`。它没有算术、没有
/// 比较、不实现 `Comparable`、相等是对象身份（与任何 `int` 都不相等），也没有隐式
/// 取值——`pos >= target - 300`、`pos.compareTo(target)`、
/// `Duration(milliseconds: target)` 在编译期就写不出来。
///
/// 需要普通 `int` 的只有两处，都经受控出口：
/// - 「目标或实时位置二选一」的最佳已知位置（显示、相对 seek 的基准、A-B 端点、
///   落库）由 `SeekTracker` 的 `reconcile` / `peek` / `bestKnownPosition` 产出。它们是
///   普通 `int`，**在途时就是目标**：拿它和同一播放器的实时位置比，类型挡不住。
///   `fushi_seek_target_unwrap` 在同一个库里按元素认这个形状（`bestKnownVsLive`），
///   并把给 `reconcile` 喂常量、把 `SeekTracker` 的 `livePositionMs` 绑成常量 / `null`
///   记成取数；最佳已知位置经公开 getter 出了库（`VideoPlayerController
///   .resumePositionMs`）再与实时位置相比，规则看不到，由行为测试守住；
/// - 真要拿目标本身的数（`SeekTracker` 实现上面那几个出口、有声书协调器报
///   `effectivePosition`、测试替身模拟后端落在目标上）只能读 [issuedPosition]。
///   Dart 管不住「谁能调这个 getter」，这是类型表达不了的剩余部分：
///   `fushi_seek_target_unwrap`（fushi_lints）在挂了插件的全部包里逐文件登记每一处
///   读，新增一处就红。
///
/// 只是值类型，与设计系统 / 运行期行为无关。
library;

/// 一次在途 seek 的目标：文件下标（单文件媒体为 0）与文件内毫秒（原始播放轴）。
///
/// 见本库说明：不可与 `int` 混算，取数只经 [issuedPosition]。
final class SeekTargetMs {
  const SeekTargetMs(int positionMs, {int fileIndex = 0})
    : _positionMs = positionMs,
      _fileIndex = fileIndex;

  final int _fileIndex;
  final int _positionMs;

  /// 这次 seek 发往的位置。受控出口：每一处读都登记在
  /// `fushi_seek_target_unwrap` 的账上（见本库说明），拿它和位置比就是猜落地。
  ({int fileIndex, int positionMs}) get issuedPosition =>
      (fileIndex: _fileIndex, positionMs: _positionMs);

  @override
  String toString() => 'SeekTargetMs($_fileIndex:$_positionMs)';
}
