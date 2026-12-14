import 'dart:async';

/// 每个模型安装目录或本机服务独立持有。版本由实际写入口推进，进度通知、
/// 日志或其他模型不会作废它。进程重启后不凭旧凭据删除文件或控制新进程。
///
/// 用户命令与撤销的关系：撤销（[restore]）占用期间进来的用户命令（下载 / 取消 /
/// 安装 / 删除 / 起停服务）**排队**，等那次撤销连同收尾结束后再推进版本、执行
/// （[advanceThen]），不丢、不静默变成空操作；撤销自己的调用链可以重入。
final class ModelWriteRevision {
  static int _sequence = DateTime.now().microsecondsSinceEpoch;
  int _revision = ++_sequence;
  int get revision => _revision;
  final Object _recordKey = Object();
  Object? _restoring;
  Completer<void>? _restoreDone;

  /// 有一次撤销正占用本版本，且当前不在那次撤销的调用链里。
  bool get busy =>
      _restoring != null && !identical(Zone.current[this], _restoring);

  /// 等到没有别的撤销占用（撤销自己的调用链里立即完成）。
  Future<void> whenFree() async {
    while (busy) {
      await _restoreDone!.future;
    }
  }

  /// 正向操作只记下自己发出的命令，不能在等待下载状态时顺手记下用户的新命令。
  Future<T> capture<T>(
    Future<T> Function() action,
    void Function(int) record,
  ) => runZoned(action, zoneValues: <Object?, Object?>{_recordKey: record});

  /// 用户命令的写入口：推进版本后执行 [action]。没被占用时推进与 [action] 的开头
  /// 与调用方在同一个同步段；撤销占用中则排在它之后（见类文档）。
  Future<T> advanceThen<T>(FutureOr<T> Function() action) {
    if (busy) return whenFree().then((_) => advanceThen(action));
    _advance();
    return Future<T>.sync(action);
  }

  /// 同步推进：只给已确认 ![busy] 的同步入口用（先 [whenFree] 或按 [busy] 排队过）。
  /// 占用中调用是编程错误。
  void advanceNow() {
    if (busy) throw StateError('模型写入正被撤销占用：经 advanceThen / whenFree 排队');
    _advance();
  }

  /// 撤销侧的条件推进：被另一次撤销占用时返回 false，由调用方判 superseded。
  /// 用户命令不用它（用户命令排队，见 [advanceThen]）。
  bool tryAdvanceForRestore() {
    if (busy) return false;
    _advance();
    return true;
  }

  void _advance() {
    _revision = ++_sequence;
    final Object? record = Zone.current[_recordKey];
    if (record is void Function(int)) record(_revision);
  }

  /// 比较、占用和消费版本在同一个同步段。占用持续到取消收尾和文件操作都结束，
  /// 只有本次还原调用的领域写入口可以重入；期间进来的用户命令排在它之后。
  Future<T?> restore<T extends Object>(
    int expected,
    Future<T> Function() action,
  ) async {
    if (_restoring != null || _revision != expected) return null;
    final Object owner = Object();
    final Completer<void> done = Completer<void>();
    _restoring = owner;
    _restoreDone = done;
    _revision = ++_sequence;
    try {
      return await runZoned(
        action,
        zoneValues: <Object?, Object?>{this: owner},
      );
    } finally {
      _restoring = null;
      _restoreDone = null;
      done.complete();
    }
  }
}
