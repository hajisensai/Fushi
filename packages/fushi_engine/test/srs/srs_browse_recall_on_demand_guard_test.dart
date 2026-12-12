// 浏览页的保持率不整表打 RWKV 分（BUG-5999）。源码守卫，钉住这件事：
//
// 整表打分的入口 `instantRecallNow`（全部按 RWKV 排队的复习卡此刻的回忆率）在生产代码里只剩声明、实现与远程
// 协议的那几处（旧版远程客户端还会调它）。浏览上下文（`srsBrowseContext`）以前每条查询 / 计数前都调它，一次刷新
// 整表打三次分；现在保持率由浏览内核在真用到时按需向库要（`SrsDbStore.browseCommand` 的 `needRecall`，按 RWKV
// 日志版本 + 时间桶缓存）。谁再在生产代码里调它（比如又把它塞回浏览上下文），这里就红。
//
// 行为面（一次刷新最多打一次分、复用不打分、曲线一次往返）由
// `packages/fushi_engine/test/srs/srs_rwkv_service_test.dart` 的计数用例与内核 `native/fushi_fsrs/src/store/browse.rs`
// 的 `recall_is_scored_on_demand_and_shared_under_one_key` 钉住。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 仓库根（本测试在 packages/fushi_engine 下跑）。
const String _kRepoRoot = '../..';

final RegExp _kWholeTable = RegExp(r'\binstantRecallNow\b');

/// 允许出现的地方（相对仓库根，正斜杠）：声明、实现、远程协议的操作目录 / 主机分派 / 客户端 stub。
const Set<String> _kAllowed = <String>{
  'packages/fushi_engine/lib/srs/srs_collection.dart',
  'packages/fushi_engine/lib/srs/srs_db_store.dart',
  'packages/fushi_engine/lib/srs/srs_collection_ops.dart',
  'packages/fushi_engine/lib/srs/srs_remote_store.dart',
  'fushi/lib/src/srs/srs_remote_store_client.dart',
};

/// 生产代码目录：各包与 app 的 lib / bin / tool。
List<Directory> _productionDirs() {
  final List<Directory> out = <Directory>[];
  final List<Directory> packages = <Directory>[
    Directory(p.join(_kRepoRoot, 'fushi')),
    ...Directory(
      p.join(_kRepoRoot, 'packages'),
    ).listSync().whereType<Directory>(),
  ];
  for (final Directory pkg in packages) {
    for (final String sub in const <String>['lib', 'bin', 'tool']) {
      final Directory d = Directory(p.join(pkg.path, sub));
      if (d.existsSync()) out.add(d);
    }
  }
  return out;
}

String _relative(String path) =>
    p.relative(path, from: _kRepoRoot).replaceAll(r'\', '/');

void main() {
  test('整表 RWKV 回忆率（instantRecallNow）不进生产代码的调用点', () {
    final List<String> offenders = <String>[];
    for (final Directory dir in _productionDirs()) {
      for (final File f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final String rel = _relative(f.path);
        if (_kAllowed.contains(rel)) continue;
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String code = lines[i].split('//').first;
          if (_kWholeTable.hasMatch(code)) offenders.add('$rel:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '浏览页的保持率由浏览内核按需要（SrsDbStore.browseCommand 的 needRecall），'
          '不在取上下文时整表打分（BUG-5999）',
    );
  });

  test('浏览上下文不带回忆率', () {
    final String browse = File(
      p.join(_kRepoRoot, 'packages/fushi_engine/lib/srs/srs_browse.dart'),
    ).readAsStringSync();
    expect(browse, isNot(contains("'recall':")));
  });
}
