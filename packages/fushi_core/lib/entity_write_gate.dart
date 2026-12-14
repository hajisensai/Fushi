import 'dart:async';

import 'package:fushi_failures/fushi_failures.dart';

/// 同一 isolate 内的实体写队列。领域服务应共享同一个实例，并在其中完成
/// 读取、条件判断和写入。跨进程共享的数据还需要由数据库事务或原生命令保护。
///
/// 默认非重入。在第一次 await 前同时预订全部键，避免交叉持有等待；不相交的任务可并行。
final class EntityWriteGate<K> {
  final Map<K, Future<void>> _tails = <K, Future<void>>{};

  Future<T> run<T>(K key, Future<T> Function() write) =>
      runAll(<K>[key], write);

  /// 仅供领域服务同步调用同一实体的其它异步写入口。调用方必须 await 所有
  /// 内层写入；不得在持锁期间启动并行写任务。离开作用域后，遗留的异步
  /// 回调即便继承了 Zone 也必须重新排队。
  Future<T> runReentrant<T>(K key, Future<T> Function() write) =>
      runAllReentrant(<K>[key], write);

  /// 一次预订一组实体，内部可以按其中任一实体重入，不允许以不同顺序扩锁。
  Future<T> runAllReentrant<T>(
    Iterable<K> entities,
    Future<T> Function() write,
  ) {
    final Set<K> keys = entities.toSet();
    final Object? active = Zone.current[this];
    if (active is _WriteScope<K> && active.open) {
      if (active.keys.containsAll(keys)) return write();
      // 锁顺序由调用代码决定，跨键嵌套属于编程错误，不能吞成某一项写入失败。
      throw InvariantError('请在最外层一次预订全部写入实体');
    }
    return runAll(keys, () async {
      final _WriteScope<K> scope = _WriteScope<K>(keys);
      try {
        return await runZoned(write, zoneValues: <Object, Object>{this: scope});
      } finally {
        scope.open = false;
      }
    });
  }

  Future<T> runAll<T>(Iterable<K> entities, Future<T> Function() write) async {
    final Set<K> keys = entities.toSet();
    final Set<Future<void>> previous = <Future<void>>{
      for (final K key in keys)
        if (_tails[key] case final Future<void> tail) tail,
    };
    final Completer<void> released = Completer<void>();
    for (final K key in keys) {
      _tails[key] = released.future;
    }
    try {
      if (previous.isNotEmpty) await Future.wait(previous);
      return await write();
    } finally {
      for (final K key in keys) {
        if (identical(_tails[key], released.future)) _tails.remove(key);
      }
      released.complete();
    }
  }
}

final class _WriteScope<K> {
  _WriteScope(this.keys);
  final Set<K> keys;
  bool open = true;
}
