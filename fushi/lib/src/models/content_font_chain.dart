/// **内容**文字的字体回退链——词典释义、EPUB 正文、例句这类「语言由内容决定」
/// 的文字，产出 WebView 用的 CSS `font-family` 值。
///
/// ## 与界面链的分界
///
/// `app_ui_font_chain.dart` 管界面，跟**显示语言**（`AppModel.appLocale`）；本文件
/// 管内容，跟**内容自身的语言**。两者共用同一张平台字体表
/// （`cjk_font_families.dart`）但策略不同，不要合并：中文界面下打开一本日文书，
/// 界面该是中文字形、正文该是日文字形，这是两个独立的正确答案。
///
/// ## 语言从哪来（优先级，高到低）
///
/// 1. **用户手动指定**——词典的 `Dictionary.languageOverride`、书的
///    `EpubBooks.language`。用户说了算，永远压过一切自动判断。
/// 2. **内容自带的元数据**——EPUB OPF 的 `dc:language`、yomitan `index.json` 的
///    `sourceLanguage` / `targetLanguage`、字幕轨的 language。
/// 3. **节点级标注**——yomitan structured content 里词典作者标的 `lang` 属性
///    （`popup.js` 已逐节点透传），由 CSS `:lang()` 消费，混排天然分段生效。
/// 4. **字符检测**——只在以上都缺失时兜底，且带已知偏向（汉字会被判成日文），
///    所以排最后。
///
/// ## 为什么未知语言不猜
///
/// [contentFontFamilies] 在语言无法确定且没有兜底要求时返回空链，调用方应保持
/// 原样（CSS 里就是不写 `font-family`）。理由与界面链同构：CSS 的 `font-family`
/// 列表里**第一个含有该字形的 face 就胜出**，拉丁字母几乎每个 CJK face 都有，
/// 所以链首放一个 CJK face 等于把拉丁排版也交给它。对语言真的未知的内容，这是把
/// 「少数汉字字形不对」换成「整段西文排版变样」——不划算。
///
/// ## 语言已知、但不是 CJK 时（英文书、法文字幕……）
///
/// 不放 CJK face（同上：会把西文排版交给它），但 **WebView 的 CSS 形态**
/// （[contentFontFamilyCss]）要在通用族前钉一个本平台的拉丁 face
/// （[latinContentFontFamilies]）。原因是 Chromium 在 Windows 上给通用族
/// `serif` / `sans-serif` / `system-ui` 取默认字体时，Latin / Common 文种用的是
/// **按浏览器界面语言本地化的默认值**：CJK 语言的 Windows 上，`lang="en"` 的正文写
/// `serif` 照样落到 CJK 明朝 / 宋体，拉丁字母是比例字形，可 ’ “ ” ‘ 这些东亚宽度
/// 「模糊」的标点取的是 CJK 字体的全角字形——`don’t` 显示成「don’ t」（BUG-6213）。
/// Flutter 侧的消费者（字幕覆盖层、复习卡）不经 CSS 通用族解析，不受影响，所以
/// [contentFontFamilies] 默认不加。
///
/// 例外是 [fallbackWhenUnknown]：查词弹窗这类**已知一定是 CJK 内容**的表面可以
/// 打开它，拿到一条按 app 内容分布排序（日文在前）的兜底链。这不是「假设内容恒为
/// 日语」——不存在全局学习语言这回事——而是「在完全无信息时，选一个受控的 face
/// 顺序，而不是让引擎按系统 locale 随机挑」。用户随时可以手动指定来推翻它。
library;

import 'dart:ui' show FontWeight;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:fushi/src/models/cjk_font_families.dart';
export 'package:fushi_engine/models/content_language.dart'
    show htmlLanguageTag, resolveContentLanguage;

/// 兜底段的书写系统顺序。与 `app_ui_font_chain.dart` 的兜底段同序，理由相同：
/// 本 app 的内容以日文居多，日文假名/专用汉字在中文字体里缺字率最高，让它排在
/// 最前能把最常见的缺字挡在受控的 face 上。
const List<CjkScript> _kFallbackScriptOrder = <CjkScript>[
  CjkScript.japanese,
  CjkScript.simplifiedChinese,
  CjkScript.traditionalChinese,
  CjkScript.korean,
];

/// 内容语言已知且不是 CJK（英文、法文、俄文……）。语言未知（null / `und`）为 false。
bool isKnownNonCjkLanguage(String? tag) =>
    cjkScriptForLanguageTag(tag) == null && _isKnownLanguageTag(tag);

/// 语言标签是否**已知**（非空、不是 `und` / `mul` / `zxx` / `mis` 这类「未定」码）。
bool _isKnownLanguageTag(String? tag) {
  if (tag == null) return false;
  final String base = tag.trim().toLowerCase().split(RegExp('[-_]')).first;
  return base.isNotEmpty &&
      !const <String>{'und', 'mul', 'zxx', 'mis'}.contains(base);
}

/// 已知非 CJK 内容在 WebView 里钉在通用族之前的西文 face（见 library 注释「语言
/// 已知、但不是 CJK 时」），按好看程度排，第一款已装的胜出。
///
/// 正文（衬线）各平台都给：generic `serif` 在 Windows / Apple 上是 Times。Georgia 没有
/// 越南文的带调字母，越南文内容跳过它，否则一个词里混两种字体。
///
/// 无衬线只有 Windows 需要：Chromium 在那里按界面语言本地化 Latin 文种的通用族默认值
/// （BUG-6213）。其它平台的通用族对西文已经给系统界面字体，返回空表、保持原样。
List<String> latinContentFontFamilies(
  TargetPlatform platform,
  CjkFontStyle style, {
  String? languageTag,
}) {
  final List<String> fonts = switch ((platform, style)) {
    (TargetPlatform.windows, CjkFontStyle.sansSerif) => const <String>[
      'Segoe UI',
    ],
    (_, CjkFontStyle.sansSerif) => const <String>[],
    (
      TargetPlatform.windows || TargetPlatform.macOS || TargetPlatform.iOS,
      CjkFontStyle.serif,
    ) =>
      const <String>['Literata', 'Noto Serif', 'Georgia', 'Times New Roman'],
    (_, CjkFontStyle.serif) => const <String>['Literata', 'Noto Serif'],
  };
  final String base = (languageTag ?? '')
      .trim()
      .toLowerCase()
      .split(RegExp('[-_]'))
      .first;
  if (base != 'vi' && base != 'vie') return fonts;
  return <String>[
    for (final String family in fonts)
      if (family != 'Georgia') family,
  ];
}

/// 构造内容文字的字体家族名链。
///
/// - [languageTag]：内容语言（BCP-47 风格，如 `ja` / `zh-Hant`）。null 或无法识别
///   为 CJK 时按 [fallbackWhenUnknown] 决定是给兜底链还是空链。
/// - [platform]：解析系统字体名用的平台，测试可注入。
/// - [style]：黑体还是明朝体/宋体。阅读器正文用 [CjkFontStyle.serif]，
///   查词弹窗用 [CjkFontStyle.sansSerif]。
/// - [customFamilies]：用户自定义字体（词典字体设置 / 阅读器字体），**按用户排序**
///   放在链首——用户的显式选择永远优先于系统字体。
/// - [fallbackWhenUnknown]：语言未知时是否给兜底链。见 library 注释。
/// - [latinFaceForNonCjk]：语言已知且不是 CJK 时，在自定义字体之后、CJK 兜底之前
///   放本平台的拉丁 face（[latinContentFontFamilies]）。WebView 的 CSS 形态
///   （[contentFontFamilyCss]）恒开，Flutter 侧默认关。
List<String> contentFontFamilies({
  required String? languageTag,
  required TargetPlatform platform,
  CjkFontStyle style = CjkFontStyle.sansSerif,
  List<String> customFamilies = const <String>[],
  bool fallbackWhenUnknown = false,
  bool latinFaceForNonCjk = false,
}) {
  // 保序 + 去重：用户把某个系统字体名手动加进自定义列表时，不该在链里出现两次。
  final Set<String> chain = <String>{};
  for (final String family in customFamilies) {
    final String trimmed = family.trim();
    if (trimmed.isNotEmpty) chain.add(trimmed);
  }

  final Map<CjkScript, List<String>> fonts = cjkFontsFor(
    platform,
    style,
    role: CjkFontRole.content,
  );
  final CjkScript? script = cjkScriptForLanguageTag(languageTag);
  final ComplexScript? complex = script == null
      ? complexScriptForLanguageTag(languageTag)
      : null;

  final List<String> latin =
      latinFaceForNonCjk &&
          complex == null &&
          isKnownNonCjkLanguage(languageTag)
      ? latinContentFontFamilies(platform, style, languageTag: languageTag)
      : const <String>[];

  if (script != null) {
    chain.addAll(fonts[script]!);
  } else if (complex != null) {
    chain.addAll(complexScriptFontsFor(complex, platform, style));
    // 正文 / 歌词 / 节点级 :lang(hi)（fallbackWhenUnknown == false）不追加 CJK 兜底：
    // Noto 的天城文 / 阿拉伯文 / 泰文字体不含拉丁字母，后面若紧跟 Noto Sans CJK 会把混排西文
    // 拽进 CJK 字体；让西文自然落到平台 generic family。弹窗根兜底（fallbackWhenUnknown
    // == true）仍续接 CJK 兜底，保证 hi-ja / hi-zh 混排词典的 CJK 字形受控。
    if (!fallbackWhenUnknown) {
      return List<String>.unmodifiable(chain);
    }
  } else if (!fallbackWhenUnknown && chain.isEmpty) {
    // 用户没指定字体、语言又不是 CJK / 复杂文字：不放 CJK face（见 library 注释）。语言已知时
    // 只钉西文 face（可能为空 = 保持调用方原样），未知时什么都不写。
    return List<String>.unmodifiable(latin);
  }
  // 拉丁 face 在 CJK 兜底之前：西文标点不能先被 CJK face 认领。
  chain.addAll(latin);

  // 缺字续接：内容里混进别的 CJK 语言（日中词典的中文释义、中文书里的日文引文）
  // 时，让它落到受控的 face 上，而不是引擎默认。
  for (final CjkScript fallback in _kFallbackScriptOrder) {
    chain.addAll(fonts[fallback]!);
  }
  return List<String>.unmodifiable(chain);
}

/// 本机系统字体：族名（小写）→ 字体自身是否带日文字形（假名 + 汉字）。
///
/// 不在表里 = 没装。来源是 `SystemFontCatalog.coverage`（原生通道的真实枚举）；
/// 清单还没到手 / 问不到时，消费处拿到的是 null，不是空表。
typedef SystemFontCoverage = Map<String, bool>;

/// 游ゴシック的族名（英文名 / 日文名，DirectWrite 两个都认）。
const Set<String> _kYuGothicNames = <String>{'yu gothic', '游ゴシック'};

/// Flutter 自绘的日文内容，字形是否会落到 Windows 系统的 `Yu Gothic` Regular。
///
/// 该字面的 400 笔画极细（见 [kWindowsJaContentFontAlias]）。WebView 用
/// [contentFontFaceCss] 的别名把 400 映射到 Medium；Flutter 没有 `@font-face`，
/// 所有自绘消费面（Fushi 卡面、HTML 卡面、字幕、字幕预览）一律用本函数判定，再经
/// [contentTextWeight] 提到 500。
///
/// 判据是「链上第一个真能画日文的族是谁」：没装的、装了但不带日文字形的（卡片
/// 常见的 `Arial`、界面字体 `Segoe UI`）都跳过，它们不参与日文字形的选择。内容语言
/// 已知且不是 CJK（英文卡、法文字幕）时正文是西文，链上第一个装了的族就把它画完，
/// 判据随之换成「第一个装了的族是谁」。
///
/// - [systemFamilies]：受控的系统字体链（[contentFontFamilies] 的结果）。
/// - [coverage]：本机字体清单；null（未知）时只认「前面只剩 Noto 日语族」。
/// - [customFamilies]：用户从字体库选的字体（引擎里注册的，不在系统清单里）。
///   非空即保持原字重。
/// - [authorFamilies]：内容自带样式点名的族（卡片 CSS），排在系统链之前。作者自己
///   点名 `Yu Gothic` 时尊重原字重。
/// - [ambientFamily]：从 `DefaultTextStyle` 继承来的主字体，排在系统链之前。它不在
///   系统清单、也不是受控系统族时，就是用户导入的界面字体，保持原字重。
bool contentUsesThinYuGothic({
  required String? languageTag,
  required TargetPlatform platform,
  required List<String> systemFamilies,
  required SystemFontCoverage? coverage,
  List<String> customFamilies = const <String>[],
  List<String> authorFamilies = const <String>[],
  String? ambientFamily,
}) {
  if (platform != TargetPlatform.windows || customFamilies.isNotEmpty) {
    return false;
  }
  // 中文 / 韩文内容由各自的字体画，走不到游ゴシック。
  final CjkScript? script = cjkScriptForLanguageTag(languageTag);
  if (script != null && script != CjkScript.japanese) return false;

  if (coverage == null) {
    if (authorFamilies.isNotEmpty) return false;
    for (final String family in <String>[?ambientFamily, ...systemFamilies]) {
      if (isWindowsJaNotoSansFamily(family)) continue;
      return _kYuGothicNames.contains(family.trim().toLowerCase());
    }
    return false;
  }

  if (ambientFamily != null &&
      !coverage.containsKey(ambientFamily.trim().toLowerCase()) &&
      !isWindowsCjkSansFamily(ambientFamily)) {
    return false;
  }
  // 装了、且带正文字形的族才画得了正文；西文字形每款字体都有，装了就算。
  final bool latinText = isKnownNonCjkLanguage(languageTag);
  bool drawsText(String key) =>
      latinText ? coverage.containsKey(key) : coverage[key] ?? false;
  for (final String family in authorFamilies) {
    final String key = family.trim().toLowerCase();
    if (_kYuGothicNames.contains(key) || drawsText(key)) return false;
  }
  for (final String family in <String>[?ambientFamily, ...systemFamilies]) {
    final String key = family.trim().toLowerCase();
    if (drawsText(key)) return _kYuGothicNames.contains(key);
  }
  return false;
}

/// 自绘内容的实际字重：落到游ゴシック（[contentUsesThinYuGothic]）时常规字重提到
/// Medium，其余字重（细体、粗体）是明确的选择，原样返回。
FontWeight contentTextWeight(
  FontWeight requested, {
  required bool thinYuGothic,
}) =>
    thinYuGothic && requested == FontWeight.w400 ? FontWeight.w500 : requested;

/// WebView 内容链配套的本地 `@font-face` 声明。
///
/// Windows 无衬线日语内容需要 [kWindowsJaContentFontAlias] 把 `400` 映射到
/// `Yu Gothic Medium`、`700` 映射到 `Yu Gothic Bold`；其它平台与衬线风格无需
/// 额外声明，返回空串。所有把 [contentFontFamilyCss] 写进 WebView 的调用方都应
/// 把返回值放进文档级 `<style>`。
String contentFontFaceCss({
  required TargetPlatform platform,
  CjkFontStyle style = CjkFontStyle.sansSerif,
}) {
  if (platform == TargetPlatform.windows && style == CjkFontStyle.sansSerif) {
    return kWindowsJaContentFontFaceCss;
  }
  return '';
}

/// [contentFontFamilies] 的 CSS 形态：产出可直接拼进 `font-family: ...` 的值。
///
/// 家族名一律加双引号（含空格的名字必须引，不含的引了也合法，统一比分支更不容易
/// 出错），末尾追加 CSS generic family 作最终兜底。链为空时返回空串，调用方据此
/// 决定「整条 `font-family` 声明都不要写」。
///
/// Windows 无衬线内容链里，只要用户没有显式自选 `Yu Gothic`，就会在系统段的
/// `Yu Gothic` 之前插入 [kWindowsJaContentFontAlias]（需配合 [contentFontFaceCss]
/// 声明 `@font-face`），让 400 正文走 `Yu Gothic Medium` 而非过细的 Regular。
String contentFontFamilyCss({
  required String? languageTag,
  required TargetPlatform platform,
  CjkFontStyle style = CjkFontStyle.sansSerif,
  List<String> customFamilies = const <String>[],
  bool fallbackWhenUnknown = false,
}) {
  final List<String> baseFamilies = contentFontFamilies(
    languageTag: languageTag,
    platform: platform,
    style: style,
    customFamilies: customFamilies,
    fallbackWhenUnknown: fallbackWhenUnknown,
    latinFaceForNonCjk: true,
  );
  if (baseFamilies.isEmpty) return '';

  List<String> families = baseFamilies;
  if (platform == TargetPlatform.windows && style == CjkFontStyle.sansSerif) {
    final bool userExplicitYuGothic = customFamilies.any(
      (String f) => f.trim() == 'Yu Gothic',
    );
    final int yuGothicIndex = baseFamilies.indexOf('Yu Gothic');
    if (!userExplicitYuGothic &&
        yuGothicIndex >= 0 &&
        !baseFamilies.contains(kWindowsJaContentFontAlias)) {
      families = <String>[
        ...baseFamilies.sublist(0, yuGothicIndex),
        kWindowsJaContentFontAlias,
        ...baseFamilies.sublist(yuGothicIndex),
      ];
    }
  }

  final String generic = style == CjkFontStyle.serif ? 'serif' : 'sans-serif';
  final String quoted = families
      .map((String f) => '"${_escapeCssFamily(f)}"')
      .join(', ');
  return '$quoted, $generic';
}

/// 家族名里的 `"` 和 `\` 需要转义才能安全放进 CSS 双引号串。系统字体名不会有这些
/// 字符，但用户自定义字体名是用户输入——不转义就是一个 CSS 注入口子。
String _escapeCssFamily(String family) =>
    family.replaceAll('\\', r'\\').replaceAll('"', r'\"');
