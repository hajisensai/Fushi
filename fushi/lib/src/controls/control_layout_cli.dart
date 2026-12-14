/// 控制通道（`config set`）写按钮布局的公共解析：JSON 外壳与「宽 / 窄两份布局」
/// 写法。每一份布局本身由宿主的 `decodeStrict`（[ControlLayout.decodeSlotsStrict]）
/// 严格解码——坏输入一律抛 [FormatException]（→ 400），不会被宽松解码悄悄写成
/// 出厂布局。纯 Dart，无 Flutter 依赖。
library;

import 'dart:convert';

import 'package:fushi/src/controls/control_layout.dart' show ControlLayout;

/// 把控制通道传来的字符串解成 JSON；不是 JSON 抛 [FormatException]。
Object? decodeControlLayoutCliJson(String raw) {
  try {
    return jsonDecode(raw);
  } on FormatException catch (e) {
    throw FormatException('不是 JSON：${e.message}');
  }
}

/// 一份布局的严格解码（[compact] = 窄屏那份，决定缺席按钮按哪套出厂位置回填）。
typedef ControlLayoutStrictDecoder<L> =
    L Function(Object? layout, bool compact);

/// `{"wide": <布局 JSON>, "compact": <布局 JSON>}` 写法（任一段可省略，省略的
/// 为 null = 不改）。外壳不对、有未知字段、任一段布局无效都抛 [FormatException]，
/// 两段都校验通过才返回（不会写进一段、另一段报错）。
({L? wide, L? compact}) parseWideCompactControlLayoutCli<L>(
  String raw,
  ControlLayoutStrictDecoder<L> decode,
) {
  final Object? decoded = decodeControlLayoutCliJson(raw);
  if (decoded is! Map<String, dynamic> ||
      !(decoded.containsKey('wide') || decoded.containsKey('compact'))) {
    throw const FormatException('写成 {"wide": …, "compact": …}');
  }
  final List<String> unknown = <String>[
    for (final String key in decoded.keys)
      if (key != 'wide' && key != 'compact') key,
  ];
  if (unknown.isNotEmpty) {
    throw FormatException(
      '未知字段 ${unknown.map((String k) => '「$k」').join('、')}'
      '（只认 wide / compact）',
    );
  }
  L? parse(String name, bool compact) {
    final Object? layout = decoded[name];
    if (layout == null) return null;
    try {
      return decode(layout, compact);
    } on FormatException catch (e) {
      throw FormatException('$name ${e.message}');
    }
  }

  return (wide: parse('wide', false), compact: parse('compact', true));
}
