import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 按条目数增长的写口（偏好、标签合并 / 改名 / 删除、作品连接、游戏、来源顺序、订阅）：
/// 往返次数与条数无关、监听者只收到一次变更，结果与逐条写相同。断言计数，不断言耗时。
final class _Statements extends QueryInterceptor {
  final List<String> log = <String>[];

  int get count => log.length;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    log.add(statement);
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    log.add(statement);
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    log.add(statement);
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    log.add(statement);
    return super.runDelete(executor, statement, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    log.add('BATCH ${statements.statements.join('; ')}');
    return super.runBatched(executor, statements);
  }
}

FushiDatabase _open([_Statements? statements]) {
  QueryExecutor executor = NativeDatabase.memory(
    setup: registerFushiSqlFunctions,
  );
  if (statements != null) executor = executor.interceptWith(statements);
  return FushiDatabase.forTesting(executor);
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late FushiDatabase db;
  late _Statements statements;
  int broadcasts = 0;
  late StreamSubscription<void> sub;

  setUp(() async {
    statements = _Statements();
    db = _open(statements);
    await db.customSelect('SELECT 1').get();
    sub = db.tableUpdates().listen((_) => broadcasts++);
  });
  tearDown(() async {
    await sub.cancel();
    await db.close();
  });

  /// [body] 的（往返次数, 广播次数）。
  Future<(int, int)> cost(Future<void> Function() body) async {
    await _settle();
    statements.log.clear();
    broadcasts = 0;
    await body();
    final int trips = statements.count;
    await _settle();
    return (trips, broadcasts);
  }

  group('偏好', () {
    test('setPrefs：往返次数与条数无关，时钟只随值变', () async {
      Map<String, String> entries(int n, String value) => <String, String>{
        for (int i = 0; i < n; i++) 'k$i': '$value$i',
      };
      final (int, int) small = await cost(() => db.setPrefs(entries(2, 'a')));
      final (int, int) large = await cost(() => db.setPrefs(entries(200, 'b')));
      expect(large, small);
      expect(large.$2, 1);
      final int? stamp = await db.getPrefUpdatedAt('k0');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.setPrefs(<String, String>{'k0': 'b0', 'k1': 'changed'});
      expect(await db.getPrefUpdatedAt('k0'), stamp, reason: '值没变不推进时钟');
      expect(await db.getPrefUpdatedAt('k1'), greaterThan(stamp!));
    });

    test('setPrefsIfNewer：只落更新的那些，与逐条 setPrefIfNewer 同结果', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final FushiDatabase other = _open();
      addTearDown(other.close);
      final Map<String, ({String value, int updatedAt})> incoming =
          <String, ({String value, int updatedAt})>{
            for (int i = 0; i < 100; i++)
              'k$i': (value: 'new$i', updatedAt: 1000 + i),
            'future': (value: 'f', updatedAt: now + 365 * 86400000),
          };
      for (final FushiDatabase d in <FushiDatabase>[db, other]) {
        for (int i = 0; i < 100; i += 2) {
          await d.setPrefIfNewer('k$i', 'old$i', updatedAt: 1050, nowMs: now);
        }
      }
      late Set<String> wrote;
      final (int, int) batched = await cost(() async {
        wrote = await db.setPrefsIfNewer(incoming, nowMs: now);
      });
      final Set<String> expected = <String>{};
      for (final MapEntry<String, ({String value, int updatedAt})> e
          in incoming.entries) {
        if (await other.setPrefIfNewer(
          e.key,
          e.value.value,
          updatedAt: e.value.updatedAt,
          nowMs: now,
        )) {
          expected.add(e.key);
        }
      }
      expect(wrote, expected);
      expect(wrote.length, inInclusiveRange(50, 100));
      Future<List<String>> rows(FushiDatabase d) async => <String>[
        for (final PreferenceRow r in await d.getAllPrefRows())
          if (r.key.startsWith('k') || r.key == 'future')
            '${r.key} ${r.value} ${r.updatedAt}',
      ]..sort();
      expect(await rows(db), await rows(other));
      expect(batched.$1, lessThanOrEqualTo(4));
      expect(batched.$2, 1);
      expect(await cost(() => db.setPrefsIfNewer(incoming, nowMs: now)), (
        1,
        0,
      ), reason: '没有更新的就不写、不广播');
    });
  });

  group('标签', () {
    Future<(int, int)> seed(int n) async {
      final int from = await db.createTag('from$n', 1);
      final int to = await db.createTag('to$n', 2);
      final int cid = await db.createMediaCollection('c$n');
      await db.transaction(() async {
        for (int i = 0; i < n; i++) {
          await db.addTagToVideoBook('v$n-$i', from);
          await db.addTagToBook('b$n-$i', from);
        }
        await db.addTagToCollection(cid, from);
        await db.removeTagFromVideoBook('v$n-0', to);
      });
      return (from, to);
    }

    test('合并 / 改名 / 删除：往返次数与宿主数无关，墓碑与时钟齐全', () async {
      final Map<int, List<(int, int)>> costs = <int, List<(int, int)>>{};
      for (final int n in <int>[2, 150]) {
        final (int from, int to) = await seed(n);
        final String kind = tagTombstoneDomainOf(TagHostKind.video);
        costs[n] = <(int, int)>[
          await cost(() => db.mergeTag(sourceId: from, targetId: to)),
        ];
        expect(
          (await db.getTagsForVideoBook('v$n-1')).map((BookTagRow t) => t.id),
          <int>[to],
        );
        Future<Set<String>> tombstones() async => <String>{
          for (final BookTagMembershipTombstoneRow t
              in await db.select(db.bookTagMembershipTombstones).get())
            if (t.mediaType == kind && t.itemKey == 'v$n-0') t.tagName,
        };
        expect(await tombstones(), <String>{'from$n'}, reason: '目标名的墓碑已清');
        expect((await db.countBooksPerTag())[to], n * 2, reason: '合集不计');

        costs[n]!.add(await cost(() => db.updateTag(to, name: 'renamed$n')));
        expect(await tombstones(), <String>{'from$n', 'to$n'});
        costs[n]!.add(await cost(() => db.deleteTag(to)));
        expect(await tombstones(), <String>{'from$n', 'to$n', 'renamed$n'});
        expect(await db.getTagsForVideoBook('v$n-1'), isEmpty);
      }
      expect(costs[150], costs[2]);
      expect(costs[150]!.map(((int, int) c) => c.$2), everyElement(1));
    });

    test('一个标签打给 / 摘自一批视频：往返次数与条数无关，结果与逐条相同', () async {
      final FushiDatabase other = _open();
      addTearDown(other.close);
      final List<String> few = <String>[for (int i = 0; i < 2; i++) 'a$i'];
      final List<String> many = <String>[for (int i = 0; i < 150; i++) 'b$i'];
      late int tag;
      for (final FushiDatabase d in <FushiDatabase>[db, other]) {
        tag = await d.createTag('t', 1);
        await d.removeTagFromVideoBook('b0', tag);
        await d.addTagToBook('b1', tag);
      }
      Future<Set<String>> state(FushiDatabase d) async => <String>{
        for (final TagAssignmentRow r in await d.getAllTagAssignments())
          '${r.mediaKind} ${r.entryKey} ${r.addedAt > 0}',
        for (final BookTagMembershipTombstoneRow r
            in await d.select(d.bookTagMembershipTombstones).get())
          '-${r.mediaType} ${r.itemKey} ${r.tagName}',
      };
      expect(
        await cost(() => db.addTagToVideoBooks(many, tag)),
        await cost(() => db.addTagToVideoBooks(few, tag)),
      );
      for (final String uid in <String>[...few, ...many]) {
        await other.addTagToVideoBook(uid, tag);
      }
      expect(await state(db), await state(other));
      final (int, int) small = await cost(
        () => db.removeTagFromVideoBooks(few, tag),
      );
      final (int, int) large = await cost(
        () => db.removeTagFromVideoBooks(many, tag),
      );
      expect(large, small);
      expect(large.$2, 1);
      for (final String uid in <String>[...few, ...many]) {
        await other.removeTagFromVideoBook(uid, tag);
      }
      expect(await state(db), await state(other));
      expect(await db.countBooksPerTag(), <int, int>{tag: 1});
      expect(await cost(() => db.addTagToVideoBooks(const <String>[], tag)), (
        0,
        0,
      ));
    });

    test('countBooksPerTag：标签再多也只一条查询', () async {
      for (int i = 0; i < 20; i++) {
        await db.addTagToVideoBook('v', await db.createTag('t$i', i));
      }
      late Map<int, int> counts;
      final (int, int) read = await cost(() async {
        counts = await db.countBooksPerTag();
      });
      expect(read, (1, 0));
      expect(counts.length, 20);
      expect(counts.values, everyElement(1));
    });
  });

  group('作品连接', () {
    MediaLinkEndpoint video(int i) =>
        (kind: MediaLinkKind.videoEpisode, key: 'v$i');
    MediaLinkEndpoint book(int i) => (kind: MediaLinkKind.book, key: 'b$i');
    Future<MediaLinkId> aiLink(int i, MediaLinkRelation relation) async =>
        (await db.applyAiMediaLink(
          relation: relation,
          from: video(i),
          to: book(i),
          source: MediaLinkSource.ai,
        ))!.id;

    test('否决 / 恢复 / 确认：往返次数与条数无关', () async {
      final List<MediaLinkId> ids = <MediaLinkId>[
        for (int i = 0; i < 122; i++)
          await aiLink(i, MediaLinkRelation.sameWork),
      ];
      final List<MediaLinkId> few = ids.sublist(0, 2);
      final List<MediaLinkId> many = ids.sublist(2);
      for (final Future<void> Function(List<MediaLinkId>) op
          in <Future<void> Function(List<MediaLinkId>)>[
            (List<MediaLinkId> x) async =>
                expect(await db.removeMediaLinks(x), x.toSet()),
            (List<MediaLinkId> x) async {
              final Map<MediaLinkId, MediaLinkRow> now = await db
                  .mediaLinksByIds(x);
              expect(
                await db.restoreMediaLinkSnapshots(<MediaLinkSnapshotRestore>[
                  for (final MediaLinkRow r in now.values)
                    (
                      id: mediaLinkIdOf(r),
                      writtenAt: r.updatedAt,
                      previous: r.copyWith(deletedAt: const Value<int?>(null)),
                    ),
                ]),
                x.length,
              );
            },
            (List<MediaLinkId> x) async =>
                expect(await db.confirmMediaLinks(x), x.toSet()),
          ]) {
        final (int, int) small = await cost(() => op(few));
        final (int, int) large = await cost(() => op(many));
        expect(large, small);
        expect(large.$2, 1);
      }
      final Map<MediaLinkId, MediaLinkRow> rows = await db.mediaLinksByIds(ids);
      expect(rows.length, ids.length);
      for (final MediaLinkRow r in rows.values) {
        expect(r.deletedAt, isNull);
        expect(mediaLinkConfirmerOf(r), MediaLinkConfirmer.user);
      }
    });

    test('否决管整对：别的关系的 AI 生效一并收掉，不读无关的行', () async {
      final MediaLinkId target = await aiLink(1, MediaLinkRelation.sameWork);
      final MediaLinkId same = mediaLinkIdFor(
        MediaLinkRelation.adaptation,
        video(1),
        book(1),
      );
      final MediaLinkId kept = await aiLink(2, MediaLinkRelation.sameWork);
      // 合并带来的：同一对上另一种关系也是 AI 生效。
      await db.mergeRemoteMediaLink(
        (await db.mediaLinkById(target))!.copyWith(
          relation: same.relation,
          fromKind: same.fromKind,
          fromKey: same.fromKey,
          toKind: same.toKind,
          toKey: same.toKey,
        ),
      );
      expect(await db.removeMediaLink(target, at: 5000), isTrue);
      final Map<MediaLinkId, MediaLinkRow> rows = await db.mediaLinksByIds(
        <MediaLinkId>[target, same, kept],
      );
      expect(rows[target]!.deletedAt, 5000);
      expect(rows[same]!.deletedAt, 5000);
      expect(rows[kept]!.deletedAt, isNull);
      expect(
        statements.log.where(
          (String s) =>
              s.startsWith('SELECT * FROM "media_links"') &&
              !s.contains('WHERE'),
        ),
        isEmpty,
      );
      expect(await db.removeMediaLink(target), isTrue, reason: '已是墓碑');
      expect(
        await db.removeMediaLink((
          fromKind: 'x',
          fromKey: 'x',
          relation: 'x',
          toKind: 'y',
          toKey: 'y',
        )),
        isFalse,
      );
    });
  });

  test('upsertGalgames：往返次数与条数无关，通关时刻逐条按旧行裁决', () async {
    List<GalgamesCompanion> games(int n, String p, int status) =>
        <GalgamesCompanion>[
          for (int i = 0; i < n; i++)
            GalgamesCompanion.insert(
              id: '$p$i',
              name: '$p$i',
              exePath: null,
              workdir: null,
              addedAt: i,
              playStatus: Value<int>(status),
            ),
        ];
    final (int, int) small = await cost(
      () => db.upsertGalgames(games(2, 'a', 0)),
    );
    final (int, int) large = await cost(
      () => db.upsertGalgames(games(200, 'b', 0)),
    );
    expect(large, small);
    expect(large.$2, 1);
    final int finished = <int>[
      for (int s = 0; s < 8; s++)
        if (resolveGalgameCompletedAt(
              previousStatus: 0,
              previousCompletedAt: null,
              nextStatus: s,
              now: 9,
            ) !=
            null)
          s,
    ].first;
    await db.upsertGalgames(games(1, 'a', finished));
    final int? at = (await db.getGalgame('a0'))!.completedAt;
    expect(at, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await db.upsertGalgames(<GalgamesCompanion>[
      ...games(1, 'a', finished),
      ...games(1, 'b', finished),
    ]);
    expect((await db.getGalgame('a0'))!.completedAt, at);
    expect((await db.getGalgame('b0'))!.completedAt, greaterThan(at!));
  });

  test(
    'reorderMediaSources / updateVideoDownloadSubscriptions 各一次往返',
    () async {
      final List<int> ids = <int>[
        for (int i = 0; i < 12; i++)
          await db.insertMediaSource(
            MediaSourcesCompanion.insert(
              label: 's$i',
              mediaKind: 'video',
              rootPath: 'C:/s$i',
              createdAt: 1,
            ),
          ),
      ];
      expect(await cost(() => db.reorderMediaSources(ids.reversed.toList())), (
        1,
        1,
      ));
      expect(
        (await db.getAllMediaSources()).map((MediaSourceRow r) => r.id),
        ids.reversed,
      );
      expect(
        await cost(
          () => db.updateVideoDownloadSubscriptions(
            <String>[for (int i = 0; i < 40; i++) 'sub$i'],
            const VideoDownloadSubscriptionsCompanion(
              nextCheckAt: Value<int?>(1),
            ),
          ),
        ),
        (1, 0),
      );
    },
  );

  test('getBookPositionsFor 与逐本 getBookPosition 同结果，查询数固定', () async {
    final List<String> uids = <String>[];
    Future<void> add(String key, String format, String? metadata) async {
      uids.add('uid-$key');
      await db
          .into(db.epubBooks)
          .insert(
            EpubBooksCompanion.insert(
              bookKey: key,
              title: key,
              epubPath: 'C:/books/$key.epub',
              extractDir: rootRegistry.toStored('C:/books/$key'),
              chapterCount: 1,
              chaptersJson: '[]',
              importedAt: 1,
              uid: Value<String>('uid-$key'),
              format: Value<String>(format),
              sourceMetadata: Value<String?>(metadata),
            ),
          );
    }

    for (int i = 0; i < 30; i++) {
      await add('t$i', BookFormat.epub.dbValue, null);
      if (i.isEven) {
        await db.putBookPosition(
          BookPosition(
            bookUid: 'uid-t$i',
            sectionIndex: i,
            normCharOffset: 0,
            charOffset: 0,
            updatedAt: 10 + i,
          ),
        );
      }
    }
    await add('m1', BookFormat.manga.dbValue, null);
    await add('m2', BookFormat.manga.dbValue, null);
    if (await db.bookProgressShapeOf('uid-m1') is MangaVolumeProgress) {
      await db.putBookPosition(
        const BookPosition(
          bookUid: 'uid-m1',
          sectionIndex: 3,
          normCharOffset: 0,
          charOffset: 0,
          updatedAt: 77,
        ),
      );
    }
    final Map<String, BookPosition> single = <String, BookPosition>{
      for (final String uid in uids) uid: ?await db.getBookPosition(uid),
    };
    late Map<String, BookPosition> batched;
    final (int, int) read = await cost(() async {
      batched = await db.getBookPositionsFor(<String>[...uids, '', 'nope']);
    });
    String shape(BookPosition p) =>
        '${p.bookUid} ${p.sectionIndex} ${p.normCharOffset} ${p.charOffset} '
        '${p.updatedAt}';
    expect(
      batched.map(
        (String k, BookPosition p) => MapEntry<String, String>(k, shape(p)),
      ),
      single.map(
        (String k, BookPosition p) => MapEntry<String, String>(k, shape(p)),
      ),
    );
    expect(read.$1, lessThanOrEqualTo(3));
  });

  test('deleteEpubBooks：语句数与书数无关，依赖行随书清、别的书不动', () async {
    Future<List<String>> seed(int n, String p) async => <String>[
      for (int i = 0; i < n; i++)
        await () async {
          final String key = '$p$i';
          await db
              .into(db.epubBooks)
              .insert(
                EpubBooksCompanion.insert(
                  bookKey: key,
                  title: key,
                  epubPath: 'C:/books/$key.epub',
                  extractDir: rootRegistry.toStored('C:/books/$key'),
                  chapterCount: 1,
                  chaptersJson: '[]',
                  importedAt: 1,
                  uid: Value<String>('uid-$key'),
                ),
              );
          await db.putBookPosition(
            BookPosition(
              bookUid: 'uid-$key',
              sectionIndex: 1,
              normCharOffset: 0,
              charOffset: 0,
              updatedAt: 10,
            ),
          );
          await db.addTagToBook(key, 1);
          return key;
        }(),
    ];
    expect(await db.createTag('t', 1), 1);
    final List<String> few = await seed(2, 'a');
    final List<String> many = await seed(100, 'b');
    await seed(1, 'keep');
    final (int, int) small = await cost(
      () => db.deleteEpubBooks(few, tombstone: true),
    );
    late int deleted;
    final (int, int) large = await cost(() async {
      deleted = await db.deleteEpubBooks(<String>[
        ...many,
        'gone',
      ], tombstone: true);
    });
    expect(large, small);
    expect(large.$2, 1);
    expect(deleted, many.length);
    expect(
      (await db.getAllEpubBooks()).map((EpubBookRow b) => b.bookKey),
      <String>['keep0'],
    );
    expect((await db.getAllBookPositions()).keys, <String>['uid-keep0']);
    expect((await db.countBooksPerTag())[1], 1);
    expect(await db.deleteEpubBook('keep0'), 1);
    expect(await db.getAllBookPositions(), isEmpty);
  });
}
