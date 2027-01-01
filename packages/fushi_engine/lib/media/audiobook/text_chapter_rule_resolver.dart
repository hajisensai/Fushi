import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';

/// 按章切出的第 [number] 个 spine 文档（从 1 起）。与按字数切的 `chapter-N.xhtml`
/// 刻意不同名：没存写法的老书靠它认出当初是怎么切的（[textChapterRuleFor]）。
String textSectionHref(int number) => 'section-$number.xhtml';

final RegExp _sizeSplitHref = RegExp(r'(?:^|/)chapter-\d+\.xhtml$');

/// 把文本文件以书名 [title] 导入书库 [db] 时默认的章节写法。
///
/// 同名书的正文文件丢了时，这次导入会换进**原条目**（`EpubImporter.placeUnderResolvedTitle`），
/// 默认沿用那本书当初的写法（[textChapterRuleOfRow]）；其余情况是新书，用自动。没有写法可选的
/// 入口直接用它；导入框拿它当默认选中项，用户改选了就按改选的切，位置由
/// `remapAnchorsAfterTextSplit` 迁过去。
Future<TextChapterRule> textChapterRuleFor(
  FushiDatabase db,
  String title,
) async {
  final EpubBookRow? restored = await findRestorableDuplicate(
    db: db,
    proposedTitle: title,
    format: BookFormat.epub.dbValue,
  );
  return restored == null
      ? TextChapterRule.automatic
      : textChapterRuleOfRow(restored);
}

/// 书行 [row] 当初的章节写法。v194 之前导入的书没存：全是按字数切的文档就是「不分章」，
/// 否则当自动。
TextChapterRule textChapterRuleOfRow(EpubBookRow row) {
  final TextChapterRule? stored = TextChapterRule.tryDecode(
    row.textChapterRule,
  );
  if (stored != null) return stored;
  final List<Object?> chapters = jsonDecode(row.chaptersJson) as List<Object?>;
  final bool splitBySize = chapters.every(
    (Object? c) => _sizeSplitHref.hasMatch(
      (c! as Map<String, Object?>)['href'] as String? ?? '',
    ),
  );
  return splitBySize
      ? const TextChapterRule(TextChapterFormat.none)
      : TextChapterRule.automatic;
}
