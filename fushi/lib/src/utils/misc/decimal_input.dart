import 'package:fushi_compute/fushi_compute.dart'
    show fullwidthAsciiToHalfwidth;

/// 用户手动输入的小数 → 数值。
///
/// 小数分隔符逗号 / 点一视同仁（德语、法语、俄语等键盘的小数键打出来是逗号），全角
/// 写法（`．` `，`，中日文输入法）也认。千位分隔不支持：出现第二个分隔符、多余字符或
/// 空串都返回 null，由调用方提示，绝不猜。只接受非负十进制数，不认科学计数法。
double? parseDecimalInput(String raw) {
  final String text = String.fromCharCodes(
    raw.trim().codeUnits.map(fullwidthAsciiToHalfwidth),
  ).replaceAll(',', '.');
  if (!RegExp(r'^(\d+(\.\d*)?|\.\d+)$').hasMatch(text)) return null;
  return double.parse(text.startsWith('.') ? '0$text' : text);
}

/// 数值 → 输入框里的文本：最多 [decimals] 位小数，不带多余的 0（`3`、`0.125`）。
/// 小数点固定写 `.`，与界面上其它数字读数一致。
String formatDecimalInput(num value, {required int decimals}) {
  final String fixed = value.toStringAsFixed(decimals);
  if (!fixed.contains('.')) return fixed;
  return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
}
