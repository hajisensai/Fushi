/// 语言标签的最底层判据（纯函数）：放在 `fushi_core`，生成 EPUB 的装配器
/// （`fushi_audio` 的 `EpubBuilder`）与渲染正文的 WebView（app）共用同一份。
library;

final RegExp _htmlLanguageTag = RegExp(
  r'^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8})*$',
);

/// 内容语言 → HTML `lang` 属性值（BCP 47，`zh_TW` 的下划线写法改成 `-`）。空、`und`、不像
/// 语言标签的值返回 null = 不标 `lang`。
///
/// 渲染正文的 WebView（阅读器章节、歌词视图、片段分享图）用它给文档标语言：语言未知时
/// 字体链兜不住的字形由系统区域的 CJK 回退字体画，中文系统上日文正文会出中文字形。
/// 生成 EPUB 时（[epubLanguageAttributes] / [epubOpfLanguage]）也只认它放行的值。
String? htmlLanguageTag(String? raw) {
  final String tag = raw?.trim().replaceAll('_', '-') ?? '';
  if (!_htmlLanguageTag.hasMatch(tag)) return null;
  if (tag.toLowerCase() == 'und') return null;
  return tag;
}

/// 生成的 EPUB 文档根元素上的语言属性（` xml:lang="…" lang="…"`，前带空格）；语言未知
/// 返回空串 = **不标**：阅读器给没声明语言的章节标上本书的会话内容语言
/// （`SanitizeSteps.stepContentLanguage`），写个 `und` / 空串反而挡住这层兜底。
String epubLanguageAttributes(String? language) {
  final String? tag = htmlLanguageTag(language);
  return tag == null ? '' : ' xml:lang="$tag" lang="$tag"';
}

/// OPF `<dc:language>` 的值：EPUB 3 要求必有，语言未知写 BCP-47 的 `und`（导入时
/// `und` 不落库，见 `EpubImporter`）。
String epubOpfLanguage(String? language) => htmlLanguageTag(language) ?? 'und';
