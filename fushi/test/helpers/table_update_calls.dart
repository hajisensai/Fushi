/// 源码守卫用：表级监听调用（`tableUpdates(...)` / `TableUpdateQuery.onTable(...)` /
/// `onAllTables(...)` / `onTableName(...)`）各自的实参文本。
Iterable<String> tableUpdateCallArguments(String source) sync* {
  for (final RegExpMatch call in RegExp(
    r'(?:\btableUpdates|TableUpdateQuery\.(?:onTable|onAllTables|onTableName))\(',
  ).allMatches(source)) {
    int depth = 1;
    int i = call.end;
    while (i < source.length && depth > 0) {
      final String c = source[i];
      if (c == '(') depth++;
      if (c == ')') depth--;
      i++;
    }
    yield source.substring(call.end, i);
  }
}
