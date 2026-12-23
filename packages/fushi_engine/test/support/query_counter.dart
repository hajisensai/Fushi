import 'package:drift/drift.dart';

/// 数一个 drift 执行器跑过的语句：测试断言「查询条数不随库大小增长」用它，不断言耗时。
final class QueryCounter extends QueryInterceptor {
  final List<String> selects = <String>[];
  final List<String> writes = <String>[];

  /// 读回的总行数。
  int rows = 0;
  int transactions = 0;

  /// 其中不套在别的事务里的（真正提交到库的次数）。
  int commits = 0;

  /// 批量执行（`db.batch`）的次数；里面的语句不进 [writes]。
  int batches = 0;

  /// 往返数据库的总次数。
  int get roundTrips => selects.length + writes.length + batches + transactions;

  void reset() {
    selects.clear();
    writes.clear();
    rows = 0;
    transactions = 0;
    commits = 0;
    batches = 0;
  }

  /// 命中 [pattern] 的查询条数。
  int selectsMatching(Pattern pattern) =>
      selects.where((String s) => s.contains(pattern)).length;

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    transactions++;
    if (parent is! TransactionExecutor) commits++;
    return super.beginTransaction(parent);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    batches++;
    return super.runBatched(executor, statements);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    selects.add(statement);
    final List<Map<String, Object?>> result = await super.runSelect(
      executor,
      statement,
      args,
    );
    rows += result.length;
    return result;
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add(statement);
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add(statement);
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add(statement);
    return super.runDelete(executor, statement, args);
  }
}
