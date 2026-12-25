/// 截屏识字送给系统 OCR（Android ML Kit / Apple Vision / Windows.Media.Ocr）的
/// 语言：悬浮球截屏识字、桌面冻结层、拍照查词、浏览器「对图片 OCR」、AI 读屏
/// 全走这一个判据。
///
/// 跟随「默认内容语言」（`default_content_language`，与查词按中文处理同一个
/// 设置）：设成中文时截屏识字用中文识别器，学中文的用户不用另找开关。没设
/// （出厂为空）时回落日语，与此前写死 `ja` 的行为一致。三端原生都按 BCP-47
/// 主子标签匹配识别器，`zh` / `zh-Hans` / `zh-TW` 都能落到中文识别器。
library;

/// 「默认内容语言」没设时截屏识字与漫画系统 OCR 回落用的语言（Fushi 出厂面向日语）。
const String kScreenOcrFallbackLanguage = 'ja';

const Set<String> _kNonSpecificOcrLanguageSubtags = <String>{
  'und',
  'mul',
  'zxx',
  'mis',
  'all',
};

final RegExp _kBcp47OcrLanguageTag = RegExp(
  r'^[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{1,8})*$',
);

/// 规范化一个可用于 OCR 引擎 / 缓存签名的 BCP-47 语言标签；空白、非语言占位值
/// （`und`/`mul`/`zxx`/`mis`/`all`/`multi` 等）或含非法字符的值返回 null。
String? usableOcrLanguageTag(String? raw) {
  final String normalized = raw?.trim().replaceAll('_', '-') ?? '';
  if (normalized.isEmpty || !_kBcp47OcrLanguageTag.hasMatch(normalized)) {
    return null;
  }
  final int sep = normalized.indexOf('-');
  final String primary = (sep < 0 ? normalized : normalized.substring(0, sep))
      .toLowerCase();
  if (_kNonSpecificOcrLanguageSubtags.contains(primary)) return null;
  return sep < 0 ? primary : '$primary${normalized.substring(sep)}';
}

/// [defaultContentLanguage] 为空（含只有空白或非具体语言占位值）时回落
/// [kScreenOcrFallbackLanguage]，否则交给原生（去首尾空白并规范化主子标签大小写）。
String resolveScreenOcrLanguage(String defaultContentLanguage) =>
    usableOcrLanguageTag(defaultContentLanguage) ?? kScreenOcrFallbackLanguage;

/// 漫画 OCR（系统 OCR / Google Lens）的语言优先级：
/// 用户显式设置的 `manga_ocr_lens_language` → 书籍/来源语言 → [defaultContentLanguage]
/// → [kScreenOcrFallbackLanguage]（`'ja'`）。
String resolveMangaOcrLanguage({
  String? explicitOcrLanguage,
  String? bookLanguage,
  required String defaultContentLanguage,
}) =>
    usableOcrLanguageTag(explicitOcrLanguage) ??
    usableOcrLanguageTag(bookLanguage) ??
    resolveScreenOcrLanguage(defaultContentLanguage);
