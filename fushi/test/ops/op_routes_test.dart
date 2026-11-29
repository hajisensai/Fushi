import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show StorageReadonlyException;
import 'package:fushi_engine/media/library_agent/library_changeset.dart'
    show LibraryChangesetFailure, LibraryChangesetOutcome;

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造路由表时不应访问 ref');
}

/// 五个域各自只测了自己的路由表；这里测合起来之后的整张表——两个域撞上同一个
/// method+path 时，服务端按注册顺序只认第一条，另一条静默变成死路由。
void main() {
  final List<CtlRoute> routes = buildOpRoutes(
    OpContext(ref: _UnusedRef(), focusMainWindow: () async {}),
  );

  test('整张路由表非空且都在 /api/admin/ 下', () {
    expect(routes.length, greaterThan(50));
    for (final CtlRoute route in routes) {
      expect(route.pattern, startsWith('/api/admin/'), reason: route.pattern);
    }
  });

  test('跨域 method+path 不重复', () {
    final Set<String> seen = <String>{};
    for (final CtlRoute route in routes) {
      final String id = '${route.method} ${route.pattern}';
      expect(seen.add(id), isTrue, reason: '重复路由：$id');
    }
  });

  test('不遮住内置的 status / open / lookup / quit', () {
    for (final String builtin in <String>[
      kCtlStatusPath,
      kCtlOpenPath,
      kCtlLookupPath,
      kCtlQuitPath,
    ]) {
      for (final CtlRoute route in routes) {
        expect(
          route.match(builtin),
          isNull,
          reason: '${route.pattern} 会吞掉内置路径 $builtin',
        );
      }
    }
  });

  test('旧路径带可用性的路由：建完路由表就有门，不等有人取操作目录', () {
    // 描述在 buildOpRoutes 里当场挂到手写路由上。以前目录是「第一次访问
    // /api/admin/ops* 才组装」，HTTP 直连一条旧路由有没有门取决于调用顺序。
    final int gated = routes
        .where(
          (CtlRoute r) =>
              r.availability != null ||
              r.listingAvailability != null ||
              r.availabilityFor != null,
        )
        .length;
    expect(gated, greaterThan(150));
  });

  test('存储层的只读拒绝在每条域路由的入口上翻译成 422 rejected（与声明的只读门同一条）', () {
    final CtlFailure? failure = translateStorageFailure(
      const StorageReadonlyException('DELETE FROM x'),
    );
    expect(failure?.status, 422);
    expect(failure?.code, 'rejected');
    expect(failure?.message, '数据已迁移到新版，旧版处于只读状态');
    expect(translateStorageFailure(StateError('x')), isNull);
    // 变更集执行器包了一层（带撤销载荷）：按包着的原因认。
    expect(
      translateStorageFailure(
        LibraryChangesetFailure(
          LibraryChangesetOutcome(dryRun: false),
          const StorageReadonlyException('UPDATE x'),
          StackTrace.empty,
        ),
      )?.code,
      'rejected',
    );
    final List<CtlRoute> domain = buildDomainOpRoutes(
      OpContext(ref: _UnusedRef(), focusMainWindow: () async {}),
    );
    expect(domain, isNotEmpty);
    for (final CtlRoute route in domain) {
      // 已经接过 translateStorageFailure：再接一个别的会抛。
      expect(
        () => route.bindFailureTranslator((Object _) => null),
        throwsStateError,
        reason: '${route.method} ${route.pattern}',
      );
    }
  });

  test('CLI 命令组名不重复，也不和内置命令重名', () {
    final Set<String> names = <String>{
      'status',
      'start',
      'open',
      'lookup',
      'quit',
    };
    for (final CtlCommandGroup group in kCtlCommandGroups) {
      expect(names.add(group.name), isTrue, reason: '重名命令组：${group.name}');
    }
  });
}
