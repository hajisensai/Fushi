/// `fushi_server.yaml` 标量的读写：yaml 包只解析不生成，各配置段手写 YAML 时的转义与
/// 布尔值认法只有这一份。
library;

import 'package:fushi_cli/cli_output.dart' show tr;

/// 配置里的布尔值（带不带引号、大小写都行）：`true` / `yes` / `on` 与 `false` / `no` / `off`；
/// 缺省 / 空 = null（调用方取默认）。
///
/// yaml 包按 YAML 1.2 只把 true / false 解成布尔，`no` / `off` 到这里是字符串。别的写法报错并
/// 点名 [key]：静默取默认会让 `scan_prune: no` 照样清理，用户看不出来。
bool? yamlBool(Object? raw, String key) {
  if (raw is bool) return raw;
  return switch ('${raw ?? ''}'.trim().toLowerCase()) {
    '' => null,
    'true' || 'yes' || 'on' => true,
    'false' || 'no' || 'off' => false,
    _ => throw FormatException(
      tr(
        '$key 只能是 true / false（yes / no、on / off 也认），实际 "$raw"',
        '$key must be true / false (yes / no and on / off also work), got "$raw"',
      ),
    ),
  };
}

final RegExp _needsEscape = RegExp(
  r'[\\"\u0000-\u001f\u007f-\u009f\u2028\u2029]',
);

/// YAML 双引号字符串。换行这类控制字符也要转义：原样写进双引号里会被折成空格或解析失败。
String yamlQuote(String s) {
  final String escaped = s.replaceAllMapped(_needsEscape, (Match m) {
    final String c = m[0]!;
    if (c == r'\' || c == '"') return '\\$c';
    return '\\u${c.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}';
  });
  return '"$escaped"';
}
