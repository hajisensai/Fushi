import 'dart:async';

/// 同时调用共享一次执行，完成后只保留成功结果。失败原样交给本轮调用方，
/// 下一次显式重试会重新加载，不能把已经失败的 Future 留在进程级缓存里。
final class StartupTask<T> {
  StartupTask(this._start);

  final Future<T> Function() _start;
  Future<T>? _result;

  Future<T> run() => _result ??= _run();

  Future<T> _run() async {
    try {
      return await Future<T>.sync(_start);
    } catch (_) {
      _result = null;
      rethrow;
    }
  }
}

/// 主入口在 runApp 后同步登记的前置步骤，由模型的初始化任务执行，
/// 共用它的在飞守卫与失败出口。成功步骤只执行一次，避免重复安装钩子、
/// 覆盖会话诊断或重复赋值 late final。每组内并发，整组结算后才允许重试。
final class StartupPreparation {
  final List<List<StartupTask<void>>> _groups = <List<StartupTask<void>>>[];

  void add(Future<void> Function() start) =>
      parallel(<Future<void> Function()>[start]);

  void parallel(List<Future<void> Function()> steps) {
    _groups.add(steps.map(StartupTask<void>.new).toList(growable: false));
  }

  Future<void> run() async {
    for (final List<StartupTask<void>> group in _groups) {
      await Future.wait<void>(
        group.map((StartupTask<void> task) => task.run()),
      );
    }
    _groups.clear();
  }
}
