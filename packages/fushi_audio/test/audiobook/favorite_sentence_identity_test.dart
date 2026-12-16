import 'package:fushi_audio/fushi_audio.dart';
import 'package:test/test.dart';

/// 收藏句内容身份（[FavoriteSentenceRepository.itemKey]）的契约（拍板 pr5155c）。
///
/// 这把键同时是 aggregate 去重键、删除墓碑 itemKey 和接收端删除的匹配键，跨设备
/// 逐字节比较。钉两件事：
/// - 位置字段（[FavoriteSentence.sectionIndex] / [FavoriteSentence.normCharOffset]）只放
///   位置序数；位置之外的身份（漫画的章）走 [FavoriteSentence.mangaChapterKey]，是键里
///   单独的一段，不往偏移里塞哈希。
/// - 没有章的条目键与四元组时代逐字节相同（存量收藏、已发出的墓碑不换键）。
void main() {
  FavoriteSentence sentence(
    SentenceSourceKind kind, {
    int? sectionIndex,
    int? normCharOffset,
    String? originLocator,
  }) => FavoriteSentence(
    source: kind.dbValue,
    text: 'ab',
    bookTitle: 't',
    bookKey: 'k',
    sectionIndex: sectionIndex,
    normCharOffset: normCharOffset,
    originLocator: originLocator,
    createdAt: DateTime.utc(2026),
  );

  test('漫画：页 / 气泡序号各占位置字段，章键是键里单独的一段', () {
    final FavoriteSentence chaptered = sentence(
      SentenceSourceKind.manga,
      sectionIndex: 3,
      normCharOffset: 2,
      originLocator: '/ch/3',
    );
    expect(chaptered.mangaChapterKey, '/ch/3');
    expect(
      FavoriteSentenceRepository.itemKeyOf(chaptered),
      '2:ab|k|3|2|5:/ch/3',
    );

    // 没有分章的本地卷：键就是四元组。
    final FavoriteSentence volume = sentence(
      SentenceSourceKind.manga,
      sectionIndex: 3,
      normCharOffset: 2,
    );
    expect(volume.mangaChapterKey, isNull);
    expect(FavoriteSentenceRepository.itemKeyOf(volume), '2:ab|k|3|2');

    // 章键里带分隔符也伪造不出另一条的键（长度前缀）。
    expect(
      FavoriteSentenceRepository.itemKeyOf(
        sentence(
          SentenceSourceKind.manga,
          sectionIndex: 3,
          normCharOffset: 2,
          originLocator: 'a|1:b',
        ),
      ),
      '2:ab|k|3|2|5:a|1:b',
    );
  });

  test('其它来源的 originLocator 是重开规格、不是身份：键与四元组时代逐字节相同', () {
    for (final SentenceSourceKind kind in SentenceSourceKind.values) {
      if (kind == SentenceSourceKind.manga) continue;
      final FavoriteSentence s = sentence(
        kind,
        normCharOffset: 1200,
        originLocator: '{"work":"w"}',
      );
      expect(s.mangaChapterKey, isNull, reason: '$kind');
      expect(
        FavoriteSentenceRepository.itemKeyOf(s),
        '2:ab|k|<null>|1200',
        reason: '$kind',
      );
    }
  });

  test('经 wire 往返后键不变', () {
    final FavoriteSentence s = sentence(
      SentenceSourceKind.manga,
      sectionIndex: 3,
      normCharOffset: 2,
      originLocator: '/ch/3',
    );
    expect(
      FavoriteSentenceRepository.itemKeyOf(
        FavoriteSentence.fromJson(s.toJson()),
      ),
      FavoriteSentenceRepository.itemKeyOf(s),
    );
  });
}
