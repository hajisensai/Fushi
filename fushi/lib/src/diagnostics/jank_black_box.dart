// 卡顿黑匣子（设置 › 诊断，默认开；用户 2026-11-29 拍板）。
//
// 用户的处境：平时用着用着卡一下，事后说不清在哪一页、做了什么，也复现不出来。黑匣子常驻记录，
// 让每次卡顿自带现场：
// - 采样：[StatusMonitor] 轻量档（帧耗时、UI 线程延迟、进程 CPU / RSS），连续卡顿合成一段；
// - 现场：卡顿第一秒的可见页面与活跃动画；段结束时附上卡顿前 [kInteractionTrailLookback] 到
//   结束的操作轨迹（[InteractionTrail]）与深度归因的慢任务 / 慢帧（[SlowTaskTracer]，默认关）；
// - 落盘：诊断目录下的 [fileName]（上限 [maxFileBytes]，超限保尾），跨重启保留；
// - 反馈：应用内反馈的日志附件带上文件末尾一段（与调试日志同一道「附带日志」开关）；
// - 标记：「刚才卡了」（全局快捷键 / 状态页 / 悬浮小窗）把最近 [kJankMarkLookbackSeconds] 秒的
//   采样、轨迹与归因冻结成一条，用于工具没判成卡顿、但用户觉得不顺的情形。
//
// 只记操作的种类与位置、页面类型名，不记输入的文字、书名、路径（见 [InteractionTrail]）。

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/diagnostics/interaction_trail.dart';
import 'package:fushi/src/diagnostics/slow_task_tracer.dart';
import 'package:fushi/src/diagnostics/status_monitor.dart';
import 'package:fushi/src/diagnostics/ui_activity_probe.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/build_version.dart';
import 'package:fushi/src/utils/misc/capped_log_file.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';

import 'package:shared_preferences/shared_preferences.dart';

/// 「刚才卡了」往回带多少秒。
const int kJankMarkLookbackSeconds = 30;

/// 每小时最多落盘几段卡顿（持续掉帧的页面不至于把文件刷满）；超出的只计数，下一条写入时注明。
const int kJankEpisodesPerHour = 120;

/// 反馈附带文件末尾多少字节。
const int kJankFeedbackTailBytes = 256 * 1024;

/// 卡顿黑匣子单例。
class JankBlackBox {
  JankBlackBox({StatusMonitor? monitor, InteractionTrail? trail})
    : _monitor = monitor ?? StatusMonitor.instance,
      _trail = trail ?? InteractionTrail.instance;

  static final JankBlackBox instance = JankBlackBox();

  static const String enabledPrefKey = 'jank_black_box_enabled';
  static const String deepPrefKey = 'jank_black_box_deep_attribution';
  static const String fileName = 'jank_log.txt';
  static const int maxFileBytes = 1024 * 1024;

  final StatusMonitor _monitor;
  final InteractionTrail _trail;

  bool _enabled = false;
  bool _deep = false;
  bool _holding = false;
  File? _file;
  CappedLogFile? _log;
  Future<void> _chain = Future<void>.value();
  final ListQueue<DateTime> _written = ListQueue<DateTime>();
  int _suppressed = 0;

  /// 黑匣子是否开着（默认开）。
  bool get enabled => _enabled;

  /// 深度归因是否开着（默认关）。
  bool get deepAttribution => _deep;

  /// 落盘文件；[init] 之前或目录解析失败时为 null。
  File? get file => _file;

  /// 在途落盘链（测试确定性 await）。
  @visibleForTesting
  Future<void> get pending => _chain;

  /// 启动时调一次：读开关、解析文件位置、按开关挂上采样与轨迹。失败不抛（诊断起不来不能拦启动）。
  Future<void> init({
    Directory? directoryOverride,
    SharedPreferences? prefsOverride,
  }) async {
    try {
      final SharedPreferences prefs =
          prefsOverride ?? await SharedPreferences.getInstance();
      _enabled = prefs.getBool(enabledPrefKey) ?? true;
      _deep = prefs.getBool(deepPrefKey) ?? false;
    } on Object catch (e) {
      debugPrint('[JankBlackBox] prefs read failed: $e');
      _enabled = true;
    }
    try {
      final Directory dir =
          directoryOverride ?? await AppPaths.diagnosticsDirectory();
      final File file = File('${dir.path}/$fileName');
      _file = file;
      final CappedLogFile log = CappedLogFile(file, maxBytes: maxFileBytes);
      _log = log;
      await log.trimIfOver();
    } on Object catch (e) {
      debugPrint('[JankBlackBox] init failed: $e');
    }
    _monitor
      ..stutterContext = _contextLines
      ..onStutterEpisodeClosed = _onEpisodeClosed;
    _apply();
    if (_enabled) {
      _append(
        '=== session ${_stamp(DateTime.now())} '
        'version=${fushiRunningCodeVersion ?? '?'} '
        'platform=${Platform.operatingSystem} '
        'deep=$_deep\n',
      );
    }
  }

  /// 开 / 关黑匣子。关掉不删已有记录。
  Future<void> setEnabled(bool value) async {
    if (value == _enabled) return;
    _enabled = value;
    _apply();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(enabledPrefKey, value);
  }

  /// 开 / 关深度归因（即时生效：只影响打开之后登记的回调）。
  Future<void> setDeepAttribution(bool value) async {
    if (value == _deep) return;
    _deep = value;
    _apply();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(deepPrefKey, value);
  }

  void _apply() {
    if (_enabled && !_holding) {
      _holding = true;
      _monitor.acquireLight();
      _trail.install();
    } else if (!_enabled && _holding) {
      _holding = false;
      _monitor.releaseLight();
      _trail.uninstall();
    }
    SlowTaskTracer.enabled = _enabled && _deep;
  }

  /// 一段卡顿的上下文：卡顿前 [kInteractionTrailLookback] 到结束的操作，与期间的慢任务 / 慢帧。
  List<String> _contextLines(DateTime from, DateTime to) {
    final List<String> out = <String>[];
    final List<String> trail = _trail.describeBetween(
      from.subtract(kInteractionTrailLookback),
      to,
    );
    if (trail.isNotEmpty) {
      out.add('ops (relative to end):');
      out.addAll(trail.map((String l) => '  $l'));
    }
    final List<SlowTaskRecord> slow = SlowTaskTracer.recordsBetween(from, to);
    if (slow.isNotEmpty) {
      out.add('slow:');
      out.addAll(
        slow.map((SlowTaskRecord r) => '  ${hmsMillis(r.at)} ${r.describe()}'),
      );
    }
    final List<String> wheel = SmoothWheelScrollDiagnostics.instance
        .snapshotLines();
    if (wheel.isNotEmpty) {
      out.add('wheel:');
      out.addAll(wheel.map((String l) => '  $l'));
    }
    return out;
  }

  void _onEpisodeClosed(StutterEvent event) {
    if (!_enabled) return;
    final DateTime now = DateTime.now();
    while (_written.isNotEmpty &&
        now.difference(_written.first) > const Duration(hours: 1)) {
      _written.removeFirst();
    }
    if (_written.length >= kJankEpisodesPerHour) {
      _suppressed++;
      return;
    }
    _written.addLast(now);
    final StringBuffer b = StringBuffer();
    if (_suppressed > 0) {
      b.writeln('(+$_suppressed stutter episodes not written: hourly cap)');
      _suppressed = 0;
    }
    b
      ..write('=== stutter ${_date(event.sample.time)} ')
      ..write(StatusMonitor.describeStutter(event));
    _append(b.toString());
  }

  /// 「刚才卡了」：结束正在进行的卡顿段，再把最近 [kJankMarkLookbackSeconds] 秒冻结成一条。
  /// 黑匣子关着时也能用（只是采样历史可能是空的），返回写入的文本。
  Future<String> markNow() async {
    _monitor.flushOpenStutter();
    final DateTime now = DateTime.now();
    final DateTime from = now.subtract(
      const Duration(seconds: kJankMarkLookbackSeconds),
    );
    UiActivitySnapshot? ui;
    try {
      ui = scanUiActivity(WidgetsBinding.instance.rootElement);
    } on Object {
      ui = null;
    }
    final StringBuffer b = StringBuffer()
      ..writeln('=== MARK ${_stamp(now)} (user: "just stuttered")')
      ..writeln(
        '  page=[${ui?.pages.join('>') ?? ''}] '
        'tick=[${ui == null || ui.tickers.isEmpty ? '' : describeTickerOwners(ui.tickers)}]',
      )
      ..writeln('  samples (last ${kJankMarkLookbackSeconds}s):');
    for (final String line in _monitor.describeRecentSamples(
      kJankMarkLookbackSeconds,
    )) {
      b.writeln('    $line');
    }
    for (final String line in _contextLines(from, now)) {
      b.writeln('  $line');
    }
    final String text = b.toString();
    _append(text);
    await _chain;
    return text;
  }

  void _append(String text) {
    final CappedLogFile? log = _log;
    if (log == null) return;
    _chain = _chain.then((_) => log.append(text)).catchError((Object e) {
      debugPrint('[JankBlackBox] append failed: $e');
    });
  }

  /// 文件末尾 [tailBytes] 字节（对齐到行首）；没有 / 读失败返回空串。同步读：在
  /// `collectFeedbackLogText` 这个同步汇总点里调用。
  String readTailSync({int tailBytes = kJankFeedbackTailBytes}) {
    final File? source = _file;
    if (source == null) return '';
    RandomAccessFile? handle;
    try {
      if (!source.existsSync()) return '';
      handle = source.openSync();
      final int length = handle.lengthSync();
      final int start = length > tailBytes ? length - tailBytes : 0;
      handle.setPositionSync(start);
      String text = utf8.decode(
        handle.readSync(length - start),
        allowMalformed: true,
      );
      if (start > 0) {
        final int firstBreak = text.indexOf('\n');
        text = firstBreak < 0 ? '' : text.substring(firstBreak + 1);
      }
      return text;
    } on FileSystemException {
      return '';
    } finally {
      handle?.closeSync();
    }
  }

  /// 清空落盘记录（状态页「清空卡顿记录」，与内存里的卡顿段一起清）。
  Future<void> clearLog() async {
    final File? f = _file;
    final CappedLogFile? log = _log;
    if (f == null || log == null) return;
    _chain = _chain.then((_) async {
      if (await f.exists()) await f.writeAsString('');
      log.forgetSize();
    });
    await _chain;
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  static String _date(DateTime t) =>
      '${t.year}-${_two(t.month)}-${_two(t.day)}';

  static String _stamp(DateTime t) => '${_date(t)} ${hmsMillis(t)}';

  /// 测试收尾。
  @visibleForTesting
  void resetForTest() {
    if (_holding) {
      _holding = false;
      _monitor.releaseLight();
      _trail.uninstall();
    }
    _enabled = false;
    _deep = false;
    _file = null;
    _log = null;
    _written.clear();
    _suppressed = 0;
    SlowTaskTracer.enabled = false;
  }
}

/// 用户主动标记（快捷键 / 按钮）：写一条标记并弹提示。
Future<void> markJankFromUser() async {
  try {
    await JankBlackBox.instance.markNow();
    FushiToast.show(msg: t.jank_mark_saved, severity: ToastSeverity.success);
  } on Object catch (e) {
    debugPrint('[JankBlackBox] mark failed: $e');
  }
}
