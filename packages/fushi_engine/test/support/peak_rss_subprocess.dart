// 峰值内存断言的父进程侧：在全新子进程里跑 worker，取回它自己测得的 RSS 数字。
//
// 为什么不在测试进程里量：`package:test` 在同一进程里并发跑多个测试文件，
// `ProcessInfo.maxRss` / `currentRss` 是整个进程的数，别的文件的分配会把它推高
// （伪红）；进程早有高峰时「峰值没再涨」又会让回归也过（假绿）。全新子进程只跑
// 被测操作，基线与峰值都只属于它。
//
// worker 一侧用 `peak_rss_worker_kit.dart` 的 [measurePeakRss]。
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 跑子进程用的 Dart VM。`dart test` 下就是 [Platform.resolvedExecutable]；包测试
/// 走 `flutter test` 时它是 `flutter_tester`，配套的 VM 在同一份 Flutter SDK 的
/// `bin/cache/dart-sdk/bin/` 下，沿祖先目录找。找不到就抛错，不静默跳过。
String dartExecutable() {
  final File self = File(Platform.resolvedExecutable);
  final String name = p.basename(self.path).toLowerCase();
  if (name == 'dart' || name == 'dart.exe') return self.path;
  final String exe = Platform.isWindows ? 'dart.exe' : 'dart';
  for (
    Directory dir = self.parent;
    dir.parent.path != dir.path;
    dir = dir.parent
  ) {
    final File candidate = File(p.join(dir.path, 'dart-sdk', 'bin', exe));
    if (candidate.existsSync()) return candidate.path;
  }
  throw StateError('找不到 Dart VM：${self.path} 不是 dart，祖先目录下也没有 dart-sdk');
}

/// 一次 worker 的测量：[baseline] 是被测操作开始前子进程的峰值 RSS，[peak] 是
/// 操作（含各个检查点）之后的峰值 RSS，单位字节。
class PeakRssReport {
  const PeakRssReport(this.baseline, this.peaks, this.extra);

  final int baseline;

  /// 每个检查点之后的峰值 RSS，按顺序；至少一个。
  final List<int> peaks;

  /// worker 回传的其它字段。
  final Map<String, Object?> extra;

  int get peak => peaks.last;

  /// 第 [i] 个检查点相对基线的增量。
  int growthAt(int i) => peaks[i] - baseline;

  int get growth => peak - baseline;
}

/// 在全新子进程里跑 [workerScript]（相对包根目录或绝对路径），[args] 原样传入，
/// 取回 worker 最后一行 stdout 的 JSON。worker 非零退出就让测试失败并带上输出。
Future<PeakRssReport> runPeakRssWorker(
  String workerScript,
  List<String> args,
) async {
  final Uri? config = await Isolate.packageConfig;
  final ProcessResult result = await Process.run(dartExecutable(), <String>[
    if (config != null) '--packages=${config.toFilePath()}',
    workerScript,
    ...args,
  ]);
  expect(
    result.exitCode,
    0,
    reason: 'worker failed\nstdout: ${result.stdout}\nstderr: ${result.stderr}',
  );
  final String last = LineSplitter.split((result.stdout as String).trim()).last;
  final Map<String, Object?> json = (jsonDecode(last) as Map<dynamic, dynamic>)
      .cast<String, Object?>();
  return PeakRssReport(
    json['baseline']! as int,
    (json['peaks']! as List<dynamic>).cast<int>(),
    json,
  );
}
