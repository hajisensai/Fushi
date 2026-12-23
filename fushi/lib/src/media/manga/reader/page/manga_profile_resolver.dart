import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_core/fushi_core.dart';

/// 进入作品会话（Profile 逐叶子解析并应用）。[languageTag] 是本书的内容语言；没有时
/// 语言级整级跳过。由页面装配成 `ProfileViewModel.enterWorkSession`（owner / bookUid /
/// 媒体类型 manga 已绑好）。
typedef MangaWorkSessionEnter = Future<void> Function(String? languageTag);

/// 漫画阅读页的 Profile 绑定（TODO-2936，逐叶子：作品 > 'manga' 媒体类型 > 语言 >
/// 默认组合）。与 EPUB / 视频阅读器同范式：非致命、与开书链并行；漫画的 bookKey 就是
/// Profile 的 book 级 entryKey（见 book_format_convert.dart 的身份说明）。
///
/// 漫画与 EPUB 共用 `epub_books` 表，语言取该行的 `language` 列，没有则继承所在作品
/// 的默认内容语言（[declaredBookContentLanguage]）。**注意那一列对漫画基本恒为 NULL**：`manga_importer` 的插入不带 language（CBZ / 图片包
/// 没有任何语言声明可读，PDF 也没有稳定的 `dc:language` 对应物），只有用户手动
/// 指定过的行才有值。两档都没有时语言级整级跳过。
class MangaProfileResolver {
  MangaProfileResolver({
    required FushiDatabase database,
    required String bookKey,
    required MangaWorkSessionEnter enterWorkSession,
  }) : _database = database,
       _bookKey = bookKey,
       _enterWorkSession = enterWorkSession;

  final FushiDatabase _database;
  final String _bookKey;
  final MangaWorkSessionEnter _enterWorkSession;

  /// 读本书内容语言（失败非致命，退回媒体类型绑定）后进入作品会话。
  Future<void> resolveAndApply() async {
    String? languageTag;
    try {
      languageTag = await declaredBookContentLanguage(_database, _bookKey);
    } catch (e, st) {
      debugPrint('[MangaFushi] 读内容语言失败（非致命，退回媒体类型绑定）: $e\n$st');
    }
    await _enterWorkSession(languageTag);
  }
}
