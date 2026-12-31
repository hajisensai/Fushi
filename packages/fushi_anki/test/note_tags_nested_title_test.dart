import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 只为调到 `@protected` 的 [BaseAnkiRepository.buildNoteTags] 与 [newNoteTags]。
class _TagRepository extends BaseAnkiRepository {
  List<String> tags(
    String userTags, {
    AnkiMiningSource? source,
    bool includeCategory = true,
    bool nest = false,
    String? titleTag,
    String? collectionTag,
    bool nsfwCover = false,
  }) => buildNoteTags(
    userTags,
    nsfwCover: nsfwCover,
    source: source,
    includeHibiki: false,
    includeCategory: includeCategory,
    nestTitleUnderCategory: nest,
    titleTag: titleTag,
    collectionTag: collectionTag,
  );

  Future<List<String>> newTags(
    AnkiSettings settings,
    AnkiMiningContext context,
  ) => newNoteTags(settings, context);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('nsfwCover 追加 NSFW 标签；用户已配同名标签（不分大小写）不重复', () {
    final repo = _TagRepository();
    expect(repo.tags('a', nsfwCover: true), <String>['a', 'NSFW']);
    expect(repo.tags('a nsfw', nsfwCover: true), <String>['a', 'nsfw']);
    expect(repo.tags('a'), <String>['a']);
  });

  test('nsfwCover 跟着 context 的两种复制走', () {
    const ctx = AnkiMiningContext(sentence: 's', nsfwCover: true);
    expect(ctx.withSourceLink(null).nsfwCover, isTrue);
    expect(
      ctx.withMediaRefs(coverRef: null, sentenceAudioRef: null).nsfwCover,
      isTrue,
    );
  });

  test('两套模板：NSFW 图悬停不揭开，点开的大图不在打码范围内', () {
    final String lapis = LapisNoteType.template.css;
    final int reveal = lapis.indexOf('filter: blur(0px)');
    expect(reveal, greaterThan(0));
    expect(
      lapis.indexOf('.NSFW img:hover', reveal),
      greaterThan(reveal),
      reason: '覆盖规则要排在上游揭开规则之后',
    );
    expect(kFushiCardStylingCss, contains('.fc-media.NSFW img'));
    expect(kFushiCardStylingCss, isNot(contains('.fc-media.NSFW img:hover')));
    expect(LapisNoteType.back, contains('<div class="img-popup"></div>'));
  });

  test(
    'work tags are opt-in and preserve hierarchy without duplicates',
    () async {
      final repo = _TagRepository();
      final ctx = AnkiMiningContext(
        sentence: 's',
        sourceLink: CardSourceLink.tryGame(gameId: 'test'),
      );
      final previous = AnkiNoteComposer.workTagNames;
      addTearDown(() {
        AnkiNoteComposer.workTagNames = previous;
      });
      int reads = 0;
      AnkiNoteComposer.workTagNames = (CardSourceLink _) async {
        reads++;
        return <String>[
          ' old ',
          ' Story :: Test Tag ',
          'story::Test_Tag',
          '::',
        ];
      };
      const settings = AnkiSettings(tags: 'Old');
      expect(await repo.newTags(settings, ctx), <String>['Old', 'fushi']);
      expect(reads, 0);
      final AnkiSettings enabled = AnkiSettings.fromJson(
        settings.copyWith(includeWorkTags: true).toJson(),
      );
      expect(await repo.newTags(enabled, ctx), <String>[
        'Old',
        'Story::Test_Tag',
        'fushi',
      ]);
      expect(reads, 1);
    },
  );
  final _TagRepository repo = _TagRepository();

  group('作品名标签挂在分类下（反馈 m0GUNdWK4U）', () {
    test('默认关：作品名仍是平级标签（现有用户行为不变）', () {
      expect(
        repo.tags('jp', source: AnkiMiningSource.video, titleTag: 'My Show'),
        <String>['jp', 'video', 'My_Show'],
      );
    });

    test('开启：书名 / 番名 / 游戏名 / 音乐都输出 <分类>::<作品名>', () {
      expect(
        repo.tags(
          '',
          source: AnkiMiningSource.video,
          nest: true,
          titleTag: 'My Show',
          collectionTag: 'Season 1',
        ),
        <String>['video', 'video::My_Show', 'video::Season_1'],
      );
      expect(
        repo.tags('', source: AnkiMiningSource.book, nest: true, titleTag: 'B'),
        <String>['book', 'book::B'],
      );
      expect(
        repo.tags('', source: AnkiMiningSource.game, nest: true, titleTag: 'G'),
        <String>['game', 'game::G'],
      );
      expect(
        repo.tags(
          '',
          source: AnkiMiningSource.music,
          nest: true,
          titleTag: 'Song',
        ),
        <String>['music', 'music::Song'],
      );
      expect(
        repo.tags(
          '',
          source: AnkiMiningSource.manga,
          nest: true,
          titleTag: 'Yotsuba',
        ),
        <String>['manga', 'manga::Yotsuba'],
      );
    });

    test('开启但关掉单独的分类标签：只剩层级标签', () {
      expect(
        repo.tags(
          '',
          source: AnkiMiningSource.video,
          includeCategory: false,
          nest: true,
          titleTag: 'My Show',
        ),
        <String>['video::My_Show'],
      );
    });

    test('没有来源分类时照旧输出平级作品名', () {
      expect(repo.tags('', nest: true, titleTag: 'Free'), <String>['Free']);
    });

    test('书名与合集名相同时去重合并', () {
      expect(
        repo.tags(
          '',
          source: AnkiMiningSource.video,
          nest: true,
          titleTag: 'Same',
          collectionTag: 'Same',
        ),
        <String>['video', 'video::Same'],
      );
    });
  });

  test('设置 JSON 往返保留开关，旧数据缺键时为关', () {
    const AnkiSettings on = AnkiSettings(tagNestTitleUnderCategory: true);
    expect(
      AnkiSettings.fromJson(on.toJson()).tagNestTitleUnderCategory,
      isTrue,
    );
    expect(
      AnkiSettings.fromJson(<String, dynamic>{}).tagNestTitleUnderCategory,
      isFalse,
    );
  });
}
