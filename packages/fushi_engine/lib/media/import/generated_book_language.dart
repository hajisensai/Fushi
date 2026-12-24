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
import 'package:fushi_engine/media/video/jimaku_client.dart'
    show detectSubtitleLanguage;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart'
    show detectSubtitleTextLanguage, resolveSubtitleEvidenceLanguage;
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show isSubtitleFilenameModifierToken, normalizeSubtitleLanguageCode;
import 'package:path/path.dart' as p;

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

final RegExp _fileNameLanguageSegment = RegExp(
  r'^[A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{2,8})*$',
);

/// 文件名里的语言标记 → BCP 47：先看 `name.<lang>.<ext>` 倒数第二段（`book.zh-Hans.srt`、
/// `story.fr.txt`、`ep.jpn.ass`，与字幕证据的 sidecar 标签同一套码表
/// [normalizeSubtitleLanguageCode]），再看字幕域的文件名标记（`[CHS]` / `简体` / `[JP]`，
/// [detectSubtitleLanguage]）。认不出 → null。
String? fileNameLanguageTag(String fileName) {
  final String name = p.basename(fileName);
  final List<String> parts = name.split('.');
  if (parts.length >= 3) {
    final String segment = parts[parts.length - 2];
    if (_fileNameLanguageSegment.hasMatch(segment)) {
      final String? base = normalizeSubtitleLanguageCode(segment);
      // 只认语言名表里有的语言：文件名里的两三个字母段（`cd`、`ep`、`abc`）多半不是语言。
      if (_kKnownLanguageTags.contains(base)) {
        // `Show.en.hi.srt` / `Show.fr.hi.srt` / `Show.en.forced.hi.srt` 里的 `.hi` 是
        // Hearing Impaired（听障）修饰而非印地语：若前面（跳过修饰段）已有已知语言段，
        // 以前面的语言为准。
        if (segment.toLowerCase() == 'hi') {
          for (int idx = parts.length - 3; idx >= 0; idx--) {
            final String prev = parts[idx];
            if (isSubtitleFilenameModifierToken(prev)) continue;
            if (_fileNameLanguageSegment.hasMatch(prev)) {
              final String? prevBase = normalizeSubtitleLanguageCode(prev);
              if (prevBase != null &&
                  prevBase != 'hi' &&
                  _kKnownLanguageTags.contains(prevBase)) {
                return declaredLanguageTag(prev);
              }
            }
            break;
          }
        }
        return declaredLanguageTag(segment);
      }
    }
  }
  return detectSubtitleLanguage(name);
}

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
      // 别名与三字母码归成 ISO 639-1（`jp` / `jpn` → `ja`，`chs` → `zh`）。
      final String base = normalizeSubtitleLanguageCode(primary) ?? primary;
      return <String>[base, ...parts.skip(1)].join('-');
    }
  }
  return languageTagFromName(trimmed);
}

/// 语言名（英文或本族语写法，可夹在更长的串里，如插件的 `中文, 汉语`）→ BCP 47 主标签；
/// 认不出返回 null，不瞎猜。
String? languageTagFromName(String name) {
  final String value = name.toLowerCase();
  for (final (String needle, String tag) in _kLanguageNames) {
    if (value.contains(needle)) return tag;
  }
  return null;
}

/// 文件名语言标记认的语言（= 语言名表覆盖的那些）。
final Set<String> _kKnownLanguageTags = <String>{
  for (final (String _, String tag) in _kLanguageNames) tag,
};

const List<(String, String)> _kLanguageNames = <(String, String)>[
  ('日本語', 'ja'),
  ('日语', 'ja'),
  ('japanese', 'ja'),
  ('english', 'en'),
  ('英語', 'en'),
  ('英语', 'en'),
  ('中文', 'zh'),
  ('汉语', 'zh'),
  ('漢語', 'zh'),
  ('chinese', 'zh'),
  ('mandarin', 'zh'),
  ('cantonese', 'yue'),
  ('한국어', 'ko'),
  ('korean', 'ko'),
  ('español', 'es'),
  ('spanish', 'es'),
  ('português', 'pt'),
  ('portuguese', 'pt'),
  ('français', 'fr'),
  ('french', 'fr'),
  ('deutsch', 'de'),
  ('german', 'de'),
  ('русский', 'ru'),
  ('russian', 'ru'),
  ('bahasa indonesia', 'id'),
  ('indonesian', 'id'),
  ('tiếng việt', 'vi'),
  ('vietnamese', 'vi'),
  ('ไทย', 'th'),
  ('thai', 'th'),
  ('العربية', 'ar'),
  ('arabic', 'ar'),
  ('türkçe', 'tr'),
  ('turkish', 'tr'),
  ('italiano', 'it'),
  ('italian', 'it'),
  ('polski', 'pl'),
  ('polish', 'pl'),
  ('українська', 'uk'),
  ('ukrainian', 'uk'),
  ('български', 'bg'),
  ('bulgarian', 'bg'),
  ('српски', 'sr'),
  ('serbian', 'sr'),
  ('فارسی', 'fa'),
  ('persian', 'fa'),
  ('हिन्दी', 'hi'),
  ('हिंदी', 'hi'),
  ('hindi', 'hi'),
  ('印地语', 'hi'),
];
