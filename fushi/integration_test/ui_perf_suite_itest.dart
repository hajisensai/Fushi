// UI 性能总测（profile 构建）：一次启动跑完「启动 / 切 tab / 静止 / 滚动 / 进详情页」，
// 结果写成 JSON，由 `tool/ui_perf.dart` 汇总、与基线构建交替对比、判定变好还是变差。
// 不要直接跑本文件，用（fushi/ 下）：
//   dart tool/ui_perf.dart run
//   dart tool/ui_perf.dart check --base=origin/develop
//
// 单个页面要深挖（timeline / CPU 采样）仍用各自的 `*_perf_itest.dart`；本文件只管「数字
// 稳定、场景齐、能前后对比」，所以测量期间不开任何剖析。
//
// 由环境变量控制：
//   FUSHI_PERF_PHASE       extract（从真实库只读抽数据集）| seed（灌库 + 逐页截图）|
//                          measure（量）
//   FUSHI_PERF_OUT         结果 JSON 路径
//   FUSHI_PERF_DATASET     数据集目录（helpers/real_library_fixture.dart，各构建共用）
//   FUSHI_PERF_DATA_ROOT   extract 用：安装版的数据根，只读
//   FUSHI_PERF_SPAWNED_AT  启动进程那一刻的 epoch 毫秒（算冷启动耗时）
import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart' show kProfileMode;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/media_collection_detail_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'helpers/real_library_fixture.dart';
import 'support/test_app_launcher.dart';

/// 每个 tab 回访几轮、详情页开几次（取中位数）。
const int _kRepeats = 3;
const double _kDpr = 1.5;

/// 一帧超过它算掉帧。固定 60 Hz 预算，不随显示器刷新率变，换机器数字口径不变。
const double _kJankMs = 1000 / 60;

/// 连续这么久没出帧算「落定」；有常驻动画的页面到 [_kSettleMaxMs] 为止。
const int _kSettleQuietMs = 200;
const int _kSettleMaxMs = 1000;
const int _kLoadMaxMs = 5000;

typedef _Window = ({String scenario, int start, int end, double? settleMs});

final List<FrameTiming> _frames = <FrameTiming>[];
final List<_Window> _windows = <_Window>[];

/// UI 线程被堵的区间：2 ms 定时器两跳之间超过 25 ms（Windows 定时器粒度约 15.6 ms）。
final List<({int start, int end})> _stalls = <({int start, int end})>[];
int _lastFrameAt = 0;

/// 静止窗口里「谁要的帧」：[SchedulerBinding.scheduleFrame] 的调用栈 → 次数。只在
/// 静止窗口内记，其余场景只多一次布尔判断。
class _ProbeBinding extends IntegrationTestWidgetsFlutterBinding {
  static Map<String, int>? sink;

  /// 图片解码：从请求到拿到首帧像素的区间。
  static final List<({int start, int end})> decodes =
      <({int start, int end})>[];
  static int decoding = 0;

  @override
  Future<Codec> instantiateImageCodecWithSize(
    ImmutableBuffer buffer, {
    TargetImageSizeCallback? getTargetSize,
  }) async => _TimedCodec(
    Timeline.now,
    await super.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: getTargetSize,
    ),
  );

  bool _drawing = false;
  bool _wanted = false;

  /// 测试框架每画完一帧都自己再要一帧（`LiveTestWidgetsFlutterBinding`，只有 benchmark
  /// 策略不要），app 静止时也会满速出帧。画的这段换成 benchmark 策略，app 自己在这期间
  /// 要的帧记下来、画完补要，出帧节奏就与正式版一样。
  @override
  void handleDrawFrame() {
    final LiveTestWidgetsFlutterBindingFramePolicy policy = framePolicy;
    framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmark;
    _drawing = true;
    try {
      super.handleDrawFrame();
    } finally {
      _drawing = false;
      framePolicy = policy;
    }
    if (_wanted) {
      _wanted = false;
      super.scheduleFrame();
    }
  }

  @override
  void scheduleFrame() {
    final Map<String, int>? to = sink;
    // hasScheduledFrame 时框架自己会忽略这次请求，不是它要来的帧。
    if (to != null && !hasScheduledFrame) {
      final String stack = StackTrace.current
          .toString()
          .split('\n')
          .where((String line) => line.startsWith('#'))
          .skip(1)
          .take(14)
          .map((String line) => line.replaceFirst(RegExp(r'^#\d+\s+'), ''))
          .join('\n');
      to[stack] = (to[stack] ?? 0) + 1;
    }
    if (_drawing) {
      _wanted = true;
      return;
    }
    super.scheduleFrame();
  }
}

class _TimedCodec implements Codec {
  _TimedCodec(this._start, this._codec);

  final int _start;
  final Codec _codec;
  bool _timed = false;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  void dispose() => _codec.dispose();

  @override
  Future<FrameInfo> getNextFrame() async {
    if (_timed) return _codec.getNextFrame();
    _timed = true;
    _ProbeBinding.decoding++;
    try {
      return await _codec.getNextFrame();
    } finally {
      _ProbeBinding.decoding--;
      _ProbeBinding.decodes.add((start: _start, end: Timeline.now));
    }
  }
}

final Map<String, Map<String, int>> _idleSources = <String, Map<String, int>>{};

String _env(String name) => Platform.environment[name] ?? '';

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  _ProbeBinding();
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('ui perf suite', (WidgetTester tester) async {
    final Map<String, Object?> result = <String, Object?>{};
    try {
      switch (_env('FUSHI_PERF_PHASE')) {
        case 'extract':
          result['extracted'] = await extractRealLibrary(
            dataRoot: _env('FUSHI_PERF_DATA_ROOT'),
            out: _env('FUSHI_PERF_DATASET'),
          );
        case 'seed':
          await _seedPhase(binding, tester);
        case 'measure':
          await _measurePhase(binding, tester, result);
        case final String other:
          throw StateError('FUSHI_PERF_PHASE=$other');
      }
    } catch (error, stack) {
      result['error'] = '$error\n$stack';
    }
    // 没人接的异常不会让上面抛出，但说明 app 没在正常工作，数字不可用。
    final Iterable<String> uncaught = binding.failureMethodsDetails.map(
      (failure) => '${failure.details}',
    );
    if (uncaught.isNotEmpty) result['error'] ??= uncaught.join('\n');
    // 先写临时文件再改名：编排端看到文件就一定是完整的，随后结束本进程。
    final File out = File(_env('FUSHI_PERF_OUT'));
    final File partial = File('${out.path}.part');
    await partial.writeAsString(jsonEncode(result), flush: true);
    await partial.rename(out.path);
  }, timeout: Timeout.none);
}

Future<AppModel> _launch(
  IntegrationTestWidgetsFlutterBinding binding,
  WidgetTester tester,
) async {
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  SchedulerBinding.instance.addTimingsCallback(_frames.addAll);
  SchedulerBinding.instance.addPersistentFrameCallback(
    (_) => _lastFrameAt = Timeline.now,
  );
  await launchFushiTestApp();
  final Stopwatch waited = Stopwatch()..start();
  while (find.byType(HomePage).evaluate().isEmpty) {
    if (waited.elapsed > const Duration(seconds: 90)) {
      throw StateError('home page did not appear within 90 s');
    }
    await _wait(20);
  }
  return readyAppModel(tester);
}

// ---------------------------------------------------------------- 测量

Future<void> _measurePhase(
  IntegrationTestWidgetsFlutterBinding binding,
  WidgetTester tester,
  Map<String, Object?> result,
) async {
  final int launchedAt = Timeline.now;
  final AppModel appModel = await _launch(binding, tester);
  final int homeEpochMs = DateTime.now().millisecondsSinceEpoch;
  final int spawnedAt = int.parse(_env('FUSHI_PERF_SPAWNED_AT'));

  int lastBeat = Timeline.now;
  final Timer watchdog = Timer.periodic(const Duration(milliseconds: 2), (_) {
    final int now = Timeline.now;
    if (now - lastBeat > 25000) _stalls.add((start: lastBeat, end: now));
    lastBeat = now;
  });

  // 启动后头 4 秒：首页首次铺开 + 启动期后台活。
  await _wait(4000);
  _windows.add((
    scenario: 'startup',
    start: launchedAt,
    end: Timeline.now,
    settleMs: null,
  ));
  tester.view.devicePixelRatio = _kDpr;
  await _settle(Timeline.now);

  final List<HomeTab> tabs = homeActiveTabs(appModel.moduleVisibility);
  // 从最后一个 tab 出发，第一轮每个 tab 都是真的切换（首页已挂载，记作回访）。
  for (final HomeTab tab in tabs) {
    if (tab == HomeTab.home) continue;
    await _action('tab-first/${tab.name}', () {
      homeShellTabNotifier.value = tab;
    });
  }
  await _openVideoSeries(tester);
  for (int round = 0; round < _kRepeats; round++) {
    for (final HomeTab tab in tabs) {
      await _action('tab-revisit/${tab.name}', () {
        homeShellTabNotifier.value = tab;
      });
      if (round == _kRepeats - 1) {
        // 静止 1 秒：没有操作时本不该出帧。
        final int start = Timeline.now;
        _ProbeBinding.sink = _idleSources[tab.name] = <String, int>{};
        await _wait(1000);
        _ProbeBinding.sink = null;
        _windows.add((
          scenario: 'idle/${tab.name}',
          start: start,
          end: Timeline.now,
          settleMs: null,
        ));
      }
    }
  }

  await _scrollScenarios(tester, tabs);
  await _detailScenario(tester, appModel);

  // FrameTiming 在 profile 下成批上报，等最后一批。
  await _wait(1200);
  watchdog.cancel();

  final Map<String, List<Map<String, double>>> samples =
      <String, List<Map<String, double>>>{};
  for (final _Window w in _windows) {
    (samples[w.scenario] ??= <Map<String, double>>[]).add(_metricsOf(w));
  }
  final Map<String, Map<String, double>> scenarios =
      <String, Map<String, double>>{
        for (final MapEntry<String, List<Map<String, double>>> e
            in samples.entries)
          e.key: <String, double>{
            for (final String metric in e.value.first.keys)
              metric: _median(<double>[
                for (final Map<String, double> s in e.value) s[metric]!,
              ]),
          },
      };
  scenarios['startup']!['homeMs'] = (homeEpochMs - spawnedAt).toDouble();
  result.addAll(<String, Object?>{
    'profile': kProfileMode,
    'physicalWidth': tester.view.physicalSize.width,
    'physicalHeight': tester.view.physicalSize.height,
    'refreshRate': tester.view.display.refreshRate,
    'scenarios': scenarios,
    'idleFrameSources': _idleSources,
  });
}

/// 视频页默认的「首页」分区只有看过的内容；切到「系列」才是海报墙。页面保活，切一次
/// 整轮有效。
Future<void> _openVideoSeries(WidgetTester tester) async {
  homeShellTabNotifier.value = HomeTab.video;
  final Finder nav = find
      .byType(FushiAdjustableSegmented<VideoLibrarySection>)
      .hitTestable();
  for (int i = 0; i < 100 && nav.evaluate().isEmpty; i++) {
    await _wait(50);
  }
  tester
      .widget<FushiAdjustableSegmented<VideoLibrarySection>>(nav.first)
      .onChanged(VideoLibrarySection.series);
  await _settle(Timeline.now);
}

/// 主页必须在最上层：被弹窗盖住时切页和滚动量到的都不是页面本身。
void _requireHomeOnTop() {
  final Element home = find.byType(HomePage).evaluate().first;
  if (!(ModalRoute.of(home)?.isCurrent ?? true)) {
    throw StateError('home page is covered by another route');
  }
}

/// 做一个操作，量到画面落定为止。
Future<void> _action(String scenario, void Function() act) async {
  final int start = Timeline.now;
  act();
  final int settledAt = await _settle(start);
  _windows.add((
    scenario: scenario,
    start: start,
    end: Timeline.now,
    settleMs: (settledAt - start) / 1000,
  ));
}

/// 等到 [_kSettleQuietMs] 没有新帧、也没有图片在解码；返回最后一帧开始的时刻。图片还在
/// 出就继续等（到 [_kLoadMaxMs]），否则「封面多久出齐」会被截断。
Future<int> _settle(int start) async {
  while (true) {
    await _wait(20);
    final int now = Timeline.now;
    final int lastDecode = _ProbeBinding.decodes.isEmpty
        ? 0
        : _ProbeBinding.decodes.last.end;
    if (now - start < _kLoadMaxMs * 1000 &&
        (_ProbeBinding.decoding > 0 ||
            now - lastDecode < _kSettleQuietMs * 1000)) {
      continue;
    }
    final int last = _lastFrameAt > start ? _lastFrameAt : start;
    if (now - last >= _kSettleQuietMs * 1000) return last;
    if (now - start >= _kSettleMaxMs * 1000) return last;
  }
}

Future<void> _scrollScenarios(WidgetTester tester, List<HomeTab> tabs) async {
  final TestPointer mouse = TestPointer(1, PointerDeviceKind.mouse);
  for (final HomeTab tab in <HomeTab>[
    HomeTab.home,
    HomeTab.books,
    HomeTab.manga,
    HomeTab.video,
    HomeTab.music,
    HomeTab.settings,
  ]) {
    if (!tabs.contains(tab)) continue;
    homeShellTabNotifier.value = tab;
    await _settle(Timeline.now);
    _requireHomeOnTop();
    final ({Offset at, ScrollPosition position})? target = _scrollTarget(
      tester,
    );
    // 内容一屏放得下的页面没有滚动场景；基线有而现在没有时由对比报告列为「量不到」。
    if (target == null) continue;
    final Offset at = target.at;
    await tester.sendEventToBinding(mouse.hover(at));
    await _wait(200);
    // 走根部 SmoothWheelScrollScope 的补间，与真实滚轮同一条路径。第一趟是冷的
    // （封面首次解码），与第二趟分开记。
    for (final String pass in <String>['cold', 'warm']) {
      final int start = Timeline.now;
      final double from = target.position.pixels;
      for (final double dy in <double>[120, -120]) {
        for (int notch = 0; notch < 8; notch++) {
          await tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));
          await _wait(90);
        }
        if (dy > 0 && target.position.pixels <= from) {
          throw StateError('wheel did not scroll ${tab.name}');
        }
      }
      await _wait(200);
      _windows.add((
        scenario: 'scroll-$pass/${tab.name}',
        start: start,
        end: Timeline.now,
        settleMs: null,
      ));
    }
    await tester.sendEventToBinding(mouse.hover(Offset.zero));
  }
}

/// 指针下可命中的最大纵向滚动区中心。
({Offset at, ScrollPosition position})? _scrollTarget(WidgetTester tester) {
  ({Offset at, ScrollPosition position})? best;
  double bestArea = 0;
  for (final Element e in find.byType(Scrollable).evaluate()) {
    final ScrollableState state =
        (e as StatefulElement).state as ScrollableState;
    if (state.axisDirection != AxisDirection.down) continue;
    if (!state.position.hasContentDimensions) continue;
    if (state.position.maxScrollExtent <= 0) continue;
    final RenderBox? box = e.renderObject as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) continue;
    final Offset center = box.localToGlobal(box.size.center(Offset.zero));
    final HitTestResult hit = tester.hitTestOnBinding(center);
    if (!hit.path.any((HitTestEntry entry) => entry.target == box)) continue;
    final double area = box.size.width * box.size.height;
    if (area > bestArea) {
      bestArea = area;
      best = (at: center, position: state.position);
    }
  }
  return best;
}

Future<void> _detailScenario(WidgetTester tester, AppModel appModel) async {
  final FushiDatabase db = appModel.database;
  // 集数最多的视频合集：详情页最重的那种。
  final int id =
      (await db
              .customSelect(
                'SELECT collection_id AS id FROM media_collection_items '
                "WHERE media_type = 'video' GROUP BY collection_id "
                'ORDER BY COUNT(*) DESC, collection_id LIMIT 1',
              )
              .getSingle())
          .read<int>('id');
  final MediaCollectionRow collection = (await db.getMediaCollectionById(id))!;
  final VideoBookRepository repo = VideoBookRepository(db);
  final NavigatorState nav = tester.state<NavigatorState>(
    find.byType(Navigator).first,
  );
  homeShellTabNotifier.value = HomeTab.video;
  await _settle(Timeline.now);
  for (int i = 0; i < _kRepeats; i++) {
    await _action('detail-open/video-collection', () {
      unawaited(
        nav.push<void>(
          adaptivePageRoute<void>(
            context: nav.context,
            builder: (_) => MediaCollectionDetailPage(
              database: db,
              collection: collection,
              loadEpisodes: () => loadCollectionEpisodeSlots(
                repository: repo,
                collectionId: collection.id,
              ),
              onOpenEpisode: (_) {},
              onChanged: () {},
            ),
          ),
        ),
      );
    });
    await _action('detail-close/video-collection', nav.pop);
  }
}

Map<String, double> _metricsOf(_Window w) {
  final List<double> build = <double>[];
  final List<double> raster = <double>[];
  int jank = 0;
  for (final FrameTiming t in _frames) {
    final int at = t.timestampInMicroseconds(FramePhase.vsyncStart);
    if (at < w.start || at > w.end) continue;
    final double b = t.buildDuration.inMicroseconds / 1000;
    final double r = t.rasterDuration.inMicroseconds / 1000;
    build.add(b);
    raster.add(r);
    if (b > _kJankMs || r > _kJankMs) jank++;
  }
  build.sort();
  raster.sort();
  double stall = 0;
  for (final ({int start, int end}) s in _stalls) {
    if (s.end < w.start || s.start > w.end) continue;
    final double ms = (s.end - s.start) / 1000;
    if (ms > stall) stall = ms;
  }
  final List<double> decode = <double>[];
  int lastDecode = w.start;
  for (final ({int start, int end}) d in _ProbeBinding.decodes) {
    if (d.start < w.start || d.start > w.end) continue;
    decode.add((d.end - d.start) / 1000);
    if (d.end > lastDecode) lastDecode = d.end;
  }
  decode.sort();
  double sum(List<double> v) => v.fold(0, (double a, double b) => a + b);
  return <String, double>{
    'frames': build.length.toDouble(),
    'jankFrames': jank.toDouble(),
    'buildP90': _pct(build, .9),
    'buildMax': _pct(build, 1),
    'buildTotal': sum(build),
    'rasterP90': _pct(raster, .9),
    'rasterMax': _pct(raster, 1),
    'rasterTotal': sum(raster),
    'stallMax': stall,
    'decodes': decode.length.toDouble(),
    'decodeP90': _pct(decode, .9),
    // 操作到最后一张图解码完：封面多久出齐。
    if (w.settleMs != null) 'imagesMs': (lastDecode - w.start) / 1000,
    if (w.settleMs != null) 'settleMs': w.settleMs!,
  };
}

double _pct(List<double> sorted, double p) =>
    sorted.isEmpty ? 0 : sorted[((sorted.length - 1) * p).round()];

double _median(List<double> values) {
  final List<double> v = <double>[...values]..sort();
  final int mid = v.length ~/ 2;
  return v.length.isOdd ? v[mid] : (v[mid - 1] + v[mid]) / 2;
}

// ---------------------------------------------------------------- 灌库

Future<void> _seedPhase(
  IntegrationTestWidgetsFlutterBinding binding,
  WidgetTester tester,
) async {
  await installRealLibrary(_env('FUSHI_PERF_DATASET'));
  final AppModel appModel = await _launch(binding, tester);
  // 逐页截图：核对量的是有内容的页面，不是空态。顺带让首次入库才做的一次性活（内嵌封面
  // 提取、取色）在测量之前做完。
  tester.view.devicePixelRatio = _kDpr;
  await _openVideoSeries(tester);
  for (final HomeTab tab in homeActiveTabs(appModel.moduleVisibility)) {
    homeShellTabNotifier.value = tab;
    await _wait(3000);
    _requireHomeOnTop();
    await captureFlutterFrame(tester, 'tab-${tab.name}', settle: false);
  }
}
