/// 智能衔接的编排：盯着播放引擎「当前 → 下一首」这一处，两首都分析好了就请 native 选点，把方案交回引擎
/// （[MusicPlayerEngine.setSmartTransition]）。
///
/// 这里不写选点规则（在 native mix_plan.rs）、也不执行（在 music_crossfade.dart），只决定**什么时候
/// 分析什么**：
/// - 只在设置选了智能衔接、正在放、这一处真是边界（专辑相邻 / CUE 相接不碰）、输出能叠两路时才动；
/// - 只分析当前与下一首，离开就取消；分析不插队，全屏歌词动画要的先跑；
/// - 只要节拍与响度，绝不为它跑人声分离；
/// - 只管本机文件；太长的不分析；手机省电模式下只用已有的缓存。
///
/// 没有方案时引擎照常用固定长度交叉淡入，原因记在 [MusicSmartTransition.state]。
library;

import 'dart:async';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_service.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_target.dart';
import 'package:fushi/src/media/music/music_crossfade.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_signal_path.dart'
    show MusicOutputPlatform;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 两份分析结果 → 方案（[plan] 为 null 时 [state] 是原因）。
typedef MusicMixPlanner =
    Future<MusicMixOutcome> Function({
      required String fromPath,
      required String toPath,
      required Duration fromDuration,
      required Duration fallback,
    });

typedef MusicMixOutcome = ({
  MusicSmartTransitionState state,
  MusicMixPlan? plan,
});

/// 手机上超过这么长的歌不分析（解码 + 整首分析的内存与耗电不值得）；桌面到分析上限为止。
const Duration kMusicSmartTransitionMobileMaxLength = Duration(minutes: 12);

/// 纯函数：native 结果 → 方案 / 原因。
MusicMixOutcome musicMixOutcomeOf(FfcManaMixResult r) {
  final MusicMixTier? tier = switch (r.tier) {
    FfcManaMixTier.beatmatched => MusicMixTier.beatmatched,
    FfcManaMixTier.bar => MusicMixTier.bar,
    FfcManaMixTier.ownFade => MusicMixTier.ownFade,
    FfcManaMixTier.trim => MusicMixTier.trim,
    _ => null,
  };
  if (tier == null) {
    return (
      state: switch (r.reason) {
        FfcManaMixReason.tooShort ||
        FfcManaMixReason.tooLong => MusicSmartTransitionState.length,
        FfcManaMixReason.noPoint => MusicSmartTransitionState.noPoint,
        _ => MusicSmartTransitionState.failed,
      },
      plan: null,
    );
  }
  return (
    state: MusicSmartTransitionState.planned,
    plan: MusicMixPlan(
      tier: tier,
      exit: Duration(milliseconds: r.exitMs),
      entry: Duration(milliseconds: r.entryMs),
      overlap: Duration(milliseconds: r.overlapMs),
      fadeIn: Duration(milliseconds: r.fadeInMs),
      keepTail: r.keepTail,
    ),
  );
}

/// native 选点（读两份几百 KB 的结果文件，放后台 isolate）。
Future<MusicMixOutcome> planMusicMixNative({
  required String fromPath,
  required String toPath,
  required Duration fromDuration,
  required Duration fallback,
}) async {
  final int fromMs = fromDuration.inMilliseconds;
  final int fallbackMs = fallback.inMilliseconds;
  return musicMixOutcomeOf(
    await runIsolateWithRoots(
      () => FushiComputeMusicAnalysis.instance.planTransition(
        fromPath: fromPath,
        toPath: toPath,
        fromDurationMs: fromMs,
        fallbackMs: fallbackMs,
      ),
    ),
  );
}

/// 手机省电模式。问不到（平台不支持）当没开。
Future<bool> _systemPowerSave() async {
  if (!Platform.isAndroid && !Platform.isIOS) return false;
  try {
    return await Battery().isInBatterySaveMode;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// 一处正在处理的衔接。
class _Job {
  _Job(this.from, this.to, this.duration, this.fallback);

  final MusicPlayItem from;
  final MusicPlayItem to;

  /// 选点时用的前一首时长（播放器报的）。
  final Duration duration;
  final Duration fallback;

  ValueListenable<MusicAudioAnalysisSnapshot>? fromAnalysis;
  ValueListenable<MusicAudioAnalysisSnapshot>? toAnalysis;
  bool planning = false;
}

class MusicSmartTransitionController {
  MusicSmartTransitionController({
    required MusicPlayerEngine engine,
    required MusicOutputPlatform platform,
    MusicAudioAnalysisService? service,
    MusicMixPlanner planner = planMusicMixNative,
    Future<bool> Function() powerSave = _systemPowerSave,
  }) : _engine = engine,
       _platform = platform,
       _injectedService = service,
       _planner = planner,
       _powerSave = powerSave {
    _engine.addListener(_onEngine);
    _onEngine();
  }

  /// 播放器报的时长变动小于这么多不重新选点（与 native 的核对容差一致）。
  static const Duration _kDurationSlack = Duration(milliseconds: 100);

  final MusicPlayerEngine _engine;
  final MusicOutputPlatform _platform;
  final MusicAudioAnalysisService? _injectedService;
  final MusicMixPlanner _planner;
  final Future<bool> Function() _powerSave;

  MusicAudioAnalysisService get _service =>
      _injectedService ?? MusicAudioAnalysisService.instance;

  _Job? _job;
  int _seenRevision = -1;

  /// 向分析服务要过东西、还没放手。
  bool _holding = false;

  bool get _mobile =>
      _platform == MusicOutputPlatform.android ||
      _platform == MusicOutputPlatform.ios;

  void _onEngine() {
    // 只是位置往前走：与选点无关。
    if (_engine.stateRevision == _seenRevision) return;
    _seenRevision = _engine.stateRevision;
    final ({MusicPlayItem from, MusicPlayItem to})? pair =
        _engine.smartTransitionPair;
    final MusicOutputSettings settings = _engine.currentSettings;
    if (pair == null ||
        musicCrossfadeAvailability(settings, platform: _platform) !=
            MusicCrossfadeAvailability.available) {
      _drop();
      return;
    }
    // 没在放（恢复的会话、暂停着换歌）不为它开算；已经开始的留着。
    final Duration? duration = _engine.duration;
    final _Job? job = _job;
    if (job != null &&
        job.from == pair.from &&
        job.to == pair.to &&
        job.fallback == settings.crossfade &&
        duration != null &&
        (duration - job.duration).abs() <= _kDurationSlack) {
      return;
    }
    if (!_engine.isPlaying || duration == null) return;
    _detach();
    final _Job next = _Job(pair.from, pair.to, duration, settings.crossfade);
    _job = next;
    unawaited(_start(next));
  }

  Future<void> _start(_Job job) async {
    final MusicAudioAnalysisTarget? from = musicAudioAnalysisTargetOf(job.from);
    final MusicAudioAnalysisTarget? to = musicAudioAnalysisTargetOf(job.to);
    if (from == null || to == null) {
      _finish(job, MusicSmartTransitionState.notLocal);
      return;
    }
    final Duration longest = _mobile
        ? kMusicSmartTransitionMobileMaxLength
        : kMusicAnalysisMaxLength;
    final Duration? toLength = job.to.playbackDuration;
    if (job.duration > longest || (toLength != null && toLength > longest)) {
      _finish(job, MusicSmartTransitionState.length);
      return;
    }
    _publish(job, MusicSmartTransitionState.analyzing);
    if (await _powerSave()) {
      final bool cached =
          await _service.hasResult(from, MusicAnalysisDepth.rhythm) &&
          await _service.hasResult(to, MusicAnalysisDepth.rhythm);
      if (!cached) {
        _finish(job, MusicSmartTransitionState.powerSave);
        return;
      }
    }
    if (!identical(job, _job)) return;
    // 正在放的那首先分析（离它的歌尾更近）。
    final MusicAudioAnalysisService service = _service;
    _holding = true;
    job
      ..fromAnalysis = service.analyze(
        from,
        owner: this,
        urgent: false,
        depth: MusicAnalysisDepth.rhythm,
      )
      ..toAnalysis = service.analyze(
        to,
        owner: this,
        urgent: false,
        depth: MusicAnalysisDepth.rhythm,
      );
    service.retainOnly(this, <MusicAudioAnalysisTarget>{from, to});
    job.fromAnalysis!.addListener(_onAnalysis);
    job.toAnalysis!.addListener(_onAnalysis);
    _onAnalysis();
  }

  void _onAnalysis() {
    final _Job? job = _job;
    final MusicAudioAnalysisPhase? a = job?.fromAnalysis?.value.phase;
    final MusicAudioAnalysisPhase? b = job?.toAnalysis?.value.phase;
    if (job == null || a == null || b == null || job.planning) return;
    bool failed(MusicAudioAnalysisPhase p) =>
        p == MusicAudioAnalysisPhase.failed ||
        p == MusicAudioAnalysisPhase.unsupported;
    if (failed(a) || failed(b)) {
      _finish(job, MusicSmartTransitionState.failed);
      return;
    }
    if (a != MusicAudioAnalysisPhase.ready ||
        b != MusicAudioAnalysisPhase.ready) {
      return;
    }
    job.planning = true;
    unawaited(_plan(job));
  }

  Future<void> _plan(_Job job) async {
    try {
      final String? from = await _service.resultPath(
        musicAudioAnalysisTargetOf(job.from)!,
      );
      final String? to = await _service.resultPath(
        musicAudioAnalysisTargetOf(job.to)!,
      );
      if (!identical(job, _job)) return;
      if (from == null || to == null) {
        _finish(job, MusicSmartTransitionState.failed);
        return;
      }
      final MusicMixOutcome outcome = await _planner(
        fromPath: from,
        toPath: to,
        fromDuration: job.duration,
        fallback: job.fallback,
      );
      _finish(job, outcome.state, plan: outcome.plan);
    } on NativeCallException catch (e, st) {
      // 结果文件读不了（刚被清掉 / 正在重写）：这一处照普通交叉淡入。
      ErrorLogService.instance.log('MusicSmartTransition.plan', e, st);
      _finish(job, MusicSmartTransitionState.failed);
    }
  }

  void _finish(
    _Job job,
    MusicSmartTransitionState state, {
    MusicMixPlan? plan,
  }) {
    if (!identical(job, _job)) return;
    _detach(keepJob: true);
    _release();
    _publish(job, state, plan: plan);
  }

  void _publish(
    _Job job,
    MusicSmartTransitionState state, {
    MusicMixPlan? plan,
  }) => unawaited(
    _engine.setSmartTransition(
      MusicSmartTransition(
        fromUid: job.from.trackUid,
        toUid: job.to.trackUid,
        state: state,
        plan: plan,
      ),
    ),
  );

  /// 停止等分析结果；[keepJob] = 这一处已有结论，留着它免得重算。
  void _detach({bool keepJob = false}) {
    final _Job? job = _job;
    if (job == null) return;
    job.fromAnalysis?.removeListener(_onAnalysis);
    job.toAnalysis?.removeListener(_onAnalysis);
    job
      ..fromAnalysis = null
      ..toAnalysis = null;
    if (!keepJob) _job = null;
  }

  /// 不再需要任何分析：取消还没做完的。
  void _release() {
    if (!_holding) return;
    _holding = false;
    _service.retainOnly(this, const <MusicAudioAnalysisTarget>{});
  }

  /// 这一处不需要智能衔接（关了 / 换成无缝 / 停播）：取消分析、撤掉方案。
  void _drop() {
    _detach();
    _release();
    unawaited(_engine.setSmartTransition(null));
  }

  void dispose() {
    _engine.removeListener(_onEngine);
    _drop();
  }
}
