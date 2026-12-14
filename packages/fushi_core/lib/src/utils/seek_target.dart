/// seek 期间的三种位置，各是一个类型（架构重构 H4，拍板台 review-pr4733-bestknown (a)）。
///
/// seek 落没落地只听播放后端的回报（`SeekTracker`）。不能拿位置做算术 / 比较去猜
/// 「到没到」（「位置 >= 目标 − 容差」「|位置 − 目标| < k」「位置 == 目标」）。这条
/// 边界写在类型里，三种位置互相之间、和 `int` 之间都没有算术、没有比较、不实现
/// `Comparable`、没有隐式取值：
///
/// - [SeekTargetMs]：在途 seek 的目标。只用来**发出 seek** 与**在途期间对外报位置**；
/// - [LivePositionMs]：播放器此刻报的位置（落地前是跳转前的旧值）。在**播放器适配
///   边界**（`SeekTracker` 绑定的实时来源、喂给 `reconcile` 的位置流、有声书协调器读
///   播放器事实处）由播放器的 `int` 读出，之后不再变回 `int`；
/// - [BestKnownPositionMs]：最佳已知位置——有 seek 在途时是目标，否则是实时位置（或
///   后端刚报的落点）。全应用的播放位置（字幕时钟、播放条、A-B 端点、相对 seek 的
///   基准、落库）都是它。
///
/// 「这次 seek 落地了没有」只由 `SeekTracker` 的类型化 API 给出（`inFlight` /
/// `isInFlight` / `settled`），调用方拿不到可以互比的「实时位置」与「最佳已知位置」
/// 两个 `int`：`live >= best - 300`、`(best - live).abs()`、`best.compareTo(live)`、
/// `Duration(milliseconds: best)` 在编译期就写不出来（`seek_target_type_test.dart`
/// 用真实的本文件与 `seek_tracker.dart` 断言它们编不过）。
///
/// 取裸 `int` 只有一个出口 [BestKnownPositionMs.sinkMs]：最佳已知位置交给**汇点**——
/// 显示（播放条、HUD、时码文本）、持久化（进度、A-B 端点、跳转历史）、wire / 播放器
/// 命令（相对 seek 的目标、按位置重开流、互联上报）、字幕 / 句子按位置取句。每一处读
/// 由 `fushi_seek_target_unwrap` 按解析出的 getter 元素**纯语法计数**、按文件登记
/// （`bestKnownSink`，只减不增）。目标本身没有单独的取数口：要它的数就是要在途时的
/// 最佳已知位置（[BestKnownPositionMs.target]），走同一个出口、同一本账。
///
/// 相等：[LivePositionMs] 是值相等（同一来源的两次读可比，`SeekTracker` 判「位置流还没
/// 跟上落点」）；[SeekTargetMs] 与 [BestKnownPositionMs] 是对象身份——与任何别的值都不
/// 相等，拿它们比相等没有意义（`fushi_seek_landing_guess` 的
/// `trackerTargetArithmetic` 报）。
///
/// 只是值类型，与设计系统 / 运行期行为无关。
library;

/// 一次在途 seek 的目标：文件下标（单文件媒体为 0）与文件内毫秒（原始播放轴）。
///
/// 见本库说明：不可与 `int` / 别的位置混算，没有取数口（经
/// [BestKnownPositionMs.target] 报成最佳已知位置）。
final class SeekTargetMs {
  const SeekTargetMs(int positionMs, {int fileIndex = 0})
    : _positionMs = positionMs,
      _fileIndex = fileIndex;

  final int _fileIndex;
  final int _positionMs;

  @override
  String toString() => 'SeekTargetMs($_fileIndex:$_positionMs)';
}

/// 播放器此刻报的位置：文件下标（单文件媒体为 0）与文件内毫秒（原始播放轴）。
///
/// 在播放器适配边界由播放器的 `int` 读出，交给 `SeekTracker`（绑定的实时来源、
/// `reconcile` 的位置流）或有声书协调器；没有取回 `int` 的出口——要用位置，用调和出的
/// [BestKnownPositionMs]。
final class LivePositionMs {
  const LivePositionMs(int positionMs, {int fileIndex = 0})
    : _positionMs = positionMs,
      _fileIndex = fileIndex;

  final int _fileIndex;
  final int _positionMs;

  /// 值相等：同一播放器的两次读可以比（`SeekTracker` 判位置流是否仍是落地那一刻的
  /// 旧值）。与 [BestKnownPositionMs] / [SeekTargetMs] / `int` 永不相等。
  @override
  bool operator ==(Object other) =>
      other is LivePositionMs &&
      other._fileIndex == _fileIndex &&
      other._positionMs == _positionMs;

  @override
  int get hashCode => Object.hash(_fileIndex, _positionMs);

  @override
  String toString() => 'LivePositionMs($_fileIndex:$_positionMs)';
}

/// 最佳已知位置：有 seek 在途时是它的目标，否则是实时位置或后端刚报的落点。
///
/// 只有 `SeekTracker`（与有声书协调器）按在途记录在三个来源间二选一；调用方拿到的
/// 这个值不知道（也不该知道）它此刻是哪一个。取 `int` 只经 [sinkMs]（汇点，按文件
/// 登记）；文件下标 [fileIndex] 不是位置，随意读。
final class BestKnownPositionMs {
  /// 后端报的位置（落点、测试替身给出的位置）。
  const BestKnownPositionMs(int positionMs, {int fileIndex = 0})
    : _positionMs = positionMs,
      _fileIndex = fileIndex;

  /// 没有 seek 在途：最佳已知位置就是实时位置。
  BestKnownPositionMs.live(LivePositionMs live)
    : _positionMs = live._positionMs,
      _fileIndex = live._fileIndex;

  /// 有 seek 在途：最佳已知位置就是它的目标。
  BestKnownPositionMs.target(SeekTargetMs target)
    : _positionMs = target._positionMs,
      _fileIndex = target._fileIndex;

  /// 后端报 [target] 那次 seek 落在 [positionMs]（同一个文件里）。
  BestKnownPositionMs.landed(SeekTargetMs target, {required int positionMs})
    : _positionMs = positionMs,
      _fileIndex = target._fileIndex;

  final int _fileIndex;
  final int _positionMs;

  /// 文件下标（单文件媒体为 0）。不是位置：读它不登记。
  int get fileIndex => _fileIndex;

  /// 交给汇点的毫秒数（显示 / 持久化 / wire / 按位置取句）。受控出口：每一处读都登记
  /// 在 `fushi_seek_target_unwrap` 的账上（`bestKnownSink`）。拿它和实时位置比就是在
  /// 猜落地——在途时它就是目标。
  int get sinkMs => _positionMs;

  @override
  String toString() => 'BestKnownPositionMs($_fileIndex:$_positionMs)';
}
