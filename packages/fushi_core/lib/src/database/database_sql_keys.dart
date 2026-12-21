import 'dart:convert';

import 'package:drift/drift.dart';

// BUG-5792：一个键集合只绑定一个参数。仅允许原生整数和文本，不能把
// Drift 的日期、BLOB 或自定义列转换器默默改成 JSON 语义。
// IN/NOT IN 都在原语句求值：不能分批后拼结果，否则 NOT IN 会多删，
// ORDER BY、LIMIT、HAVING、跨列 OR 和受影响行数也失去全局语义。
const String _sqlKeyPrefix = 'SELECT value FROM json_each(';
const String sqlKeyRows = '${_sqlKeyPrefix}?)';

Variable<String> sqlKeyParameter<T extends Object>(Iterable<T> keys) =>
    Variable<String>(
      jsonEncode(keys is List<T> ? keys : keys.toList(growable: false)),
    );

extension TextKeySet on Expression<String> {
  Expression<bool> isInKeys(Iterable<String> keys) =>
      _keyMembership(this, keys);
  Expression<bool> isNotInKeys(Iterable<String> keys) =>
      _keyMembership(this, keys, negate: true);
}

extension IntegerKeySet on Expression<int> {
  Expression<bool> isInKeys(Iterable<int> keys) => _keyMembership(this, keys);
  Expression<bool> isNotInKeys(Iterable<int> keys) =>
      _keyMembership(this, keys, negate: true);
}

Expression<bool> _keyMembership<T extends Object>(
  Expression<T> column,
  Iterable<T> keys, {
  bool negate = false,
}) {
  final List<T> values = keys is List<T> ? keys : keys.toList(growable: false);
  // 空集和单键仍走 Drift 的常量 / 单参数路径。
  if (values.length <= 1) {
    return negate ? column.isNotIn(values) : column.isIn(values);
  }
  return _KeyMembership<T>(column, sqlKeyParameter(values), negate);
}

final class _KeyMembership<T extends Object> extends Expression<bool> {
  _KeyMembership(this.column, this.parameter, this.negate);
  final Expression<T> column;
  final Variable<String> parameter;
  final bool negate;
  @override
  Precedence get precedence => Precedence.comparisonEq;

  @override
  void writeInto(GenerationContext context) {
    writeInner(context, column);
    context.buffer.write(negate ? ' NOT IN (' : ' IN (');
    context.buffer.write(_sqlKeyPrefix);
    parameter.writeInto(context);
    context.buffer.write('))');
  }
}
