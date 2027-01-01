import 'dart:async';

import 'package:fushi_engine/epub/reading_position_machine.dart';

/// 阅读位置驱动器的宿主：位置机效果里要页面做的那几件事。
///
/// 阅读器页面（`reader_fushi_page.dart` 的 State）用一个适配器实现它；行为测用假宿主
/// 跑同一份 [ReadingPositionDriver]。宿主只做 UI / WebView / DB 那一侧的动作，
/// 「什么时候做」全由位置机与驱动器决定。
abstract interface class ReadingPositionHost {
  /// 页面还挂着（`State.mounted`）。计时器到点时不挂着就什么都不做。
  bool get positionHostActive;

  /// 内容就绪变了（遮罩挂上 / 撤下），页面重建。
  void onContentReadyChanged();

  /// 新一代恢复开始：上一代的等待方放行（false），换新的等待句柄。
  void onRestoreBegan();

  /// 恢复成功落地。
  void onRestoreSucceeded(RestoreSucceeded success);

  /// 恢复失败收尾（六种来由一份处理）。
  void onRestoreFailed(RestoreFailed failure);

  /// 回执不属于当前代，已丢弃（只记日志）。
  void onStaleRestoreReceipt();

  /// settle 窗内的滚动回传被丢掉：窗关之后补采一次。
  void onSampleDeferredPastSettle();

  /// 滚动采样节流尾沿到点（页面据此喂阅读计时）。驱动器随后发 [ScrollThrottleElapsed]。
  void onScrollThrottleElapsed();

  /// 位置机判「现在采」：采一次视口，做完发 [ScrollSampleFinished]。
  void sampleViewportNow();

  /// 这一刻允许写 `reader_positions`（临时浏览跳转整页不落盘、书行缺 uid 不写）。
  bool get acceptsPositionWrites;

  /// 把 [anchor] 写进 `reader_positions`（以及落库后的附带动作）。驱动器保证：只在
  /// [acceptsPositionWrites] 为真时调用，调用前已把 [PersistIssued] 告诉位置机。
  Future<void> writePosition(ReadingAnchor anchor);
}

/// 阅读器页面与 [ReadingPositionMachine] 之间的唯一接线：发事件、按顺序执行位置机
/// 返回的效果（架构重构 G1）。
///
/// 位置机是纯 reducer，不读时钟、不起计时器、不做 IO；这里是它的效果执行器，持有
/// 位置机的三只计时器——恢复看门狗（[WatchdogArmed]）、滚动采样节流尾沿
/// （[ScrollSampleThrottled]）、落库防抖（[PersistScheduled]）——计时器只负责叫醒，
/// 截止时刻与判据都在位置机里。其余效果交给 [ReadingPositionHost]。
///
/// 以前这段执行逻辑写在页面的 `_dispatchPosition` 里，行为测只能另写一份效果执行器
/// 去模拟它；现在页面与行为测跑的是同一份（`fushi/test/reader/reading_position_driver_test.dart`、
/// `reading_position_view_modes_test.dart`）。
final class ReadingPositionDriver {
  ReadingPositionDriver(
    this._host, {
    DateTime Function()? clock,
    this.persistDebounce = const Duration(milliseconds: 500),
  }) : _clock = clock ?? DateTime.now;

  final ReadingPositionHost _host;
  final DateTime Function() _clock;

  /// 落库防抖：同一时刻只留最后一次 [PersistScheduled]。
  final Duration persistDebounce;

  final ReadingPositionMachine _machine = ReadingPositionMachine();

  Timer? _watchdog;
  Timer? _scrollThrottle;
  Timer? _persistTimer;

  /// 位置机当前状态（不可变快照）。
  ReadingPositionState get state => _machine.state;

  /// 宿主还挂着（见 [ReadingPositionHost.positionHostActive]）。
  bool get hostActive => _host.positionHostActive;

  /// 发一个事件，按顺序执行它返回的效果，再把效果交回调用方（调用方据此决定后续，
  /// 例如样本被拒就不做账本 / UI）。
  List<ReadingPositionEffect> dispatch(ReadingPositionEvent event) {
    final List<ReadingPositionEffect> effects = _machine.dispatch(event);
    for (final ReadingPositionEffect effect in effects) {
      switch (effect) {
        case ContentReadyChanged():
          _host.onContentReadyChanged();
        case RestoreBegan():
          _host.onRestoreBegan();
        case WatchdogArmed(:final DateTime deadline):
          _armWatchdog(deadline);
        case WatchdogDisarmed():
          _watchdog?.cancel();
          _watchdog = null;
        case RestoreSucceeded():
          _host.onRestoreSucceeded(effect);
        case RestoreFailed():
          _host.onRestoreFailed(effect);
        case RestoreReceiptIgnored():
          _host.onStaleRestoreReceipt();
        case PersistScheduled(:final ReadingAnchor anchor):
          _schedulePersist(anchor);
        case ScrollSampleDeferredPastSettle():
          // BUG-2227：窗内丢掉的可能不只是瞬态归零，也可能是用户紧接着的真实滚动 /
          // 翻页落点。窗关后补采一次，让落点页及时成为账本当前单元。
          _host.onSampleDeferredPastSettle();
        case ScrollSampleThrottled(:final DateTime at):
          _armScrollThrottle(at);
        case ScrollThrottleCancelled():
          _scrollThrottle?.cancel();
          _scrollThrottle = null;
        case ScrollSampleNow():
          _host.sampleViewportNow();
        case ViewportSampleAccepted():
        case ViewportSampleRejected():
        case ScrollIgnored():
        case ScrollSampleCoalesced():
          break;
      }
    }
    return effects;
  }

  /// 看门狗计时器：按位置机给的**绝对**截止时刻起（抖动重复武装时截止时刻不外推），
  /// 到点只是叫醒位置机——恢复已经落定 / 被新一代顶掉（截止时刻已后移）时它什么都
  /// 不做。
  void _armWatchdog(DateTime deadline) {
    _watchdog?.cancel();
    _watchdog = Timer(_until(deadline), () {
      _watchdog = null;
      if (!_host.positionHostActive) return;
      dispatch(RestoreWatchdogExpired(now: _clock()));
    });
  }

  /// 滚动采样节流尾沿：位置机给出补采时刻，到点交回位置机（保证停住后的最终位置
  /// 一定被采到）。
  void _armScrollThrottle(DateTime at) {
    _scrollThrottle?.cancel();
    _scrollThrottle = Timer(_until(at), () {
      _scrollThrottle = null;
      if (!_host.positionHostActive) return;
      _host.onScrollThrottleElapsed();
      dispatch(ScrollThrottleElapsed(now: _clock()));
    });
  }

  Duration _until(DateTime at) {
    final Duration wait = at.difference(_clock());
    return wait.isNegative ? Duration.zero : wait;
  }

  void _schedulePersist(ReadingAnchor anchor) {
    _persistTimer?.cancel();
    _persistTimer = Timer(persistDebounce, () {
      _persistTimer = null;
      unawaited(_write(anchor));
    });
  }

  /// 丢掉还没到点的防抖落库（临时浏览结束、页面销毁时）。
  void cancelPendingPersist() {
    _persistTimer?.cancel();
    _persistTimer = null;
  }

  /// 退出 / 切后台 / 引擎丢失前的 flush：丢掉防抖，把位置机给的可信位置
  /// （[ReadingPositionState.flushAnchor]）直接落库。没有可信位置（从没打开成）不写。
  Future<void> flush() async {
    cancelPendingPersist();
    final ReadingAnchor? anchor = state.flushAnchor;
    if (anchor == null) return;
    await _write(anchor);
  }

  /// 落库的唯一出口：防抖到点与 flush 都走这里。先告诉位置机（落库去重的判据「上次
  /// 落库值」只在位置机里），再交宿主写库。
  Future<void> _write(ReadingAnchor anchor) async {
    if (!_host.acceptsPositionWrites) return;
    dispatch(PersistIssued(anchor: anchor));
    await _host.writePosition(anchor);
  }

  /// 页面销毁：停掉全部计时器。之后 [flush] 仍可用（页面在 dispose 末尾才交出最后一次位置写）。
  void dispose() {
    _watchdog?.cancel();
    _watchdog = null;
    _scrollThrottle?.cancel();
    _scrollThrottle = null;
    cancelPendingPersist();
  }
}
