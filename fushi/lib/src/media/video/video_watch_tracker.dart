import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/video/video_playback_source.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/interval_coverage.dart';
import 'package:fushi_engine/stats/study_char_count.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart'
    show VideoProgressSource;

/// 单集看完判定纯函数：进度 ≥ 90% 且尚未报告过、且时长已知。
///
/// 只驱动「单集看完」的外部上报（[VideoWatchTracker] 的 `onEpisodeCompleted`，媒体
/// 追踪同步）。**播放不再给库里的视频打「已看」勾**（BUG-3491，所有者 2026-10-17
/// 拍板）：列表一律显示时间进度 + 百分比，续播推进 / 已看计数改认「手动标记或进度
/// 到片尾区」（`CollectionMemberProgress.isFinished`）。
///
/// **何时判**：播放中每次位置采样（1 秒一次 + 播放源每次通知）各判一次，离开本集
/// （退出播放页 / 换集 / 页面销毁）时按离开那一刻的位置再判一次；暂停态拖进度条
/// 预览不算。此前只在 [StudyClock] 每 60 秒一次的 tick 上判、离开时那一次又因为
/// 播放源先被摘掉而永远判不到。
bool shouldMarkCompleted(int? positionMs, int? durationMs, bool already) {
  if (already) return false;
  if (positionMs == null || durationMs == null || durationMs <= 0) return false;
  return positionMs / durationMs >= 0.9;
}

/// 远端流的断点按哪类后端记（门槛见 `ProgressPolicy`）。**直播频道**
/// （[isLiveChannel]，由条目来源与地址判定，见 `isLiveIptvChannel`）按
/// [VideoProgressSource.liveChannel] 一律不记断点：写进去下次起播会带
/// `start=<旧位置>` 落到直播窗口之外（黑屏 / 卡住），「继续观看」也会把频道当成看了
/// 一半的片子。
///
/// 不看播放器报的时长：滑动窗口直播会报出非零时长，互联转码 / Jellyfin 渐进式这类点播
/// 又会暂时报不出时长——时长分不开直播与点播。
VideoProgressSource streamProgressSource({required bool isLiveChannel}) =>
    isLiveChannel
    ? VideoProgressSource.liveChannel
    : VideoProgressSource.remotePlayback;

/// 一句 cue 计入字幕字数所需的最低真实播放停留（媒体时间，毫秒）。
/// 短 cue 取自身时长为门（日语字幕大量 cue 短于该值，固定阈值会让它们永远不计）。
///
/// 取自跨域共享的 [kArrivalDwellMs]：「多久才算停留过」是同一条产品判据，漫画的
/// 翻页停留门用的是同一个数，不再各写各的 1500。
const int kCueDwellMs = kArrivalDwellMs;

/// 停留量与墙钟流逝的对账余量（毫秒）。媒体时间推进得比墙钟快出这个余量以上的部分
/// 不算停留——拖进度条 / 字幕列表点跳会让位置瞬间前进几秒而墙钟只过了几十毫秒。
/// 留一点余量是因为倍速播放与 tick 抖动会让两者不严格相等。
const int kCueDwellWallClockSlackMs = 250;

/// 位置采样间隔。位置推进按这个节奏采样成「片内区间」并入 [IntervalCoverage]（字幕
/// 字数的「看过没」判据），播放中每次采样喂一次空闲门。1s 足够细：一次 ≥ 1.5s 的 seek 在
/// 一个采样间隔里就会超过 [kPlaybackAdvanceSlackMs] 余量被判成跳变。
const Duration kWatchSampleInterval = Duration(seconds: 1);

/// 采样间隔内「媒体推进 vs 墙钟 × 倍速」的对账余量（毫秒）。超出 = seek 跳变，该
/// 区间不算看过（跳过去的内容没看）。
const int kPlaybackAdvanceSlackMs = 500;

/// 纯谓词（BUG-1763）：候选 cue 的**真实播放推进量**是否已满足停留门。
///
/// [playedMs] 只累计播放态下的位置前进（seek 跳变与暂停不算，见调用方的观察窗
/// 累计规则）。旧实现「位置进入 cue 即全额计」没有任何停留判据：暂停态拖进度条、
/// 字幕列表点击、开视频落在断点 cue 上，都会把整句字数刷进统计。
bool shouldCountCueDwell({
  required int playedMs,
  required int? cueStartMs,
  required int? cueEndMs,
}) {
  final int threshold =
      (cueStartMs != null && cueEndMs != null && cueEndMs > cueStartMs)
      ? math.min(kCueDwellMs, cueEndMs - cueStartMs)
      : kCueDwellMs;
  return playedMs >= threshold;
}

/// 纯函数（BUG-2108）：两次采样之间位置从 [fromMs] 推进到 [toMs]，墙钟走了 [wallMs]，
/// 倍速 [speed]——这是**连续播放**还是 seek 跳变？连续播放时媒体推进 ≈ 墙钟 × 倍速，
/// 允许 25% 抖动 + [kPlaybackAdvanceSlackMs] 余量；超出即跳变。倒退 / 不动一律 false
/// （暂停 / 拖回 / 回放上一句，位置没有向前推进就没有「新看到的内容」）。
bool isContinuousPlaybackAdvance({
  required int fromMs,
  required int toMs,
  required int wallMs,
  required double speed,
}) {
  final int delta = toMs - fromMs;
  if (delta <= 0 || wallMs <= 0) return false;
  final double rate = speed > 0 ? speed : 1.0;
  return delta <= wallMs * rate * 1.25 + kPlaybackAdvanceSlackMs;
}

/// 视频观看统计采集器：字幕字数（停留门 + 首次覆盖去重，见 [shouldCountCueDwell]）+
/// 完成标记 + 喂时钟的空闲门；**观看时长本身由 [StudyClock] 按墙钟计**。
///
/// 观看时长口径（所有者 2026-11-07 拍板，取代 BUG-2108 的「只计首次覆盖片长」）：
/// **按实际花在视频上的时间算**，与小说阅读面同一套墙钟时钟——暂停查词、回放上一句、
/// 拖回重听都是学习时间，照计；不在看的时候由页面的计时门停表（切后台、被整页 /
/// 对话框 / 侧板盖住、手动暂停，见 `StudyClockRunGate`），挂机由空闲门截断
/// （[StudyClock.idleTimeout]，与阅读面同一设置）。播放中每个采样点 [StudyClock.touch]
/// 一次：连续播放本身就是「在看」的证据，不会被空闲门误截；暂停后停在原地超过空闲
/// 阈值才不再入账。合盖睡眠 / 长时间卡缓冲由时钟的断档守卫（120s）兜底。
///
/// 片内覆盖并集（[IntervalCoverage]）仍按视频身份持久化，但只服务字幕字数：本次
/// 会话前就已整段看过的 cue 不再计字（[_coverageAtAttach]），会话内回看由
/// [_countedCues] 去重——字数是「新读到的字」，时长是「花掉的时间」，两本账各自成立。
/// 停留量与覆盖比对都在字幕时间轴 / 视频时间轴之间按
/// [VideoPlaybackSource.subtitleDelayMs] 换算（9rdFBLEnVg）。
///
/// **时钟的起停不归本类管**：[start] / [stop] 只管位置采样与落库，起表由宿主的计时门
/// 决定（页面在 [start] 之后按门的结论起表）。播放态翻转经 [onPlayingChanged] 报给
/// 宿主（失焦时「仍在播放才计」要它）。
///
/// 不直接依赖 `VideoPlayerController`（其状态读 libmpv，测试宿主无法实例化），
/// 而经 [VideoPlaybackSource] 接口，因此纯单测可用 fake 验证采集逻辑。
class VideoWatchTracker {
  VideoWatchTracker({
    required this.bookUid,
    required StudyClock clock,
    FutureOr<void> Function()? onEpisodeCompleted,
    Future<String?> Function()? loadCoverage,
    Future<void> Function(String json)? saveCoverage,
    this.onPlayingChanged,
  }) : assert(
         clock.accrual == StudyAccrual.wallClock,
         '视频面时钟按墙钟计（2026-11-07）：时长 = 实际花在视频上的时间',
       ),
       _clock = clock,
       _onEpisodeCompleted = onEpisodeCompleted,
       _loadCoverage = loadCoverage,
       _saveCoverage = saveCoverage {
    // 完成判定不挂在 60 秒 tick 上（BUG-3491）：tick 落在哪一刻是随机的，
    // 判定改由位置采样（[_sample]）与离开时（[stop]）负责。
    _clock.onTick = (DateTime _) {
      unawaited(_persistCoverage());
    };
  }

  final String bookUid;
  final StudyClock _clock;

  /// 本采集器喂的时钟（宿主的计时门据此起停表）。
  StudyClock get clock => _clock;

  /// 采样到的播放态翻转（播放 ↔ 暂停）。宿主据此喂计时门「失焦时仍在播放才计」。
  void Function(bool playing)? onPlayingChanged;
  bool? _reportedPlaying;
  final FutureOr<void> Function()? _onEpisodeCompleted;
  final Future<String?> Function()? _loadCoverage;
  final Future<void> Function(String json)? _saveCoverage;

  VideoPlaybackSource? _source;

  /// 会话内已计字的句子，按**句子本身**（字幕轴起止 + 文本）去重，不按 cue 下标：
  /// 中途换字幕源（默认轨 → 外挂文件、换轨、重载）后旧表的下标对新表毫无意义，按
  /// 下标去重会把新表里同号的句子当成「已计」而漏掉（9rdFBLEnVg）。
  final Set<({int startMs, int endMs, String text})> _countedCues =
      <({int startMs, int endMs, String text})>{};
  bool _episodeCompletionReported = false;

  @visibleForTesting
  int debugSubtitleChars = 0;

  /// 字幕字数照不照计（默认计）。视频进后台只放声音时宿主关掉它（拍板台
  /// 42UUu_kcwD-media）：与有声书后台听书同一口径（BUG-2558），后台那段只计时长、
  /// 不计字——没有画面，谈不上「看过」这句字幕。关着期间经过的句不进去重集，回到
  /// 前台重看时照常计字。
  bool countSubtitleChars = true;

  /// 绑定播放源并开始监听 cue 变化（字幕字数采集）；同时异步加载该视频的覆盖并集。
  void attach(VideoPlaybackSource source) {
    _source = source;
    source.addListener(_onSourceChanged);
    _coverageLoad ??= _initCoverage();
  }

  /// 开始位置采样（覆盖 / 完成判定 / 喂空闲门）。**不起表**——时钟由宿主的计时门
  /// 起停（见类文档）。
  void start() {
    _lastSample = null;
    _sampler ??= Timer.periodic(kWatchSampleInterval, (_) => _sample());
    _sample();
  }

  /// 停止采样并停表（离开 / 进后台）。返回的 Future 在最后一次 DB 写完成后才完成，
  /// 供进程退出路径 await（TODO-086/BUG-191）。可重复调用，第二次 no-op。之后要续，
  /// 宿主先 [start] 再按计时门起表。
  ///
  /// **当场写、不推迟**（BUG-2251）：观看段、覆盖并集、看完上报都在这里立刻发起。覆盖
  /// 并集同步发起，紧接着重开同一个视频时的读取排在它后面，不会读到旧并集。多数调用方
  /// （页面 dispose / 换集）等不了返回的 future，所以本方法自己登记给退出路径
  /// （[ExitFlushRegistry.track]）：关库前等它写完，调用方不用记得接。
  Future<void> stop() => ExitFlushRegistry.instance.track(_stop());

  Future<void> _stop() async {
    _sampler?.cancel();
    _sampler = null;
    _sample();
    _lastSample = null;
    // 离开那一刻的位置必须**同步**取下：[dispose] 调完本方法会立刻摘掉播放源，
    // 等到下面的 await 回来时 [_source] 已是 null——此前离开时这一次完成判定
    // 永远落空（BUG-3491：跳到 ED 再点下一集 / 在片尾退出都不打勾）。
    final VideoPlaybackSource? s = _source;
    final int? positionMs = s?.positionMs;
    final int? durationMs = s?.durationMs;
    // 三件事互不依赖，一起发起：看完上报可能要走网络，不能挡着本机的账。
    await Future.wait<void>(<Future<void>>[
      _clock.stop(),
      _persistCoverage(),
      _checkCompletionAt(positionMs, durationMs),
    ]);
  }

  /// 不停采样、不停表，把此刻为止的观看段与覆盖并集落库（退后台 / 进程退出的统一
  /// flush，页面可能随后恢复）。连同在途的看完上报一起等。
  Future<void> flushNow() async {
    if (_sampler != null) _sample();
    await Future.wait<void>(<Future<void>>[
      _clock.flushNow(),
      _persistCoverage(),
      _completionReport,
    ]);
  }

  /// 换集：清空字幕去重集、停留门候选与外部单集完成门闩；本地 book 完成标记仍按
  /// 整本书保持。候选必须一并清：下标指向的是旧集 cue 表。
  void onEpisodeChanged() {
    _countedCues.clear();
    _pendingCueIndex = -1;
    _pendingPlayedMs = 0;
    _pendingObservedAt = null;
    _episodeCompletionReported = false;
  }

  /// 与页面解绑：最后一笔照样当场写，退出路径会等它（见 [stop]）。
  void dispose() => unawaited(close());

  /// 同 [dispose]，但把最后一次停表 / 完成判定 / 覆盖落库的 future 交回：离开时的
  /// 完成判定可能还要经远端客户端取追番身份（[onEpisodeCompleted]），宿主据此等它
  /// 用完再关客户端（BUG-5012）。
  Future<void> close() {
    final Future<void> stopped = stop();
    _source?.removeListener(_onSourceChanged);
    _source = null;
    return stopped;
  }

  // ── 位置采样：首次覆盖区间（字幕字数用）+ 完成判定 + 空闲门 ────────────────

  /// 本视频已看过的片内区间并集（attach 时从持久层加载，会话中增长）。
  IntervalCoverage _coverage = IntervalCoverage();

  /// 本次会话前的覆盖快照：字幕字数门用（已看过的句不再计字）。
  IntervalCoverage _coverageAtAttach = IntervalCoverage();
  Future<void>? _coverageLoad;
  bool _coverageReady = false;
  bool _coverageDirty = false;
  Timer? _sampler;

  /// 位置采样在跑（[start] 之后、[stop] 之前）。宿主的计时门只在采样期间起表：
  /// 采样停了就没人喂空闲门 / 报播放态，此时起表会把不在看的时间记进去。
  bool get isSampling => _sampler != null;

  /// 上一次采样：(位置, 墙钟, 播放态)。
  ({int? posMs, DateTime at, bool playing})? _lastSample;

  /// 已覆盖并集（测试 / 诊断）。
  @visibleForTesting
  IntervalCoverage get debugCoverage => _coverage;

  /// 覆盖并集加载完成（测试等待用）。
  @visibleForTesting
  Future<void> get debugCoverageLoaded => _coverageLoad ?? Future<void>.value();

  /// 模拟一次定时器采样（测试用：真定时器不在受控墙钟里，要验证「定时 tick 与
  /// 播放源通知交错」的记账只能手动触发）。
  @visibleForTesting
  void debugSampleNow() => _sample();

  Future<void> _initCoverage() async {
    String? json;
    try {
      json = await _loadCoverage?.call();
    } catch (e, st) {
      // fail-open：读不到就当没看过（宁可多计一次首看，不阻塞播放）。
      ErrorLogService.instance.log('VideoWatchTracker.loadCoverage', e, st);
    }
    _coverage = IntervalCoverage.fromJson(json);
    _coverageAtAttach = _coverage.copy();
    _coverageReady = true;
  }

  /// 采一次位置：播放中喂空闲门（[StudyClock.touch]）并报告播放态翻转；相邻两次
  /// 采样之间若是连续播放，把 `[prev, now)` 并入覆盖并集（只给字幕字数判「看过没」，
  /// 不再折成时长）。
  ///
  /// 采样点 = 定时器每秒一次 + 播放源每次通知（play / pause / seek / 换句都会
  /// 通知），所以状态翻转那一刻也会被结算到，精度不受 1s 节奏限制。
  void _sample() {
    final VideoPlaybackSource? s = _source;
    if (s == null) return;
    final DateTime now = debugNowForTesting();
    final int? pos = s.positionMs;
    final bool playing = s.isPlaying;
    if (_reportedPlaying != playing) {
      _reportedPlaying = playing;
      onPlayingChanged?.call(playing);
    }
    if (playing) {
      // 连续播放就是在看：喂空闲门，长片不被 10 分钟无输入截断。
      _clock.touch();
      // 播放中每个采样点都判一次完成（BUG-3491）；暂停态拖条预览不判，离开时
      // 由 [stop] 按离开那一刻的位置补判。
      unawaited(_checkCompletionAt(pos, s.durationMs));
    }
    final ({int? posMs, DateTime at, bool playing})? prev = _lastSample;
    _lastSample = (posMs: pos, at: now, playing: playing);
    if (prev == null || !_coverageReady) return;
    final int? from = prev.posMs;
    if (from == null || pos == null) return;
    // 两端都在播放才算一段连续播放窗口；中途暂停过的窗口（≤ 1s）整窗不并入。
    if (!prev.playing || !playing) return;
    final int wallMs = now.difference(prev.at).inMilliseconds;
    if (!isContinuousPlaybackAdvance(
      fromMs: from,
      toMs: pos,
      wallMs: wallMs,
      speed: s.speed,
    )) {
      return;
    }
    if (_coverage.add(from, pos) > 0) _coverageDirty = true;
  }

  /// 覆盖并集有新内容就同步发起一次写；返回的 future 连同之前还在途的（60 秒 tick
  /// 发起的）一起等——否则刚好撞上 tick 时，[stop] 看见「不脏」就提前返回了。
  Future<void> _persistCoverage() {
    final Future<void> Function(String)? save = _saveCoverage;
    if (_coverageDirty && _coverageReady && save != null) {
      _coverageDirty = false;
      _coverageWrites = Future.wait<void>(<Future<void>>[
        _coverageWrites,
        _writeCoverage(save, _coverage.toJson()),
      ]);
    }
    return _coverageWrites;
  }

  Future<void> _coverageWrites = Future<void>.value();

  Future<void> _writeCoverage(
    Future<void> Function(String json) save,
    String json,
  ) async {
    try {
      await save(json);
    } catch (e, st) {
      // fail-open：写失败下个 tick 再写（并集只增不减，重写是幂等的）。
      _coverageDirty = true;
      ErrorLogService.instance.log('VideoWatchTracker.saveCoverage', e, st);
    }
  }

  /// BUG-1763 停留门候选（观察窗）：当前句、其字幕文本/起止时刻、上次观察到的
  /// 播放位置、以及累计的**真实播放推进量**。
  int _pendingCueIndex = -1;
  String _pendingCueText = '';
  int? _pendingCueStartMs;
  int? _pendingCueEndMs;

  /// 进句那一刻的字幕调轴：字幕轴 → 视频轴的换算（覆盖快照在视频轴上）。
  int _pendingCueDelayMs = 0;
  int _pendingLastPosMs = 0;
  int _pendingPlayedMs = 0;
  DateTime? _pendingObservedAt;

  /// 测试注入的墙钟：停留量与观看时长都要与真实流逝时间对账（见 [_accumulatePending]
  /// / [_sample]）。
  @visibleForTesting
  DateTime Function() debugNowForTesting = DateTime.now;

  /// BUG-1763：字幕字数入账必须过停留门（[shouldCountCueDwell]），不再「位置进入
  /// cue 即全额计」。旧实现不看 isPlaying、不看播了多久：暂停态拖进度条 / 字幕列表
  /// 点击跳句 / 开视频落在断点 cue 上，每个落点命中的句子都全额入账——「0 分钟
  /// 观看 + 几千字幕字」可以纯靠暂停拖条刷出来。
  ///
  /// 停留量由 [_accumulatePending] 从「进句 / 换句」两个事件之间的媒体位置推进推导，
  /// 并与墙钟对账——**不按 tick 累加**，因为生产端明确抑制同句 tick 通知（详见
  /// [_accumulatePending] 的说明）。达到门槛立即入账。
  void _onSourceChanged() {
    final VideoPlaybackSource? s = _source;
    if (s == null) return;
    // 播放源每次通知都是一个采样点（播放态翻转 / seek / 换句）。
    if (_sampler != null) _sample();
    final int idx = s.currentCueIndex;
    // 停留量在**字幕时间轴**上量（cue 的起止在这根轴上）。直接拿视频位置去夹 cue
    // 时间窗，调过轴（外挂字幕的常态）时位置整段落在窗外、夹完恒等于窗端点，推进量
    // 恒为 0，字幕字数一句都计不上（9rdFBLEnVg）。
    final int delayMs = s.subtitleDelayMs;
    final int? videoPos = s.positionMs;
    final int? pos = videoPos == null ? null : videoPos - delayMs;
    if (idx != _pendingCueIndex) {
      // 换句这一刻先把上一句的停留量结算掉：生产路径上这**就是**上一句能收到的最后
      // 一次通知（见 [_accumulatePending] 的说明）。
      _accumulatePending(pos);
      _commitPendingIfDwelled();
      final AudioCue? cue = idx >= 0 ? s.currentCue : null;
      final String? text = cue?.text;
      if (cue != null &&
          text != null &&
          pos != null &&
          !_countedCues.contains(_cueKey(cue.startMs, cue.endMs, text))) {
        _pendingCueIndex = idx;
        _pendingCueText = text;
        _pendingCueStartMs = cue.startMs;
        _pendingCueEndMs = cue.endMs;
        _pendingCueDelayMs = delayMs;
        _pendingLastPosMs = _clampToPendingCue(pos);
        _pendingPlayedMs = 0;
        _pendingObservedAt = debugNowForTesting();
      }
      return;
    }
    if (_pendingCueIndex < 0 || pos == null) return;
    // 同句再次收到通知（部分源会因别的原因通知）：照常推进，与换句结算共用同一套账。
    _accumulatePending(pos);
    if (shouldCountCueDwell(
      playedMs: _pendingPlayedMs,
      cueStartMs: _pendingCueStartMs,
      cueEndMs: _pendingCueEndMs,
    )) {
      _commitPendingIfDwelled();
    }
  }

  /// 会话内去重键（见 [_countedCues]）。缺起止的 cue 以 -1 占位，仍按文本区分。
  static ({int startMs, int endMs, String text}) _cueKey(
    int? startMs,
    int? endMs,
    String text,
  ) => (startMs: startMs ?? -1, endMs: endMs ?? -1, text: text);

  /// 把 [pos] 夹进候选 cue 的时间窗。换句那一刻 pos 已经落在下一句里，不夹的话会把
  /// 后面的时间算进上一句；跳走同理。
  int _clampToPendingCue(int pos) {
    final int? start = _pendingCueStartMs;
    final int? end = _pendingCueEndMs;
    if (start == null || end == null || end <= start) return pos;
    return pos < start ? start : (pos > end ? end : pos);
  }

  /// 把候选 cue 的停留量推进到 [pos] 这一刻。
  ///
  /// **不能依赖「同句 tick 会不会来」**：[VideoPlayerController] 的契约明确规定命中
  /// 下标与当前相同时**不重复** notifyListeners（源码注释写着「避免每 125ms tick 无谓
  /// notifyListeners」）。所以生产路径上一句 cue 从进到出只收到两次通知——进句一次、
  /// 换句一次。按 tick 累加的写法在生产里恒为 0，字幕字数会**永远计不上**（而假源每
  /// 500ms emit 一次的测试照样绿）。故停留量从这两个事件之间的媒体位置推进推导。
  ///
  /// 两道钳制，缺一不可：
  ///  * 位置先夹进本句时间窗（[_clampToPendingCue]），否则换句那一刻的 pos 会把下一句
  ///    的时间算进上一句；
  ///  * 再与**墙钟**流逝量对账取小：拖进度条 / 字幕列表点跳会让媒体时间瞬间推进几秒而
  ///    墙钟只过了几十毫秒，那不是停留。倍速播放时按墙钟收费，偏保守（宁可少算）。
  void _accumulatePending(int? pos) {
    if (_pendingCueIndex < 0 || pos == null) return;
    final DateTime now = debugNowForTesting();
    final DateTime? since = _pendingObservedAt;
    final int clamped = _clampToPendingCue(pos);
    final int delta = clamped - _pendingLastPosMs;
    _pendingLastPosMs = clamped;
    _pendingObservedAt = now;
    if (delta <= 0) return;
    final int wallMs = since == null
        ? delta
        : now.difference(since).inMilliseconds + kCueDwellWallClockSlackMs;
    _pendingPlayedMs += math.min(delta, math.max(0, wallMs));
  }

  /// 结算候选：停留量达标才入账（去重集兜底），未达标直接丢弃（宁可少算）。
  /// 本次会话前就整段看过的句（覆盖快照）不再计字——重听不计，字数与时长同律。
  void _commitPendingIfDwelled() {
    final int idx = _pendingCueIndex;
    if (idx < 0) return;
    _pendingCueIndex = -1;
    if (!shouldCountCueDwell(
      playedMs: _pendingPlayedMs,
      cueStartMs: _pendingCueStartMs,
      cueEndMs: _pendingCueEndMs,
    )) {
      return;
    }
    if (!countSubtitleChars) return;
    final int? start = _pendingCueStartMs;
    final int? end = _pendingCueEndMs;
    if (!_countedCues.add(_cueKey(start, end, _pendingCueText))) return;
    // 覆盖并集记的是视频时间轴：cue 时间窗先按进句时的调轴换回视频轴再比。
    if (start != null &&
        end != null &&
        _coverageAtAttach.covers(
          start + _pendingCueDelayMs,
          end + _pendingCueDelayMs,
        )) {
      return;
    }
    // 与 EPUB / 漫画 / galgame 同一口径（[countStudyChars]）。此前是裸
    // `runes.length`：标点空白照计、英文按字母计，同一列 study_segments.chars
    // 里三种口径混着相加，跨媒体的每日目标与热力图本身就不成立。
    final int chars = countStudyChars(_pendingCueText);
    if (chars > 0) {
      debugSubtitleChars += chars;
      // 字幕字数与观看时长记到**同一段**（同 uid 同一行），不再各自派生 dateKey。
      _clock.addChars(chars);
    }
  }

  /// 完成判定（播放中每个采样点 + 离开时各判一次，见 [shouldMarkCompleted]）。
  /// 位置 / 时长由调用方当场取好传入：离开时播放源可能已经摘掉。
  ///
  /// 返回的 future 连同**已经发起、还在途**的那次上报一起等：播放中越过 90% 由采样点发起
  /// 上报，随即离开时 [stop] 再判只会看到「报过了」，不等它就会关掉它正用着的客户端。
  Future<void> _checkCompletionAt(int? positionMs, int? durationMs) {
    if (shouldMarkCompleted(
      positionMs,
      durationMs,
      _episodeCompletionReported,
    )) {
      _episodeCompletionReported = true;
      _completionReport = Future.wait<void>(<Future<void>>[
        _completionReport,
        _reportCompletion(),
      ]);
    }
    return _completionReport;
  }

  Future<void> _completionReport = Future<void>.value();

  Future<void> _reportCompletion() async {
    try {
      await _onEpisodeCompleted?.call();
    } catch (e, st) {
      // fail-open：完成标记失败不阻塞播放 / 退出；下个 tick 再试。补
      // ErrorLogService.log 使 DB 写异常线上可诊断（fail_open_logging_guard）。
      ErrorLogService.instance.log('VideoWatchTracker.checkCompletion', e, st);
    }
  }
}
