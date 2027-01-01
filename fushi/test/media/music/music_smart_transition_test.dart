import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_service.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/music/music_smart_transition.dart';
import 'package:fushi/src/pages/implementations/music/music_signal_path_panel.dart'
    show musicSmartTransitionLabel;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_compute/fushi_compute.dart';

/// 智能衔接的编排：什么时候分析、分析谁、方案怎么到后端。选点规则的测试在 native
/// （mix_plan.rs），执行的测试在 music_crossfade_test.dart。
class _FakeService implements MusicAudioAnalysisService {
  final Map<String, ValueNotifier<MusicAudioAnalysisSnapshot>> tracks =
      <String, ValueNotifier<MusicAudioAnalysisSnapshot>>{};
  final List<String> requested = <String>[];
  Set<String> kept = <String>{};
  bool cached = false;

  void ready(String uid) => tracks[uid]!.value =
      const MusicAudioAnalysisSnapshot(phase: MusicAudioAnalysisPhase.ready);

  @override
  ValueListenable<MusicAudioAnalysisSnapshot> analyze(
    MusicAudioAnalysisTarget target, {
    required Object owner,
    bool urgent = true,
    MusicAnalysisDepth depth = MusicAnalysisDepth.full,
  }) {
    expect(depth, MusicAnalysisDepth.rhythm, reason: '不为衔接跑分离');
    expect(urgent, isFalse, reason: '不抢全屏歌词动画的');
    requested.add(target.trackUid);
    return tracks[target
        .trackUid] ??= ValueNotifier<MusicAudioAnalysisSnapshot>(
      const MusicAudioAnalysisSnapshot(phase: MusicAudioAnalysisPhase.queued),
    );
  }

  @override
  void retainOnly(Object owner, Set<MusicAudioAnalysisTarget> keep) => kept =
      <String>{for (final MusicAudioAnalysisTarget t in keep) t.trackUid};

  @override
  Future<String?> resultPath(MusicAudioAnalysisTarget target) async =>
      '/r/${target.trackUid}.fma';

  @override
  Future<bool> hasResult(
    MusicAudioAnalysisTarget target,
    MusicAnalysisDepth depth,
  ) async => cached;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend implements MusicOutputBackend {
  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);
  final List<MusicTransition> sent = <MusicTransition>[];

  @override
  Stream<MusicBackendEvent> get events => controller.stream;
  @override
  Future<void> applySettings(MusicOutputSettings settings) async {}
  @override
  Future<void> openPair(
    MusicPlayItem current,
    MusicPlayItem? next, {
    required bool play,
    MusicTransition transition = MusicTransition.gapless,
    Duration startAt = Duration.zero,
  }) async => sent.add(transition);
  @override
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  }) async => sent.add(transition);
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setAbLoop(Duration? a, Duration? b) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() => controller.close();
  @override
  Future<MusicSignalPathSnapshot?> readSignalPath() async => null;
  @override
  Future<List<MusicAudioDevice>> listAudioDevices() async =>
      const <MusicAudioDevice>[];
}

MusicPlayItem _item(
  String uid, {
  String? album,
  int? track,
  String? path,
  int durationMs = 200000,
}) => MusicPlayItem(
  trackUid: uid,
  path: path ?? '/m/$uid.flac',
  title: uid,
  albumUid: album,
  discNo: 1,
  trackNo: track,
  durationMs: durationMs,
);

const MusicMixPlan _plan = MusicMixPlan(
  tier: MusicMixTier.bar,
  exit: Duration(seconds: 190),
  entry: Duration(seconds: 1),
  overlap: Duration(seconds: 4),
  fadeIn: Duration(seconds: 1),
  keepTail: false,
);

Future<void> _settle() async {
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  // 面板文案读界面语言。
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Backend backend;
  late _FakeService service;
  late MusicPlayerEngine engine;
  late MusicOutputSettings settings;
  late List<(String, String, Duration)> planned;
  late MusicMixOutcome outcome;
  late bool powerSave;
  MusicSmartTransitionController? controller;

  setUp(() {
    backend = _Backend();
    service = _FakeService();
    settings = const MusicOutputSettings(
      gapless: true,
      replayGain: MusicReplayGainMode.off,
      crossfade: Duration(seconds: 4),
      crossfadeContinuous: true,
      smartTransition: true,
    );
    planned = <(String, String, Duration)>[];
    outcome = (state: MusicSmartTransitionState.planned, plan: _plan);
    powerSave = false;
    engine = MusicPlayerEngine(
      backendFactory: () => backend,
      replayGainEnabled: () => false,
      baseSettings: () => settings,
    );
  });
  tearDown(() {
    controller?.dispose();
    controller = null;
    engine.dispose();
  });

  void attach([MusicOutputPlatform platform = MusicOutputPlatform.windows]) =>
      controller = MusicSmartTransitionController(
        engine: engine,
        platform: platform,
        service: service,
        powerSave: () async => powerSave,
        planner:
            ({
              required String fromPath,
              required String toPath,
              required Duration fromDuration,
              required Duration fallback,
            }) async {
              planned.add((fromPath, toPath, fromDuration));
              return outcome;
            },
      );

  Future<void> start(List<MusicPlayItem> items, {int? durationMs}) async {
    await engine.playQueue(items);
    backend.controller.add(const MusicBackendPlaying(true));
    backend.controller.add(
      MusicBackendPosition(
        const Duration(seconds: 1),
        Duration(milliseconds: durationMs ?? items.first.durationMs!),
      ),
    );
    await _settle();
  }

  test('两首都分析好 → 选点 → 下一首按方案重排', () async {
    attach();
    await start(<MusicPlayItem>[_item('a'), _item('b'), _item('c')]);
    expect(service.requested, <String>['a', 'b']);
    expect(service.kept, <String>{'a', 'b'});
    expect(engine.smartTransition?.state, MusicSmartTransitionState.analyzing);
    expect(backend.sent.last, MusicTransition.crossfade);
    service.ready('a');
    await _settle();
    expect(planned, isEmpty);
    service.ready('b');
    await _settle();
    expect(planned.single, (
      '/r/a.fma',
      '/r/b.fma',
      const Duration(seconds: 200),
    ));
    expect(backend.sent.last, const MusicTransition.planned(_plan));
    expect(service.kept, isEmpty, reason: '用完就放手');
    // 位置往前走不重新选点。
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 2), Duration(seconds: 200)),
    );
    await _settle();
    expect(planned, hasLength(1));
  });

  test('换到下一首：进度从进入点起，接着为新的一处分析', () async {
    attach();
    await start(<MusicPlayItem>[_item('a'), _item('b'), _item('c')]);
    service
      ..ready('a')
      ..ready('b');
    await _settle();
    backend.controller.add(
      const MusicBackendAdvanced('b', Duration(seconds: 1)),
    );
    await _settle();
    expect(engine.current?.trackUid, 'b');
    expect(engine.position, const Duration(seconds: 1));
    expect(engine.smartTransition?.plan, isNull, reason: '上一处的方案不能用在这一处');
    expect(service.kept, <String>{'b', 'c'});
  });

  test('专辑相邻曲目保持无缝：不分析（「连续曲目也淡入」开着也一样）', () async {
    attach();
    await start(<MusicPlayItem>[
      _item('a1', album: 'A', track: 1),
      _item('a2', album: 'A', track: 2),
    ]);
    expect(service.requested, isEmpty);
    expect(engine.smartTransition, isNull);
    expect(backend.sent.last, MusicTransition.gapless);
  });

  test('关着 / 只选交叉淡入 / 独占：不分析；改成智能衔接后立刻开始，改回去撤掉', () async {
    settings = settings.copyWith(smartTransition: false);
    attach();
    await start(<MusicPlayItem>[_item('a'), _item('b')]);
    expect(service.requested, isEmpty);
    settings = settings.copyWith(smartTransition: true, exclusive: true);
    await engine.reapplySettings();
    await _settle();
    expect(service.requested, isEmpty);
    settings = settings.copyWith(exclusive: false);
    await engine.reapplySettings();
    await _settle();
    expect(service.requested, <String>['a', 'b']);
    service
      ..ready('a')
      ..ready('b');
    await _settle();
    expect(backend.sent.last.plan, _plan);
    settings = settings.copyWith(smartTransition: false);
    await engine.reapplySettings();
    await _settle();
    expect(engine.smartTransition, isNull);
    expect(backend.sent.last, MusicTransition.crossfade);
  });

  test('没在放不开算；单曲循环不算', () async {
    attach();
    await engine.playQueue(<MusicPlayItem>[_item('a'), _item('b')]);
    backend.controller.add(const MusicBackendPlaying(false));
    await _settle();
    service.requested.clear();
    await engine.setRepeatMode(MusicRepeatMode.one);
    backend.controller.add(const MusicBackendPlaying(true));
    await _settle();
    expect(service.requested, isEmpty);
    expect(engine.smartTransition, isNull);
  });

  test('在线曲目 / 太长 / 分析失败 / 没有合适的点：普通淡入并记下原因', () async {
    attach();
    await start(<MusicPlayItem>[
      _item('a'),
      _item('b', path: 'https://example.com/b.flac'),
    ]);
    expect(engine.smartTransition?.state, MusicSmartTransitionState.notLocal);

    await start(<MusicPlayItem>[_item('l', durationMs: 1500000), _item('b')]);
    expect(engine.smartTransition?.state, MusicSmartTransitionState.length);
    expect(service.requested, isEmpty);

    await start(<MusicPlayItem>[_item('c'), _item('d')]);
    service.tracks['d']!.value = const MusicAudioAnalysisSnapshot(
      phase: MusicAudioAnalysisPhase.failed,
    );
    await _settle();
    expect(engine.smartTransition?.state, MusicSmartTransitionState.failed);
    expect(backend.sent.last, MusicTransition.crossfade);

    outcome = (state: MusicSmartTransitionState.noPoint, plan: null);
    await start(<MusicPlayItem>[_item('e'), _item('f')]);
    service
      ..ready('e')
      ..ready('f');
    await _settle();
    expect(engine.smartTransition?.state, MusicSmartTransitionState.noPoint);
    expect(backend.sent.last, MusicTransition.crossfade);
  });

  test('手机：超过 12 分钟不分析；省电模式只用已有结果', () async {
    attach(MusicOutputPlatform.android);
    await start(<MusicPlayItem>[_item('l', durationMs: 780000), _item('b')]);
    expect(engine.smartTransition?.state, MusicSmartTransitionState.length);
    powerSave = true;
    await start(<MusicPlayItem>[_item('a'), _item('b')]);
    expect(engine.smartTransition?.state, MusicSmartTransitionState.powerSave);
    expect(service.requested, isEmpty);
    service.cached = true;
    await start(<MusicPlayItem>[_item('c'), _item('d')]);
    expect(service.requested, <String>['c', 'd']);
  });

  test('播放器后来报的时长不一样：重新选点', () async {
    attach();
    await start(<MusicPlayItem>[_item('a'), _item('b')]);
    service
      ..ready('a')
      ..ready('b');
    await _settle();
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 3), Duration(seconds: 198)),
    );
    await _settle();
    expect(planned.last.$3, const Duration(seconds: 198));
    expect(planned, hasLength(2));
  });

  test('native 结果 → 方案 / 原因；面板文案每种都有', () {
    FfcManaMixResult r(int tier, int reason) => (
      tier: tier,
      reason: reason,
      exitMs: 190000,
      entryMs: 1000,
      overlapMs: 4000,
      fadeInMs: 1000,
      keepTail: false,
    );
    expect(musicMixOutcomeOf(r(FfcManaMixTier.bar, 0)).plan, _plan);
    expect(
      musicMixOutcomeOf(
        r(FfcManaMixTier.plain, FfcManaMixReason.noPoint),
      ).state,
      MusicSmartTransitionState.noPoint,
    );
    expect(
      musicMixOutcomeOf(
        r(FfcManaMixTier.plain, FfcManaMixReason.durationMismatch),
      ).state,
      MusicSmartTransitionState.failed,
    );
    LocaleSettings.setLocale(AppLocale.en);
    expect(musicSmartTransitionLabel(null), isNull);
    expect(<String?>{
      for (final MusicMixTier tier in MusicMixTier.values)
        musicSmartTransitionLabel(
          MusicSmartTransition(
            fromUid: 'a',
            toUid: 'b',
            state: MusicSmartTransitionState.planned,
            plan: MusicMixPlan(
              tier: tier,
              exit: Duration.zero,
              entry: Duration.zero,
              overlap: Duration.zero,
              fadeIn: Duration.zero,
              keepTail: false,
            ),
          ),
        ),
    }, hasLength(MusicMixTier.values.length));
  });
}
