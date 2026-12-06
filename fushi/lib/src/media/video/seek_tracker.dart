/// 「这次 seek 落地了没有」的唯一记账处（架构重构 H4）。
///
/// 播放器吐的位置在 seek 落地前是跳转前的旧值（暂停态尤其久）。需要「seek 之后」这个
/// 事实的消费者——字幕活动集、跳句高亮快照、恢复进度的写入守护、按当前位置重开流、
/// 图形字幕 OCR 截帧——原先各自从 125ms 轮询到的位置去猜，再各配一个拍数上限
/// （BUG-179 / 378 / 796 / 1288 / 2731 / 3313 / 3488 / 3561）。
///
/// 现在只有一条在途记录 [SeekRequest]，落地与否由后端自己的事件说了算
/// （[SeekTracker.onBackendEvent]）：libmpv 是事件队列里的
/// `MPV_EVENT_PLAYBACK_RESTART`（media_kit 补丁 `NativePlayer.seekEvents`），网页后端是
/// 站点 `<video>` 的 seek 回执。没有拍数、没有超时：后端不说落地，就一直算在途（卡在
/// 缓冲、暂停着等都一样）；后端说失败，立刻放手。
///
/// 事件与在途记录**按请求身份对账**：下发前把 [SeekRequest] 交给后端
/// （[SeekEventSource.tagNextSeek]），后端在这条命令的每个收场事件里原样带回
/// （[SeekBackendEvent.tag]）。不比较目标毫秒数——两次请求可以要同一个位置，旧命令迟到
/// 的收场不能冒领新记录（BUG-2731 的换档路径：在途 seek 到 X 时按 X 重开流）。没有交给
/// 后端的记录（[SeekTracker.begin] 之后没有命令，如打开媒体时预登记的起播点）不会被任何
/// 后端事件收场，只能被下一次 [SeekTracker.begin] 顶替、[SeekTracker.abandon] 或
/// [SeekTracker.clear]。
///
/// 新增一个需要「seek 之后」时机的功能：读 [SeekTracker.inFlight] 或订阅
/// [SeekTracker.settled]，不要再从位置去猜（`seek_tracker_guard_test.dart` 会红）。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart'
    show BestKnownPositionMs, LivePositionMs, SeekTargetMs;

// 本库 API 上的三种位置类型随本库一起给出：消费者不必另去 import fushi_core。
export 'package:fushi_core/fushi_core.dart'
    show BestKnownPositionMs, LivePositionMs, SeekTargetMs;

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

  /// 没在目标落地、也不会再落地：命令被拒、下发时抛错、媒体被换掉 / 关掉，或后端把它
  /// 并进了排在后面的一条**没人认领**的命令（[SeekBackendEvent.superseded]：没有别的
  /// 在途记录会替它收场，消费者按此刻的可信位置重算）。
  failed,

  /// 被 [SeekTracker.begin] 登记的新请求顶替（那次 seek 自己会收场），或追踪被整体
  /// 清空（换片 / 销毁）。
  superseded,
}

/// 一次已发出的 seek。
class SeekRequest {
  SeekRequest._(this.id, this.kind, this.targetMs, this.fromMs);

  /// 每次 [SeekTracker.begin] 递增。
  final int id;
  final SeekKind kind;

  /// 目标位置（原始播放轴）。只用来在途期间报位置（经 [SeekTracker.reconcile] /
  /// [SeekTracker.peek] / [SeekTracker.bestKnownPosition] 报成
  /// [BestKnownPositionMs]），不和位置比：它是 [SeekTargetMs]，不是 `int`（诊断文本可以
  /// 直接打印它）。
  final SeekTargetMs targetMs;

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
  const SeekBackendEvent(this.outcome, {this.tag, this.positionMs});

  /// 落地：新位置的帧已经显示。
  const SeekBackendEvent.landed({this.tag, this.positionMs})
    : outcome = SeekOutcome.landed;

  /// 没发生：被拒 / 下发失败 / 媒体被换掉。
  const SeekBackendEvent.failed({this.tag})
    : outcome = SeekOutcome.failed,
      positionMs = null;

  /// 后端把这条命令并进了排在它后面的另一条 seek（带不带身份都算），它自己永远不会
  /// 落地。
  const SeekBackendEvent.superseded({this.tag})
    : outcome = SeekOutcome.superseded,
      positionMs = null;

  final SeekOutcome outcome;

  /// 这条命令下发前经 [SeekEventSource.tagNextSeek] 交给后端的请求身份，原样带回。
  /// null = 这条命令没人认领（进度条拖动途中的直发 seek），或是一次不属于任何绝对
  /// seek 的重新起播（载入文件、循环、相对 / 逐帧 seek）：不收场任何在途记录。
  final Object? tag;

  /// 后端报的落点（落地且后端给了才有）。
  final int? positionMs;

  bool get landed => outcome == SeekOutcome.landed;

  @override
  String toString() => 'SeekBackendEvent(${outcome.name}, $tag @$positionMs)';
}

/// 会回报 seek 收场的播放后端：libmpv（media_kit 补丁的 `NativePlayer.seekEvents`）、
/// 网页 `<video>`（seek 回执）。没有这样一个后端的控制器不登记在途记录——没人能让它
/// 收场。
abstract interface class SeekEventSource {
  /// 每条绝对 seek 恰好收场一次：落地、失败，或被排在它后面的另一条命令（带不带
  /// 身份都算）顶替。同步送达。不属于任何绝对 seek 的重新起播也发一项落地
  /// （[SeekBackendEvent.tag] 为 null）。
  Stream<SeekBackendEvent> get seekEvents;

  /// 把 [tag] 绑到**紧接着**发给本后端的那条 seek 命令上：它的收场事件原样带回。
  /// 在把命令交给后端之前同步调。
  void tagNextSeek(Object tag);
}

/// 位置按类型分开（fushi_core `seek_target.dart`，拍板台 review-pr4733-bestknown (a)）：
/// 实时位置从播放器适配边界以 [LivePositionMs] 进来（构造时绑定的 `livePositionMs`、
/// [reconcile] 的位置流），对外只报 [BestKnownPositionMs]（[reconcile] / [peek] /
/// [bestKnownPosition]：在途时是目标，否则是实时位置或刚落地的落点）。两者之间没有
/// 比较、没有相减，「位置 vs 目标 ± 容差」在编译期写不出来；要不要等落地读 [inFlight] /
/// [isInFlight]、订阅 [settled]。
///
/// 绑成常量的实时来源（`livePositionMs: () => const LivePositionMs(-1)`）、喂常量的
/// [reconcile] 不再是缺口：报出来的仍是 [BestKnownPositionMs]，要变回 `int` 只能经
/// [BestKnownPositionMs.sinkMs]——那一处读由 `fushi_seek_target_unwrap` 按文件登记。
class SeekTracker {
  SeekTracker({required LivePositionMs? Function() livePositionMs})
    : _livePositionMs = livePositionMs;

  /// 播放器此刻报的位置（落地前是跳转前的旧值）。
  final LivePositionMs? Function() _livePositionMs;

  int _nextId = 1;
  SeekRequest? _inFlight;

  /// 刚落地的那次 seek 的落点与落地那一刻播放器还吐着的旧位置：轮询位置还没跟上
  /// 之前，[reconcile] 用落点顶着（见 [reconcile]）。
  BestKnownPositionMs? _landedPosition;
  LivePositionMs? _staleRaw;

  final StreamController<SeekSettlement> _settled =
      StreamController<SeekSettlement>.broadcast(sync: true);

  /// 在途（已发出、后端还没说落地或失败）的 seek；没有则为 null。
  SeekRequest? get inFlight => _inFlight;

  /// [kind] 类的 seek 正在途。
  bool isInFlight(SeekKind kind) => _inFlight?.kind == kind;

  /// 每次 seek 收场（落地 / 失败 / 被顶替）发一项，同步送达。
  Stream<SeekSettlement> get settled => _settled.stream;

  /// 登记一次即将发出的 seek。必须在把命令交给后端**之前**调（[fromMs] 此刻还是
  /// 跳转前的位置）。上一条在途记录被顶替。
  ///
  /// [fileIndex] 是多文件媒体（有声书）的目标文件下标，单文件媒体为 0。
  SeekRequest begin({
    required SeekKind kind,
    required int targetMs,
    required int? fromMs,
    int fileIndex = 0,
  }) {
    _settle(SeekOutcome.superseded);
    _landedPosition = null;
    _staleRaw = null;
    return _inFlight = SeekRequest._(
      _nextId++,
      kind,
      SeekTargetMs(targetMs, fileIndex: fileIndex),
      fromMs,
    );
  }

  /// 后端的一项回报。落地那一刻播放器还吐着的位置（可能仍是跳转前的旧值）从绑定的
  /// 实时来源读，[reconcile] / [peek] 在它更新之前用落点顶着。
  ///
  /// 只有 [SeekBackendEvent.tag] 就是在途记录本身时才收场：更早一次 seek 的迟到回报
  /// （已被顶替）、没人认领的命令、目标恰好相同的别的请求，一律忽略。
  void onBackendEvent(SeekBackendEvent event) {
    final SeekRequest? request = _inFlight;
    if (request == null || !identical(request, event.tag)) return;
    if (!event.landed) {
      // 被拒 / 媒体没了 / 被后端并进别的命令：都是「这条记录结束了、没有更新的记录
      // 接手」（并进带身份的命令时，那条记录早已由 [begin] 顶替了这一条，走不到这里）。
      _settle(SeekOutcome.failed);
      return;
    }
    final int? positionMs = event.positionMs;
    _landedPosition = positionMs == null
        ? null
        : BestKnownPositionMs.landed(request.targetMs, positionMs: positionMs);
    _staleRaw = positionMs == null ? null : _livePositionMs();
    _settle(SeekOutcome.landed, positionMs: positionMs);
  }

  /// 命令式后端：把 [request] 的 seek 命令交给 [command]，命令的 Future **恰在落地时**
  /// 完成——just_audio 是这种后端：Android 端只在进入 `STATE_READY`（`completeSeek`）时
  /// 回 seek 结果，桌面 just_audio_media_kit 补丁等 libmpv 报这条 seek 收场才返回
  /// （`ci/patches/hosted/just_audio_media_kit-2.1.0/`）。正常完成 = 落地，抛错 = 失败
  /// （再抛给调用方）；等待期间被 [begin] 顶替的旧请求完成时什么都不做。
  ///
  /// 返回 [request] 自己是否落地：为 false 时它已被更新的意图顶替（或被 [clear]
  /// 作废），调用方不得再按它的目标写任何状态——那是新意图的事。
  ///
  /// 这是「Future 返回即落地」这条后端契约在仓库里唯一的落点：调用方不自己构造
  /// [SeekBackendEvent]（`fushi_seek_landing_guess` 的 `seekEventFabrication`）。
  Future<bool> awaitCommand(
    SeekRequest request,
    Future<Object?> Function() command,
  ) async {
    try {
      await command();
    } catch (_) {
      abandon(request);
      rethrow;
    }
    if (!identical(_inFlight, request)) return false;
    _landedPosition = null;
    _staleRaw = null;
    _settle(SeekOutcome.landed);
    return true;
  }

  /// [request] 的命令没能交给后端（下发时抛错）。已被顶替的记录忽略。
  void abandon(SeekRequest request) {
    if (!identical(_inFlight, request)) return;
    _settle(SeekOutcome.failed);
  }

  /// 换片 / 销毁：在途记录作废。
  void clear() {
    _settle(SeekOutcome.superseded);
    _landedPosition = null;
    _staleRaw = null;
  }

  /// 把位置流送来的实时位置 [raw] 调和成最佳已知位置：
  ///
  /// - [SeekKind.plain] / [SeekKind.restore] 在途：报目标（播放器还吐着旧值）；
  /// - [SeekKind.cue] 在途：原样报（高亮由跳句快照钉住）；
  /// - 刚落地、播放器的位置流还没更新（仍等于落地那一刻的旧值）：报后端给的落点；
  /// - 其余：原样报。
  BestKnownPositionMs reconcile(LivePositionMs raw) {
    final SeekRequest? request = _inFlight;
    if (request != null) {
      return request.kind == SeekKind.cue
          ? BestKnownPositionMs.live(raw)
          : BestKnownPositionMs.target(request.targetMs);
    }
    final BestKnownPositionMs? landed = _landedPosition;
    if (landed == null) return BestKnownPositionMs.live(raw);
    if (raw == _staleRaw) return landed;
    _landedPosition = null;
    _staleRaw = null;
    return BestKnownPositionMs.live(raw);
  }

  /// [reconcile] 的无副作用版本（每帧读的时钟用），位置取绑定的实时来源。在途的跳句
  /// 与没有 seek 在途时，实时来源还没有位置（未载入）就报 null。
  BestKnownPositionMs? peek() {
    final LivePositionMs? raw = _livePositionMs();
    final SeekRequest? request = _inFlight;
    if (request != null && request.kind != SeekKind.cue) {
      return BestKnownPositionMs.target(request.targetMs);
    }
    if (raw == null) return null;
    final BestKnownPositionMs? landed = request == null
        ? _landedPosition
        : null;
    return landed != null && raw == _staleRaw
        ? landed
        : BestKnownPositionMs.live(raw);
  }

  /// 最佳已知位置：有 seek 在途（不分种类）时取它的目标，否则取绑定的实时位置——
  /// 「按当前位置重开流」、相对 seek 的基准、播放条显示用（与 [reconcile] 不同：跳句
  /// 在途也报目标，不管落地后的旧值顶替）。实时来源还没有位置时为 null。
  BestKnownPositionMs? bestKnownPosition() {
    final SeekRequest? request = _inFlight;
    if (request != null) return BestKnownPositionMs.target(request.targetMs);
    final LivePositionMs? raw = _livePositionMs();
    return raw == null ? null : BestKnownPositionMs.live(raw);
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
