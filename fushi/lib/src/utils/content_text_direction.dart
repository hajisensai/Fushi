import 'package:flutter/widgets.dart';

/// 「按内容决定文字方向」的唯一实现（BUG-6191 / BUG-6391）。
///
/// 无论整段塑形的查词文本（视频字幕、字幕列表、剪贴板查词条、texthooker 行、
/// 片段导出字幕、样式预览）还是歌词可视化等纯布局代码，都经 [contentTextDirection] /
/// [ContentDirectionality] 决定方向，不再继承界面方向；仓库里不再另写 RTL 正则 /
/// 码位表（`content_text_direction_guard_test.dart` 守卫）。
///
/// 判定规则同 UAX#9 的段落方向（P2 / P3）：取第一个强方向字符（字母）；数字、标点、
/// 空白、组合符号都是弱 / 中性字符，跳过；一个强方向字符都没有时取 [fallback]。
TextDirection contentTextDirection(
  String text, {
  TextDirection fallback = TextDirection.ltr,
}) => _firstDirection(text) ?? fallback;

/// [text] 里第一个强方向字母给出的方向；没有则 null。
TextDirection? _firstDirection(String text) {
  for (final int rune in text.runes) {
    // ASCII 快路径：字幕 / 歌词绝大多数行的首字符在这里就定了。
    if (rune < 0x80) {
      if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) {
        return TextDirection.ltr;
      }
      continue;
    }
    // 假名与中日韩统一表意文字：日文内容的常见首字符，不必过正则。
    if ((rune >= 0x3041 && rune <= 0x3096) ||
        (rune >= 0x30A1 && rune <= 0x30FA) ||
        (rune >= 0x4E00 && rune <= 0x9FFF)) {
      return TextDirection.ltr;
    }
    final String ch = String.fromCharCode(rune);
    if (_letter.hasMatch(ch)) {
      return _isRtlScriptRune(rune) ? TextDirection.rtl : TextDirection.ltr;
    }
  }
  return null;
}

/// [contentTextDirection] 的布尔形态：内容是不是从右往左。
bool isRtlContent(String text) =>
    contentTextDirection(text) == TextDirection.rtl;

final RegExp _letter = RegExp(r'\p{L}', unicode: true);

/// Unicode 给从右往左文字（Bidi_Class R / AL）划的码位区：
/// - U+0590–U+08FF：希伯来、阿拉伯、叙利亚、它拿、N'Ko、撒玛利亚、曼达及阿拉伯扩展；
/// - U+FB1D–U+FDFF、U+FE70–U+FEFF：希伯来 / 阿拉伯表现形式；
/// - U+10800–U+10FFF：增补平面的 RTL 文字区（含 Hanifi Rohingya、Yezidi）；
/// - U+1E800–U+1EFFF：Mende Kikakui、Adlam、阿拉伯数学字母。
/// 区内的数字与标点不是字母，在调用方已被跳过。
bool _isRtlScriptRune(int rune) =>
    (rune >= 0x0590 && rune <= 0x08FF) ||
    (rune >= 0xFB1D && rune <= 0xFDFF) ||
    (rune >= 0xFE70 && rune <= 0xFEFF) ||
    (rune >= 0x10800 && rune <= 0x10FFF) ||
    (rune >= 0x1E800 && rune <= 0x1EFFF);

/// 让子树按 [text] 的内容方向排布，而不是继承界面方向。
///
/// 纯布局层，与设计系统无关（M3E / Cupertino 共用同一份）。子树里凡是读
/// [Directionality] 的东西（`EdgeInsetsDirectional`、`BorderRadiusDirectional`、
/// `AlignmentDirectional` 等）都跟着内容走。
class ContentDirectionality extends StatelessWidget {
  const ContentDirectionality({
    required this.text,
    required this.child,
    super.key,
  });

  /// 决定方向的内容。传这一段 widget 实际排出来的那段文字（一行 / 一段），
  /// 不传整篇：每行各按自己的首个强方向字符定方向。
  final String text;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: contentTextDirection(text),
      child: child,
    );
  }
}

/// 仅为排版宿主推断语言。其余 RTL 文字无单一可靠的语言推断，交给文档元数据。
String? rtlTypographyLanguage(int rune) {
  if (!_isRtlScriptRune(rune)) return null;
  if (rune >= 0x0590 && rune <= 0x05FF) return 'he';
  if ((rune >= 0x0600 && rune <= 0x06FF) ||
      (rune >= 0x0750 && rune <= 0x077F)) {
    return 'ar';
  }
  return null;
}
