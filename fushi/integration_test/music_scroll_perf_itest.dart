// 音乐页「边播放边滚轮滚动」帧时探针（BUG-5618）。
//
// 复现用户现场：Windows 桌面、200% 缩放、曲库几百张专辑（一半只有内嵌封面），
// 一首歌在放（底部播放条常驻、mpv 按真实频率报位置），指针停在专辑墙上，鼠标滚轮
// 一档一档连拨——与真实滚轮同一条路径（根部 `SmoothWheelScrollScope` 的补间）。
//
// 每一轮：往下连拨 [_kNotchesPerBurst] 档（每档间隔 [_kNotchGapMs] ms）× [_kBursts]
// 组、组间停 [_kBurstGapMs] ms，再同样拨回来。一档 = Windows「每次滚动 3 行」的
// 100 物理 px，交给 [PointerScrollEvent] 的是 100 / DPR 逻辑 px。记：
//   - 引擎 [FrameTiming] 的 build / raster p50 / p90 / p99 / max；
//   - 超预算帧（build 或 raster 任一段超过一个 60 Hz 帧 16.7 ms）占比，另报 8.3 ms
//     （120 Hz）一档；
//   - 期间播放引擎通知次数（位置采样频率）、数据库表更新次数（应为 0，非 0 说明有
//     后台扫描 / 刮削在写库，这一轮作废）。
// 第 0 轮是冷的（封面首次读文件、解码、取色）；之后几轮在同一段里来回，是热的。
// 最后再跑一轮带 widget 级 build / layout / paint 事件的 VM timeline（帧时被事件
// 放大，不进对比表），按线程汇总 self 时间最多的事件，定位剩下的热点。
// 结果以 `[music-perf]` 前缀打进日志，同时写到 `<FUSHI_TEST_ROOT>/music_scroll_perf.txt`，
// timeline 原始事件写到 `<FUSHI_TEST_ROOT>/music_scroll_perf_trace.json`。
//
// 曲库：`MUSIC_PERF_LIB=<目录>`（默认 `<FUSHI_TEST_ROOT>/music-perf-lib`）。目录为空或
// 不存在时按 `helpers/music_perf_library.dart` 造一份合成曲库（240 张专辑、约 2400 首，
// 首次约 1 分钟），之后复用；目录里已有不是本探针造的内容时当真实曲库直接扫。
//
// 跑法（profile 才有可信的 build 段；离屏、不抢焦点、数据根隔离）：
//   FLUTTER_ROOT=D:\flutter_sdk\flutter_3.50.0
//   FUSHI_TEST_WINDOW_RECT=-32000,-32000,2880,1800
//   MUSIC_PERF_LIB=D:\hibiki-tmp\music-perf-lib
//   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass
//     -File tool/run_windows_itest.ps1 -Mode profile
//     integration_test/music_scroll_perf_itest.dart
// 可选 `MUSIC_PERF_ROUNDS=4`（含冷的第 0 轮）、`MUSIC_PERF_TRACE=false`（不跑 timeline 轮）、
// `MUSIC_PERF_DPR=2`、`MUSIC_PERF_PLAY=false`（不放歌，对照用）。每轮核对开头打印的
// window 尺寸，与 FUSHI_TEST_WINDOW_RECT 对不上的那次作废。
import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/foundation.dart'
    show FlutterExceptionHandler, kProfileMode, kReleaseMode;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_library_scanner.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/startup/test_environment.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:vm_service/vm_service.dart' as vm;

import 'helpers/library_fixture.dart';
import 'helpers/music_perf_library.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _tag = '[music-perf]';

String _env(String name, String fallback) {
  final String v = Platform.environment[name] ?? '';
  return v.isEmpty ? fallback : v;
}

final int _kRounds = int.parse(_env('MUSIC_PERF_ROUNDS', '4'));
final bool _kTrace = _env('MUSIC_PERF_TRACE', 'true') == 'true';
final bool _kPlay = _env('MUSIC_PERF_PLAY', 'true') == 'true';
final double _kDpr = double.parse(_env('MUSIC_PERF_DPR', '2'));

const int _kNotchesPerBurst = 10;
const int _kBursts = 4;
const int _kNotchGapMs = 40;
const int _kBurstGapMs = 250;

/// 一个 60 Hz 帧 / 一个 120 Hz 帧。
const double _kBudgetMs = 1000 / 60;
const double _kBudget120Ms = 1000 / 120;

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

final StringBuffer _report = StringBuffer();

void _log(String line) {
  debugPrint('$_tag $line');
  _report.writeln(line);
}

String _f(double v) => v.toStringAsFixed(2);

double _pct(List<double> sorted, double p) => sorted.isEmpty
    ? 0
    : sorted[((sorted.length - 1) * p).round().clamp(0, sorted.length - 1)];

/// 一轮的统计（汇总表用）。
class _RoundStats {
  _RoundStats(this.label);
  final String label;
  int frames = 0;
  List<double> build = const <double>[];
  List<double> raster = const <double>[];
  int over = 0;
  int over120 = 0;
  int engineNotifies = 0;
  int dbUpdates = 0;

  String get line =>
      '$label | $frames | ${_f(_pct(build, .5))} / ${_f(_pct(build, .9))} / '
      '${_f(_pct(build, .99))} / ${_f(build.isEmpty ? 0 : build.last)} | '
      '${_f(_pct(raster, .5))} / ${_f(_pct(raster, .9))} / '
      '${_f(_pct(raster, .99))} / ${_f(raster.isEmpty ? 0 : raster.last)} | '
      '$over (${(frames == 0 ? 0 : over * 100 / frames).toStringAsFixed(1)}%) | '
      '$over120 (${(frames == 0 ? 0 : over120 * 100 / frames).toStringAsFixed(1)}%) | '
      '$engineNotifies | $dbUpdates';
}

final List<_RoundStats> _rounds = <_RoundStats>[];
final List<FrameTiming> _timings = <FrameTiming>[];

/// 指针落点：指针下可命中的最大纵向滚动区（专辑墙）的中心。
Offset? _pickPointerTarget(WidgetTester tester) {
  Offset? best;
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
      best = center;
    }
  }
  return best;
}

/// 指针下最大纵向滚动区的可滚范围（判专辑墙是否已经列出来）。
double _wallExtent(WidgetTester tester) {
  double best = 0;
  for (final Element e in find.byType(Scrollable).evaluate()) {
    final ScrollableState state =
        (e as StatefulElement).state as ScrollableState;
    if (state.axisDirection != AxisDirection.down) continue;
    if (!state.position.hasContentDimensions) continue;
    if (state.position.maxScrollExtent > best) {
      best = state.position.maxScrollExtent;
    }
  }
  return best;
}

/// 一轮滚动：往下 [_kBursts] 组、再往上 [_kBursts] 组。
Future<void> _scrollPattern(WidgetTester tester, TestPointer mouse) async {
  final double notch = 100 / _kDpr;
  for (final double dy in <double>[notch, -notch]) {
    for (int b = 0; b < _kBursts; b++) {
      for (int n = 0; n < _kNotchesPerBurst; n++) {
        await tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));
        await _wait(_kNotchGapMs);
      }
      await _wait(_kBurstGapMs);
    }
  }
  // 最后一档的补间 + 收尾帧。
  await _wait(600);
}

Future<_RoundStats> _round(
  WidgetTester tester,
  TestPointer mouse,
  AppModel appModel,
  String label,
) async {
  final _RoundStats s = _RoundStats(label);
  int notifies = 0;
  void onEngine() => notifies++;
  final MusicPlayerEngine engine = appModel.musicHost.musicSession.engine;
  engine.addListener(onEngine);
  int db = 0;
  final StreamSubscription<Set<TableUpdate>> dbSub = appModel.database
      .tableUpdates()
      .listen((Set<TableUpdate> _) => db++);
  final int t0 = Timeline.now;
  await _scrollPattern(tester, mouse);
  final int t1 = Timeline.now;
  engine.removeListener(onEngine);
  await dbSub.cancel();
  // FrameTiming 批量回报有延迟。
  await _wait(1000);
  final List<FrameTiming> f = _timings
      .where(
        (FrameTiming t) =>
            t.timestampInMicroseconds(ui.FramePhase.vsyncStart) >= t0 &&
            t.timestampInMicroseconds(ui.FramePhase.vsyncStart) <= t1,
      )
      .toList();
  s.frames = f.length;
  List<double> ms(Duration Function(FrameTiming) pick) =>
      f.map((FrameTiming t) => pick(t).inMicroseconds / 1000).toList()..sort();
  s.build = ms((FrameTiming t) => t.buildDuration);
  s.raster = ms((FrameTiming t) => t.rasterDuration);
  bool overBy(FrameTiming t, double budget) =>
      t.buildDuration.inMicroseconds / 1000 > budget ||
      t.rasterDuration.inMicroseconds / 1000 > budget;
  s.over = f.where((FrameTiming t) => overBy(t, _kBudgetMs)).length;
  s.over120 = f.where((FrameTiming t) => overBy(t, _kBudget120Ms)).length;
  s.engineNotifies = notifies;
  s.dbUpdates = db;
  _log('round ${s.line}');
  return s;
}

/// timeline 一个事件（重建嵌套后的 self 时间）。
class _Ev {
  _Ev(this.name, this.tid, this.start, this.end);
  final String name;
  final int tid;
  final int start;
  int end;
  int childTotal = 0;
  _Ev? parent;
  int get dur => end - start;
  int get self => dur - childTotal;
}

/// 按线程汇总 self 时间最多的事件，再列出 UI / raster 线程上最长的几帧里
/// self 时间最多的事件。
void _reportTimeline(vm.Timeline tl) {
  final Map<int, String> threadNames = <int, String>{};
  final Map<int, List<Map<String, dynamic>>> byTid =
      <int, List<Map<String, dynamic>>>{};
  for (final vm.TimelineEvent e in tl.traceEvents ?? <vm.TimelineEvent>[]) {
    final Map<String, dynamic> j = e.json!;
    final String? ph = j['ph'] as String?;
    if (ph == 'M' && j['name'] == 'thread_name') {
      final Object? args = j['args'];
      if (args is Map && args['name'] is String) {
        threadNames[j['tid'] as int? ?? 0] = args['name'] as String;
      }
      continue;
    }
    if (ph != 'B' && ph != 'E' && ph != 'X') continue;
    (byTid[j['tid'] as int? ?? 0] ??= <Map<String, dynamic>>[]).add(j);
  }
  final List<_Ev> all = <_Ev>[];
  byTid.forEach((int tid, List<Map<String, dynamic>> evs) {
    evs.sort(
      (Map<String, dynamic> a, Map<String, dynamic> b) =>
          (a['ts'] as int).compareTo(b['ts'] as int),
    );
    final List<_Ev> open = <_Ev>[];
    final List<_Ev> done = <_Ev>[];
    for (final Map<String, dynamic> j in evs) {
      final int ts = j['ts'] as int;
      switch (j['ph']) {
        case 'B':
          open.add(_Ev(j['name'] as String, tid, ts, ts));
        case 'E':
          if (open.isNotEmpty) done.add(open.removeLast()..end = ts);
        case 'X':
          done.add(
            _Ev(j['name'] as String, tid, ts, ts + (j['dur'] as int? ?? 0)),
          );
      }
    }
    // 按区间包含关系重建父子（B/E 与 X 混排）。
    done.sort((_Ev a, _Ev b) {
      final int c = a.start.compareTo(b.start);
      return c != 0 ? c : b.end.compareTo(a.end);
    });
    final List<_Ev> stack = <_Ev>[];
    for (final _Ev e in done) {
      while (stack.isNotEmpty && stack.last.end <= e.start) {
        stack.removeLast();
      }
      e.parent = stack.isEmpty ? null : stack.last;
      e.parent?.childTotal += e.dur;
      stack.add(e);
    }
    all.addAll(done);
  });

  String threadOf(int tid) => threadNames[tid] ?? 'tid$tid';
  final Map<int, List<_Ev>> perThread = <int, List<_Ev>>{};
  for (final _Ev e in all) {
    (perThread[e.tid] ??= <_Ev>[]).add(e);
  }
  final List<int> tids = perThread.keys.toList()
    ..sort(
      (int a, int b) => perThread[b]!
          .where((_Ev e) => e.parent == null)
          .fold<int>(0, (int s, _Ev e) => s + e.dur)
          .compareTo(
            perThread[a]!
                .where((_Ev e) => e.parent == null)
                .fold<int>(0, (int s, _Ev e) => s + e.dur),
          ),
    );
  for (final int tid in tids.take(4)) {
    final List<_Ev> evs = perThread[tid]!;
    final Map<String, int> self = <String, int>{};
    final Map<String, int> count = <String, int>{};
    for (final _Ev e in evs) {
      self[e.name] = (self[e.name] ?? 0) + e.self;
      count[e.name] = (count[e.name] ?? 0) + 1;
    }
    final int busy = evs
        .where((_Ev e) => e.parent == null)
        .fold<int>(0, (int s, _Ev e) => s + e.dur);
    final List<MapEntry<String, int>> top = self.entries.toList()
      ..sort(
        (MapEntry<String, int> a, MapEntry<String, int> b) =>
            b.value.compareTo(a.value),
      );
    _log(
      'trace thread ${threadOf(tid)} busy=${busy ~/ 1000}ms topSelf: '
      '${top.take(25).map((MapEntry<String, int> e) => '${e.key}=${_f(e.value / 1000)}ms/${count[e.key]}').join(', ')}',
    );
    // 这个线程上最长的 5 个顶层事件，各列 self 时间最多的 8 个子孙。
    final List<_Ev> roots = evs.where((_Ev e) => e.parent == null).toList()
      ..sort((_Ev a, _Ev b) => b.dur.compareTo(a.dur));
    for (final _Ev r in roots.take(5)) {
      bool under(_Ev e) {
        for (_Ev? q = e.parent; q != null; q = q.parent) {
          if (identical(q, r)) return true;
        }
        return false;
      }

      final Map<String, int> sub = <String, int>{};
      for (final _Ev e in evs.where(under)) {
        sub[e.name] = (sub[e.name] ?? 0) + e.self;
      }
      final List<MapEntry<String, int>> heavy = sub.entries.toList()
        ..sort(
          (MapEntry<String, int> a, MapEntry<String, int> b) =>
              b.value.compareTo(a.value),
        );
      _log(
        'trace   long ${r.name} ${_f(r.dur / 1000)}ms self=${_f(r.self / 1000)} '
        'heavy[${heavy.take(8).map((MapEntry<String, int> e) => '${e.key}=${_f(e.value / 1000)}').join(', ')}]',
      );
    }
  }
}

Future<void> _dumpTimeline(vm.Timeline tl) async {
  final String? root = fushiTestRootPath();
  if (root == null || root.isEmpty) return;
  final String events = (tl.traceEvents ?? <vm.TimelineEvent>[])
      .map((vm.TimelineEvent e) => jsonEncode(e.json))
      .join(',\n');
  final File out = File(p.join(root, 'music_scroll_perf_trace.json'));
  await out.writeAsString('{"traceEvents":[\n$events\n]}');
  _log('traceFile=${out.path}');
}

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('music page wheel-scroll frame timing while playing', (
    WidgetTester tester,
  ) async {
    // app 的 main 会换掉 FlutterError.onError；失败的 expect 要报回框架，断言前还原。
    final FlutterExceptionHandler? originalOnError = FlutterError.onError;
    // 启动页设成音乐模块：`HomePage.debugSelectTab` 只在 debug 构建注册，profile
    // 下切不了 tab。音乐页监听曲库表变化，扫完后自己重列。
    await launchFushiTestApp(
      seedPrefs: <String, String>{
        ModuleId.startupPrefKey: 's:${ModuleId.music.prefKey}',
      },
    );
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    final AppModel appModel = await readyAppModel(tester);
    HomePage.debugSelectTab?.call(HomeTab.music);

    final String testRoot = fushiTestRootPath() ?? Directory.systemTemp.path;
    final String libPath = _env(
      'MUSIC_PERF_LIB',
      p.join(testRoot, 'music-perf-lib'),
    );
    late MusicPerfLibrary lib;
    await tester.runAsync(() async {
      lib = await ensureMusicPerfLibrary(libPath, log: _log);
    });
    final Stopwatch scanSw = Stopwatch()..start();
    late MusicScanSummary scan;
    await tester.runAsync(() async {
      final int sourceId = await appModel.database.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'music-perf',
          mediaKind: 'music',
          rootPath: lib.root.path,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      scan = await MusicLibraryScanner(
        appModel.database,
      ).scanSource(sourceId: sourceId, rootPath: lib.root.path);
    });
    final List<MusicAlbumRow> albums = await appModel.database
        .listMusicAlbums();
    final int embeddedOnly = albums
        .where(
          (MusicAlbumRow a) => a.coverPath == null && a.coverTrackUid != null,
        )
        .length;
    _log(
      'library ${lib.root.path} synthetic=${lib.synthetic} '
      'generated=${lib.generated} tracks=${scan.trackCount} '
      'albums=${albums.length} embeddedOnly=$embeddedOnly '
      'scan=${scanSw.elapsed.inMilliseconds}ms errors=${scan.errors.length}',
    );

    // 专辑墙列出来。
    double extent = 0;
    for (int i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      extent = _wallExtent(tester);
      if (extent > 2000) break;
    }
    _log('wall maxScrollExtent=${extent.round()}');

    // 放歌：第一张专辑从第一首起播（mpv 真实解码、按真实频率报位置）。
    bool playing = false;
    if (_kPlay && albums.isNotEmpty) {
      final MusicAlbumRow album = albums.first;
      final List<MusicTrackRow> tracks = await appModel.database
          .listMusicTracks(albumUid: album.albumUid);
      final List<MusicPlayItem> items = <MusicPlayItem>[
        for (final MusicTrackRow t in tracks) musicPlayItemOf(t, album: album),
      ];
      await appModel.musicHost.musicSession.engine.playQueue(items);
      for (int i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        if (appModel.musicHost.musicSession.engine.position > Duration.zero)
          break;
      }
      playing =
          appModel.musicHost.musicSession.engine.isPlaying &&
          appModel.musicHost.musicSession.engine.position > Duration.zero;
      _log(
        'playing=$playing track=${appModel.musicHost.musicSession.engine.current?.title} '
        'pos=${appModel.musicHost.musicSession.engine.position.inMilliseconds}ms',
      );
    }

    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    final Size nativePhysical = tester.view.physicalSize;
    final double nativeDpr = tester.view.devicePixelRatio;
    tester.view.devicePixelRatio = _kDpr;
    // 进场动画 / 首屏封面解码落定。
    await _wait(4000);
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    _log(
      'window=${nativePhysical.width.round()}x${nativePhysical.height.round()} '
      'nativeDpr=$nativeDpr dpr=$_kDpr '
      'logical=${(nativePhysical.width / _kDpr).round()}x'
      '${(nativePhysical.height / _kDpr).round()} '
      'refresh=${tester.view.display.refreshRate} '
      'notch=${_f(100 / _kDpr)} burst=$_kNotchesPerBurst@${_kNotchGapMs}ms '
      'x$_kBursts rounds=$_kRounds play=$_kPlay '
      'mode=${kReleaseMode
          ? 'release'
          : kProfileMode
          ? 'profile'
          : 'debug'}',
    );
    final ObserveShot rest = await captureFlutterFrame(
      tester,
      'music-wall-rest',
      settle: false,
    );
    _log('shot rest=${rest.path} nonBlank=${rest.nonBlank}');

    final Offset? at = _pickPointerTarget(tester);
    _log('pointer at=$at');
    final TestPointer mouse = TestPointer(1, PointerDeviceKind.mouse);
    if (at != null) {
      await tester.sendEventToBinding(mouse.hover(at));
      await _wait(800);
      for (int r = 0; r < _kRounds; r++) {
        _rounds.add(
          await _round(tester, mouse, appModel, r == 0 ? 'cold' : 'warm#$r'),
        );
      }
      if (_kTrace) {
        debugProfileBuildsEnabled = true;
        debugProfileLayoutsEnabled = true;
        debugProfilePaintsEnabled = true;
        vm.Timeline? tl;
        try {
          tl = await binding.traceTimeline(
            () => _scrollPattern(tester, mouse),
            streams: const <String>['Dart', 'Embedder', 'GC'],
          );
        } finally {
          debugProfileBuildsEnabled = false;
          debugProfileLayoutsEnabled = false;
          debugProfilePaintsEnabled = false;
        }
        _reportTimeline(tl);
        await _dumpTimeline(tl);
      }
      await tester.sendEventToBinding(mouse.scroll(Offset(0, 400 / _kDpr)));
      await _wait(1500);
      final ObserveShot mid = await captureFlutterFrame(
        tester,
        'music-wall-mid',
        settle: false,
      );
      _log('shot mid=${mid.path} nonBlank=${mid.nonBlank}');
    }
    SchedulerBinding.instance.removeTimingsCallback(_timings.addAll);
    await appModel.musicHost.musicSession.engine.pause();

    _log('summary (ms; over = build or raster > budget):');
    _log(
      'label | frames | build p50 / p90 / p99 / max | '
      'raster p50 / p90 / p99 / max | over16.7 | over8.3 | engineNotifies | '
      'dbUpdates',
    );
    for (final _RoundStats s in _rounds) {
      _log(s.line);
    }
    final File out = File(p.join(testRoot, 'music_scroll_perf.txt'));
    out.writeAsStringSync(_report.toString());
    debugPrint('$_tag report=${out.path}');
    tester.view.reset();

    FlutterError.onError = originalOnError;
    expect(at, isNotNull, reason: '专辑墙应可滚动（maxScrollExtent=$extent）');
    expect(albums, isNotEmpty);
    if (_kPlay) expect(playing, isTrue, reason: '测速期间应有曲目在播放');
    expect(_rounds.length, _kRounds);
    expect(_rounds.every((_RoundStats s) => s.frames > 0), isTrue);
  });
}
