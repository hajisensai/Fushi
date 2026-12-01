// 架构重构 N4（审计 app-server-download-runtime-fork）：下载管线与内容订阅只由引擎的
// 下载运行时（download_runtime.dart）组装。
//
// 以前 app 与 fushi_server 各自 new 管线，管线的新能力以可空钩子加入，宿主不接也编得过，
// 于是服务端静默缺功能（跳过特典无效、投递后 resume 不落盘……）。现在宿主只交
// `DownloadRuntimeAssembly`（@hostAssembly，全部 required，没有的能力写成 HostSlot 的
// 「不适用 / 未接」）；管线向宿主要的能力是 `VideoDownloadPipelineHooks`（同样 @hostAssembly，
// 管线构造器 required），管线新增钩子时两端装配与测试一起编不过。这条守卫再堵住「绕过运行时、
// 在宿主里直接 new 一个管线」的回头路。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 生产代码根（相对 packages/fushi_engine）。
const List<String> _roots = <String>[
  'lib',
  '../fushi_server/lib',
  '../../fushi/lib',
];

/// 唯一允许构造的文件。
const String _runtime = 'lib/media/video/download/download_runtime.dart';

/// `new` 一个管线 / 订阅服务（构造器声明本身 `Xxx({` 不算），或拆下构造器
/// （`Xxx.new`）留到别处再调——两种写法都是绕过运行时的构造。
final RegExp _construct = RegExp(
  r'\bVideoDownload(?:Pipeline|Subscription)Service(?:\((?!\{)|\.new\b)',
);

void main() {
  test('生产代码只在 download_runtime.dart 里构造下载管线与订阅服务', () {
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final String root in _roots) {
      final Directory dir = Directory(root);
      expect(dir.existsSync(), isTrue, reason: '找不到生产代码根 $root');
      for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        scanned++;
        final String rel = p.normalize(entity.path).replaceAll(r'\', '/');
        if (rel == _runtime) continue;
        final List<String> lines = entity.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (_construct.hasMatch(line)) offenders.add('$rel:${i + 1}: $line');
        }
      }
    }
    expect(scanned, greaterThan(100), reason: '扫描范围不对：几乎没扫到文件');
    expect(
      offenders,
      isEmpty,
      reason:
          '宿主不直接 new 管线 / 订阅服务：交一份 DownloadRuntimeAssembly 给 '
          'DownloadRuntime.start（download_runtime.dart）',
    );
  });
}
