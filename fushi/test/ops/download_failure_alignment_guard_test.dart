// tests-for-changes: fushi/lib/src/ops/**
// tests-for-changes: fushi/lib/src/sync/**
// tests-for-changes: packages/fushi_engine/lib/sync/**
// tests-for-changes: packages/fushi_server/lib/src/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show VideoDownloadBackendUnavailable;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadAlreadyQueued, VideoDownloadPipelineActionRequired;
import 'package:fushi_engine/sync/downloads/download_failures.dart';
import 'package:fushi_engine/sync/downloads/download_ops.dart';
import 'package:fushi_engine/sync/subscriptions/subscription_ops.dart';

import 'package:fushi/src/ops/ctl_download_job_routes.dart';
import 'package:fushi/src/ops/ctl_video_discovery_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-5854：下载域异常 → [CtlFailure] 全仓只有一张表（engine `download_failures.dart`
/// 的 [downloadCtlFailure]），每个会碰到这些异常的调用面都从它派生。以前两份表分叉：
/// 同一个「要用户先处理下载后端」，`dl add` 回 409 `action_required`，`video get`
/// （发现页入队）回 422 `rejected`；后端不可用在 `dl add` 那份里根本没有，穿出成 500。

/// 构建期不碰 ref；任何访问都说明构建路由表时越界读了 app 状态。
class _NoRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('构建路由表时不应访问 ref：${invocation.memberName}');
}

/// 表要认的下载域异常（每种一个样本）与约定的错误码。
final List<({Object error, int status, String code})> _samples =
    <({Object error, int status, String code})>[
      (
        error: const VideoDownloadBackendUnavailable('no backend'),
        status: 409,
        code: 'action_required',
      ),
      (
        error: const VideoDownloadPipelineActionRequired('needs setup'),
        status: 409,
        code: 'action_required',
      ),
      (
        error: const VideoDownloadAlreadyQueued('already queued'),
        status: 409,
        code: 'conflict',
      ),
      (error: const FormatException('bad'), status: 400, code: 'bad_request'),
      (error: ArgumentError('bad'), status: 400, code: 'bad_request'),
    ];

/// 表在操作面上只许被引用、不许重写：这些类型在操作面目录里出现在 `catch` / `is` /
/// 模式里，就是又写了一份映射。
const Set<String> _mappedTypes = <String>{
  'VideoDownloadBackendUnavailable',
  'VideoDownloadPipelineActionRequired',
  'VideoDownloadAlreadyQueued',
};

/// 操作面目录（相对 `fushi/`）：app 控制通道与 AI 操作、app 当 host、engine 的跨宿主
/// 操作、服务端。
const List<String> _opSurfaceDirs = <String>[
  'lib/src/ops',
  'lib/src/sync',
  '../packages/fushi_engine/lib/sync',
  '../packages/fushi_server/lib/src',
];

const String _tableFile =
    '../packages/fushi_engine/lib/sync/downloads/download_failures.dart';

/// [unit] 里按类型认下载域异常的位置（`on T`、`is T`、`T(...)` 模式、`T x` 模式）。
List<String> _typeTestsIn(CompilationUnit unit, String path) {
  final List<String> hits = <String>[];
  void check(TypeAnnotation? type, AstNode at) {
    final String? name = type is NamedType ? type.name.lexeme : null;
    if (name != null && _mappedTypes.contains(name)) {
      final int line = unit.lineInfo.getLocation(at.offset).lineNumber;
      hits.add('$path:$line ${at.toSource()}');
    }
  }

  for (final CatchClause c in nodesOf<CatchClause>(unit)) {
    check(c.exceptionType, c.exceptionType ?? c);
  }
  for (final IsExpression e in nodesOf<IsExpression>(unit)) {
    check(e.type, e);
  }
  for (final ObjectPattern p in nodesOf<ObjectPattern>(unit)) {
    check(p.type, p);
  }
  for (final DeclaredVariablePattern p in nodesOf<DeclaredVariablePattern>(
    unit,
  )) {
    check(p.type, p);
  }
  return hits;
}

void main() {
  test('映射表：每种下载域异常对应约定的状态码与短码', () {
    for (final ({Object error, int status, String code}) s in _samples) {
      final CtlFailure? f = downloadCtlFailure(s.error);
      expect(f, isNotNull, reason: '${s.error.runtimeType} 不在表里');
      expect((f!.status, f.code), (s.status, s.code), reason: '${s.error}');
    }
    expect(downloadCtlFailure(StateError('x')), isNull);
  });

  group('每个调用面的路由都接了这张表', () {
    test('下载任务（三个面）与订阅（三个面）', () {
      for (final DownloadOpMount mount in <DownloadOpMount>[
        DownloadOpMount.app,
        DownloadOpMount.server,
        DownloadOpMount.interconnect,
      ]) {
        final List<FushiOp> ops = buildDownloadOps(
          mount,
          DownloadOpHost(
            facade:
                (
                  String? device, {
                  required bool forAdd,
                  required bool undoable,
                }) async => null,
          ),
        );
        expect(ops, isNotEmpty);
        for (final FushiOp op in ops) {
          expect(mapsDownloadFailures(op.route), isTrue, reason: op.id);
        }
      }
      for (final SubscriptionOpMount mount in <SubscriptionOpMount>[
        SubscriptionOpMount.app,
        SubscriptionOpMount.server,
        SubscriptionOpMount.interconnect,
      ]) {
        final List<FushiOp> ops = buildSubscriptionOps(
          mount,
          SubscriptionOpHost(host: () => null),
        );
        expect(ops, isNotEmpty);
        for (final FushiOp op in ops) {
          expect(mapsDownloadFailures(op.route), isTrue, reason: op.id);
        }
      }
    });

    test('改名 / 移动、边下边播与发现页入队（app）', () {
      final List<FushiOp> pipelineOps = buildDownloadJobPipelineOpsFor(
        () => null,
      );
      expect(pipelineOps.map((FushiOp op) => op.id), <String>[
        'downloads.job.relocate',
        'downloads.job.import-early',
      ]);
      for (final FushiOp op in pipelineOps) {
        expect(mapsDownloadFailures(op.route), isTrue, reason: op.id);
      }
      final FushiOp acquire = buildVideoDiscoveryOps(
        OpDescribeKit(OpContext(ref: _NoRef(), focusMainWindow: () async {})),
      ).singleWhere((FushiOp op) => op.decl == VideoDiscoveryOps.acquire);
      expect(mapsDownloadFailures(acquire.route), isTrue);
    });
  });

  test('同一异常：经下载任务路由与表给出的错误码一致（两入口不一致就红）', () async {
    for (final ({Object error, int status, String code}) s in _samples) {
      final OpInvoker invoker = OpInvoker(
        OpCatalog(
          buildDownloadOps(
            DownloadOpMount.server,
            DownloadOpHost(
              facade:
                  (
                    String? device, {
                    required bool forAdd,
                    required bool undoable,
                  }) async =>
                      Error.throwWithStackTrace(s.error, StackTrace.current),
            ),
          ),
        ),
      );
      final Object thrown = await invoker
          .invoke(DownloadOpMount.server.list.id, const <String, Object?>{})
          .then<Object>(
            (OpInvocation _) => 'no error',
            onError: (Object e) => e,
          );
      // 发现页入队的路由接的是同一个翻译（上一组用例按 identical 查过），所以这里与
      // 表一致 = 两个入口一致。
      expect(thrown, isA<CtlFailure>(), reason: '${s.error}');
      final CtlFailure f = thrown as CtlFailure;
      final CtlFailure table = downloadCtlFailure(s.error)!;
      expect(
        (f.status, f.code),
        (table.status, table.code),
        reason: '${s.error}',
      );
    }
  });

  test('操作面目录里没有第二份映射（除表文件外不按类型认这些异常）', () {
    final List<String> hits = <String>[];
    for (final String dir in _opSurfaceDirs) {
      final List<File> files =
          Directory(dir)
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))
              .toList()
            ..sort((File a, File b) => a.path.compareTo(b.path));
      expect(files, isNotEmpty, reason: '扫描面 $dir 是空的（目录挪了？）');
      for (final File file in files) {
        final String path = file.path.replaceAll(r'\', '/');
        if (path == _tableFile) continue;
        hits.addAll(_typeTestsIn(DartSource.file(file.path).unit, path));
      }
    }
    expect(
      hits,
      isEmpty,
      reason: '下载域异常的换码只在 download_failures.dart 写一次；改用 downloadCtlFailure',
    );
  });
}
