import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart';

/// 文本转书时怎么分章。
enum TextBookSplit {
  /// 识别章节标题，按章切；认不出时等同 [bySize]。只对 `txt` 生效。
  byChapter,

  /// 只按字数切，目录是「Chapter N」：识别章节之前所有文本书的分法。
  bySize,
}

/// 按章切出的第 [number] 个 spine 文档（从 1 起）。与按字数切的 `chapter-N.xhtml`
/// 刻意不同名：[textBookSplitFor] 靠它认出库里一本书当初是怎么切的。
String textSectionHref(int number) => 'section-$number.xhtml';

final RegExp _sizeSplitHref = RegExp(r'(?:^|/)chapter-\d+\.xhtml$');

/// 把文本文件以书名 [title] 导入书库 [db] 时该用的分法。
///
/// 阅读位置、书签、高亮都按「第几个文档 + 文档内偏移」存。同名书的正文文件丢了时，
/// 这次导入会换进**原条目**（`EpubImporter.placeUnderResolvedTitle`），那些位置随之
/// 指向新内容；原来按字数切的书就必须仍按字数切，否则读到第 12 段的人会落到第 12 章。
/// 其余情况都是新书，没有旧位置。
Future<TextBookSplit> textBookSplitFor(FushiDatabase db, String title) async {
  final EpubBookRow? restored = await findRestorableDuplicate(
    db: db,
    proposedTitle: title,
    format: BookFormat.epub.dbValue,
  );
  if (restored == null) return TextBookSplit.byChapter;
  final List<Object?> chapters =
      jsonDecode(restored.chaptersJson) as List<Object?>;
  final bool splitBySize = chapters.every(
    (Object? c) => _sizeSplitHref.hasMatch(
      (c! as Map<String, Object?>)['href'] as String? ?? '',
    ),
  );
  return splitBySize ? TextBookSplit.bySize : TextBookSplit.byChapter;
}
