import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi/src/pages/implementations/media_collection_detail_page.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/memory_prefs.dart';

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase database;
  late int collectionId;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    await database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>('show-e1'),
        title: Value<String>('Show S01E01'),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored('D:/Show/Show S01E01.mkv'),
        ),
      ),
    );
    collectionId = await database.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    await database.addToCollection(collectionId, MediaKind.video, 'show-e1');
  });

  tearDown(() => database.close());

  Future<List<VideoBookRow>> loadMembers() async => <VideoBookRow>[
    (await database.getVideoBookByBookUid('show-e1'))!,
  ];

  Widget buildApp() => TranslationProvider(
    child: MaterialApp(
      home: MediaCollectionDetailPage(
        database: database,
        collection: MediaCollectionRow(
          origin: 'user',
          organizeAliases: '',
          id: collectionId,
          name: 'Show',
          collectionType: 'playlist',
          coverSource: null,
          sortOrder: 0,
          createdAt: 0,
          orderUpdatedAt: 0,
        ),
        loadEpisodes: () async => <CollectionEpisodeSlot>[
          for (final VideoBookRow row in await (loadMembers)())
            CollectionEpisodeSlot.local(row),
        ],
        onOpenEpisode: (_) {},
        onChanged: () {},
      ),
    ),
  );

  Future<void> pumpWide(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();
  }

  testWidgets('v77 作品人物只在完整演职员区展示，hero 不重复', (WidgetTester tester) async {
    final int workId = await database.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value<int?>(collectionId),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    await database.upsertVideoMetadataPeople(<VideoMetadataPeopleCompanion>[
      VideoMetadataPeopleCompanion.insert(
        personKey: 'director',
        name: 'Director Name',
        updatedAt: 1,
      ),
      VideoMetadataPeopleCompanion.insert(
        personKey: 'actor',
        name: 'Actor Name',
        updatedAt: 1,
      ),
      VideoMetadataPeopleCompanion.insert(
        personKey: 'voice',
        name: 'Voice Name',
        updatedAt: 1,
      ),
      VideoMetadataPeopleCompanion.insert(
        personKey: 'writer',
        name: 'Writer Name',
        updatedAt: 1,
      ),
    ]);
    await database
        .upsertVideoMetadataCharacters(<VideoMetadataCharactersCompanion>[
          VideoMetadataCharactersCompanion.insert(
            characterKey: 'hero',
            name: 'Hero',
            updatedAt: 1,
          ),
        ]);
    await database.replaceVideoMetadataCredits(
      workId: workId,
      credits: <VideoMetadataCreditsCompanion>[
        VideoMetadataCreditsCompanion.insert(
          personKey: 'director',
          creditKind: 'director',
          sortOrder: const Value<int>(0),
        ),
        VideoMetadataCreditsCompanion.insert(
          personKey: 'actor',
          characterKey: const Value<String?>('hero'),
          creditKind: 'actor',
          roleName: const Value<String>('Hero'),
          sortOrder: const Value<int>(1),
        ),
        VideoMetadataCreditsCompanion.insert(
          personKey: 'voice',
          characterKey: const Value<String?>('hero'),
          creditKind: 'voice_actor',
          roleName: const Value<String>('Hero'),
          sortOrder: const Value<int>(2),
        ),
        VideoMetadataCreditsCompanion.insert(
          personKey: 'writer',
          creditKind: 'writer',
          sortOrder: const Value<int>(3),
        ),
      ],
    );

    await pumpWide(tester);

    final Finder heroCredits = find.byKey(
      const ValueKey<String>('collection-hero-credits'),
    );
    expect(heroCredits, findsNothing, reason: '人物卡已经在 hero 下方完整展示，不应重复');
    expect(find.text('Director Name'), findsOneWidget);
    expect(find.text('Actor Name'), findsOneWidget);
    expect(find.text('Voice Name'), findsOneWidget);
    expect(find.text('Writer Name'), findsOneWidget);
    expect(find.text('Hero'), findsWidgets);
  });

  testWidgets('无 v77 作品人物时保留旧详情页回退', (WidgetTester tester) async {
    await pumpWide(tester);

    expect(
      find.byKey(const ValueKey<String>('collection-hero-credits')),
      findsNothing,
    );
    expect(find.text('Show'), findsWidgets);
    expect(find.textContaining('已看完'), findsWidgets);
  });

  testWidgets('v77 作品简介与规范分集标题直接回填详情页', (WidgetTester tester) async {
    final int workId = await database.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value<int?>(collectionId),
        mediaType: 'tv',
        title: '无职转生 ～到了异世界就拿出真本事～',
        originalTitle: const Value<String?>('無職転生'),
        overview: const Value<String?>('一名家里蹲转生到剑与魔法世界后的故事。'),
        year: const Value<int?>(2021),
        rating: const Value<double?>(8.4),
        updatedAt: 1,
      ),
    );
    final int seasonId = await database.upsertVideoMetadataSeason(
      VideoMetadataSeasonsCompanion.insert(
        workId: workId,
        seasonNumber: 1,
        title: const Value<String?>('第 1 季'),
        updatedAt: 1,
      ),
    );
    await database.upsertVideoMetadataEpisode(
      VideoMetadataEpisodesCompanion.insert(
        seasonId: seasonId,
        bookUid: const Value<String?>('show-e1'),
        episodeNumber: 1,
        title: const Value<String?>('无职者的转生'),
        overview: const Value<String?>('鲁迪乌斯开始了新的人生。'),
        updatedAt: 1,
      ),
    );

    await pumpWide(tester);

    expect(find.text('无职转生 ～到了异世界就拿出真本事～'), findsOneWidget);
    expect(find.textContaining('一名家里蹲转生到剑与魔法世界'), findsWidgets);
    // 集号进了缩略图上的集号胶囊，集卡标题只剩集名。
    expect(find.text('无职者的转生'), findsOneWidget);
    expect(find.text('Show S01E01'), findsNothing);
  });
}
