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
// 后端实现文件里的 `Future<bool> addTorrent(` 是声明，不是调用，不受限制；包装后端的
// 装饰层（观测总线的写后作废、合成视图的投递路由）在 `@override` 的同名方法里把调用
// 原样转给内层后端，也是后端契约的实现、不是新入口——调用装饰层的地方照样被扫到。
// 新入口要下载就 `pipeline.enqueue` / `enqueueManual`，不要绕过管线直接加种子。
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/ast_receiver.dart';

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
  // 下载管线的入队阶段（batch6 N5 从管线本体拆出）。
  '../packages/fushi_engine/lib/media/video/download/video_download_pipeline/stage_enqueue.part.dart',
  '../packages/fushi_engine/lib/sync/torrent_engine/host_torrent_engine_routes.dart',
};

/// `TorrentBackend` 上的加种子方法。
const Set<String> _addMethods = <String>{
  'addTorrent',
  'addTorrentMetainfo',
  'addTorrentMetainfoPaused',
};

/// [source] 里对加种子方法带接收者的调用（`x.addTorrent(…)` 等），形如 `行号: 源码行`
/// （行号取方法名所在行）。声明与注释不是调用；`@override` 的同名方法体里的调用是装饰层
/// 把契约原样转给内层后端（[_isDecoratorForward]），不算入口。
List<String> _addCallLines(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _AddCallVisitor visitor = _AddCallVisitor();
  unit.accept(visitor);
  final LineInfo lineInfo = unit.lineInfo;
  final List<String> lines = source.split('\n');
  return <String>[
    for (final MethodInvocation call in visitor.calls)
      _hitLine(lines, lineInfo.getLocation(call.methodName.offset).lineNumber),
  ];
}

String _hitLine(List<String> lines, int line) =>
    '$line: ${lines[line - 1].trim()}';

/// [call] 是不是 `@override` 的同名方法把调用原样转给内层后端（装饰层）。
bool _isDecoratorForward(MethodInvocation call) {
  final MethodDeclaration? method = call
      .thisOrAncestorOfType<MethodDeclaration>();
  if (method == null || method.name.lexeme != call.methodName.name) {
    return false;
  }
  return method.metadata.any((Annotation a) => a.name.name == 'override');
}

class _AddCallVisitor extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> calls = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!isBareCall(node) &&
        _addMethods.contains(node.methodName.name) &&
        !_isDecoratorForward(node)) {
      calls.add(node);
    }
    super.visitMethodInvocation(node);
  }
}

void main() {
  test('扫描器自检：认得出调用，不把声明 / 注释 / 其它 add 方法算进去', () {
    const String sample = '''
class Decorator implements TorrentBackend {
  @override
  Future<bool> addTorrent(String m) => _mutating(() => inner.addTorrent(m));
  @override
  Future<bool> addTorrentMetainfo(Object b) => inner.addTorrentMetainfoPaused(b);
  Future<bool> enqueue(String m) => inner.addTorrent(m);
}
Future<void> f() async {
  // backend.addTorrent(magnet) 只是注释
  await backend.addTorrent(magnet, category: c);
  await client.addTorrentFile(path);
  await backend
      .addTorrentMetainfo(bytes);
  await backend.addTrackers(id, urls);
}
''';
    // 装饰层同名转交（行 3）不算；转给内层的**别的**加种子方法（行 5）与不是
    // override 的方法（行 6）照样算入口。
    expect(_addCallLines(sample), <String>[
      '5: Future<bool> addTorrentMetainfo(Object b) => inner.addTorrentMetainfoPaused(b);',
      '6: Future<bool> enqueue(String m) => inner.addTorrent(m);',
      '10: await backend.addTorrent(magnet, category: c);',
      '13: .addTorrentMetainfo(bytes);',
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
