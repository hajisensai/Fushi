import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/page/manga_sentence_favorite.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show
        FavoriteSentence,
        FavoriteSentenceRepository,
        kFavoriteSentenceSourceManga;
import 'package:fushi_core/fushi_core.dart';

void main() {
  late FushiDatabase db;
  late FavoriteSentenceRepository repo;
  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    repo = FavoriteSentenceRepository(db);
  });

  MangaSentenceFavorite target({
    String? chapter,
    int page = 3,
    int group = 2,
  }) => MangaSentenceFavorite(
    text: 'ありがとう！',
    bookKey: 'comic',
    bookTitle: '作品',
    page: page,
    group: group,
    chapterKey: chapter,
    chapterName: chapter == null ? null : '第 3 话',
  );

  test('漫画原句带实际命中页、稳定章键、统计日期和词头，重复操作保持意图', () async {
    final MangaSentenceFavorite selection = target(chapter: '/ch/3');
    expect(await selection.isSaved(db), isFalse);
    await selection.setSaved(
      db,
      save: true,
      headword: (expression: '有難う', reading: 'ありがとう'),
    );
    expect(await selection.isSaved(db), isTrue);
    await target(chapter: '/ch/3').setSaved(db, save: true);
    final FavoriteSentence row = (await repo.getAll()).single;
    expect(row.source, kFavoriteSentenceSourceManga);
    expect(row.bookKey, 'comic');
    expect(row.text, selection.text);
    expect(row.expression, '有難う');
    expect(row.reading, 'ありがとう');
    expect(row.sectionIndex, 3);
    expect(row.originLocator, '/ch/3');
    // 位置字段只放位置序数：页码、页内气泡序号；章是身份里单独的一段（拍板 pr5155c）。
    expect(row.normCharOffset, 2);
    expect(row.mangaChapterKey, '/ch/3');
    expect(row.chapterLabel, contains('第 3 话'));
    expect(row.dateKey, await db.resolveActiveStatDateKey(row.createdAt));
    final FavoriteSentence synced = FavoriteSentence.fromJson(row.toJson());
    expect(synced.originLocator, row.originLocator);
    expect(synced.normCharOffset, row.normCharOffset);
    await selection.setSaved(db, save: false);
    await selection.setSaved(db, save: false);
    expect(await repo.getAll(), isEmpty);
  });

  test('同句出现在不同章、不同页和同页不同气泡时互不覆盖，取消收藏只移除命中项', () async {
    final List<MangaSentenceFavorite> hits = <MangaSentenceFavorite>[
      target(),
      target(chapter: 'a'),
      target(chapter: 'b'),
      target(chapter: 'a', group: 1),
      target(chapter: 'a', page: 2),
    ];
    for (final MangaSentenceFavorite hit in hits) {
      await hit.setSaved(db, save: true);
    }
    final List<FavoriteSentence> rows = await repo.getAll();
    expect(
      rows.map(FavoriteSentenceRepository.itemKeyOf).toSet(),
      hasLength(hits.length),
    );
    expect(
      rows
          .singleWhere((FavoriteSentence row) => row.originLocator == null)
          .sectionIndex,
      3,
    );
    await target(chapter: 'a').setSaved(db, save: false);
    for (final MangaSentenceFavorite hit in hits) {
      expect(await hit.isSaved(db), hit != hits[1]);
    }
  });
}
