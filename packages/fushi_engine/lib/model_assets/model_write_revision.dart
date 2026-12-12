import 'dart:async';

/// 每个模型安装目录或本机服务独立持有。版本由实际写入口推进，进度通知、
/// 日志或其他模型不会作废它。进程重启后不凭旧凭据删除文件或控制新进程。
final class ModelWriteRevision {
  static int _sequence = DateTime.now().microsecondsSinceEpoch;
  int _revision = ++_sequence;
  int get revision => _revision;
  final Object _recordKey = Object();
  Object? _restoring;

  bool get busy =>
      _restoring != null && !identical(Zone.current[this], _restoring);

  /// 正向操作只记下自己发出的命令，不能在等待下载状态时顺手记下用户的新命令。
  Future<T> capture<T>(
    Future<T> Function() action,
    void Function(int) record,
  ) => runZoned(action, zoneValues: <Object?, Object?>{_recordKey: record});

  bool tryAdvance() {
    if (busy) return false;
    _revision = ++_sequence;
    final Object? record = Zone.current[_recordKey];
    if (record is void Function(int)) record(_revision);
    return true;
  }

  /// 比较、占用和消费版本在同一个同步段。占用持续到取消收尾和文件操作都结束，
  /// 只有本次还原调用的领域写入口可以重入。
  Future<T?> restore<T extends Object>(
    int expected,
    Future<T> Function() action,
  ) async {
    if (_restoring != null || _revision != expected) return null;
    final Object owner = Object();
    _restoring = owner;
    _revision = ++_sequence;
    try {
      return await runZoned(
        action,
        zoneValues: <Object?, Object?>{this: owner},
      );
    } finally {
      _restoring = null;
    }
  }
}
