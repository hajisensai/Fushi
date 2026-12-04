// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_cli/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**
// 源码守卫（batch3 N1）：往下载后端「加种子」只有两条路。
//
// 旧 JSON 下载计划系统（番剧下载服务 / 选种对话框 / 通用磁力推送 / 旧订阅）各自
// 直接调 `TorrentBackend.addTorrent`，于是同一颗种子有两套任务系统、两份状态：
// 管线表里没有它，下载页、互联、CLI 都看不到，完成后的导入也走另一条路。那套系统
// 删掉之后，加种子只剩：
//   1. 下载管线（`VideoDownloadPipelineService`：经 [TorrentAddCoordinator]，
//      暂停态加种子直接调 `addTorrentMetainfoPaused`）；
//   2. 互联 host 的引擎路由（对端的 `InterconnectTorrentEngineBackend.addTorrent`
//      落到本机后端，那是后端实现本身的另一半）。
// 后端实现文件里的 `Future<bool> addTorrent(` 是声明，不是调用，不受限制。新入口
// 要下载就 `pipeline.enqueue` / `enqueueManual`，不要绕过管线直接加种子。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 扫描的源码根（相对 `fushi/`）。
const List<String> _roots = <String>[
  'lib',
  '../packages/fushi_engine/lib',
  '../packages/fushi_server/lib',
  '../packages/fushi_cli/lib',
];

/// 允许直接调用后端加种子方法的文件（相对 `fushi/`，`/` 分隔）。
const Set<String> _allowed = <String>{
  '../packages/fushi_engine/lib/media/torrent/torrent_add_coordinator.dart',
  '../packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart',
  '../packages/fushi_engine/lib/sync/torrent_engine/host_torrent_engine_routes.dart',
};

/// `TorrentBackend` 上的加种子方法调用（`.addTorrent(` / `.addTorrentMetainfo(` /
/// `.addTorrentMetainfoPaused(`）。声明形态（`Future<bool> addTorrent(`）前面没有 `.`。
final RegExp _addCall = RegExp(
  r'\.(addTorrent|addTorrentMetainfo|addTorrentMetainfoPaused)\s*\(',
);

/// [source] 里非注释行上的加种子调用，形如 `行号: 源码行`。
List<String> _addCallLines(String source) {
  final List<String> hits = <String>[];
  final List<String> lines = source.split('\n');
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    final String trimmed = line.trimLeft();
    if (trimmed.startsWith('//')) continue;
    if (_addCall.hasMatch(line)) hits.add('${i + 1}: $trimmed');
  }
  return hits;
}

void main() {
  test('扫描器自检：认得出调用，不把声明 / 注释 / 其它 add 方法算进去', () {
    const String sample = '''
  @override
  Future<bool> addTorrent(String magnet) async => true;
  // backend.addTorrent(magnet) 只是注释
  await backend.addTorrent(magnet, category: c);
  await client.addTorrentFile(path);
  await backend
      .addTorrentMetainfo(bytes);
  await backend.addTrackers(id, urls);
''';
    expect(_addCallLines(sample), <String>[
      '4: await backend.addTorrent(magnet, category: c);',
      '7: .addTorrentMetainfo(bytes);',
    ]);
  });

  test('加种子只走下载管线与互联引擎路由', () {
    final Map<String, List<String>> offenders = <String, List<String>>{};
    int scanned = 0;
    for (final String root in _roots) {
      final Directory dir = Directory(root);
      expect(dir.existsSync(), isTrue, reason: '扫描根 $root 不存在（路径变了要同步本守卫）');
      for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        scanned++;
        final String rel = p.posix.joinAll(p.split(entity.path));
        if (_allowed.contains(rel)) continue;
        final List<String> hits = _addCallLines(entity.readAsStringSync());
        if (hits.isNotEmpty) offenders[rel] = hits;
      }
    }
    expect(scanned, greaterThan(100), reason: '扫描根下应有大量源码，0 说明路径错了');
    expect(
      offenders,
      isEmpty,
      reason:
          '直接往后端加种子会绕开下载管线（任务表、判重、导入、互联都看不到它）；'
          '改成 pipeline.enqueue / enqueueManual',
    );
  });

  test('白名单里的文件仍然存在且确有调用（删了 / 改了就收紧白名单）', () {
    for (final String rel in _allowed) {
      final File file = File(rel);
      expect(file.existsSync(), isTrue, reason: rel);
      expect(_addCallLines(file.readAsStringSync()), isNotEmpty, reason: rel);
    }
  });
}
