import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show
        FavoriteSentence,
        FavoriteSentenceRepository,
        kFavoriteSentenceSourceManga;
import 'package:fushi_core/fushi_core.dart';

/// 在打开菜单 / 查词的那一刻冻结 OCR 原句、实际命中页和章身份，避免双页取首页、
/// 翻页或换章后把旧句挂到新位置。收藏夹按 sectionIndex 和 originLocator 跳回页与章。
final class MangaSentenceFavorite {
  MangaSentenceFavorite({
    required this.text,
    required this.bookKey,
    required this.bookTitle,
    required this.page,
    required this.group,
    required this.chapterKey,
    required this.chapterName,
  });

  final String text;
  final String bookKey;
  final String bookTitle;
  final int page;
  final int group;
  final String? chapterKey;
  final String? chapterName;

  // 收藏库的同步键为书、节、偏移、文字四元组。节留给页码，偏移在漫画中表示
  // 章与气泡的稳定身份，避免跨章同页或同页不同气泡里的同一句短语互相覆盖。
  // 取 52 位，经过 JSON number 跨端同步也能无损往返。
  late final int _anchor = int.parse(
    sha256
        .convert(utf8.encode(jsonEncode(<Object?>[chapterKey, group])))
        .toString()
        .substring(0, 13),
    radix: 16,
  );

  Future<String?> _find(FavoriteSentenceRepository repo) =>
      repo.matchedFavoriteId(
        text: text,
        bookKey: bookKey,
        sectionIndex: page,
        normCharOffset: _anchor,
      );

  Future<bool> isSaved(FushiDatabase db) async =>
      await _find(FavoriteSentenceRepository(db)) != null;

  /// 收藏状态不可用时不显示操作，不阻塞同一菜单里的复制、播放等其它操作。
  Future<bool?> readStatus(FushiDatabase db) async {
    try {
      return await isSaved(db);
    } catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaSentenceFavorite.readStatus',
        error,
        stack,
      );
      return null;
    }
  }

  /// 按操作发起时显示的意图写入。菜单展开后在别处收藏了同一句，再点收藏也不会反删。
  Future<void> setSaved(
    FushiDatabase db, {
    required bool save,
    ({String expression, String reading})? headword,
  }) => db.transaction(() async {
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(db);
    final String? id = await _find(repo);
    if (id != null) {
      if (!save) await repo.removeById(id);
      return;
    }
    if (!save) return;
    final DateTime now = DateTime.now();
    final String chapter = chapterName?.trim() ?? '';
    final String label = chapter.isEmpty
        ? t.reader_bookmark_page_label(page: '${page + 1}')
        : t.reader_bookmark_chapter_page_label(
            chapter: chapter,
            page: '${page + 1}',
          );
    await repo.add(
      FavoriteSentence(
        source: kFavoriteSentenceSourceManga,
        text: text,
        bookKey: bookKey,
        bookTitle: bookTitle,
        chapterLabel: label,
        sectionIndex: page,
        normCharOffset: _anchor,
        originLocator: chapterKey,
        createdAt: now,
        dateKey: await db.resolveActiveStatDateKey(now),
        expression: headword?.expression,
        reading: headword?.reading,
      ),
    );
  });

  Future<bool> apply(
    FushiDatabase db, {
    required bool save,
    ({String expression, String reading})? headword,
  }) async {
    try {
      await setSaved(db, save: save, headword: headword);
      FushiToast.show(
        msg: save ? t.favorite_added : t.favorite_removed,
        severity: ToastSeverity.success,
      );
      return true;
    } catch (error, stack) {
      ErrorLogService.instance.log('MangaSentenceFavorite.apply', error, stack);
      FushiToast.show(
        msg: t.music_favorite_failed(error: error.runtimeType.toString()),
        severity: ToastSeverity.error,
      );
      return false;
    }
  }
}
