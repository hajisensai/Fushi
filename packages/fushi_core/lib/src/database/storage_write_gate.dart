/// 存储写入层的只读门（架构重构 C5）。
///
/// 「数据已迁移到新版、旧版只读」这类状态的**唯一判据与唯一执行点**：宿主把判据绑到
/// 主库的 [StorageWriteGate] 上（`FushiDatabase.writeGate`），库的每一条写语句在发出去
/// 之前由 [StorageWriteGateInterceptor] 检查——只读时抛 [StorageReadonlyException]，事务
/// 里第一条被拦下的语句让 drift 回滚整个事务。UI、后台任务、控制通道 / AI 操作写同一个
/// 库，所以是同一道门：调用方不用（也不许）各自在入口抄一句「只读就拒绝」，新写的写
/// 路径自动受保护。
///
/// 例外只有一类：**本机偏好**（`preferences` 表）。只读状态本身、设置页、「重新导出」
/// 通道的进度都记在偏好里，只读时照常可写。判据按语句的目标表认，不靠调用方声明。
library;

import 'package:drift/drift.dart';

/// 存储处于只读状态，这次写入被拒绝。各调用面自己映射：控制通道回 422 `rejected`
/// （与路由上声明的只读门同一条回包），界面按「已迁移只读」提示。
class StorageReadonlyException implements Exception {
  const StorageReadonlyException(this.what);

  /// 稳定短码（控制通道的错误 code）。
  static const String code = 'readonly';

  /// 被拒绝的写入（SQL 的开头一段，或调用方给的说明）。只进日志，不给用户看。
  final String what;

  @override
  String toString() => 'StorageReadonlyException($what)';
}

/// 一个库实例的只读门，见库文档。
final class StorageWriteGate {
  bool Function()? _readonly;

  /// 绑定判据（每次写入现求值）。一个库只绑一次：重复绑是编程错误。
  void bind(bool Function() isReadonly) {
    if (_readonly != null) {
      throw StateError('StorageWriteGate 已经绑过判据');
    }
    _readonly = isReadonly;
  }

  /// 此刻是否只读。没绑判据的库（测试、临时打开的备份库、别的 isolate 上的连接）恒可写。
  bool get isReadonly => _readonly?.call() ?? false;

  /// 只读就抛 [StorageReadonlyException]。给**不经主库**却属于同一份数据的写入口用
  /// （落在数据目录里的文件层：刮削图层等）——它们与库同属一道门。
  void ensureWritable(String what) {
    if (isReadonly) throw StorageReadonlyException(what);
  }
}

/// 把 [StorageWriteGate] 接到库的写语句上，见库文档。
final class StorageWriteGateInterceptor extends QueryInterceptor {
  StorageWriteGateInterceptor(this._gate);

  final StorageWriteGate _gate;

  /// 写语句的目标表：`INSERT [OR …] INTO t` / `UPDATE [OR …] t` / `DELETE FROM t` /
  /// `REPLACE INTO t`。认不出目标的写语句（DDL 等）回空串。
  static final RegExp _target = RegExp(
    r'^\s*(?:INSERT(?:\s+OR\s+\w+)?\s+INTO|REPLACE\s+INTO|UPDATE(?:\s+OR\s+\w+)?|DELETE\s+FROM)\s+'
    r'["`\[]?(\w+)',
    caseSensitive: false,
  );

  /// 会改库的语句开头（给 `customStatement` 用：它也能跑 PRAGMA / SELECT）。
  static final RegExp _writes = RegExp(
    r'^\s*(?:INSERT|REPLACE|UPDATE|DELETE|CREATE|DROP|ALTER)\b',
    caseSensitive: false,
  );

  /// 只读时照常可写的表：本机偏好。
  static const Set<String> exemptTables = <String>{'preferences'};

  void _check(String statement) {
    if (!_gate.isReadonly) return;
    final String table =
        _target.firstMatch(statement)?.group(1)?.toLowerCase() ?? '';
    if (exemptTables.contains(table)) return;
    final String head = statement.trimLeft();
    throw StorageReadonlyException(
      head.length > 80 ? head.substring(0, 80) : head,
    );
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    for (final String statement in statements.statements) {
      _check(statement);
    }
    return super.runBatched(executor, statements);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _check(statement);
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _check(statement);
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _check(statement);
    return super.runDelete(executor, statement, args);
  }

  /// `INSERT … RETURNING` / `UPDATE … RETURNING` / `DELETE … RETURNING` 以及
  /// `customSelect` 里手写的写语句都走查询通道：同样按语句开头认。
  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (_writes.hasMatch(statement)) _check(statement);
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (_writes.hasMatch(statement)) _check(statement);
    return super.runCustom(executor, statement, args);
  }
}
