/// 偏好读写入口的**唯一清单**（正则片段），偏好键守卫的扫描面都从这里派生。
///
/// 扫描面跟着读写 API 走，不跟着方法名前缀走：偏好读取从 `getPref(...) as T` 改成类型化的
/// `prefOf<T>(key, 默认值)` / `prefOrNull<T>(key)` 之后，只认 `getPref*` 的扫描面塌成十几处、
/// 新键能绕过登记（PR #4738 复审）。新加一种读写写法，只在这里加一处，下面各类扫描（键登记、
/// 默认值对账、动态键族、「旧键没有任何入口引用」）一起覆盖到。
library;

/// 读入口（方法名，不含括号）：库层 `getPref*`（`getPref` / `getPrefTyped` /
/// `getPrefsWithPrefix` …）与类型化读取 `prefOf` / `prefOrNull`（含主题层的私有同形
/// `_prefOf` / `_prefOrNull`）。
const String kPrefReadEntry =
    r'(?<![A-Za-z0-9])(?:_?getPref(?!erence)\w*|_?pref(?:Of|OrNull))';

/// 写入口：`setPref*`。
const String kPrefWriteEntry = r'(?<![A-Za-z0-9])_?setPref(?!erence)\w*';

/// 库层其余按键操作的入口：删除 / 监听。
const String kPrefOtherLibraryEntry =
    r'(?<![A-Za-z0-9])(?:delete|remove|watch)Pref(?!erence)\w*';

/// 来源自己的短键入口（`getPreference(key: …)` / `setPreference(key: …)`）：短键落在开放
/// 命名空间 `src:` 里。
const String kPrefSourceEntry = r'(?<![A-Za-z0-9])(?:get|set)Preference\w*';

/// 可选的类型实参 + 开括号。
const String _kTypeArgsAndParen = r'(?:<[^>()]*>)?\(';

/// 读入口调用到开括号为止（默认值对账：第二参或 `defaultValue:` 是默认值）。
const String kPrefReadCall = '(?:$kPrefReadEntry)$_kTypeArgsAndParen';

/// 第一参是键的读写调用到开括号为止（键登记扫描）：读 / 写入口与来源短键入口。
const String kPrefKeyedCall =
    '(?:$kPrefReadEntry|$kPrefWriteEntry|$kPrefSourceEntry)$_kTypeArgsAndParen';

/// 库层全部按键入口调用到开括号为止（动态键族扫描）：读 / 写 / 删除 / 监听。
const String kPrefLibraryCall =
    '(?:$kPrefReadEntry|$kPrefWriteEntry|$kPrefOtherLibraryEntry)'
    '$_kTypeArgsAndParen';

/// 任何偏好读写入口以 [key] 为第一参的调用：字面量（`getPref('k'` / `prefOf<bool>('k'` /
/// `getPreference(key: 'k'` …），或 [constantNames] 里的某个常量名（`prefOf<bool>(kFoo,`）。
RegExp prefKeyCall(
  String key, {
  List<String> constantNames = const <String>[],
}) {
  final String literal = '[\'"]${RegExp.escape(key)}[\'"]';
  final String argument = <String>[
    literal,
    for (final String name in constantNames)
      '(?:[A-Za-z_]\\w*\\.)?${RegExp.escape(name)}(?![\\w])',
  ].join('|');
  return RegExp(
    '(?:$kPrefLibraryCall|(?:$kPrefSourceEntry)$_kTypeArgsAndParen)'
    '\\s*(?:key:\\s*)?(?:$argument)',
  );
}

/// [source] 里**可能**有 [prefKeyCall]`(key, constantNames:)` 的匹配：[prefKeyCall] 的每个
/// 匹配都含 [key] 或某个 [constantNames] 的原文，不含任何一个的文件一定不匹配。
///
/// 整仓扫描先用它筛掉其余文件，再对剩下的跑正则：[prefKeyCall] 以后顾断言的多路分支开头，
/// Dart 的正则引擎没有字面前缀可跳，只能在每个位置逐一试，`lib/` 加 `packages/*/lib`
/// （含生成的 `strings.g.dart` / `database.g.dart`，合计一百多 MB）整遍正则要 20 秒以上，
/// 满载时把守卫顶过 30 秒超时。注释遮蔽只会删字，原文里没有的遮蔽后也没有，所以筛在遮蔽前做。
bool mayHavePrefKeyCall(
  String source,
  String key, {
  List<String> constantNames = const <String>[],
}) =>
    source.contains(key) ||
    constantNames.any((String name) => source.contains(name));

/// 方法名级别的判定（按语法树扫描用，`test/helpers/pref_key_source_scan.dart` 与偏好键守卫
/// 的默认值对账）：与上面的正则片段同一份清单，整名匹配。
final RegExp _readName = RegExp('^(?:$kPrefReadEntry)\$');
final RegExp _keyedName = RegExp(
  '^(?:$kPrefReadEntry|$kPrefWriteEntry|$kPrefSourceEntry)\$',
);
final RegExp _libraryName = RegExp(
  '^(?:$kPrefReadEntry|$kPrefWriteEntry|$kPrefOtherLibraryEntry)\$',
);

/// [name] 是读入口（`getPref*` / `prefOf` / `prefOrNull` …）。
bool isPrefReadEntry(String name) => _readName.hasMatch(name);

/// [name] 是第一参为键的读写入口：读 / 写入口与来源短键入口（同 [kPrefKeyedCall]）。
bool isPrefKeyedEntry(String name) => _keyedName.hasMatch(name);

/// [name] 是库层按键入口：读 / 写 / 删除 / 监听（同 [kPrefLibraryCall]）。
bool isPrefLibraryEntry(String name) => _libraryName.hasMatch(name);
