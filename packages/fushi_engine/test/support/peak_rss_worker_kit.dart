// 峰值内存 worker 一侧的工具（不依赖 package:test，子进程里直接 import）。
// 父进程侧见 `peak_rss_subprocess.dart`。
import 'dart:convert';
import 'dart:io';

/// 先记基线峰值 RSS，再依次执行 [steps]（每步之后记一次峰值），最后往 stdout
/// 打一行 JSON：`{"baseline":N,"peaks":[...]}`，[extra] 并入同一个对象。
///
/// 基线取操作开始前的 `maxRss`，所以子进程启动与加载代码的占用不计入增量；
/// 调用方应在调用前自己做完与被测操作无关的准备（生成数据、热身）。
Future<void> measurePeakRss(
  List<Future<void> Function()> steps, {
  Map<String, Object?> Function()? extra,
}) async {
  final int baseline = ProcessInfo.maxRss;
  final List<int> peaks = <int>[];
  for (final Future<void> Function() step in steps) {
    await step();
    peaks.add(ProcessInfo.maxRss);
  }
  stdout.writeln(
    jsonEncode(<String, Object?>{
      'baseline': baseline,
      'peaks': peaks,
      if (extra != null) ...extra(),
    }),
  );
}
