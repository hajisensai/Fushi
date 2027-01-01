import 'dart:async';

/// 按键串行：同一个键的工作按到达顺序一件做完才做下一件，不同键互不等待。
///
/// 给「读旧状态 → 换掉 → 按旧状态搬数据」这种中间不能插进另一趟的工作用。不可重入：
/// 持有某个键时再等同一个键会等死自己。
class KeyedSerial<K extends Object> {
  /// 每个键最后排进来的那件工作；没人排队就移除。
  final Map<K, Future<void>> _tails = <K, Future<void>>{};

  Future<T> run<T>(K key, Future<T> Function() body) async {
    final Future<void>? ahead = _tails[key];
    final Completer<void> done = Completer<void>();
    _tails[key] = done.future;
    try {
      if (ahead != null) await ahead;
      return await body();
    } finally {
      if (identical(_tails[key], done.future)) _tails.remove(key);
      done.complete();
    }
  }
}
