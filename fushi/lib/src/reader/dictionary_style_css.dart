/// 把可视化样式规则表编译成注入弹窗的 CSS。
///
/// 与 `dictionary_font_css.dart` / `dictionary_language_css.dart` 同范式：UI 设置
/// → 生成 CSS 文本 → 经既有 `globalDictCSS` / `customDictCSS` 通道下发。popup.js
/// 一行不用改，三个消费面（app 内 / Android `:popup` 弹窗 / 浏览器扩展）自动吃到。
library;

import 'package:fushi/src/dictionary/dict_style_rules.dart';

/// 编译全局规则（[DictStyleRule.dictionaryName] == null）。
///
/// 产物拼在用户手写全局 CSS **之前**，让手写的能覆盖可视化的。
String buildGlobalDictStyleCss(List<DictStyleRule> rules) {
  final StringBuffer out = StringBuffer();
  for (final DictStyleRule rule in rules) {
    if (rule.dictionaryName != null) continue;
    final String body = _declarations(rule.props);
    if (body.isEmpty) continue;
    out.writeln('${dictStylePartSelector(rule.part)} { $body }');
    // 振假名字号放大时必须同步抬高 .ruby-unit 的上方预留带（按字号 × 1.1，与
    // popup.css 基础层的 0.6em / 0.66em 同比例）并让 .ruby-reserve 孪生体跟上，
    // 否则放大后的振假名会顶出预留带撞上上一行文字、或与相邻读音横向重叠。
    if (rule.part == DictStylePart.ruby &&
        rule.props.fontScale != null &&
        rule.props.fontScale! > 0) {
      final double scale = rule.props.fontScale!;
      final String reserve = _num(scale * 1.1);
      final String fontSize = _num(scale);
      out.writeln('.ruby-unit { padding-top: ${reserve}em !important; }');
      out.writeln('.ruby-reserve { font-size: ${fontSize}em !important; }');
    }
  }
  return out.toString();
}

/// 编译某本词典的 per-dictionary 规则。
///
/// 返回的选择器**不带** `[data-dictionary]` 前缀——下发通道会把整段交给
/// `constructDictCss()`（`assets/popup/dict-media.js`）统一加作用域前缀，与用户
/// 手写的 per-dict CSS 走完全相同的路径。在这里自己再加一次前缀会变成
/// `[data-dictionary="X"] [data-dictionary="X"] .foo`，一条都命中不了。
String buildPerDictionaryStyleCss(
  List<DictStyleRule> rules,
  String dictionaryName,
) {
  if (dictionaryName.isEmpty) return '';
  final StringBuffer out = StringBuffer();
  for (final DictStyleRule rule in rules) {
    if (rule.dictionaryName != dictionaryName) continue;
    // 解码期已经抹平过非法组合，这里是第二道闸：直接构造对象的调用方
    // （测试、未来的导入路径）不该绕过约束。
    if (!dictStylePartSupportsPerDictionary(rule.part)) continue;
    final String body = _declarations(rule.props);
    if (body.isEmpty) continue;
    out.writeln('${dictStylePartSelector(rule.part)} { $body }');
  }
  return out.toString();
}

/// 规则表里出现过的所有词典名（用于决定要给哪几本拼 per-dict CSS）。
Set<String> dictionariesWithStyleRules(List<DictStyleRule> rules) => <String>{
  for (final DictStyleRule rule in rules)
    if (rule.dictionaryName != null &&
        dictStylePartSupportsPerDictionary(rule.part))
      rule.dictionaryName!,
};

/// 单典 CSS 的编译本身（可视化产物 + 手写，逐本合并）：App 当前生效的单典 CSS
/// （`AppModel.effectiveCustomDictCSS`）与浏览器扩展所选配置的视图共用。
///
/// 键集是两边的并集——只设了可视化规则、没写过手写 CSS 的词典也必须出现在结果里，否则
/// 规则静默失效。返回不可变 Map。
Map<String, String> compileCustomDictCss(
  List<DictStyleRule> rules,
  Map<String, String> authored,
) {
  final Set<String> names = <String>{
    ...authored.keys,
    ...dictionariesWithStyleRules(rules),
  };
  final Map<String, String> out = <String, String>{};
  for (final String name in names) {
    final String merged = mergeGeneratedAndAuthoredCss(
      buildPerDictionaryStyleCss(rules, name),
      authored[name] ?? '',
    );
    if (merged.trim().isEmpty) continue;
    out[name] = merged;
  }
  return Map<String, String>.unmodifiable(out);
}

/// 把编译产物与用户手写 CSS 拼成最终下发文本。
///
/// 顺序即优先级：产物在前、手写在后。同特异度下后者胜出，用户手写永远能覆盖
/// 可视化面板设的值。
String mergeGeneratedAndAuthoredCss(String generated, String authored) {
  final String g = generated.trim();
  final String a = authored.trim();
  if (g.isEmpty) return authored;
  if (a.isEmpty) return generated;
  return '$g\n$a';
}

/// 生成一条规则的声明串。
///
/// 全部带 `!important`：词典自带的 `styles.css` 是**同特异度**（同样被
/// `constructDictCss` 加了 `[data-dictionary="X"]` 前缀）且注入位置不确定，全局
/// 规则的特异度还更低（`.expression` 打不过 `[data-dictionary="X"] .expression`）。
/// 不加就是「设了没反应」。字体链 `dictionary_language_css.dart` 同样处理。
String _declarations(DictStyleProps props) {
  final List<String> decls = <String>[];
  if (props.textColor != null) {
    decls.add('color: ${_cssColor(props.textColor!)} !important');
  }
  if (props.backgroundColor != null) {
    decls.add(
      'background-color: ${_cssColor(props.backgroundColor!)} !important',
    );
  }
  if (props.bold != null) {
    decls.add('font-weight: ${props.bold! ? 'bold' : 'normal'} !important');
  }
  if (props.italic != null) {
    decls.add('font-style: ${props.italic! ? 'italic' : 'normal'} !important');
  }
  if (props.underline != null) {
    decls.add(
      'text-decoration: ${props.underline! ? 'underline' : 'none'} !important',
    );
  }
  if (props.fontScale != null) {
    decls.add('font-size: ${_num(props.fontScale!)}em !important');
  }
  if (props.cornerRadius != null) {
    // 只写 border-radius，**不改 display**。旧实现顺手塞了一条
    // `display: inline-block !important`（理由是「inline 元素没有盒子、圆角无效」——
    // 这个前提是错的：行内盒的背景 / 边框照样按 border-radius 画圆角）。它把词条卡
    // `.entry`、释义正文 `.glossary-content`、词典名行这些块级部位全部压成收缩包裹的
    // 行内块：多列卡片里释义宽度塌成一两个字，正文被挤成竖排一字一行（用户 10-09
    // 「词典样式开圆角后样式改炸」两张截图）。圆角是纯外观属性，不该动布局。
    decls.add('border-radius: ${_num(props.cornerRadius!)}px !important');
  }
  return decls.join('; ');
}

/// 0xAARRGGBB → `rgba(r, g, b, a)`。
///
/// 不用 `#RRGGBBAA`：Android WebView 老版本对八位 hex 支持不一致，rgba() 到处都认。
String _cssColor(int argb) {
  final int a = (argb >> 24) & 0xFF;
  final int r = (argb >> 16) & 0xFF;
  final int g = (argb >> 8) & 0xFF;
  final int b = argb & 0xFF;
  final String alpha = _num(a / 255.0);
  return 'rgba($r, $g, $b, $alpha)';
}

/// 去掉浮点尾巴：`1.0` → `1`，`1.20` → `1.2`。CSS 里 `1.0em` 合法但难读，且会让
/// 编译产物的字节比对（守卫测试）对无意义的格式差异敏感。
String _num(double v) {
  final String s = v.toStringAsFixed(3);
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}
