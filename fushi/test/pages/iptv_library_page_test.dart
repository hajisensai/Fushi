// 视频库 IPTV 分区：复用已导入的频道行与合集——分组选台、最近观看、搜索、失效标记、
// 从哪个分组打开就带哪个合集、库变了自己重读。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/iptv_unavailable_channels.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/iptv_library_page.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';

void main() {
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late List<({String uid, int? collectionId})> opened;
  late int imports;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    opened = <({String uid, int? collectionId})>[];
    imports = 0;
  });

  tearDown(() async {
    prefs.dispose();
    await db.close();
  });

  Future<void> channel(String id) => db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: 'video/iptv/s-$id',
      title: 'Ch $id',
      videoPath: rootRegistry.toStored('http://tv.example/$id.m3u8'),
    ),
  );

  Future<int> group(String name, List<String> ids) async {
    final int id = await db.createMediaCollection(
      name,
      collectionType: 'playlist',
    );
    for (final String c in ids) {
      await db.addToCollection(id, MediaKind.video, 'video/iptv/s-$c');
    }
    return id;
  }

  Widget harness({bool visible = true}) => TranslationProvider(
    child: MaterialApp(
      home: Scaffold(
        body: SectionVisibilityScope(
          visible: visible,
          child: IptvLibraryPage(
            repository: VideoBookRepository(db),
            prefs: prefs,
            openChannel:
                ({
                  required BuildContext context,
                  required VideoBookRepository repo,
                  required String bookUid,
                  int? playlistCollectionId,
                }) async => opened.add((
                  uid: bookUid,
                  collectionId: playlistCollectionId,
                )),
            channelLogo: (_) => null,
            onImport: () async => imports++,
            navigation: const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );

  /// 频道格的标题（含「最近观看」里的），按画出来的顺序。
  List<String> titles(WidgetTester tester) => <String>[
    for (final FushiListTileControl tile
        in tester.widgetList<FushiListTileControl>(
          find.byType(FushiListTileControl),
        ))
      (tile.title! as Text).data!,
  ];

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    // 重读有一个假时钟上的去抖 Timer：每轮都要推时间，零步长永远等不到。
    await pumpRealUntil(
      tester,
      done,
      what: 'IPTV 页读库',
      pumpStep: const Duration(milliseconds: 50),
    );
    await tester.pumpAndSettle();
  }

  Finder recentRow() => find.byKey(const ValueKey<String>('video-iptv-recent'));

  testWidgets('没有频道：空态给导入入口', (WidgetTester tester) async {
    await tester.pumpWidget(harness());
    await waitFor(
      tester,
      () => find.text(t.video_iptv_channel_empty).evaluate().isNotEmpty,
    );
    await tester.tap(find.text(t.video_iptv_import_action));
    await tester.pumpAndSettle();
    expect(imports, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('按分组选台：从哪个分组打开就带哪个合集', (WidgetTester tester) async {
    late int news;
    late int sports;
    await tester.runAsync(() async {
      for (final String id in <String>['a', 'b', 'c']) {
        await channel(id);
      }
      news = await group('News', <String>['a', 'b']);
      sports = await group('Sports', <String>['c', 'a']);
    });
    await tester.pumpWidget(harness());
    await waitFor(tester, () => titles(tester).isNotEmpty);
    expect(titles(tester), <String>['Ch a', 'Ch b', 'Ch c'], reason: '全部：去重');
    expect(recentRow(), findsNothing, reason: '还没看过任何台');

    await tester.tap(find.text('Sports'));
    await tester.pumpAndSettle();
    expect(titles(tester), <String>['Ch c', 'Ch a']);
    await tester.tap(find.text('Ch a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.online_sources_filter_all));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ch a'));
    await tester.pumpAndSettle();
    expect(opened, <({String uid, int? collectionId})>[
      (uid: 'video/iptv/s-a', collectionId: sports),
      (uid: 'video/iptv/s-a', collectionId: news),
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('看过一个台、标了失效：页面自己跟上；失效的台照样能打开', (WidgetTester tester) async {
    await tester.runAsync(() async {
      await channel('a');
      await channel('b');
      await group('News', <String>['a', 'b']);
    });
    await tester.pumpWidget(harness());
    await waitFor(tester, () => titles(tester).isNotEmpty);

    await tester.runAsync(() async {
      await VideoProgressStore.of(
        db,
      ).recordLivePlay(const VideoProgressKey('video/iptv/s-b'));
      await IptvUnavailableChannels(prefs).mark('video/iptv/s-a');
    });
    await waitFor(tester, () => recentRow().evaluate().isNotEmpty);
    expect(
      find.descendant(of: recentRow(), matching: find.text('Ch b')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: recentRow(), matching: find.text('Ch a')),
      findsNothing,
    );
    expect(find.text(t.video_iptv_channel_unavailable), findsOneWidget);
    await tester.tap(find.text('Ch a'));
    await tester.pumpAndSettle();
    expect(opened.single.uid, 'video/iptv/s-a');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('藏着时不读库，露出来补读', (WidgetTester tester) async {
    await tester.runAsync(() => channel('a'));
    await tester.pumpWidget(harness(visible: false));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(titles(tester), isEmpty);
    await tester.pumpWidget(harness());
    await waitFor(tester, () => titles(tester).isNotEmpty);
    expect(titles(tester), <String>['Ch a']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
