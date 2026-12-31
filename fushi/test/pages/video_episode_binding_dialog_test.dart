import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/video/metadata/video_episode_binding_dialog.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';

/// 集级 UserVerified（Shoko）：集卡菜单「手动指定季集」→ 选季 / 集 → 写覆盖表 +
/// 立刻改绑分集行；再打开可清除。
void main() {
  final Set<String> changed = <String>{};
  setUp(changed.clear);
  Future<(int workId, int seasonId)> seed(FushiDatabase db) async {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>('f'),
        title: Value<String>('Show 03'),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored(p.absolute('Show', 'Show 03.mkv')),
        ),
      ),
    );
    final int collectionId = await db.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'f');
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value<int?>(collectionId),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    final int seasonId = await db.upsertVideoMetadataSeason(
      VideoMetadataSeasonsCompanion.insert(
        workId: workId,
        seasonNumber: 1,
        updatedAt: 1,
      ),
    );
    for (int n = 1; n <= 3; n++) {
      await db.upsertVideoMetadataEpisode(
        VideoMetadataEpisodesCompanion.insert(
          seasonId: seasonId,
          episodeNumber: n,
          title: Value<String?>('Title $n'),
          bookUid: Value<String?>(n == 3 ? 'f' : null),
          updatedAt: 1,
        ),
      );
    }
    return (workId, seasonId);
  }

  Future<bool?> open(WidgetTester tester, FushiDatabase db, int? workId) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await pinVideoEpisodeBinding(
                  context: context,
                  database: db,
                  workId: workId,
                  bookUid: 'f',
                  onDirectorySeasonChanged: (Set<String> uids) =>
                      changed.addAll(uids),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('picking an episode writes the pin and rebinds the row now', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final (int workId, int seasonId) = await seed(db);

    await open(tester, db, workId);
    expect(find.text(t.collection_episode_link_hint), findsOneWidget);
    // 初值是当前绑定的第 3 集；改成第 2 集。
    await tester.tap(
      find.byKey(const ValueKey<String>('video-episode-link-episode')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .text('${t.collection_episode_link_episode(number: 2)} · Title 2')
          .last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    final VideoEpisodeBindingOverrideRow? pin = await db
        .getVideoEpisodeBindingOverride('f');
    expect(pin?.seasonNumber, 1);
    expect(pin?.episodeNumber, 2);
    final Map<int, String?> bound = <int, String?>{
      for (final VideoMetadataEpisodeRow row
          in await db.getVideoMetadataEpisodes(seasonId))
        row.episodeNumber: row.bookUid,
    };
    expect(bound, <int, String?>{1: null, 2: 'f', 3: null});
    expect(
      (await db.getVideoMetadataEpisodesByBook('f')).single.anidbMatchRating,
      'userVerified',
    );

    // 再打开：有「清除手动指定」；清掉后覆盖表空，行绑定保持（下次刮削回自动）。
    await open(tester, db, workId);
    await tester.tap(find.text(t.collection_episode_link_clear));
    await tester.pumpAndSettle();
    expect(await db.getVideoEpisodeBindingOverride('f'), isNull);
    expect(
      (await db.getVideoMetadataEpisodesByBook('f')).single.episodeNumber,
      2,
    );
  });

  testWidgets('卡片换过编号后，初值是文件现在绑的那一集，直接保存不会钉错', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final (int workId, _) = await seed(db);
    // 用户当时钉的是旧编号 S2E1；重刮后那一集是现在的 S1E3，文件绑在它上面。
    await db.setVideoEpisodeBindingOverride(
      'f',
      seasonNumber: 2,
      episodeNumber: 1,
    );
    await open(tester, db, workId);
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    final VideoEpisodeBindingOverrideRow pin = (await db
        .getVideoEpisodeBindingOverride('f'))!;
    expect((pin.seasonNumber, pin.episodeNumber), (1, 3));
    expect(
      (await db.getVideoMetadataEpisodesByBook('f')).single.episodeNumber,
      3,
    );
  });

  testWidgets('对话框开着时卡片换了编号：保存的还是挑的那一集', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final (int workId, int seasonId) = await seed(db);
    final List<VideoMetadataEpisodeRow> rows = await db
        .getVideoMetadataEpisodes(seasonId);
    Future<void> identify(Map<int, String> ids) =>
        db.replaceVideoMetadataIdentitiesOf(
          VideoMetadataOwners(episodeIds: ids.keys.toSet()),
          <VideoMetadataProviderIdentitiesCompanion>[
            for (final MapEntry<int, String> id in ids.entries)
              VideoMetadataProviderIdentitiesCompanion.insert(
                identityKey: 'episode:${id.key}:tmdb',
                episodeId: Value<int?>(id.key),
                provider: 'tmdb',
                externalId: id.value,
                updatedAt: 1,
              ),
          ],
        );
    await identify(<int, String>{
      for (final VideoMetadataEpisodeRow row in rows)
        row.id: 'e${row.episodeNumber}',
    });
    await open(tester, db, workId);
    await tester.tap(
      find.byKey(const ValueKey<String>('video-episode-link-episode')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .text('${t.collection_episode_link_episode(number: 2)} · Title 2')
          .last,
    );
    await tester.pumpAndSettle();
    // 刮削落库：原来的第 2 集现在是第 1 集。
    await identify(<int, String>{
      rows[0].id: 'e2',
      rows[1].id: 'e1',
      rows[2].id: 'e3',
    });
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();
    expect((await db.getVideoEpisodeBindingOverride('f'))?.episodeNumber, 1);
    expect(
      (await db.getVideoMetadataEpisodesByBook('f')).single.episodeNumber,
      1,
    );
  });

  for (final (String name, (int, int)? stale) in <(String, (int, int)?)>[
    ('旧编号已不在卡片上', (2, 1)),
    ('旧集号已不在卡片上', (1, 9)),
    ('没有任何绑定', null),
  ]) {
    testWidgets('文件没绑上、$name：不替用户选集，选了才能保存', (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final (int workId, _) = await seed(db);
      await db.customStatement(
        'UPDATE video_metadata_episodes SET book_uid = NULL',
      );
      if (stale != null) {
        await db.setVideoEpisodeBindingOverride(
          'f',
          seasonNumber: stale.$1,
          episodeNumber: stale.$2,
        );
      }

      await open(tester, db, workId);
      await tester.tap(find.text(t.dialog_save), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text(t.collection_episode_link_hint), findsOneWidget);
      final VideoEpisodeBindingOverrideRow? kept = await db
          .getVideoEpisodeBindingOverride('f');
      expect(
        kept == null ? null : (kept.seasonNumber, kept.episodeNumber),
        stale,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('video-episode-link-episode')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find
            .text('${t.collection_episode_link_episode(number: 2)} · Title 2')
            .last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_save));
      await tester.pumpAndSettle();
      expect(
        (await db.getVideoMetadataEpisodesByBook('f')).single.episodeNumber,
        2,
      );
    });
  }

  final Finder seasonField = find.byKey(
    const ValueKey<String>('video-episode-link-directory-season'),
  );
  testWidgets('应用到目录只重刮未单独指定的文件，取消目录指定也保留单集指定', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final (int workId, _) = await seed(db);
    await db.setVideoEpisodeBindingOverride(
      'f',
      seasonNumber: 1,
      episodeNumber: 3,
    );
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('other'),
        title: const Value<String>('Show 04'),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored(p.absolute('Show', 'Show 04.mkv')),
        ),
      ),
    );

    await open(tester, db, workId);
    await tester.ensureVisible(
      find.text(t.collection_episode_link_directory_apply),
    );
    await tester.tap(find.text(t.collection_episode_link_directory_apply));
    await tester.pumpAndSettle();
    expect(find.text(t.collection_episode_link_hint), findsNothing);
    await tester.enterText(seasonField, '61');
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();
    expect((await db.getVideoDirectorySeasons()).single.seasonNumber, 61);
    expect(changed, <String>{'other'});

    changed.clear();
    await open(tester, db, workId);
    expect(
      find.text(
        t.collection_episode_link_directory_current(name: 'Show', number: 61),
      ),
      findsOneWidget,
    );
    final Finder clear = find.text(t.collection_episode_link_directory_clear);
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(await db.getVideoDirectorySeasons(), isEmpty);
    expect(changed, <String>{'other'});
    expect((await db.getVideoEpisodeBindingOverride('f'))?.seasonNumber, 1);
  });

  testWidgets('未刮出作品时可指定目录，空白与负数不能保存，0 表示特别篇', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('f'),
        title: const Value<String>('Show 03'),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored(p.absolute('Show', 'Show 03.mkv')),
        ),
      ),
    );
    await open(tester, db, null);
    expect(seasonField, findsOneWidget);
    for (final String invalid in <String>['', '-1']) {
      await tester.enterText(seasonField, invalid);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_save), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(await db.getVideoDirectorySeasons(), isEmpty);
      expect(changed, isEmpty);
    }
    await tester.enterText(seasonField, '0');
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();
    expect((await db.getVideoDirectorySeasons()).single.seasonNumber, 0);
    expect(changed, <String>{'f'});
    expect(await db.getVideoEpisodeBindingOverride('f'), isNull);
  });

  testWidgets('取消单集指定后回到已有目录指定并更新该文件', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final (int workId, _) = await seed(db);
    await db.setVideoDirectorySeason(
      rootRegistry.toStored(p.absolute('Show')),
      seasonNumber: 2,
    );
    await db.setVideoEpisodeBindingOverride(
      'f',
      seasonNumber: 1,
      episodeNumber: 3,
    );
    await open(tester, db, workId);
    await tester.tap(find.text(t.collection_episode_link_clear));
    await tester.pumpAndSettle();
    expect(await db.getVideoEpisodeBindingOverride('f'), isNull);
    expect((await db.getVideoDirectorySeasons()).single.seasonNumber, 2);
    expect(changed, <String>{'f'});
  });

  testWidgets('network video with no scraped seasons → toast, no dialog', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>('f'),
        title: Value<String>('Show 03'),
        videoPath: Value<StoredPath?>(
          StoredPath.uri('https://example.org/Show/03.mkv'),
        ),
      ),
    );
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        bookUid: const Value<String?>('f'),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    final bool? result = await open(tester, db, workId);
    expect(result, isFalse);
    expect(find.text(t.collection_episode_link_hint), findsNothing);
  });
}
