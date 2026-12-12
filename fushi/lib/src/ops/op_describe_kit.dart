import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/ops/op_context.dart';

/// 各域操作共用的工具：在撤销 / 组合闭包里调别的操作（安装的撤销 = 卸载），以及几种
/// 通用撤销形态与可用性谓词。只拼现有实现，不写业务逻辑（spec §4）。
///
/// 调别的操作有两条路：已迁到 [OpSpec] 的用 [invoke]（按声明对象找，参数照声明校验）；
/// 还在旧路径上的域只能用字符串引用（[callRoute] / [route] /
/// [readListField]，按 `METHOD pattern` 找）。字符串引用由
/// `fushi/test/ops/op_catalog_ratchet_guard_test.dart` 卡住：每个文件的引用处数只减
/// 不增（基线 `test/ops/goldens/op_legacy_surface.json`），且不许出现已迁操作的路由
/// 模式。目标已迁到 [OpSpec] 的字符串引用在 [route] 里抛错。
class OpDescribeKit {
  /// [routes] 可以后给（[attach]）：[OpSpec] 来路的操作要先拿到 kit 才能构造，
  /// 路由表由它们派生。撤销 / 组合闭包都是执行时才查表。
  OpDescribeKit(this.context, [List<CtlRoute>? routes]) {
    if (routes != null) attach(routes);
  }

  final OpContext context;
  Map<String, CtlRoute> _routes = const <String, CtlRoute>{};
  Map<OpSpec, FushiOp> _ops = Map<OpSpec, FushiOp>.identity();

  /// 装上整张路由表（含 [OpSpec] 派生的路由）。
  void attach(List<CtlRoute> routes) {
    _routes = <String, CtlRoute>{
      for (final CtlRoute route in routes)
        '${route.method} ${route.pattern}': route,
    };
    _ops = Map<OpSpec, FushiOp>.identity()
      ..addAll(<OpSpec, FushiOp>{
        for (final CtlRoute route in routes)
          if (route.op case final FushiOp op) op.decl: op,
      });
  }

  /// 调另一个已迁到 [OpSpec] 的操作（撤销、组合）：按声明对象找；[pathArgs] 代入
  /// `:段`，[body] 照 [target] 的参数表校验（写错参数名立刻抛）。
  Future<Object?> invoke(
    OpSpec target, {
    Map<String, String> pathArgs = const <String, String>{},
    Map<String, Object?> body = const <String, Object?>{},
  }) {
    final FushiOp? op = _ops[target];
    if (op == null) throw StateError('操作 ${target.id} 不在这张路由表里');
    return op.run(OpArgs.direct(target, pathArgs: pathArgs, body: body));
  }

  /// **旧路径**：按 `METHOD pattern` 找现有路由；不存在抛 [StateError]。
  CtlRoute route(String method, String pattern) {
    final CtlRoute? route = _routes['$method $pattern'];
    if (route == null) throw StateError('路由 $method $pattern 不存在');
    if (route.op case final FushiOp op) {
      // 目标已迁到 OpSpec：只许按声明对象调（[invoke]），字符串引用不再新增。
      throw StateError('$method $pattern 已由 OpSpec ${op.id} 声明，改用 kit.invoke');
    }
    return route;
  }

  /// **旧路径**：以 HTTP 等价的方式调一条现有路由（`:name` 段用 [params] 代入）。
  /// 目标已迁到 [OpSpec] 的改用 [invoke]。
  Future<Object?> callRoute(
    String method,
    String pattern, {
    Map<String, String> params = const <String, String>{},
    Map<String, Object?> body = const <String, Object?>{},
  }) {
    final CtlRoute target = route(method, pattern);
    final String path = pattern
        .split('/')
        .map((String seg) {
          if (!seg.startsWith(':')) return seg;
          final String? value = params[seg.substring(1)];
          if (value == null) throw StateError('$pattern 缺路径参数 $seg');
          return Uri.encodeComponent(value);
        })
        .join('/');
    return target.invoke(
      CtlCall(method: method, path: path, params: params, body: body),
    );
  }

  /// 只在正向执行时读取一次前态。撤销时把旧值与操作结果一起交给后端原子比较写入。
  /// 额外凭据（例如版本号）随快照持久化，不允许覆盖 params、old 或 new。
  OpUndo snapshotUndo({
    required Set<String> ownedFields,
    required ConditionalRestore restore,
    required Future<Object?> Function(Map<String, String> params) read,
    required Object? Function(CtlCall call, Object? result) newValue,
    OpUndoAroundRun? aroundRun,
    Future<Map<String, Object?>> Function(CtlCall call)? captureExtra,
    Map<String, Object?> Function(
      CtlCall call,
      Map<String, Object?> before,
      Object? result,
    )?
    recordExtra,
  }) => OpUndo(
    ownedFields: ownedFields,
    restore: restore,
    aroundRun: aroundRun,
    capture: (CtlCall call) async => <String, Object?>{
      if (captureExtra != null) ...await captureExtra(call),
      'params': call.params,
      'old': await read(call.params),
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) {
      final Object? after = newValue(call, result);
      return OpUndoRecord(
        payload: <String, Object?>{
          if (recordExtra != null) ...recordExtra(call, before, result),
          ...before,
          'new': after,
        },
        before: _display(before['old']),
        after: _display(after),
      );
    },
  );

  /// 从列表路由（`{listKey: [{idField: …, field: …}]}`）里读一项的一个字段。
  Future<Object?> readListField({
    required String pattern,
    required String listKey,
    required String id,
    required String field,
    String idField = 'id',
    Map<String, String> params = const <String, String>{},
  }) async {
    final Object? listed = await callRoute('GET', pattern, params: params);
    final Object? rows = listed is Map ? listed[listKey] : listed;
    if (rows is! List) return null;
    for (final Object? row in rows) {
      if (row is Map && '${row[idField]}' == id) return row[field];
    }
    throw CtlFailure.notFound('$id 已不存在');
  }

  /// 按 JSON 值比较，映射不比较键的插入顺序，字符串不能冒充数字或 null。
  static bool sameJson(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every(
            (Object? key) => b.containsKey(key) && sameJson(a[key], b[key]),
          );
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (int i = 0; i < a.length; i++) {
        if (!sameJson(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  static String? _display(Object? value) {
    if (value == null) return null;
    final String text = value is String ? value : jsonEncode(value);
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }
}
