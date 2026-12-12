part of 'database.dart';

/// 只有正向操作实际插入的行才能成为撤销目标。与普通的表级失效信号不同，
/// 此观察者只在当前异步调用链与指定连接中可见，不收集并发扫描 / UI 的写入。
/// 回调在写入事务内取得稳定身份，整次操作返回后连继承 Zone 的后台任务也停止记账。
final class LibraryInsertCapture {
  LibraryInsertCapture._(this._db, this._inserted);
  final FushiDatabase _db;
  final Future<void> Function(Object row) _inserted;
  bool _active = true;
  static final Object _key = Object();

  static Future<T> run<T>(
    FushiDatabase db,
    Future<T> Function() body,
    Future<void> Function(Object row) inserted,
  ) async {
    final LibraryInsertCapture capture = LibraryInsertCapture._(db, inserted);
    try {
      return await runZoned(
        body,
        zoneValues: <Object?, Object?>{_key: capture},
      );
    } finally {
      capture._active = false;
    }
  }

  static LibraryInsertCapture? _of(Object db) {
    final Object? value = Zone.current[_key];
    return value is LibraryInsertCapture &&
            value._active &&
            identical(db, value._db)
        ? value
        : null;
  }

  Future<void> _record(Object? row) async {
    if (_active && row != null) await _inserted(row);
  }
}
