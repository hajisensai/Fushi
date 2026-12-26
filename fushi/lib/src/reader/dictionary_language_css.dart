/// 查词弹窗的**按内容语言**字体 CSS 生成器。
///
/// 词典卡片里天然混排多种语言——日中词典就是「词头日文 + 释义中文」，中文释义里
/// 还会夹日文例句。混排解不了「整段是什么语言」这个问题，因为它根本不成立；能解的
/// 是**按 DOM 分区各自标注**，让 CSS 的 `:lang()` 继承机制分段生效。
///
/// ## 三层规则，特异性由低到高（后写的同特异性规则胜出）
///
/// 1. `html, body` —— 兜底链。查词弹窗是已知的 CJK 内容表面，所以这里用
///    `fallbackWhenUnknown: true`：完全无信息时也给一条受控的 face 顺序，而不是
///    让引擎按系统 locale 挑（那正是「日文词条在中文系统上显示成中文字形」的来源，
///    popup.css 原本只写了 macOS 的 Hiragino，Windows/Android 上直接掉 `sans-serif`）。
/// 2. `[data-dictionary="名"]` —— 词典级。释义区按**这本词典的释义语言**
///    （`index.json` 的 `targetLanguage`，或用户手动指定）。DOM 上早就有
///    `data-dictionary` 属性，所以这层零 JS 改动。
/// 3. `:lang(...)` —— 节点级。yomitan structured content 里词典作者标的 `lang`，
///    `popup.js` 已逐节点透传（还带 `nextLanguage` 沿树继承）。作者标注最精确，
///    所以排最后、覆盖前两层。
///
/// ## 为什么根节点**不能**设 `lang="ja"`
///
/// 设了以后每个节点都匹配 `:lang(ja)`，第 2、3 层全部失效——一个「让日文更对」的
/// 改动会把日中词典的中文释义也拽进日文字体。根节点靠第 1 层的兜底链解决缺字体
/// 问题，`:lang()` 只用来匹配**显式标注过**的子树。
library;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:fushi/src/models/cjk_font_families.dart';
import 'package:fushi/src/models/content_font_chain.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/reader_settings.dart' show ReaderCustomFontCss;

/// 一本词典在字体分流里需要的全部信息。
class DictionaryLanguageEntry {
  const DictionaryLanguageEntry({
    required this.name,
    required this.glossaryLanguage,
  });

  /// 词典名 = DOM 上 `data-dictionary` 属性的值。
  final String name;

  /// 释义区语言（用户手动指定优先，其次 `index.json` 的 targetLanguage）。
  /// null = 未知，此层不生成规则（落到兜底链）。
  final String? glossaryLanguage;
}

/// `:lang()` 规则要生成的语言标签。链本身由 [contentFontFamilyCss] 按标签解析，
/// 这里只决定「生成哪几条规则、按什么顺序」。
///
/// `:lang(zh)` 按 BCP-47 前缀匹配，会一并命中 `zh-Hant` / `zh-CN`，所以繁体规则
/// 必须**写在简体之后**（同特异性，后写胜出），否则繁体子树会被简体规则接管。
const List<String> _kLangRules = <String>['ja', 'ko', 'zh', 'zh-Hant', 'hi'];

/// 生成注入查词弹窗的字体 CSS。
///
/// - [customFamilies]：用户在字体库里为词典配的家族名，**按用户排序**，进每一条
///   规则的链首——用户的显式选择优先于任何语言判断。
/// - [familyLanguages]：家族名 → 内容语言范围（`DictionaryFontBuild.familyLanguages`）。
///   每条规则只放范围含这条规则语言的家族（[FontChainLanguage.content]）：限定给中文的
///   字体只进 `zh` / `zh-Hant` 规则，日文词头不被它接管。表里没有的家族不限语言。
/// - [dictionaries]：词典名 → 释义语言。
/// - [platform]：解析系统字体名用的平台，测试可注入。
///
/// 返回可直接塞进 `<style>` 的 CSS 文本。
String dictionaryLanguageFontCss({
  required List<String> customFamilies,
  required List<DictionaryLanguageEntry> dictionaries,
  required TargetPlatform platform,
  Map<String, FontLanguageScope> familyLanguages =
      const <String, FontLanguageScope>{},

  /// 全局设置里的默认内容语言（`PreferencesRepository.defaultContentLanguage`）。
  /// 只影响第 1 层的兜底链：用户设了就按那个语言建链，没设才退回硬编码顺序。
  String? defaultLanguage,

  /// 第 1 层兜底链挂在哪。app 内弹窗整份文档就是词典，用 `html, body`；浏览器扩展的
  /// 弹窗活在网页的 shadow root 里，那里没有 html/body，根是 `#entries-container`
  /// （与 content-css 生成器对 popup.css 的 html/body 重定根同一个选择器）。
  String rootSelector = 'html, body',

  /// 有导入字体文件生效时为 true：在根上关掉字重合成（`font-synthesis` 继承，
  /// 整个弹窗生效）。导入字体只有常规字面时，词头等粗体被 WebView 合成加粗，
  /// 轮廓自相交的字形（Klee One「費」）会被描成中空；关掉后没有粗体文件就按常规
  /// 字重显示，有粗体文件时由 `@font-face` 的真实字重选中它。见
  /// `ReaderCustomFontCss.noWeightSynthesisDeclarations`。
  bool suppressWeightSynthesis = false,
}) {
  final StringBuffer out = StringBuffer();
  if (suppressWeightSynthesis) {
    out.writeln(
      '$rootSelector { ${ReaderCustomFontCss.noWeightSynthesisDeclarations} }',
    );
  }

  // 一条规则的用户字体：范围含这条规则语言的家族，保持用户顺序。
  List<String> familiesFor(String? tag) {
    final FontChainLanguage language = FontChainLanguage.content(tag);
    return <String>[
      for (final String family in customFamilies)
        if (language.admits(familyLanguages[family] ?? FontLanguageScope.all))
          family,
    ];
  }

  // 第 1 层：兜底链。语言未知也给受控顺序（见 library 注释）。
  final String rootChain = contentFontFamilyCss(
    languageTag: defaultLanguage,
    platform: platform,
    customFamilies: familiesFor(defaultLanguage),
    fallbackWhenUnknown: true,
  );
  if (rootChain.isNotEmpty) {
    out.writeln('$rootSelector { font-family: $rootChain !important; }');
  }

  // 第 2 层：词典级。同一语言的多本词典合并成一条选择器，省得规则数随词典数线性
  // 膨胀（装 30 本词典是常态）。
  final Map<String, List<String>> byLanguage = <String, List<String>>{};
  for (final DictionaryLanguageEntry entry in dictionaries) {
    final String language = entry.glossaryLanguage?.trim() ?? '';
    if (language.isEmpty || entry.name.isEmpty) continue;
    if (cjkScriptForLanguageTag(language) == null &&
        !isDevanagariLanguageTag(language)) {
      continue;
    }
    byLanguage.putIfAbsent(language, () => <String>[]).add(entry.name);
  }
  String scriptExtraCss(String tag) =>
      isDevanagariLanguageTag(tag) ? ' letter-spacing: normal !important;' : '';

  for (final MapEntry<String, List<String>> group in byLanguage.entries) {
    final String chain = contentFontFamilyCss(
      languageTag: group.key,
      platform: platform,
      customFamilies: familiesFor(group.key),
    );
    if (chain.isEmpty) continue;
    final String selector = group.value
        .map((String name) => '[data-dictionary="${_escapeCssString(name)}"]')
        .join(', ');
    out.writeln(
      '$selector { font-family: $chain !important;${scriptExtraCss(group.key)} }',
    );
  }

  // 第 3 层：节点级作者标注，覆盖前两层。
  for (final String tag in _kLangRules) {
    final String chain = contentFontFamilyCss(
      languageTag: tag,
      platform: platform,
      customFamilies: familiesFor(tag),
    );
    if (chain.isEmpty) continue;
    out.writeln(
      ':lang($tag) { font-family: $chain !important;${scriptExtraCss(tag)} }',
    );
    if (isDevanagariLanguageTag(tag)) {
      // 天城文元音附标（ी/ै/र्/ँ 等）上伸超出 M3E/Apple 词头 1.2 的行盒，在
      // .expression-scroll 的 overflow-y:hidden 下顶部会被切掉；提到 1.6 保住
      // 完整字形（CJK/西文词头不受影响）。
      out.writeln('.expression:lang($tag) { line-height: 1.6 !important; }');
    }
  }

  return out.toString();
}

/// 词典名是**用户导入的文件/包名**，会含引号、反斜杠、换行。不转义就是一个 CSS
/// 注入口子（`"` 提前闭合属性选择器后面的内容全部当规则解析）。
String _escapeCssString(String value) => value
    .replaceAll('\\', r'\\')
    .replaceAll('"', r'\"')
    .replaceAll('\n', r'\A ')
    .replaceAll('\r', '');

/// 查词弹窗里**界面文案节点**（popup.js `uiText()` 打的 `data-fushi-ui`：空态「未找到
/// 搜索结果」、提示条、菜单、面板等 app i18n 串）的字体规则。
///
/// 弹窗里的字体分两个域：词典内容走 [dictionaryLanguageFontCss]（词典字体 + 内容语言
/// 链），界面文案走**软件界面字体**（字体库 `appUi` 目标 + 显示语言的系统链，与 Flutter
/// 侧 `appUiFontChain` 同一份）。此前界面串漏在内容域里，用户给词典配的字体会接管
/// 「未找到搜索结果」（反馈 0UA6WZpiYn）。
///
/// [chain] 是 [appUiFontChain] 的结果（空 = 非 CJK 界面且没配 UI 字体，保持平台默认，
/// 落到 `system-ui`）。规则必须排在 [dictionaryLanguageFontCss] 之后：它与 `:lang()`
/// 规则同特异性且都带 `!important`，靠后写胜出。`[data-fushi-ui] :where(...)` 覆盖节点内
/// 的子元素（子树里也匹配 `:lang()`），但放过 svg 图标。
///
/// [suppressWeightSynthesis]：界面字体里有导入字体文件生效时为 true，理由同
/// [dictionaryLanguageFontCss] 的同名参数——空态标题（600）等粗体界面串不能被 WebView
/// 合成加粗成中空字形。词典那份只看词典字体是否导入，界面字体要单独判。
String dictionaryUiFontCss(
  List<String> chain, {
  bool suppressWeightSynthesis = false,
}) {
  final String families = chain.isEmpty
      ? 'system-ui, sans-serif'
      : '${chain.map((String f) => '"${_escapeCssString(f)}"').join(', ')}, sans-serif';
  final String synthesis = suppressWeightSynthesis
      ? ' ${ReaderCustomFontCss.noWeightSynthesisDeclarations}'
      : '';
  return '[data-fushi-ui], [data-fushi-ui] :where(:not(svg, svg *)) '
      '{ font-family: $families !important;$synthesis }\n';
}
