import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:fushi_audio/fushi_audio.dart';

import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/stats/study_cover_tracker.dart';
import 'package:fushi/src/stats/study_diag_log.dart';

/// 阅读时钟「此刻可跑」的统一判据（BUG-2209 / BUG-2208 / BUG-2558）。
///
/// 三个正交旗：用户点状态行计时器手动暂停（[manualPause]）、app 切后台 / 桌面失焦
/// （[lifecycleStopped]）、阅读器面板 / 弹层 / 全页路由压在正文上（[modalDepth] > 0，
/// 对齐 Hoshi Android 的 `modalPaused`）。任一为真都不算在读。阅读器里所有 start /
/// stop 决策只经这一个判据——旧实现只看手动暂停旗，后台听书跟随每次翻章 / 进度刷新
/// 都把已被生命周期停掉的时钟重新起表。
///
/// BUG-2558：[audiobookPlaying]（有声书**此刻真在出声**）是唯一能豁免生命周期停表
/// 的输入。切后台 / 锁屏 / 桌面 Alt+Tab 之后音频经媒体中心继续播，用户就是在听书
/// 学习，这段时间必须照常计时；一旦媒体中心按下暂停 / 播完 / 会话结束，
/// [audiobookPlaying] 立刻回到 false，判据随之停表。BUG-2209 防的「后台挂起 / 熄屏 /
/// 睡眠的墙钟被一次性计入」依然成立——**没在播就不计**，豁免要的是正在出声这条具体
/// 证据，不是「后台」这个状态本身。
///
/// 后台分支**不看 [modalDepth]**：[modalDepth] 的语义是「用户在操作压住正文的面板，
/// 不是在读」，而屏幕已经关掉 / 窗口已经切走时面板一样不可见，这条语义不成立；从有声
/// 书面板点下播放再锁屏是最常见的听书路径，看 [modalDepth] 会把它整段吞掉。前台仍按
/// BUG-2208 原样停表（面板开着听书 = 在调面板）。[manualPause] 任何时候都一票否决。
bool studyClockMayRun({
  required bool manualPause,
  required bool lifecycleStopped,
  required int modalDepth,
  required bool audiobookPlaying,
}) {
  if (manualPause) return false;
  if (lifecycleStopped) return audiobookPlaying;
  return modalDepth == 0;
}

/// 小说阅读器的阅读计时子域（G6 从阅读器 State 拆出）：本页**唯一**的阅读时钟
/// （v92：时长 / 字数同一段同一 uid）、开始方式门、三枚停表旗与「被路由盖住」观察
/// 的唯一持有者。页面只做装配：把生命周期、面板、有声书播放态这些事件喂进来，读
/// [sessionTotals] / [manualPause] 画界面。
///
/// 所有 start / stop 决策只经 [studyClockMayRun] 一个判据（[sync]），任何入口都不
/// 直接 `start()` / `stop()` 时钟。
final class ReaderStudyClockController {
  ReaderStudyClockController({
    required StudyClock Function() createClock,
    required ReaderStudyClockStartMode startMode,
    required Duration? Function() idleTimeout,
    required bool Function() sourceReviewActive,
    required bool Function() audiobookPlaying,
    required bool Function() isMounted,
    required VoidCallback onPauseStateChanged,
    required Future<void> Function() beforeCover,
    StudyCoverTracker? coverTracker,
  }) : _createClock = createClock,
       _idleTimeout = idleTimeout,
       _sourceReviewActive = sourceReviewActive,
       _audiobookPlaying = audiobookPlaying,
       _isMounted = isMounted,
       _onPauseStateChanged = onPauseStateChanged,
       _beforeCover = beforeCover,
       startGate = ReaderStudyClockStartGate(startMode) {
    _coverWatch = StudyCoverWatch(
      tracker: coverTracker,
      onChanged: () {
        if (_isMounted()) sync();
      },
    );
  }

  final StudyClock Function() _createClock;
  final Duration? Function() _idleTimeout;
  final bool Function() _sourceReviewActive;
  final bool Function() _audiobookPlaying;
  final bool Function() _isMounted;
  final VoidCallback _onPauseStateChanged;
  final Future<void> Function() _beforeCover;

  /// 阅读计时开始方式（手动 / 打开即开始 / 翻页后开始）与手动暂停旗的唯一持有者。
  /// 打开书那一刻按设置定初值（构造时），会话内改设置不影响已打开的书。
  final ReaderStudyClockStartGate startGate;

  StudyClock? _clock;

  /// app 切后台 / 桌面失焦期间为 true。BUG-2209：后台听书跟随会经 [ensure] 反复
  /// 到达，必须有一枚生命周期旗让它知道「现在不许起表」，而不是只看手动暂停旗。
  bool _lifecycleStopped = false;

  /// 压在正文上的面板 / 弹层 / 全页路由计数（BUG-2208）。> 0 时时钟停表：调半小时
  /// 外观参数、翻目录、搜书、看插图都不是阅读。经 [whilePaused] / [holdModal] 增减。
  int _modalDepth = 0;

  /// 根导航上有没有路由压住阅读器（[studyCoverTracker] 的统一判据）。与
  /// [_modalDepth] 一起进判据：整页路由、对话框、侧板、菜单——不管是阅读器自己弹的、
  /// 悬浮球 / 通知 / 全局快捷键从页面外推上来的，还是以后新加的入口——都默认停表；
  /// 只有路由构造时带了 [StudyClockTransparentSettings] 的弹层（统计侧板、制卡操作单
  /// / 高级制卡）不停（BUG-3994）。
  late final StudyCoverWatch _coverWatch;

  /// 上一次喂给 [noteAudiobookPlaying] 的有声书播放态镜像（BUG-2558）。
  ///
  /// **只用于边沿检测**（播放态翻转时才 sync 时钟运行态）；[mayRun] 判定时现读
  /// 控制器，不读这里——镜像滞后一帧无所谓，判据滞后就会多计。
  bool _audiobookPlayingMirror = false;

  /// 会话计时被手动暂停（用户点状态行计时器 / 统计侧栏 / 快捷键 P，或开始方式为
  /// 「手动」/「翻页后开始」而尚未开始）。为 true 时 [ensure] / 生命周期 resumed
  /// 都不再 `start()`，直到用户点继续或（翻页后开始）首次向前翻页。
  bool get manualPause => startGate.manualPause;

  /// 阅读页是否要常驻「统计已暂停」提示（[ReaderStudyClockStartGate.needsManualResume]）。
  bool get needsManualResume => startGate.needsManualResume;

  /// 有面板 / 弹层持有停表（[whilePaused] / [holdModal]）。选区菜单、手柄查词这些
  /// 「延迟到达的正文消息」用它判断正文此刻是否被压住。
  bool get modalHeld => _modalDepth > 0;

  /// 时钟此刻可跑（[studyClockMayRun]）。
  ///
  /// BUG-2558：`audiobookPlaying` 直接读控制器的**当前**播放态，不用任何镜像字段——
  /// 判据要的是「此刻真在出声」，缓存一份就会在媒体中心暂停后多计到下一次事件。
  bool get mayRun =>
      !_sourceReviewActive() &&
      studyClockMayRun(
        manualPause: manualPause,
        lifecycleStopped: _lifecycleStopped,
        modalDepth: _modalDepth + (_coverWatch.covered ? 1 : 0),
        audiobookPlaying: _audiobookPlaying(),
      );

  /// 状态行 / 统计侧栏的会话累计读口：账只在 [StudyClock] 一本（v92 纪律），时钟
  /// 未建（首屏未就绪）时给零值 + 未计时。
  StudySessionTotals sessionTotals() =>
      _clock?.sessionTotals() ?? (durationMs: 0, chars: 0, active: false);

  /// 建好并按判据启动本页唯一的阅读时钟（幂等；对已在跑的时钟 start() 是 no-op，
  /// 重排版 / 重恢复不打断计时、不重锚任何账）。
  ///
  /// 时长与字数记到**同一段**（`study_segments` 同 uid 一行）：不存在第二本账可被
  /// 重锚吃掉（BUG-1052），也不存在「有时长没字数被拒写」的口径分叉（BUG-1107）。
  StudyClock ensure() {
    final StudyClock clock = _clock ??= _createClock();
    // BUG-2213：空闲门分钟数每次都从设置刷（字段本就可变）——旧实现只在建时钟时
    // 快照一次，阅读中改设置要退出重开书才生效。
    clock.idleTimeout = _idleTimeout();
    // 手动暂停 / 切后台 / 面板打开时不自动起表（章导航 / 进度刷新都会经这里）：
    // 统一判据，见 [studyClockMayRun]。
    if (mayRun) clock.start();
    return clock;
  }

  /// 把时钟运行态对齐到判据：可跑 → `start()`（对已在跑的是 no-op），不可跑 →
  /// `stop()`（结算部分窗口 + 封段落库；对已停的是 no-op）。任一输入翻转后调用。
  void sync() {
    final StudyClock? clock = _clock;
    if (clock == null) return;
    if (mayRun) {
      clock.start();
    } else {
      unawaited(clock.stop());
    }
  }

  /// 阅读位置有动静（滚动 / 翻页 / 有声书换句）：喂空闲门。
  void touch() => _clock?.touch();

  /// 设置面板里可能改了空闲门分钟数，关掉即生效（BUG-2213）。
  void refreshIdleTimeout() => _clock?.idleTimeout = _idleTimeout();

  /// 生命周期：切后台 / 失焦置旗、回前台清旗，再经判据对齐（BUG-892 / BUG-2209）。
  /// 有声书在播时判据豁免生命周期旗（BUG-2558），所以这里只管置旗。
  void setLifecycleStopped(bool stopped) {
    _lifecycleStopped = stopped;
    sync();
  }

  /// 在 `didChangeDependencies` 里喂本页路由，供「被盖住」判据（BUG-3994）。
  void attachRoute(Route<dynamic>? route) => _coverWatch.attach(route);

  /// 面板会话持有 / 释放一层停表（统计侧板不停表，由调用方判）。
  void holdModal(bool hold) {
    _modalDepth += hold ? 1 : -1;
    if (_isMounted()) sync();
  }

  /// 在面板 / 弹层 / 全页路由压住正文期间停表（BUG-2208，对齐 Hoshi Android 的
  /// `modalPaused`）：进入时 `stop()` 结算到此刻并封段落库，退出后按判据续表
  /// （手动暂停 / 后台仍不续）。查词浮窗与 Anki 制卡对话框**不**经这里——那是阅读的
  /// 一部分。计数而非 bool：面板里再开对话框（有声书面板 → 导入）嵌套时不会提前续表。
  Future<T?> whilePaused<T>(Future<T?> Function() body) async {
    _modalDepth++;
    sync();
    try {
      // Every reader-covering modal (including unbound audio import) shares
      // the same selection boundary. Set depth before awaiting WebView cleanup.
      await _beforeCover();
      if (!_isMounted()) return null;
      return await body();
    } finally {
      _modalDepth--;
      if (_isMounted()) sync();
    }
  }

  /// 手动计时开关：暂停 → `stop()` 结算并封段；继续 → `start()` 重锚 tick 起点开
  /// 新段。旗标同时门住 [ensure] 与生命周期 resumed 的自动起表。开始方式门持有暂停
  /// 旗：手动停 / 续同时结束「翻页后开始」的等待（用户已亲手决定）。
  void toggleManualPause() {
    ensure();
    startGate.toggleManualPause();
    _onPauseStateChanged();
    // 统一判据（BUG-2209）：切后台期间点「继续」只是清旗、回前台再起表。
    sync();
  }

  /// 阅读计时开始方式「翻页后开始」：门刚判出首次向前翻页，按统一判据起表。由
  /// `arriveReadUnitThroughStartGate` 在账本 arrive **之前**调用（BUG-3100）。
  void autoStartOnTurn() {
    studyDiag('clock', 'auto-start on first page turn');
    _startFromGate();
  }

  /// 有声书播放态翻转时把时钟运行态对齐回判据（BUG-2558）。
  ///
  /// 后台 / 失焦期间「有声书在播」是唯一能豁免生命周期停表的输入，而**暂停之后不会
  /// 再有 cue 推进**——媒体中心按下暂停 / 播完 / 耳机拔出那一刻若不立刻 sync，时钟会
  /// 一直空转到下一次前台事件。只在翻转时 sync；镜像字段只做边沿检测，判据本身仍现读。
  void noteAudiobookPlaying(bool playing) {
    if (playing == _audiobookPlayingMirror) return;
    _audiobookPlayingMirror = playing;
    // 阅读计时开始方式「翻页后开始」：按下有声书播放同样算开始阅读（「手动」不受
    // 影响——手动暂停旗照旧一票否决，听书也要用户自己点继续）。
    if (startGate.noteAudiobookPlaying(playing)) {
      studyDiag('clock', 'auto-start on audiobook play');
      _startFromGate();
      return;
    }
    sync();
  }

  /// 把「上一次 tick 到现在」的部分窗口结算并落库（不停表）。章导航 / 退出 /
  /// 生命周期节点调用，让最后一段不因随后的 dispose 而丢。
  Future<void> flush() async {
    await _clock?.flushNow();
  }

  /// 关书：摘掉路由观察，时钟走零 IO 的 `detach`——dispose 是同步的，在这里发起的
  /// 事务没有任何人持有它的 future，会与随后的 `db.close()` 互等；停表攒下的写交给
  /// 退出汇合点统一 await。时钟为空 = 本页从没开始计时，整段跳过。
  void dispose() {
    _coverWatch.dispose();
    _clock?.detach();
  }

  /// 开始方式门刚清掉暂停旗：刷新计时键的暂停态图标、建表并按判据起表。面板压正文
  /// / 切后台时判据仍不放行，与手动「继续」同律。
  void _startFromGate() {
    if (!_isMounted()) return;
    _onPauseStateChanged();
    ensure();
    sync();
  }
}
