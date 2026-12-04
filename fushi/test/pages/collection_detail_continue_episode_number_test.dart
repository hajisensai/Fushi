import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi/src/pages/implementations/media_collection_detail_page.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

import '../helpers/memory_prefs.dart';

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

/// BUG-4921（应用内反馈 1fHQK9I4hL）：剧集页「继续看 第 N 集」的 N 用的是续播成员
/// 的列表顺位号。只导入了后半季（第 151 集起）时，集卡写「151」、续播行却写
/// 「第1集」。N 必须与集卡序号同一判据：文件名整批解析出的真实集号。
void main() {
  setUp(() async => _testHost = await openMemoryHost());
  TestWidgetsFlutterBinding.ensureInitialized();

  group('collectionMemberEpisodeNumber', () {
    test('解析得出 → 真实集号；与下标无关', () {
      final List<String> names = <String>[
        '/v/[Grp] Show - 151.mkv',
        '/v/[Grp] Show - 152.mkv',
      ];
      expect(collectionMemberEpisodeNumber(names, 0), 151);
      expect(collectionMemberEpisodeNumber(names, 1), 152);
    });

    test('解析不出 → 回落顺位号', () {
      expect(
        collectionMemberEpisodeNumber(<String>['/v/foo.mkv', '/v/bar.mkv'], 1),
        2,
      );
    });
  });

  late FushiDatabase db;
  late int collectionId;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    for (final (String uid, String title) in const <(String, String)>[
      ('video/e151', '[Grp] Show - 151'),
      ('video/e152', '[Grp] Show - 152'),
    ]) {
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value(uid),
          title: Value(title),
          videoPath: Value(rootRegistry.toStored('/v/$title.mkv')),
        ),
      );
    }
    collectionId = await db.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'video/e151');
    await db.addToCollection(collectionId, MediaKind.video, 'video/e152');
  });

  tearDown(() => db.close());

  Future<List<CollectionEpisodeSlot>> loadSlots() async {
    final List<MediaCollectionItemRow> items = await db.getCollectionItems(
      collectionId,
    );
    return <CollectionEpisodeSlot>[
      for (final MediaCollectionItemRow item in items)
        if (await db.getVideoBookByBookUid(item.entryKey)
            case final VideoBookRow row)
          CollectionEpisodeSlot.local(row),
    ];
  }

  Widget buildApp() => TranslationProvider(
    child: MaterialApp(
      home: MediaCollectionDetailPage(
        database: db,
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
        loadEpisodes: loadSlots,
        onOpenEpisode: (VideoBookRow _) async {},
        onChanged: () {},
      ),
    ),
  );

  testWidgets('续播行写续播那集的真实集号（152），不写顺位号（2）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await VideoProgressStore.of(
      db,
    ).markCompleted('video/e151', at: (DateTime(2026)).millisecondsSinceEpoch);
    await VideoProgressStore.of(db).putPosition(
      VideoProgressKey('video/e151'),
      positionMs: 1000,
      at: DateTime.now().millisecondsSinceEpoch,
    );

    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(t.collection_continue_progress(n: 152)),
      findsWidgets,
    );
    expect(
      find.textContaining(t.collection_continue_progress(n: 2)),
      findsNothing,
    );
  });
}
