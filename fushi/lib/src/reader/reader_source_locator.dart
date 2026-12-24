import 'package:fushi_compute/fushi_compute.dart' show ChapterTextMap;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/src/reader/reader_resource_sanitizer.dart';

/// 小说卡片来源（[CardSourceLink.charOffset] / [CardSourceLink.charLength]）与制卡
/// 历史（`mined_sentences.norm_char_offset/length`）记的章内范围：**学习单位口径**
/// （JS `getNormalizedOffset` / `nodeStartOffsets`，即选区 payload 的
/// `sentenceNormalizedOffset` / `normalizedOffset`）。回看时这对值原样变成
/// `Bookmark.charAnchor`，由 `scrollToCharOffset` 与落点句标记按同一口径落位，
/// [validateReaderSourceLocator] 也按同一口径校验。
///
/// 句级 span 优先（回看标出的是「那一句」），没有句级 span 才退到选区。
///
/// **不能**传音频匹配坐标（`matchableOffset` / `sentenceMatchableOffset`）：那是
/// 有声书 cue 匹配用的白名单 UTF-16 码元数，拉丁 / 数字逐字母计、全角符号等计法
/// 都和学习单位不同，拿去当回看锚点会让高亮整体错位（BUG：小说卡片来源回看高亮
/// 落到后面的词上）。
({int offset, int length})? readerSourceStudySpan({
  required ({int offset, int length})? sentence,
  required ({int offset, int length, String text})? selection,
}) {
  if (sentence != null) return sentence;
  if (selection != null) {
    return (offset: selection.offset, length: selection.length);
  }
  return null;
}

/// 存的来源区间在本章里还在不在（不在就抛 [FormatException]，调用方退到普通书签）。
///
/// 章内学习单位总数取本章的 [ChapterTextMap]（与阅读器下发的 DOM 同一条清洗链、同一个
/// 文本节点序列建，逐节点断词，跳过 ruby 注释）——与 `nodeStartOffsets` /
/// `getNormalizedOffset` 同一口径，不再另走一遍 DOM 自己数。章节纯文本长度、缓存的学习
/// 字数是别的口径（ruby 附近、跨节点的拉丁词尤其不同），不能拿来校验。
///
/// 要扫一整章 DOM：开书路径经 [validateReaderSourceLocatorOffUi]。
void validateReaderSourceLocator(EpubBook book, CardSourceLink link) {
  final int? chapter = link.chapterIndex;
  if (link.kind != CardSourceKind.book ||
      chapter == null ||
      chapter < 0 ||
      chapter >= book.chapters.length) {
    throw const FormatException('Source chapter no longer exists');
  }
  final ChapterTextMap? map = ReaderResourceSanitizer.chapterTextMap(
    book.chapters[chapter].html,
  );
  if (map == null) {
    throw const FormatException('Source chapter cannot be parsed');
  }
  final int total = map.studyUnitCount;
  final int? start = link.charOffset;
  final int length = link.charLength ?? 0;
  if (start == null ||
      start < 0 ||
      length < 0 ||
      (total == 0 ? start != 0 || length != 0 : start >= total) ||
      length > total - start) {
    throw const FormatException('Source character range no longer exists');
  }
}

/// [validateReaderSourceLocator] 放进后台 isolate（章节正文也在那边读）。
Future<void> validateReaderSourceLocatorOffUi(
  EpubBook book,
  CardSourceLink link,
) {
  final EpubBook light = EpubBook(title: book.title, chapters: book.chapters);
  return runIsolateWithRoots(
    () => validateReaderSourceLocator(light, link),
    debugName: 'reader-source-locator',
  );
}
