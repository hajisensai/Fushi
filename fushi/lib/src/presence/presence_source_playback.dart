/// 播放类来源（视频 / 音乐 / 有声书）向 [PresenceHub] 上报的共用件。与设计系统无关（纯状态）。
///
/// Discord 只要「从哪一刻开始 / 到哪一刻结束」两个时间戳，不要每帧的位置：
/// [PresencePlaybackAnchor] 只在播放 / 暂停翻转、跳转（seek）、换总长、换倍速时给出新的锚点，
/// 正常播放中的位置推进不产生任何 update（下游按锚点自己外推）。
library;

import 'package:flutter/foundation.dart';

import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';

/// 播放锚点：判断一次采样是不是「需要重报」的状态变化。
final class PresencePlaybackAnchor {
  PresencePlaybackAnchor({
    DateTime Function()? now,
    this.seekTolerance = const Duration(seconds: 2),
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// 实际位置与按锚点外推的位置差超过它即视为跳转。
  final Duration seekTolerance;

  bool _sampled = false;
  bool _playing = false;
  Duration? _position;
  Duration? _duration;
  double _speed = 1.0;
  DateTime _anchoredAt = DateTime.fromMillisecondsSinceEpoch(0);

  bool get playing => _playing;
  Duration? get position => _position;
  Duration? get duration => _duration;

  /// 喂一次采样；返回 true = 锚点换了（要重报），false = 只是正常推进。
  bool sample({
    required bool playing,
    required Duration? position,
    required Duration? duration,
    double speed = 1.0,
  }) {
    final DateTime now = _now();
    final Duration? normalizedDuration =
        duration == null || duration <= Duration.zero ? null : duration;
    bool reanchor =
        !_sampled ||
        playing != _playing ||
        speed != _speed ||
        normalizedDuration?.inSeconds != _duration?.inSeconds ||
        (position == null) != (_position == null);
    if (!reanchor && position != null && _position != null) {
      final Duration expected = _playing
          ? _position! + (now.difference(_anchoredAt) * _speed)
          : _position!;
      reanchor = (position - expected).abs() > seekTolerance;
    }
    if (!reanchor) return false;
    _sampled = true;
    _playing = playing;
    _position = position;
    _duration = normalizedDuration;
    _speed = speed;
    _anchoredAt = now;
    return true;
  }

  /// 换了作品：下一次采样必定重报。
  void reset() => _sampled = false;
}

/// [base] 换上播放事实（copyWith 不能把位置清成 null，这里整条重建）。
PresenceActivity presenceWithPlayback(
  PresenceActivity base, {
  required bool playing,
  required Duration? position,
  required Duration? duration,
}) => PresenceActivity(
  kind: base.kind,
  subject: base.subject,
  title: base.title,
  progress: base.progress,
  remoteCoverUrl: base.remoteCoverUrl,
  startedAt: base.startedAt,
  playbackPosition: position,
  playbackDuration: duration,
  playing: playing,
  studyMediaKind: base.studyMediaKind,
  studyMediaKey: base.studyMediaKey,
);

/// [base] 换上远程封面（异步查到刮削 URL 后补上）。
PresenceActivity presenceWithCover(PresenceActivity base, Uri? cover) =>
    PresenceActivity(
      kind: base.kind,
      subject: base.subject,
      title: base.title,
      progress: base.progress,
      remoteCoverUrl: cover,
      startedAt: base.startedAt,
      playbackPosition: base.playbackPosition,
      playbackDuration: base.playbackDuration,
      playing: base.playing,
      studyMediaKind: base.studyMediaKind,
      studyMediaKey: base.studyMediaKey,
    );

/// 一个播放类来源的上报器：持有一个槽位，盯住播放器的 [Listenable]，只在锚点变化时 update。
///
/// 用法：作品确定后 [report]（作品事实 + 怎么读播放态），作品事实变了再 [report]，
/// 暂时没有可报的 [clear]，来源结束 [dispose]。
final class PresencePlaybackReporter {
  PresencePlaybackReporter({PresenceHub? hub, DateTime Function()? now})
    : _hub = hub ?? PresenceHub.instance,
      _anchor = PresencePlaybackAnchor(now: now);

  final PresenceHub _hub;
  final PresencePlaybackAnchor _anchor;
  PresenceSlot? _slot;
  PresenceActivity? _base;
  Listenable? _source;
  bool Function()? _isPlaying;
  Duration? Function()? _position;
  Duration? Function()? _duration;
  double Function()? _speed;
  bool _disposed = false;

  /// 当前作品事实（不含播放事实）；没在报时为 null。
  PresenceActivity? get base => _base;

  /// 槽位里此刻的动态（含播放事实；测试 / 诊断用）。
  PresenceActivity? get reported => _slot?.activity;

  /// 报告（或换掉）作品事实，并按给的读法取播放态。作品事实变了锚点重置。
  ///
  /// [source] 非空时上报器自己盯它（每次通知采样一次）；为 null 时由调用方在播放器
  /// 通知里反复调本方法驱动采样（内容相同的重复调用只采样、不重报）。
  void report(
    PresenceActivity base, {
    Listenable? source,
    required bool Function() isPlaying,
    required Duration? Function() position,
    required Duration? Function() duration,
    double Function()? speed,
  }) {
    if (_disposed) return;
    if (!identical(source, _source)) {
      _source?.removeListener(_onSource);
      _source = source;
      source?.addListener(_onSource);
    }
    final bool changed = base != _base;
    _isPlaying = isPlaying;
    _position = position;
    _duration = duration;
    _speed = speed;
    _base = base;
    _rebase(changed);
  }

  /// 只换作品事实里的某几项（进度 / 封面），播放读法不变。没在报时无操作。
  void updateBase(PresenceActivity Function(PresenceActivity base) change) {
    final PresenceActivity? base = _base;
    if (_disposed || base == null) return;
    final PresenceActivity next = change(base);
    final bool changed = next != base;
    _base = next;
    _rebase(changed);
  }

  /// 作品事实变了就按此刻的位置重新取锚（下游按「这次 update 的时刻 − 位置」推开始时间，
  /// 沿用旧锚点的位置会把开始时间推错）；没变只按正常采样走。
  void _rebase(bool changed) {
    if (changed) _anchor.reset();
    _push(force: changed);
  }

  /// 暂时没有可报的（加载中 / 交给别的来源报）：槽位留着，内容清空、不再盯播放器。
  void clear() {
    _source?.removeListener(_onSource);
    _source = null;
    _base = null;
    _isPlaying = null;
    _position = null;
    _duration = null;
    _speed = null;
    _anchor.reset();
    _slot?.update(null);
  }

  void dispose() {
    if (_disposed) return;
    clear();
    _disposed = true;
    _slot?.close();
    _slot = null;
  }

  void _onSource() => _push(force: false);

  void _push({required bool force}) {
    final PresenceActivity? base = _base;
    final bool Function()? isPlaying = _isPlaying;
    if (base == null || isPlaying == null) return;
    final bool changed = _anchor.sample(
      playing: isPlaying(),
      position: _position?.call(),
      duration: _duration?.call(),
      speed: _speed?.call() ?? 1.0,
    );
    if (!changed && !force) return;
    (_slot ??= _hub.open()).update(
      presenceWithPlayback(
        base,
        playing: _anchor.playing,
        position: _anchor.position,
        duration: _anchor.duration,
      ),
    );
  }
}
