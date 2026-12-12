import 'package:flutter_test/flutter_test.dart'
    show Description, Matcher, equals, unorderedMatches;
import 'package:path/path.dart' as p;

/// 按**路径等价**断言，而不是按字符串（BUG-6011）。
///
/// 路径列一律经 `StoredPath` 往返（BUG-5812 ③），读回来的是本平台原生写法：Windows 上
/// `'${dir.path}/x.png'` 写进去，读出来是 `dir\x.png`。拿字符串比，测试只在 posix 上绿、
/// Windows 上恒红；`p.equals` 在 Windows 上认分隔符写法与大小写差异，在 posix 上与 `==`
/// 等价（反斜杠是合法文件名字符），所以同一条断言两边都按「同一个文件」的语义判。
///
/// 列表 / 集合用 [samePaths]（有序）/ [samePathSet]（无序）。
Matcher samePath(String expected) => _SamePath(expected);

/// 有序路径列表：每项按 [samePath] 比。
Matcher samePaths(Iterable<String> expected) =>
    // `equals` 的深比较认元素里的 Matcher；`orderedEquals` 只按 `==` 比，不能用。
    equals(expected.map(samePath).toList());

/// 无序路径集合：每项按 [samePath] 比。
Matcher samePathSet(Iterable<String> expected) =>
    unorderedMatches(expected.map(samePath).toList());

class _SamePath extends Matcher {
  const _SamePath(this._expected);

  final String _expected;

  @override
  bool matches(Object? item, Map<Object?, Object?> matchState) =>
      item is String && p.equals(item, _expected);

  @override
  Description describe(Description description) =>
      description.add('the same path as ').addDescriptionOf(_expected);
}
