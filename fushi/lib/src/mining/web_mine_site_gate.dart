import 'dart:async';

import 'package:fushi/src/media/video/web_video_bridge.dart';
import 'package:fushi/src/mining/web_mine_queue_run.dart';

/// 一页只有一个逐行重放者。复用 bridge 最新快照，避免导航/切轨指令返回前
/// 已到达的状态丢失。计时器只报告没有回执，绝不作为开录依据。
class WebMineSiteGate {
  WebMineSiteGate({this.timeout = const Duration(seconds: 30)});

  final Duration timeout;
  WebVideoPlaybackState? _state;
  void Function(WebVideoPlaybackState state)? _listen;
  void Function()? _cancel;
  bool Function(WebVideoPlaybackState? state)? _matches;
  bool _invalid = false;

  void publish(WebVideoPlaybackState state) {
    _state = state;
    if (_matches?.call(state) == false) _invalid = true;
    _listen?.call(state);
  }

  void interrupt() => _cancel?.call();

  void surfaceGone() {
    _state = null;
    _invalid = true;
    interrupt();
  }

  Future<WebMineNavigateOutcome> waitForVideo(String videoKey) => _wait(
    (WebVideoPlaybackState state) =>
        state.videoKey == videoKey && state.hasVideo,
  );

  Future<WebMineNavigateOutcome> _wait(
    bool Function(WebVideoPlaybackState) ready, {
    Future<void> Function()? request,
  }) {
    if (_cancel != null) throw StateError('Concurrent replay preparation');
    final Completer<WebMineNavigateOutcome> result =
        Completer<WebMineNavigateOutcome>();
    late final Timer timer;
    void finish(WebMineNavigateOutcome outcome) {
      timer.cancel();
      _listen = null;
      _cancel = null;
      result.complete(outcome);
    }

    timer = Timer(timeout, () => finish(WebMineNavigateOutcome.timedOut));
    _cancel = () => finish(WebMineNavigateOutcome.interrupted);
    _listen = (WebVideoPlaybackState state) {
      if (ready(state)) finish(WebMineNavigateOutcome.ready);
    };
    final WebVideoPlaybackState? current = _state;
    if (current != null) _listen!(current);
    // 先订阅，再向 WebView 发命令。命令本身卡住也受同一失败出口和中断约束。
    if (!result.isCompleted && request != null) {
      unawaited(
        Future<void>.sync(request).catchError((Object error, StackTrace stack) {
          if (result.isCompleted) return;
          timer.cancel();
          _listen = null;
          _cancel = null;
          result.completeError(error, stack);
        }),
      );
    }
    return result.future;
  }

  /// 轨列表可能晚于画面。先等列表，再发一次选择指令；只有实际回报的当前轨算数。
  Future<void> alignAudio({
    required String videoKey,
    required String audio,
    required Future<void> Function(String) select,
    required bool Function() stopped,
  }) async {
    void check() {
      if (stopped()) throw StateError('web_mine_interrupted');
      if (_state?.videoKey != videoKey) {
        throw StateError('web_mine_video_changed');
      }
    }

    check();
    if (audio.isEmpty) return;
    bool available(WebVideoPlaybackState state) =>
        state.videoKey != videoKey ||
        (state.hasVideo &&
            (state.siteAudioTrackCurrent == audio ||
                state.siteAudioTracks.any(
                  (WebVideoSiteTrack t) => t.id == audio,
                )));
    bool selected(WebVideoPlaybackState state) =>
        state.videoKey != videoKey ||
        (state.hasVideo &&
            state.siteAudioTrackCurrent == audio &&
            !state.buffering);
    if (await _wait(available) != WebMineNavigateOutcome.ready) {
      throw StateError('web_mine_audio_unavailable');
    }
    check();
    final WebMineNavigateOutcome outcome = await _wait(
      selected,
      request: _state!.siteAudioTrackCurrent == audio
          ? null
          : () => select(audio),
    );
    if (outcome != WebMineNavigateOutcome.ready) {
      throw StateError('web_mine_audio_unconfirmed');
    }
    check();
  }

  /// 环形缓冲区覆盖整句。中途切过轨再切回也不可保留这段素材。
  Future<T> capture<T>({
    required String videoKey,
    required String audio,
    required Future<T> Function() run,
  }) async {
    _matches = (WebVideoPlaybackState? state) =>
        state != null &&
        state.hasVideo &&
        state.videoKey == videoKey &&
        (audio.isEmpty || state.siteAudioTrackCurrent == audio);
    _invalid = !_matches!(_state);
    try {
      verifyCapture();
      final T value = await run();
      verifyCapture();
      return value;
    } finally {
      _matches = null;
    }
  }

  void verifyCapture() {
    if (_invalid) throw StateError('web_mine_source_changed');
  }
}
