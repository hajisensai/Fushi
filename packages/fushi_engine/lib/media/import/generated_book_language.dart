/// Fushi **自己生成**的书（字幕书 / 有声书正文、TXT / 粘贴文本、在线小说、网页小说、
/// ッツ 导出重建的书）
/// 标什么语言——全仓唯一判据。
///
/// 生成器（`EpubBuilder` / `CuesToEpub` / `TextToEpub` / `LnReaderEpubAssembler` /
/// `rebuildTtuBookAsEpub`）把它写进
/// OPF `dc:language` 与各文档根元素的 `lang`；导入时 `dc:language` 落成本书的语言列，阅读器的
/// 字体链、查词语言、WebView `lang` 都跟它走。以前生成器一律硬写 `ja`，中文 / 英文字幕书、
/// 中文 TXT 全被标成日文（BUG-6354）。
///
/// 优先级（[resolveGeneratedBookLanguage]）：
/// 1. 导入时用户明确选的语言（[BookLanguageEvidence.picked]）；
/// 2. 来源元数据声明的语言（[BookLanguageEvidence.sourceMetadata]：Audiobookshelf 条目
///    `media.metadata.language`、在线源插件语言、网页 `<html lang>`）；
/// 3. 字幕 / 文本自己的证据：文件名语言标记（`book.zh.srt`、`[CHS]`，[fileNameLanguageTag]）
///    与正文文字判定（[detectSubtitleTextLanguage]），两者按字幕域既有的合成规则
///    [resolveSubtitleEvidenceLanguage] 合并——文字只判得出书写系统：标签的语言就用这种
///    书写系统时信标签（乌克兰语、法语、`zh-Hant`），不符时信文字（文件名标签常是错的）；
/// 4. 都没有 → null = 未知：`dc:language` 写 `und`、文档不标 `lang`、不落库，阅读器开书时
///    按当前 Profile 的默认内容语言兜底（`resolveContentLanguage` 的全局默认档）。默认内容
///    语言**不**烤进书里：它是读的时候的偏好，换 Profile / 改默认后应当跟着变。
library;

import 'package:fushi_core/fushi_core.dart' show htmlLanguageTag;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart'
    show detectSubtitleTextLanguage, resolveSubtitleEvidenceLanguage;
import 'package:fushi_engine/media/video/subtitle/subtitle_filename_language.dart'
    show
        detectSubtitleFilenameLanguage,
        kSubtitleLanguageFullNames,
        normalizeSubtitleLanguageCode;

/// 调用方手上关于一本待生成的书的语言证据（文字判定由生成器拿正文做）。
final class BookLanguageEvidence {
  const BookLanguageEvidence({
    this.picked,
    this.sourceMetadata,
    this.sourceFileName,
  });

  /// 没有任何外部证据（只能靠文字判定）。
  static const BookLanguageEvidence none = BookLanguageEvidence();

  /// 用户在导入流程里明确选的语言（BCP 47 / 语言名）。
  final String? picked;

  /// 来源元数据声明的语言（BCP 47、ISO 639-2 码或语言名，如 Audiobookshelf 的 `English`）。
  final String? sourceMetadata;

  /// 字幕 / 文本源文件的路径或文件名（只看文件名里的语言标记）。
  final String? sourceFileName;

  /// 补上源文件名（已有的不覆盖）。
  BookLanguageEvidence withSourceFileName(String? path) =>
      sourceFileName != null || path == null
      ? this
      : BookLanguageEvidence(
          picked: picked,
          sourceMetadata: sourceMetadata,
          sourceFileName: path,
        );
}

/// 文字判定最多看这么多字：判据只数书写系统的比例，几万字已经稳定，整本几 MB 的 TXT
/// 全扫只是白费。
const int _kSampleChars = 20000;

final RegExp _markup = RegExp(r'<[^>]*>');
final RegExp _whitespace = RegExp(r'\s+');

/// 见 library doc。[sampleText] 是要生成的**正文文字**（字幕 cue 文本 / 解析后的各段正文），
/// 按需逐段取。源码不行：HTML 的 `<style>` / `<script>` 内容会占满取样，解析过的文档用
/// `xhtmlReadableText` 取。文字里残留的行内标记（cue 的 `<font …>`）会剥掉。
/// 返回 BCP 47 标签；null = 语言未知（生成器写 `und`、不标 `lang`）。
String? resolveGeneratedBookLanguage(
  BookLanguageEvidence evidence, {
  Iterable<String> sampleText = const <String>[],
}) {
  final String? declared =
      declaredLanguageTag(evidence.picked) ??
      declaredLanguageTag(evidence.sourceMetadata);
  if (declared != null) return declared;
  final String? fileName = evidence.sourceFileName;
  final String? tagged = fileName == null || fileName.trim().isEmpty
      ? null
      : fileNameLanguageTag(fileName);
  final String? detected = detectSubtitleTextLanguage(_sample(sampleText));
  // 没有标签时文字只判得出 `en` = 「拉丁字母」：法 / 德 / 西语也是这个结果，标成英文会把
  // 查词带到英文词典上，不如按未知交给默认内容语言。
  if (tagged == null && detected == 'en') return null;
  return resolveSubtitleEvidenceLanguage(tagged: tagged, detected: detected);
}

/// 文件名里的语言标记 → BCP 47：统一委托 [detectSubtitleFilenameLanguage]
/// （含倒数第二段点分段、括号标记、母语标记与 `.hi` / `hi-*` / `[HI]` 消歧）。认不出 → null。
String? fileNameLanguageTag(String fileName) =>
    declaredLanguageTag(detectSubtitleFilenameLanguage(fileName)?.tag);

List<String> _sample(Iterable<String> texts) {
  final List<String> out = <String>[];
  int budget = _kSampleChars;
  for (final String text in texts) {
    if (budget <= 0) break;
    final String head = text.length > budget * 4
        ? text.substring(0, budget * 4)
        : text;
    // 空白不是证据：排版缩进不许吃掉取样额度。
    final String plain = head
        .replaceAll(_markup, ' ')
        .replaceAll(_whitespace, ' ');
    if (plain.isEmpty || plain == ' ') continue;
    final String taken = plain.length > budget
        ? plain.substring(0, budget)
        : plain;
    out.add(taken);
    budget -= taken.length;
  }
  return out;
}

/// 声明过的语言值（BCP 47 标签、ISO 639-2 码、英文或本族语语言名）→ BCP 47 标签；认不出 /
/// `und` / 空 → null。三字母码归成两字母（`jpn` → `ja`），script / region 子标签保留
/// （`zh-Hant-TW` 原样），语言名按 [languageTagFromName] 查。
String? declaredLanguageTag(String? raw) {
  final String trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final String? tag = htmlLanguageTag(trimmed);
  if (tag != null) {
    final List<String> parts = tag.split('-');
    final String primary = parts.first.toLowerCase();
    if (primary.length == 2 || primary.length == 3) {
      // 别名与三字母码归成 ISO 639-1（`jp` / `jpn` → `ja`，`chs` → `zh`）；
      // 非法的 `hi-*`（如 `hi-sdh` / `hi-en` / `hi-fi`）在这里一并拒绝。
      final String? base = normalizeSubtitleLanguageCode(tag);
      if (base == null) return null;
      return <String>[base, ...parts.skip(1)].join('-');
    }
  }
  return languageTagFromName(trimmed);
}

/// 语言名（英文或本族语写法，可夹在更长的串里，如插件的 `中文, 汉语`）→ BCP 47 主标签；
/// 认不出返回 null，不瞎猜。
String? languageTagFromName(String name) {
  final String value = name.toLowerCase();
  for (final MapEntry<String, String> entry
      in kSubtitleLanguageFullNames.entries) {
    if (value.contains(entry.key)) return entry.value;
  }
  // 字幕域把粤语并进 zh，不在那张表里；写了中文名的（`Chinese (Cantonese)`）仍按 zh。
  if (value.contains('cantonese')) return 'yue';
  return null;
}
