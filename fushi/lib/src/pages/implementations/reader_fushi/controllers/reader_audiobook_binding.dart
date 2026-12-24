import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_audio/fushi_audio.dart';

import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/lookup_resume_hold.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 小说阅读器「本页与有声书会话控制器的绑定」子域（G6 从阅读器 State 拆出）。
///
/// 控制器是会话对象（[AudiobookSession] 持有，开着后台播放时比本页活得久）：本页只
/// 绑定 / 解绑，不 dispose。这里持有绑定期间的全部页面侧状态：
///
/// - **当前控制器**（[controller]）：[bind] / [unbind] 是唯一写点，换绑时同步挂 / 摘
///   「播放态 → chrome 重建」监听——播放 / 暂停、跟随两颗键的图标取自控制器运行态，
///   顶栏 / 悬浮球拿到的是构建时算好的动作；控制器只 notify 自己的监听者，页面不重建
///   图标就会撒谎。监听只在「播放态 / 跟随态翻转」时回调 [onChromePlaybackChanged]
///   （位置 tick 不触发）。
/// - **查词暂停**：页内弹窗与副屏查词页各是一个持有者（[PlaybackHoldSet]）；最后一个
///   持有者放手时续播，可「从句首重播」（[lookupRestartCue]）；续播在途期间仍算按住
///   （[playbackHeldForLookup]）。查词锚点句 [lookupCue] 由选区解析写入。
/// - **cue 推进的会话标记**：句内翻页观察代际（[nextCueEdgeGen]）、音频跨章到达章
///   （[markChapterArrival]）、纯图片章停留序列在途（[imageChapterPauseInFlight]）、
///   片段导出在途（[clipExporting]）。
final class ReaderAudiobookBinding {
  ReaderAudiobookBinding({
    required VoidCallback onChromePlaybackChanged,
    required void Function(AudiobookPlayerController controller)
    onChromeAttached,
    required void Function(AudiobookPlayerController controller)
    onChromeDetached,
    required bool Function() restartSentenceAfterLookup,
    required VoidCallback onLookupHoldChanged,
  }) : _onChromePlaybackChanged = onChromePlaybackChanged,
       _onChromeAttached = onChromeAttached,
       _onChromeDetached = onChromeDetached,
       _restartSentenceAfterLookup = restartSentenceAfterLookup,
       _onLookupHoldChanged = onLookupHoldChanged;

  final VoidCallback _onChromePlaybackChanged;
  final void Function(AudiobookPlayerController) _onChromeAttached;
  final void Function(AudiobookPlayerController) _onChromeDetached;
  final bool Function() _restartSentenceAfterLookup;
  final VoidCallback _onLookupHoldChanged;

  AudiobookPlayerController? _controller;
  AudiobookPlayerController? _chromeListened;
  bool _chromeLastPlaying = false;
  bool _chromeLastFollow = false;
  bool _disposed = false;

  /// 本页当前绑定的会话控制器（没挂有声书时为 null）。
  AudiobookPlayerController? get controller => _controller;

  /// 绑定 [controller]，并把 chrome 监听换到它上面。
  void bind(AudiobookPlayerController controller) {
    _controller = controller;
    _syncChromeListener();
  }

  /// 解绑当前控制器（不 dispose），摘掉 chrome 监听。
  void unbind() {
    _controller = null;
    _syncChromeListener();
  }

  void _syncChromeListener() {
    final AudiobookPlayerController? ctrl = _controller;
    if (identical(ctrl, _chromeListened)) return;
    final AudiobookPlayerController? old = _chromeListened;
    if (old != null) {
      old.removeListener(_onPlaybackNotified);
      old.followAudio.removeListener(_onPlaybackNotified);
      _onChromeDetached(old);
    }
    _chromeListened = ctrl;
    if (ctrl != null) {
      ctrl.addListener(_onPlaybackNotified);
      ctrl.followAudio.addListener(_onPlaybackNotified);
      _chromeLastPlaying = ctrl.isPlaying;
      _chromeLastFollow = ctrl.followAudio.value;
      _onChromeAttached(ctrl);
    }
  }

  void _onPlaybackNotified() {
    final AudiobookPlayerController? ctrl = _chromeListened;
    if (ctrl == null || _disposed) return;
    final bool playing = ctrl.isPlaying;
    final bool follow = ctrl.followAudio.value;
    if (playing == _chromeLastPlaying && follow == _chromeLastFollow) return;
    _chromeLastPlaying = playing;
    _chromeLastFollow = follow;
    _onChromePlaybackChanged();
  }

  // ── 查词暂停 ───────────────────────────────────────────────────────────

  late final PlaybackHoldSet _lookupHolds = PlaybackHoldSet(
    CallbackPlaybackHoldTarget(
      isPlaying: () => _controller?.isPlaying ?? false,
      pause: () => _controller?.pause(),
      resume: _resumeAudiobookAfterLookup,
    ),
  );

  bool _lookupResumeInFlight = false;

  /// 查词锚点句：选区解析出的有声书句子（弹窗收尾 [clearDictionaryResult] 清掉）。
  AudioCue? lookupCue;

  /// 查词暂停期间最近一次在正文 / 歌词里点中的句，关弹窗「从句首重播」用。与
  /// [lookupCue] 分开存：弹窗收尾会先清掉 [lookupCue]。
  AudioCue? _lookupRestartCue;

  /// 查词欠着一次续播（有持有者暂停过正在播的有声书，且用户期间没有接管）。
  bool get lookupResumeOwed => _lookupHolds.resumeOwed;

  /// 有声书被查词按住：欠着续播，或关弹窗后的续播还在途、播放器尚未起播。歌词覆盖层
  /// 据此不把「已不按住、还没在播」的间隙当成用户暂停（awLXfD49Ep）。
  bool get playbackHeldForLookup =>
      _lookupHolds.resumeOwed || _lookupResumeInFlight;

  /// 查词欠着续播时把当前 [lookupCue] 记成关弹窗后「从句首重播」的句。
  void rememberLookupRestartCue() {
    if (_lookupHolds.resumeOwed) _lookupRestartCue = lookupCue;
  }

  /// 「查词时暂停」：[reason] 开始按住。[pause] 为 false（设置关着）只登记持有、不碰
  /// 播放。幂等：已暂停的有声书不动。
  void pauseForLookup(PlaybackHoldReason reason, {required bool pause}) {
    _lookupHolds.acquire(reason, pause: pause);
  }

  /// [reason] 放手。最后一个持有者放手时 [resume] 为 true 就续播（见
  /// [_resumeAudiobookAfterLookup]）；否则只销掉欠的续播、保持暂停。
  void releaseLookupPause(PlaybackHoldReason reason, {required bool resume}) {
    final bool owed = _lookupHolds.resumeOwed;
    final bool resumed = _lookupHolds.release(reason, resume: resume);
    if (owed && !resumed && !_lookupHolds.resumeOwed) _lookupDebtDropped();
  }

  /// 制卡后「关闭弹窗、不续播」：销掉欠的续播；持有者照旧按着，关闭时不再续播。
  void dropLookupPauseDebt() {
    if (!_lookupHolds.resumeOwed) return;
    _lookupHolds.surrender();
    _lookupDebtDropped();
  }

  void _lookupDebtDropped() {
    _lookupRestartCue = null;
    // 歌词覆盖层读 playbackHeldForLookup：要重建。
    _onLookupHoldChanged();
  }

  /// [PlaybackHoldTarget.resume]：查词持有者全部放手，且暂停是它们造成的。
  void _resumeAudiobookAfterLookup() {
    final AudiobookPlayerController? ctrl = _controller;
    if (ctrl == null) return;
    // 恢复是异步的（激活链 + 等播放器真正起播）：在途期间仍算查词「按住」，否则歌词
    // 覆盖层会在「已不按住、还没在播」的间隙里把它当成用户暂停、复位底栏并重排
    // （awLXfD49Ep）。播放器真的起播、或这次激活不会起播（被拒 / 已请求停止）时撤掉——
    // 不能等 `play()` 的 Future：原生后端上它挂到下一次暂停才完成，会把恢复后的整段
    // 播放都记成「按住」（见 lookupResumeHoldReleased）。
    _lookupResumeInFlight = true;
    // 查词后从句首重播：页内弹窗查词记下了 [_lookupRestartCue]；副屏伴侣查词不走
    // 选区解析，没有它，退到暂停时正在播的句子（lookupRestartCue 的 currentCue）。
    final AudioCue? restartCue = lookupRestartCue(
      restartEnabled: _restartSentenceAfterLookup(),
      alreadyPlaying: ctrl.isPlaying,
      lookupCue: _lookupRestartCue,
      currentCue: ctrl.currentCue,
    );
    _lookupRestartCue = null;
    final Future<void> resumed = restartCue == null
        ? ctrl.play()
        : _resumeFromSentence(ctrl, restartCue);
    unawaited(
      resumed.catchError((Object e, StackTrace stack) {
        ErrorLogService.instance.log('ReaderFushi.lookupResume', e, stack);
      }),
    );
    unawaited(
      lookupResumeHoldReleased(
        playback: ctrl,
        isPlaying: () => ctrl.isPlaying,
        resume: resumed,
      ).then((_) {
        if (_disposed || !_lookupResumeInFlight) return;
        _lookupResumeInFlight = false;
        // 覆盖层读 playbackHeldForLookup：撤掉按住要重建，不靠控制器之后碰巧 notify。
        _onLookupHoldChanged();
      }),
    );
  }

  /// 查词后「从句首重播」：先跳到 [cue] 句首，再走与原地续播同一个 `play()`。
  /// 不用 `playCueAndContinue`：它的 Future 在起播之前就完成，查词按住
  /// （[lookupResumeHoldReleased]）会提前撤掉；这里返回的仍是 `play()` 的 Future。
  /// 跳句定位失败（对齐数据无效）时 `skipToCue` 原地不动，照常原地续播。
  Future<void> _resumeFromSentence(
    AudiobookPlayerController ctrl,
    AudioCue cue,
  ) async {
    await ctrl.skipToCue(cue, automatic: true);
    // await 期间用户可能退出有声书（控制器被换掉 / dispose）。
    if (_disposed || !identical(_controller, ctrl)) return;
    await ctrl.play();
  }

  // ── cue 推进的会话标记 ─────────────────────────────────────────────────

  int _cueEdgeGen = 0;
  int _chapterArrivalSection = -1;
  bool _imageChapterPauseInFlight = false;
  bool _clipExporting = false;

  /// 句内翻页观察换代：每次 cue 通知 / 每次到点翻页 +1，返回新代际。迟到的异步分界
  /// 结果代际不符（[isCueEdgeGen] 为假）就丢掉，不覆盖更新的观察。
  int nextCueEdgeGen() => ++_cueEdgeGen;

  /// [gen] 仍是最新的句内翻页观察代际。
  bool isCueEdgeGen(int gen) => gen == _cueEdgeGen;

  /// 记下「本次到达第 [section] 章由音频跨章驱动」（-1 = 不记）：落地后第一次真实
  /// cue 高亮把文档开头当作上一句锚点，让章首插图也走图片等待 + 揭遮罩。
  void markChapterArrival(int section) => _chapterArrivalSection = section;

  /// 消费到达标记：标记的章就是 [currentChapter]、不在恢复中（[restoreInFlight] 假）、
  /// 且本次高亮是一条真实 cue 时返回 true 并清掉标记；其余情况原样保留（载入期的瞬态
  /// notify、未匹配 cue 的清高亮都不消费，等第一条匹配 cue 落地）。
  bool consumeChapterArrival({
    required AudioCue? cue,
    required int currentChapter,
    required bool restoreInFlight,
  }) {
    final int section = _chapterArrivalSection;
    if (section < 0) return false;
    if (cue == null || cue.textFragmentId.isEmpty) return false;
    if (restoreInFlight || currentChapter != section) return false;
    _chapterArrivalSection = -1;
    return true;
  }

  /// 纯图片章逐个停留的序列在途（防重入跨章导航）。
  bool get imageChapterPauseInFlight => _imageChapterPauseInFlight;

  /// 纯图片章停留序列开始。
  void beginImageChapterPause() => _imageChapterPauseInFlight = true;

  /// 纯图片章停留序列收尾。
  void endImageChapterPause() => _imageChapterPauseInFlight = false;

  /// 有声书片段导出进行中（防重入）。
  bool get clipExporting => _clipExporting;

  /// 片段导出开始。
  void beginClipExport() => _clipExporting = true;

  /// 片段导出收尾（成功 / 失败都走 finally）。
  void endClipExport() => _clipExporting = false;

  /// 页面销毁：迟到的续播收尾不再回调页面。控制器解绑由页面在此之前 [unbind]。
  void dispose() => _disposed = true;
}
