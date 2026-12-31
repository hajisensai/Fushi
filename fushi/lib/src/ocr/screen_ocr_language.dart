/// 截屏识字送给系统 OCR（Android ML Kit / Apple Vision / Windows.Media.Ocr）的
/// 语言：悬浮球截屏识字、桌面冻结层、拍照查词、浏览器「对图片 OCR」、AI 读屏
/// 全走这一个判据。
///
/// 跟随「默认内容语言」（`default_content_language`，与查词按中文处理同一个
/// 设置）：设成中文时截屏识字用中文识别器，学中文的用户不用另找开关。没设
/// （出厂为空）时回落日语，与此前写死 `ja` 的行为一致。三端原生都按 BCP-47
/// 主子标签匹配识别器，`zh` / `zh-Hans` / `zh-TW` 都能落到中文识别器。
library;

import 'package:fushi_engine/media/video/subtitle/subtitle_filename_language.dart'
    show normalizeSubtitleLanguageCode;

/// 「默认内容语言」没设时的截屏识字、没标语言的漫画的 OCR 回落用的语言（Fushi 出厂面向日语）。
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
final RegExp _kAsciiScriptSubtag = RegExp(r'^[a-zA-Z]{4}$');
final RegExp _kAsciiRegionSubtag = RegExp(r'^[a-zA-Z]{2}$');

/// 规范化一个可用于系统 OCR 识别器选择的 BCP-47 语言标签（RFC 5646 规范大小写：
/// 主标签小写、4 字母文字子标签首字母大写、2 字母地区子标签大写）；空白、非语言占位值
/// （`und`/`mul`/`zxx`/`mis`/`all`/`multi` 等）或含非法字符的值返回 null。
String? usableOcrLanguageTag(String? raw) {
  final String normalized = raw?.trim().replaceAll('_', '-') ?? '';
  if (normalized.isEmpty || !_kBcp47OcrLanguageTag.hasMatch(normalized)) {
    return null;
  }
  final List<String> parts = normalized.split('-');
  final String? firstPart = parts.firstOrNull;
  if (firstPart == null) return null;
  final String declared = firstPart.toLowerCase();
  if (_kNonSpecificOcrLanguageSubtags.contains(declared)) return null;
  // 书籍元数据常写三字母码（EPUB 的 `jpn` / `kor`）；各平台识别器与 Lens 只认两字母主标签，
  // 不归一就会落到拉丁模型。
  final String primary = normalizeSubtitleLanguageCode(declared) ?? declared;
  if (parts.length == 1) return primary;
  final List<String> canonical = <String>[primary];
  for (final String sub in parts.skip(1)) {
    if (sub.length == 4 && _kAsciiScriptSubtag.hasMatch(sub)) {
      canonical.add(
        '${sub.substring(0, 1).toUpperCase()}'
        '${sub.substring(1).toLowerCase()}',
      );
    } else if (sub.length == 2 && _kAsciiRegionSubtag.hasMatch(sub)) {
      canonical.add(sub.toUpperCase());
    } else {
      canonical.add(sub.toLowerCase());
    }
  }
  return canonical.join('-');
}

/// [defaultContentLanguage] 为空（含只有空白或非具体语言占位值）时回落
/// [kScreenOcrFallbackLanguage]，否则交给原生（去首尾空白并规范化主子标签大小写）。
String resolveScreenOcrLanguage(String defaultContentLanguage) =>
    usableOcrLanguageTag(defaultContentLanguage) ?? kScreenOcrFallbackLanguage;

/// 漫画 OCR（系统 OCR / Google Lens）**有依据**的语言：用户显式设置的
/// `manga_ocr_lens_language` → 书籍/来源语言；两样都没有（或都不是具体语言）时为 null。
///
/// null 与日语是两回事：识别器总得挑一种语言跑，没依据就按 [mangaOcrRecognitionLanguage]
/// 回落日语；但大模型重读的期望语言（`MangaAiOcrContext.language`）只能是有依据的——拿回落的
/// 日语去对一本没标语言的英文漫画，几乎每个框都会被判成认错、整卷送出去花钱。
///
/// 刻意不看「默认内容语言」：它是界面 / 查词的默认值，设成中文或英文却在读没标语言的
/// 日漫的人很常见，跟着它走会把识别悄悄换成另一种语言，还让已识别的页按新语言重跑
/// （语言进逐页缓存签名）。截屏识字没有「这本书」可问，才用 [resolveScreenOcrLanguage]。
String? evidencedMangaOcrLanguage({
  String? explicitOcrLanguage,
  String? bookLanguage,
}) =>
    usableOcrLanguageTag(explicitOcrLanguage) ??
    usableOcrLanguageTag(bookLanguage);

/// 交给识别器（与逐页缓存签名）的语言：[evidenced]（[evidencedMangaOcrLanguage] 的结果）
/// 没有依据时回落 [kScreenOcrFallbackLanguage]（`'ja'`）。
String mangaOcrRecognitionLanguage(String? evidenced) =>
    evidenced ?? kScreenOcrFallbackLanguage;
