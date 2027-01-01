import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';

/// 按章切出的第 [number] 个 spine 文档（从 1 起）。与按字数切的 `chapter-N.xhtml`
/// 刻意不同名：没存写法的老书靠它认出当初是怎么切的（[textChapterRuleFor]）。
String textSectionHref(int number) => 'section-$number.xhtml';

final RegExp _sizeSplitHref = RegExp(r'(?:^|/)chapter-\d+\.xhtml$');

/// 把文本文件以书名 [title] 导入书库 [db] 时该用的章节写法；[chosen] 是用户这次选的。
///
/// 阅读位置、书签、高亮都按「第几个文档 + 文档内偏移」存。同名书的正文文件丢了时，
/// 这次导入会换进**原条目**（`EpubImporter.placeUnderResolvedTitle`），那些位置随之
/// 指向新内容；所以一律用那本书当初的写法，不看 [chosen]，否则读到第 12 段的人会落到第
/// 12 章。v194 之前导入的书没存写法：按字数切的仍按字数切，按章切的用 [chosen]。
/// 其余情况都是新书，没有旧位置。
Future<TextChapterRule> textChapterRuleFor(
  FushiDatabase db,
  String title, {
  TextChapterRule chosen = TextChapterRule.automatic,
}) async {
  final EpubBookRow? restored = await findRestorableDuplicate(
    db: db,
    proposedTitle: title,
    format: BookFormat.epub.dbValue,
  );
  if (restored == null) return chosen;
  final TextChapterRule? stored = TextChapterRule.tryDecode(
    restored.textChapterRule,
  );
  if (stored != null) return stored;
  final List<Object?> chapters =
      jsonDecode(restored.chaptersJson) as List<Object?>;
  final bool splitBySize = chapters.every(
    (Object? c) => _sizeSplitHref.hasMatch(
      (c! as Map<String, Object?>)['href'] as String? ?? '',
    ),
  );
  return splitBySize ? const TextChapterRule(TextChapterFormat.none) : chosen;
}
