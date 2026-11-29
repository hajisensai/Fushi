/// 「这次 seek 落地了没有」的唯一记账处（架构重构 H4）。
///
/// 播放器吐的位置在 seek 落地前是跳转前的旧值（暂停态尤其久）。需要「seek 之后」这个
/// 事实的消费者——字幕活动集、跳句高亮快照、恢复进度的写入守护、按当前位置重开流、
/// 图形字幕 OCR 截帧——原先各自从 125ms 轮询到的位置去猜，再各配一个拍数上限
/// （BUG-179 / 378 / 796 / 1288 / 2731 / 3313 / 3488 / 3561）。
///
/// 现在只有一条在途记录 [SeekRequest]，落地与否由后端自己的事件说了算
/// （[SeekTracker.onLanded] / [SeekTracker.onFailed]）：libmpv 是事件队列里的
/// `MPV_EVENT_PLAYBACK_RESTART`（media_kit 补丁 `NativePlayer.seekEvents`），网页后端是
/// 站点 `<video>` 的 `seeked`。没有拍数、没有超时：后端不说落地，就一直算在途（卡在
/// 缓冲、暂停着等都一样）；后端说失败，立刻放手。
///
/// 新增一个需要「seek 之后」时机的功能：读 [SeekTracker.inFlight] 或订阅
/// [SeekTracker.settled]，不要再从位置去猜（`seek_tracker_guard_test.dart` 会红）。
library;

import 'dart:async';

/// 这次 seek 是哪一类（决定在途期间位置怎么调和）。
enum SeekKind {
  /// 普通跳转（±秒、章节、进度条、收藏句）：在途期间字幕按目标位置算。
  plain,

  /// 跳到某一句（落点在句首之前的 preRoll 处）：在途期间高亮由跳句快照钉住，
  /// 位置仍读播放器吐的值（不能先把目标句清成 preRoll 的 gap）。
  cue,

  /// 打开媒体时恢复上次进度：在途期间不写进度（此刻的位置是过渡期小值）。
  restore,
}

/// seek 怎么收场的。
enum SeekOutcome {
  /// 后端确认播放已在新位置重新起来。
  landed,

  /// 没发生：命令被拒、下发时抛错、媒体被换掉 / 关掉。
  failed,

  /// 被更新的一次 seek 顶替，或追踪被整体清空（换片 / 销毁）。
  superseded,
}

/// 一次已发出的 seek。
class SeekRequest {
  SeekRequest._(this.id, this.kind, this.targetMs, this.fromMs);

  /// 每次 [SeekTracker.begin] 递增。
  final int id;
  final SeekKind kind;

  /// 目标位置（毫秒，原始播放轴）。
  final int targetMs;

  /// 发出时播放器的位置；没有位置时为 null。
  final int? fromMs;

  @override
  String toString() => 'SeekRequest(#$id ${kind.name} $fromMs -> $targetMs)';
}

/// [SeekTracker.settled] 的一项。
class SeekSettlement {
  const SeekSettlement(this.request, this.outcome, {this.positionMs});

  final SeekRequest request;
  final SeekOutcome outcome;

  /// 后端报的落点（[SeekOutcome.landed] 且后端给了才有）。
  final int? positionMs;

  @override
  String toString() => 'SeekSettlement($request ${outcome.name} @$positionMs)';
}

/// 后端对一次 seek 的回报（[SeekEventSource.seekEvents] 的一项）。
class SeekBackendEvent {
  const SeekBackendEvent({
    required this.landed,
    required this.targetMs,
    this.positionMs,
  });

  /// true = 落地；false = 没发生（被拒 / 媒体被换掉）。
  final bool landed;

  /// 这次 seek 的目标（与发出时的毫秒数逐位相等，用来对上在途记录）。
  final int targetMs;

  /// 后端报的落点（落地且后端给了才有）。
  final int? positionMs;
}

/// 会回报 seek 收场的播放后端。libmpv 走 media_kit 补丁的 `NativePlayer.seekEvents`；
/// 其它后端（网页 `<video>`）实现本接口。不实现 = 不回报，控制器不为它登记在途记录。
abstract interface class SeekEventSource {
  /// 每条绝对 seek 恰好收场一次：落地或失败。同步送达。
  Stream<SeekBackendEvent> get seekEvents;
}

class SeekTracker {
  int _nextId = 1;
  SeekRequest? _inFlight;

  /// 刚落地的那次 seek 的落点与落地那一刻播放器还吐着的旧位置：轮询位置还没跟上
  /// 之前，[reconcile] 用落点顶着（见 [reconcile]）。
  int? _landedPositionMs;
  int? _staleRawMs;

  final StreamController<SeekSettlement> _settled =
      StreamController<SeekSettlement>.broadcast(sync: true);

  /// 在途（已发出、后端还没说落地或失败）的 seek；没有则为 null。
  SeekRequest? get inFlight => _inFlight;

  /// 在途 seek 的目标；没有在途 seek 为 null。
  int? get inFlightTargetMs => _inFlight?.targetMs;

  /// [kind] 类的 seek 正在途。
  bool isInFlight(SeekKind kind) => _inFlight?.kind == kind;

  /// 每次 seek 收场（落地 / 失败 / 被顶替）发一项，同步送达。
  Stream<SeekSettlement> get settled => _settled.stream;

  /// 登记一次即将发出的 seek。必须在把命令交给后端**之前**调（[fromMs] 此刻还是
  /// 跳转前的位置）。上一条在途记录被顶替。
  SeekRequest begin({
    required SeekKind kind,
    required int targetMs,
    required int? fromMs,
  }) {
    _settle(SeekOutcome.superseded);
    _landedPositionMs = null;
    _staleRawMs = null;
    return _inFlight = SeekRequest._(_nextId++, kind, targetMs, fromMs);
  }

  /// 后端报告：一次目标为 [targetMs] 的 seek 落地了，落点 [positionMs]。
  /// [rawPositionMs] 是此刻播放器还吐着的位置（可能仍是跳转前的旧值）。
  ///
  /// 目标对不上在途记录的是更早一次 seek 的落地（已被顶替），忽略。
  void onLanded({required int targetMs, int? positionMs, int? rawPositionMs}) {
    final SeekRequest? request = _inFlight;
    if (request == null || request.targetMs != targetMs) return;
    _landedPositionMs = positionMs;
    _staleRawMs = positionMs == null ? null : rawPositionMs;
    _settle(SeekOutcome.landed, positionMs: positionMs);
  }

  /// 后端报告：一次目标为 [targetMs] 的 seek 没发生（被拒 / 媒体被换掉）。
  void onFailed({required int targetMs}) {
    final SeekRequest? request = _inFlight;
    if (request == null || request.targetMs != targetMs) return;
    _settle(SeekOutcome.failed);
  }

  /// [request] 的命令没能交给后端（下发时抛错）。已被顶替的记录忽略。
  void abandon(SeekRequest request) {
    if (!identical(_inFlight, request)) return;
    _settle(SeekOutcome.failed);
  }

  /// 换片 / 销毁：在途记录作废。
  void clear() {
    _settle(SeekOutcome.superseded);
    _landedPositionMs = null;
    _staleRawMs = null;
  }

  /// 把播放器吐的位置 [rawMs] 调和成可信位置：
  ///
  /// - [SeekKind.plain] / [SeekKind.restore] 在途：返回目标（播放器还吐着旧值）；
  /// - [SeekKind.cue] 在途：原样返回（高亮由跳句快照钉住）；
  /// - 刚落地、播放器的位置流还没更新（仍等于落地那一刻的旧值）：返回后端报的落点；
  /// - 其余：原样返回。
  int reconcile(int rawMs) {
    final SeekRequest? request = _inFlight;
    if (request != null) {
      return request.kind == SeekKind.cue ? rawMs : request.targetMs;
    }
    final int? landed = _landedPositionMs;
    if (landed == null) return rawMs;
    if (rawMs == _staleRawMs) return landed;
    _landedPositionMs = null;
    _staleRawMs = null;
    return rawMs;
  }

  /// [reconcile] 的无副作用版本（每帧读的时钟用）。
  int peek(int rawMs) {
    final SeekRequest? request = _inFlight;
    if (request != null) {
      return request.kind == SeekKind.cue ? rawMs : request.targetMs;
    }
    final int? landed = _landedPositionMs;
    return landed != null && rawMs == _staleRawMs ? landed : rawMs;
  }

  void _settle(SeekOutcome outcome, {int? positionMs}) {
    final SeekRequest? request = _inFlight;
    if (request == null) return;
    _inFlight = null;
    if (_settled.isClosed) return;
    _settled.add(SeekSettlement(request, outcome, positionMs: positionMs));
  }

  void dispose() {
    _inFlight = null;
    _settled.close();
  }
}
