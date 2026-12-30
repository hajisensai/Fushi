import 'dart:async';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_runtime.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/media_collection_detail_page.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';

/// 把「写目录季号」停在半路，好在写库期间关掉页面。
class _DirectorySeasonGate extends QueryInterceptor {
  final Completer<void> reached = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (statement.contains('video_directory_seasons')) {
      if (!reached.isCompleted) reached.complete();
      await release.future;
    }
    return executor.runInsert(statement, args);
  }
}

class _RecordingRuntime implements VideoScrapeRuntime {
  final List<Set<String>> rescraped = <Set<String>>[];

  @override
  Future<bool> rescrapeForSeasonChange(Set<String> bookUids) async {
    rescraped.add(bookUids);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 合集详情页给目录指定季号：已有绑定要重刮才跟着更新，保存后页面关没关都要重刮。
void main() {
  late MemoryHost host;
  late FushiDatabase db;
  late _DirectorySeasonGate gate;
  late int collectionId;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    host = await openMemoryHost();
    gate = _DirectorySeasonGate();
    db = FushiDatabase.forTesting(NativeDatabase.memory().interceptWith(gate));
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('video/e1'),
        title: const Value<String>('Show 01'),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored(p.absolute('Show', 'Show 01.mkv')),
        ),
      ),
    );
    collectionId = await db.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'video/e1');
  });

  tearDown(() => db.close());

  Widget buildPage() => TranslationProvider(
    child: withShortcutScope(
      MaterialApp(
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
          loadEpisodes: () async => <CollectionEpisodeSlot>[
            CollectionEpisodeSlot.local(
              (await db.getVideoBookByBookUid('video/e1'))!,
            ),
          ],
          onOpenEpisode: (VideoBookRow _) {},
          onChanged: () {},
        ),
      ),
    ),
  );

  for (final bool closed in <bool>[false, true]) {
    testWidgets('保存目录季号后重刮受影响的文件（${closed ? '写库期间页面已关掉' : '页面还开着'}）', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final _RecordingRuntime runtime = _RecordingRuntime();
      await tester.pumpWidget(memoryHostScope(host, buildPage()));
      await tester.pumpAndSettle();
      ProviderScope.containerOf(
        tester.element(find.byType(MediaCollectionDetailPage)),
        listen: false,
      ).read(appProvider).videoScrapeRuntime = runtime;

      final TestGesture gesture = await tester.startGesture(
        tester.getCenter(
          find.byKey(const ValueKey<String>('collection-episode-row-video/e1')),
        ),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pumpAndSettle();
      final Finder entry = find.text(t.collection_episode_link_manual);
      if (entry.evaluate().isEmpty) {
        await tester.tap(find.byKey(const ValueKey<String>('item_menu_more')));
        await tester.pumpAndSettle();
      }
      await tester.tap(entry);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(
          const ValueKey<String>('video-episode-link-directory-season'),
        ),
        '2',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_save));
      await tester.pumpAndSettle();
      expect(gate.reached.isCompleted, isTrue);
      expect(runtime.rescraped, isEmpty, reason: '还没写进库');

      if (closed) {
        await tester.pumpWidget(memoryHostScope(host, const SizedBox()));
        expect(find.byType(MediaCollectionDetailPage), findsNothing);
      }
      // 写库的续体在假时钟里、库的回包在真实事件循环里：两边轮流推进。
      gate.release.complete();
      for (int i = 0; i < 200 && runtime.rescraped.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final List<VideoDirectorySeasonRow> saved = (await tester.runAsync(
        db.getVideoDirectorySeasons,
      ))!;
      await tester.pumpAndSettle();

      expect(saved.single.seasonNumber, 2);
      expect(runtime.rescraped, <Set<String>>[
        <String>{'video/e1'},
      ]);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    });
  }
}
