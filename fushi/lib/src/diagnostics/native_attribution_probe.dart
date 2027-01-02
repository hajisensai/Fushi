// 内存采样探针（[PreviousExitLog.startMemorySampling]）：原生内存归因（BUG-4075 证据缺口 ⑩）。
//
// 截至 #fyqsAwZOjU：关掉动画（每 30 s 只 24 帧）、停在阅读器（几乎不出帧）、同步一开头就失败（没进媒体
// 阶段）时，malloc 照样每 30 s 涨 0.6–1 GB 直到 Scudo OOM；同窗口 SRS 账本里什么操作都没有。剩下的
// 嫌疑都在「后台线程上的原生代码」——Dart 侧账本看不见它们。这里不靠猜，直接问内核：
//
// - `cpu=[…]`：每个窗口里各线程（按线程名归组，数字折成 #）吃了多少 CPU 秒。在涨内存的那条线程
//   必然在跑：rayon / fushi-rwkv-# = RWKV，DartWorker = 后台 isolate 里的 FFI，1.raster = 渲染……
//   `cpuSum=[…]`：进程自启动以来的累计 CPU 与最吃 CPU 的线程组（追熄屏耗电杀进程，反馈 Z9FwhY9377）。
// - `vm=[…]`：`/proc/self/maps` 里匿名映射按名字（`[anon:scudo:secondary]`、`dart-*`……）归组的
//   虚拟大小 / 映射数；`sec=[…]`：Scudo secondary（大块分配，各自一段 mmap）的块大小分布——看得出是
//   一堆同样大小的块在涨（某个循环每轮分配一块没放）还是少数巨块。
// - malloc 首次越过 [kNativeAttributionDumpThresholdsMb] 的每一档：后台 isolate 读一遍
//   `/proc/self/smaps`，按映射名记 Rss，连同全部线程的累计 CPU 写一条诊断日志（随反馈上传）。
//
// 只在 Android / Linux 有 /proc；别的平台返回 null。读 /proc 都是小文件或一次顺序读，
// 每 30 s 一次，开销在毫秒级。

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:fushi/src/diagnostics/native_heap_probe.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 汇总里最多列几项。
const int kNativeAttributionTop = 8;

/// malloc（MB）首次越过这些值时记一份详细 dump（每档一次）。
const List<int> kNativeAttributionDumpThresholdsMb = <int>[800, 1600, 2400];

/// 文件映射常驻页（`/proc/self/status` 的 RssFile，MB）首次越过这些值时也记一份 dump（每档
/// 一次）。#hw7f_pogDW：启动 30 s 内 rss 2.5 GB 里 file=2.3 GB、malloc 才 72 MB，malloc 档位
/// 不触发，报告里只有一个 `file=` 总数，看不出是哪个文件被整段读进来（词典 blobs？srs.db 的
/// mmap？视频？）。smaps dump 按文件名列 Rss，正好回答这个。
const List<int> kFileRssDumpThresholdsMb = <int>[1024, 2048];

/// 线程 CPU 的时钟节拍（Android / Linux 的 USER_HZ 固定 100）。
const int kProcClockTicksPerSecond = 100;

bool get _hasProc => Platform.isAndroid || Platform.isLinux;

/// 一条线程的 `/proc/<pid>/task/<tid>/stat` 解析结果。
@immutable
class ProcThreadStat {
  const ProcThreadStat({
    required this.name,
    required this.state,
    required this.ticks,
  });

  final String name;
  final String state;

  /// utime + stime（节拍）。
  final int ticks;
}

/// 解析 `stat` 正文（线程名可能带空格 / 括号，以最后一个 `)` 为界）；格式不对返回 null。
@visibleForTesting
ProcThreadStat? parseProcThreadStat(String stat) {
  final int open = stat.indexOf('(');
  final int close = stat.lastIndexOf(')');
  if (open < 0 || close < open) return null;
  final List<String> rest = stat
      .substring(close + 1)
      .trim()
      .split(RegExp(r'\s+'));
  // rest[0] = state（字段 3）；utime = 字段 14 = rest[11]，stime = 字段 15 = rest[12]。
  if (rest.length < 13) return null;
  final int? utime = int.tryParse(rest[11]);
  final int? stime = int.tryParse(rest[12]);
  if (utime == null || stime == null) return null;
  return ProcThreadStat(
    name: stat.substring(open + 1, close),
    state: rest[0],
    ticks: utime + stime,
  );
}

/// 线程名归组：数字折成 `#`（`fushi-rwkv-3` → `fushi-rwkv-#`、`DartWorker` 原样）。
String threadGroupOf(String name) => name.replaceAll(RegExp(r'\d+'), '#');

/// 读本进程全部线程的 `/proc/self/task/*/stat`（tid → 读数）；没有 /proc 返回空表。
Map<int, ProcThreadStat> readProcThreads({
  @visibleForTesting String taskDirPath = '/proc/self/task',
}) {
  assert(() {
    debugReadProcThreadsCallsInCurrentIsolate++;
    return true;
  }());
  final Map<int, ProcThreadStat> out = <int, ProcThreadStat>{};
  final Directory dir = Directory(taskDirPath);
  final List<FileSystemEntity> tasks;
  try {
    tasks = dir.listSync(followLinks: false);
  } on FileSystemException {
    return out;
  }
  for (final FileSystemEntity t in tasks) {
    final int? tid = int.tryParse(t.path.split(RegExp(r'[/\\]')).last);
    if (tid == null) continue;
    try {
      final ProcThreadStat? s = parseProcThreadStat(
        File('${t.path}/stat').readAsStringSync(),
      );
      if (s != null) out[tid] = s;
    } on FileSystemException {
      // 线程刚退出。
    }
  }
  return out;
}

/// 两次读数之间各线程组的 CPU 增量（节拍），连同组里线程数与此刻在跑（R）的线程数。
/// 新出现的线程按它的全部累计算（窗口里新建的线程也算进这个窗口）。
@visibleForTesting
String? describeThreadCpuDelta(
  Map<int, ProcThreadStat> previous,
  Map<int, ProcThreadStat> current, {
  int top = kNativeAttributionTop,
}) {
  final (int total, String body)? g = _threadGroupDelta(previous, current, top);
  if (g == null) return null;
  return 'cpu=${_ticksToSec(g.$1)}s[${g.$2}]';
}

/// 累计 CPU：`cpuSum=<进程自启动以来>s[<最吃 CPU 的线程组累计> …]`。
///
/// 每 30 s 的 `cpu=` 只覆盖最近几个窗口；被厂商熄屏耗电检查杀掉时（MIUI
/// `ScreenOffCPUCheckKill over +25m used +45m`，反馈 Z9FwhY9377）要回答的是「这半小时里
/// 谁吃了 45 分钟 CPU」，最后几个窗口里进程又可能已经闲下来。进程总数取 `/proc/self/stat`
/// （含已退出线程），分组取仍活着的线程的累计——两者差额就是已退出线程吃掉的。
/// [processTicks] 读不到时总数退回活线程累计之和——不含已退出线程，只是下限，写成
/// `cpuSum≥…s[…]`，别和真进程总数混读；分组也没有时返回 null。
@visibleForTesting
String? describeCumulativeCpu(
  int? processTicks,
  Map<int, ProcThreadStat> threads, {
  int top = kCumulativeCpuTop,
}) {
  final (int total, String body)? g = _threadGroupDelta(
    const <int, ProcThreadStat>{},
    threads,
    top,
  );
  if (g == null && processTicks == null) return null;
  final String groups = g == null ? '' : '[${g.$2}]';
  if (processTicks == null) return 'cpuSum≥${_ticksToSec(g!.$1)}s$groups';
  return 'cpuSum=${_ticksToSec(processTicks)}s$groups';
}

/// `cpuSum=` 里列几个线程组。
const int kCumulativeCpuTop = 3;

String _ticksToSec(int ticks) =>
    (ticks / kProcClockTicksPerSecond).toStringAsFixed(1);

/// 各线程组在 [previous] → [current] 之间的 CPU 增量：（总节拍，按增量排序的前 [top] 组）。
/// 没有任何线程吃过 CPU 时返回 null。
(int, String)? _threadGroupDelta(
  Map<int, ProcThreadStat> previous,
  Map<int, ProcThreadStat> current,
  int top,
) {
  final Map<String, (int ticks, int threads, int running)> groups =
      <String, (int, int, int)>{};
  int total = 0;
  for (final MapEntry<int, ProcThreadStat> e in current.entries) {
    final ProcThreadStat now = e.value;
    final ProcThreadStat? before = previous[e.key];
    final int delta = before != null && before.name == now.name
        ? now.ticks - before.ticks
        : now.ticks;
    if (delta < 0) continue;
    total += delta;
    final String g = threadGroupOf(now.name);
    final (int, int, int) acc = groups[g] ?? (0, 0, 0);
    groups[g] = (
      acc.$1 + delta,
      acc.$2 + 1,
      acc.$3 + (now.state == 'R' ? 1 : 0),
    );
  }
  final List<MapEntry<String, (int, int, int)>> busy =
      groups.entries.where((e) => e.value.$1 > 0).toList()
        ..sort((a, b) => b.value.$1.compareTo(a.value.$1));
  if (busy.isEmpty) return null;
  final String body = busy
      .take(top)
      .map((MapEntry<String, (int, int, int)> e) {
        final (int ticks, int threads, int running) = e.value;
        return '${e.key}${threads > 1 ? '×$threads' : ''} ${_ticksToSec(ticks)}s'
            '${running > 0 ? ' R$running' : ''}';
      })
      .join('; ');
  return (total, '$body${busy.length > top ? '; +${busy.length - top}' : ''}');
}

/// 本进程自启动以来的 CPU 节拍（`/proc/self/stat` 的 utime+stime，含已退出线程）。
int? _readProcessTicks({String processStatPath = '/proc/self/stat'}) {
  try {
    return parseProcThreadStat(File(processStatPath).readAsStringSync())?.ticks;
  } on FileSystemException {
    return null;
  }
}

int _probeResetEpoch = 0;
Map<int, ProcThreadStat> _lastThreads = <int, ProcThreadStat>{};

/// 后台 isolate 一次性读取 `/proc/self/task/*/stat` 与 `/proc/self/stat`（顶层函数，
/// 不捕获主线程上下文）。
(Map<int, ProcThreadStat>, int?) _readProcCpuSnapshotSync(
  String taskDirPath,
  String processStatPath,
) => (
  readProcThreads(taskDirPath: taskDirPath),
  _readProcessTicks(processStatPath: processStatPath),
);

/// 仅测试用：覆写 [threadCpuProbe] 读取的 `/proc/self/task` 与 `/proc/self/stat` 路径。
@visibleForTesting
String? debugProcTaskDirOverride;

@visibleForTesting
String? debugProcStatPathOverride;

/// 仅测试用：覆写 [nativeMapsProbe] 读取的 `/proc/self/maps` 路径。
@visibleForTesting
String? debugNativeMapsPathOverride;

/// `cpu=…s[组 秒 …] cpuSum=…s[组 秒 …]`：上次采样以来各线程组吃的 CPU，连同进程
/// 自启动以来的累计（[describeCumulativeCpu]）。读 `/proc/self/task/*/stat` 与
/// `/proc/self/stat` 经 [runIsolateWithRoots] 放到后台 isolate，不阻塞主线程。
Future<String?> threadCpuProbe() async {
  final String? taskOverride = debugProcTaskDirOverride;
  final String? statOverride = debugProcStatPathOverride;
  if (taskOverride == null && statOverride == null && !_hasProc) {
    return null;
  }
  final int epoch = _probeResetEpoch;
  final String tasks = taskOverride ?? '/proc/self/task';
  final String procStat = statOverride ?? '/proc/self/stat';
  final (
    Map<int, ProcThreadStat> now,
    int? processTicks,
  ) = await runIsolateWithRoots<(Map<int, ProcThreadStat>, int?)>(
    () => _readProcCpuSnapshotSync(tasks, procStat),
    debugName: 'thread-cpu-probe',
  );
  final Map<int, ProcThreadStat> previous = epoch == _probeResetEpoch
      ? _lastThreads
      : const <int, ProcThreadStat>{};
  final String? delta = describeThreadCpuDelta(previous, now);
  if (epoch == _probeResetEpoch) _lastThreads = now;
  final String? sum = describeCumulativeCpu(processTicks, now);
  final String out = <String?>[delta, sum].whereType<String>().join(' ');
  return out.isEmpty ? null : out;
}

/// 一段映射的归组名：`[anon:scudo:secondary]` → `scudo:secondary`，无名匿名 → `anon`，
/// 文件映射 → null（不计；文件页由 `file=` 读数管）。名字里的数字 / 十六进制串折掉。
@visibleForTesting
String? mappingGroupOf(String name, {required int inode}) {
  if (name.isEmpty) return inode == 0 ? 'anon' : null;
  if (name.startsWith('[anon:')) {
    return name
        .substring(6, name.length - 1)
        .replaceAll(RegExp(r'[0-9a-fA-Fx]{4,}|\d+'), '#');
  }
  if (name.startsWith('[')) return name; // [heap] [stack] ……
  return null;
}

/// 一行 maps：(起, 止, 名字, inode)；解析不了返回 null。
(int, int, String, int)? _parseMapsLine(String line) {
  final List<String> f = line.split(RegExp(r'\s+'));
  if (f.length < 5) return null;
  final int dash = f[0].indexOf('-');
  if (dash < 0) return null;
  final int? start = int.tryParse(f[0].substring(0, dash), radix: 16);
  final int? end = int.tryParse(f[0].substring(dash + 1), radix: 16);
  final int? inode = int.tryParse(f[4]);
  if (start == null || end == null || inode == null) return null;
  return (start, end, f.length > 5 ? f.sublist(5).join(' ') : '', inode);
}

String _mb(int bytes) => bytes >= 1 << 20
    ? '${(bytes / (1 << 20)).toStringAsFixed(bytes >= 100 << 20 ? 0 : 1)}MB'
    : '${(bytes / 1024).ceil()}KB';

/// 仅测试用：记录当前 isolate 上执行 [describeMaps] 的次数。后台 isolate 拥有独立的
/// 顶层变量副本，因此在后台 isolate 执行时主 isolate 上的计数保持不变。
@visibleForTesting
int debugDescribeMapsCallsInCurrentIsolate = 0;

/// 仅测试用：记录当前 isolate 上执行 [readProcThreads] 的次数。
@visibleForTesting
int debugReadProcThreadsCallsInCurrentIsolate = 0;

/// `/proc/self/maps` 正文 → `vm=[组 虚拟大小/映射数 …] sec=[块大小×个数 …]`。
@visibleForTesting
String? describeMaps(String maps, {int top = kNativeAttributionTop}) {
  assert(() {
    debugDescribeMapsCallsInCurrentIsolate++;
    return true;
  }());
  final Map<String, (int bytes, int count)> groups = <String, (int, int)>{};
  final Map<int, int> secondary = <int, int>{};
  for (final String line in maps.split('\n')) {
    final (int, int, String, int)? m = _parseMapsLine(line);
    if (m == null) continue;
    final (int start, int end, String name, int inode) = m;
    final String? g = mappingGroupOf(name, inode: inode);
    if (g == null) continue;
    final int size = end - start;
    final (int, int) acc = groups[g] ?? (0, 0);
    groups[g] = (acc.$1 + size, acc.$2 + 1);
    if (g == 'scudo:secondary') {
      // 按 64 KB 取整（每块前后带保护页，同一种分配大小落在同一档）。
      final int bucket = (size + 0xFFFF) & ~0xFFFF;
      secondary[bucket] = (secondary[bucket] ?? 0) + 1;
    }
  }
  if (groups.isEmpty) return null;
  final List<MapEntry<String, (int, int)>> big = groups.entries.toList()
    ..sort((a, b) => b.value.$1.compareTo(a.value.$1));
  final StringBuffer b = StringBuffer('vm=[')
    ..write(
      big
          .take(top)
          .map((e) => '${e.key} ${_mb(e.value.$1)}/${e.value.$2}')
          .join('; '),
    )
    ..write(']');
  if (secondary.isNotEmpty) {
    final List<MapEntry<int, int>> sizes = secondary.entries.toList()
      ..sort((a, b) => (b.key * b.value).compareTo(a.key * a.value));
    b.write(
      ' sec=[${sizes.take(5).map((e) => '${_mb(e.key)}×${e.value}').join(' ')}]',
    );
  }
  return b.toString();
}

/// 后台 isolate 读 `/proc/self/maps` 并汇总匿名映射分组（顶层函数，不捕获任何上下文）。
String? _readNativeMapsSync(String mapsPath) {
  try {
    return describeMaps(File(mapsPath).readAsStringSync());
  } on FileSystemException {
    return null;
  }
}

/// `vm=[…] sec=[…]`：匿名映射分组。经 [runIsolateWithRoots] 在后台 isolate 读完并
/// 逐行解析 `/proc/self/maps`，不阻塞主线程（Issue #6307）。
Future<String?> nativeMapsProbe() {
  final String? override = debugNativeMapsPathOverride;
  if (override == null && !_hasProc) return Future<String?>.value(null);
  final String path = override ?? '/proc/self/maps';
  return runIsolateWithRoots<String?>(
    () => _readNativeMapsSync(path),
    debugName: 'native-maps-probe',
  );
}

/// `/proc/self/smaps` 正文 → 按映射组（含文件映射，按「上级目录/文件名」——词典、模型各自
/// 一个目录、文件名常相同）累计 Rss，前 [top] 项。
@visibleForTesting
String describeSmapsRss(String smaps, {int top = 16}) {
  final Map<String, int> rss = <String, int>{};
  String? current;
  for (final String line in smaps.split('\n')) {
    final (int, int, String, int)? m =
        RegExp(r'^[0-9a-f]+-[0-9a-f]+ ').hasMatch(line)
        ? _parseMapsLine(line)
        : null;
    if (m != null) {
      final (int _, int _, String name, int inode) = m;
      current =
          mappingGroupOf(name, inode: inode) ??
          (name.isEmpty ? 'file?' : _lastTwoSegments(name));
      continue;
    }
    if (current != null && line.startsWith('Rss:')) {
      final int? kb = int.tryParse(
        line.substring(4).trim().split(RegExp(r'\s+')).first,
      );
      if (kb != null) rss[current] = (rss[current] ?? 0) + kb * 1024;
    }
  }
  final List<MapEntry<String, int>> sorted = rss.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return sorted.take(top).map((e) => '${e.key} ${_mb(e.value)}').join('; ');
}

/// `/data/app/…/base.apk` → `…/base.apk` 的后两段：`dict_a/blobs.bin`。
String _lastTwoSegments(String path) {
  final List<String> parts = path
      .split('/')
      .where((String s) => s.isNotEmpty)
      .toList();
  return parts.length <= 1 ? path : parts.sublist(parts.length - 2).join('/');
}

final Set<int> _dumped = <int>{};
final Set<int> _fileDumped = <int>{};

/// 后台 isolate 一次性读取全部线程累计 CPU 与 `/proc/self/smaps`（顶层函数，不捕获
/// 主线程回调）。
(String, String) _readSmapsAndCpuDumpSync() {
  final Map<int, ProcThreadStat> threads = readProcThreads();
  final String cpu =
      describeThreadCpuDelta(const <int, ProcThreadStat>{}, threads, top: 40) ??
      '-';
  try {
    return (describeSmapsRss(File('/proc/self/smaps').readAsStringSync()), cpu);
  } on Object catch (e) {
    return ('smaps! $e', cpu);
  }
}

/// 每次采样后调用：malloc 首次越过 [kNativeAttributionDumpThresholdsMb] 某一档、或文件映射
/// 常驻（[fileRssMb]）首次越过 [kFileRssDumpThresholdsMb] 某一档时，后台读 smaps + 全部线程
/// 累计 CPU，交给 [sink]。两项都取不到（非 Android）时什么都不做；一次采样最多 dump 一份。
void maybeDumpNativeAttribution(
  int? mallocMb,
  void Function(String text) sink, {
  int? fileRssMb,
}) {
  if (!_hasProc) return;
  final String? trigger = nativeAttributionDumpTrigger(mallocMb, fileRssMb);
  if (trigger == null) return;
  runIsolateWithRoots<(String, String)>(
        _readSmapsAndCpuDumpSync,
        debugName: 'native-attribution-dump',
      )
      .then(((String, String) dump) {
        sink('$trigger rss=[${dump.$1}] 累计${dump.$2}');
      })
      .catchError((Object e) {
        sink('$trigger smaps! $e 累计-');
      });
}

/// 这次采样该不该 dump、因为哪一档（`malloc≥800MB` / `file≥1024MB`）；都没越新档返回 null。
/// 每档只报一次（记进已 dump 集合）。
@visibleForTesting
String? nativeAttributionDumpTrigger(int? mallocMb, int? fileRssMb) {
  if (mallocMb != null) {
    for (final int t in kNativeAttributionDumpThresholdsMb) {
      if (mallocMb >= t && _dumped.add(t)) return 'malloc≥${t}MB';
    }
  }
  if (fileRssMb != null) {
    for (final int t in kFileRssDumpThresholdsMb) {
      if (fileRssMb >= t && _fileDumped.add(t)) return 'file≥${t}MB';
    }
  }
  return null;
}

/// `/proc/self/status` 正文里的 `RssFile:`（MB）；没有返回 null。
@visibleForTesting
int? parseProcStatusFileRssMb(String? status) {
  if (status == null) return null;
  final RegExpMatch? m = RegExp(
    r'^RssFile:\s*(\d+)\s*kB',
    multiLine: true,
  ).firstMatch(status);
  return m == null ? null : int.parse(m.group(1)!) >> 10;
}

int? _fileRssMb() {
  try {
    return parseProcStatusFileRssMb(
      File('/proc/self/status').readAsStringSync(),
    );
  } on FileSystemException {
    return null;
  }
}

/// [nativeAttributionDumpProbe] 的 dump 去处（生产启动时接到诊断日志）。
void Function(String text)? nativeAttributionSink;

/// 采样探针形态的 dump 触发器：不出读数（返回 null），只在 malloc 越档时触发 dump。
String? nativeAttributionDumpProbe() {
  final void Function(String text)? sink = nativeAttributionSink;
  if (sink != null && _hasProc) {
    maybeDumpNativeAttribution(
      nativeHeapAllocatedMb(),
      sink,
      fileRssMb: _fileRssMb(),
    );
  }
  return null;
}

/// 测试收尾：清掉跨调用状态。
@visibleForTesting
void resetNativeAttributionProbe() {
  _probeResetEpoch++;
  _lastThreads = <int, ProcThreadStat>{};
  _dumped.clear();
  _fileDumped.clear();
  debugDescribeMapsCallsInCurrentIsolate = 0;
  debugReadProcThreadsCallsInCurrentIsolate = 0;
  debugNativeMapsPathOverride = null;
  debugProcTaskDirOverride = null;
  debugProcStatPathOverride = null;
}
