import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 批量写口（合集成员、读完标记、下载文件行）：语句数与条数无关、监听者只收到一次变更、
/// 没变就不写；结果与逐个写完全相同。断言计数，不断言耗时。
final class _Statements extends QueryInterceptor {
  final List<String> log = <String>[];

  int get count => log.length;

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) =>
      super.beginTransaction(parent);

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

Future<void> _addBook(FushiDatabase db, String key, {String? metadata}) => db
    .into(db.epubBooks)
    .insert(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: 'C:/books/$key.epub',
        extractDir: rootRegistry.toStored('C:/books/$key'),
        chapterCount: 1,
        chaptersJson: '[]',
        tocJson: const Value<String?>('[]'),
        importedAt: 1,
        uid: Value<String>('uid-$key'),
        sourceMetadata: Value<String?>(metadata),
      ),
    );

/// 合集相关三张表的内容（去掉写入时刻）。
Future<List<String>> _collectionState(FushiDatabase db) async => <String>[
  for (final MediaCollectionRow c in await db.getAllMediaCollections())
    'collection ${c.id} ${c.name} ${c.origin}',
  for (final MediaCollectionItemRow i
      in await (db.select(db.mediaCollectionItems)
            ..orderBy(<OrderingTerm Function($MediaCollectionItemsTable)>[
              (t) => OrderingTerm.asc(t.collectionId),
              (t) => OrderingTerm.asc(t.sortIndex),
              (t) => OrderingTerm.asc(t.entryKey),
            ]))
          .get())
    'item ${i.collectionId} ${i.mediaType} ${i.entryKey} ${i.pinnedByUser}',
  ...(<String>[
    for (final CollectionMemberTombstoneRow t
        in await db.getAllCollectionMemberTombstones())
      'tombstone ${t.collectionName} ${t.mediaType} ${t.entryKey}',
  ]..sort()),
];

void main() {
  test('addAllToCollection：语句数与成员数无关，监听者只收到一次', () async {
    final _Statements statements = _Statements();
    final FushiDatabase db = _open(statements);
    final int small = await db.createMediaCollection('small');
    final int big = await db.createMediaCollection('big');
    int signals = 0;
    final StreamSubscription<void> sub = db
        .watchCollectionTablesChanged()
        .listen((_) => signals++);
    List<CollectionMemberAddition> videos(int n) => <CollectionMemberAddition>[
      for (int i = 0; i < n; i++)
        CollectionMemberAddition.of(MediaKind.video, 'v$i'),
    ];
    Future<int> cost(Future<void> Function() body) async {
      statements.log.clear();
      await body();
      return statements.count;
    }

    final int one = await cost(() => db.addAllToCollection(small, videos(1)));
    await _settle();
    signals = 0;
    final int hundred = await cost(
      () => db.addAllToCollection(big, videos(100)),
    );
    await _settle();
    expect(hundred, one, reason: statements.log.join('\n'));
    expect(signals, 1);
    expect(
      <String>[
        for (final MediaCollectionItemRow i in await db.getCollectionItems(big))
          i.entryKey,
      ],
      <String>[for (int i = 0; i < 100; i++) 'v$i'],
    );

    // 全是既有成员：不写、不惊动监听者。
    signals = 0;
    await db.addAllToCollection(big, videos(100));
    await _settle();
    expect(signals, 0);

    final int removing = await cost(
      () => db.removeAllFromCollection(big, <CollectionMemberKey>[
        for (final CollectionMemberAddition m in videos(60)) m.key,
      ]),
    );
    await _settle();
    expect(signals, 1);
    final int removingOne = await cost(
      () => db.removeFromCollection(big, MediaKind.video, 'v60'),
    );
    expect(removing, removingOne);
    expect(await db.getCollectionItems(big), hasLength(39));
    await sub.cancel();
    await db.close();
  });

  test('跨合集建合集 / 加成员 / 重排：语句数与合集数无关，监听者各只收到一次', () async {
    final _Statements statements = _Statements();
    final FushiDatabase db = _open(statements);
    int signals = 0;
    final StreamSubscription<void> sub = db
        .watchCollectionTablesChanged()
        .listen((_) => signals++);
    Future<List<int>> run(int n) async {
      final List<int> costs = <int>[];
      Future<T> step<T>(Future<T> Function() body) async {
        await _settle();
        signals = 0;
        statements.log.clear();
        final T result = await body();
        costs.add(statements.count);
        await _settle();
        expect(signals, 1);
        return result;
      }

      final List<int> ids = await step(
        () => db.createMediaCollections(<MediaCollectionDraft>[
          for (int i = 0; i < n; i++)
            MediaCollectionDraft('$n-$i', collectionType: 'playlist'),
        ]),
      );
      await step(
        () => db.addAllToCollections(<int, Iterable<CollectionMemberAddition>>{
          for (final int id in ids)
            id: <CollectionMemberAddition>[
              for (int e = 0; e < 3; e++)
                CollectionMemberAddition.of(MediaKind.video, '$id/$e'),
            ],
        }, userIntent: false),
      );
      await step(
        () =>
            db.reorderCollectionsAutomatically(<int, List<CollectionMemberKey>>{
              for (final int id in ids)
                id: <CollectionMemberKey>[
                  for (int e = 2; e >= 0; e--)
                    (mediaType: MediaKind.video.dbValue, entryKey: '$id/$e'),
                ],
            }),
      );
      final Map<int, List<MediaCollectionItemRow>> items = await db
          .getItemsOfCollections(ids);
      for (final int id in ids) {
        expect(
          items[id]!.map((MediaCollectionItemRow i) => i.entryKey),
          <String>['$id/2', '$id/1', '$id/0'],
        );
      }
      return costs;
    }

    expect(await run(100), await run(1));
    await sub.cancel();
    await db.close();
  });

  test('跨合集批量与逐个合集做结果相同（重名、已有、合集墓碑、成员墓碑、目录）', () async {
    Future<List<String>> run({required bool batched}) async {
      final FushiDatabase db = _open();
      final int old = await db.createMediaCollection(
        'old',
        collectionType: 'playlist',
      );
      final int dead = await db.createMediaCollection(
        'dead',
        collectionType: 'playlist',
      );
      await db.deleteMediaCollection(dead);
      final int other = await db.createMediaCollection('other');
      // old 移出过 a、other 移出过 b：各自的墓碑只该被各自的加入清掉。
      for (final (int id, String key) in <(int, String)>[
        (old, 'a'),
        (old, 'b'),
        (other, 'a'),
        (other, 'b'),
      ]) {
        await db.addToCollection(id, MediaKind.video, key);
        await db.addToCollection(id, MediaKind.video, 'keep');
        await db.removeFromCollection(id, MediaKind.video, key);
      }
      final List<MediaCollectionDraft> drafts = <MediaCollectionDraft>[
        const MediaCollectionDraft('old', collectionType: 'playlist'),
        const MediaCollectionDraft(
          'dead',
          collectionType: 'playlist',
          origin: CollectionOrigin.rule,
          organizeKey: 'k',
        ),
        MediaCollectionDraft(
          'folder',
          origin: CollectionOrigin.folder,
          sourceFolderPath: rootRegistry.toStored('/x/folder'),
        ),
        const MediaCollectionDraft('folder'),
      ];
      final List<int> ids = batched
          ? await db.createMediaCollections(drafts)
          : <int>[
              for (final MediaCollectionDraft d in drafts)
                ...await db.createMediaCollections(<MediaCollectionDraft>[d]),
            ];
      expect(ids[0], old);
      expect(ids[3], ids[2]);
      CollectionMemberAddition v(String key) =>
          CollectionMemberAddition.of(MediaKind.video, key);
      final Map<int, List<CollectionMemberAddition>> joining =
          <int, List<CollectionMemberAddition>>{
            old: <CollectionMemberAddition>[v('b'), v('keep'), v('n')],
            other: <CollectionMemberAddition>[v('a')],
            ids[1]: <CollectionMemberAddition>[v('b'), v('a')],
            ids[2]: const <CollectionMemberAddition>[],
          };
      if (batched) {
        await db.addAllToCollections(joining, userIntent: false);
      } else {
        for (final MapEntry<int, List<CollectionMemberAddition>> e
            in joining.entries) {
          await db.addAllToCollection(e.key, e.value, userIntent: false);
        }
      }
      final List<String> state = <String>[
        ...await _collectionState(db),
        for (final MediaCollectionRow c in await db.getAllMediaCollections())
          'row ${c.name} ${c.sortOrder} ${c.organizeKey} ${c.sourceFolderPath}',
      ];
      await db.close();
      return state;
    }

    final List<String> state = await run(batched: true);
    expect(state, await run(batched: false));
    expect(state, contains('tombstone old video a'));
    expect(state, contains('tombstone other video b'));
    expect(state, isNot(contains('tombstone old video b')));
    expect(state, isNot(contains('tombstone other video a')));
  });

  test('批量加入 / 移出与逐个做结果相同（随机混合种类、旧键、墓碑、钉住）', () async {
    for (int seed = 0; seed < 40; seed++) {
      final List<FushiDatabase> dbs = <FushiDatabase>[_open(), _open()];
      final List<int> ids = <int>[];
      for (final FushiDatabase db in dbs) {
        for (final String key in <String>['a', 'b', 'c', 'd']) {
          await _addBook(db, key);
        }
        await db.setCollectionBookAlias('uid-b', 'peer-b');
        ids.add(
          await db.createMediaCollection(
            'mixed',
            origin: CollectionOrigin.rule,
          ),
        );
      }
      expect(ids.toSet(), hasLength(1));
      final Random random = Random(seed);
      const List<(MediaKind, String)> pool = <(MediaKind, String)>[
        (MediaKind.epub, 'uid-a'),
        (MediaKind.epub, 'a'),
        (MediaKind.epub, 'uid-b'),
        (MediaKind.epub, 'b'),
        (MediaKind.epub, 'peer-b'),
        (MediaKind.epub, 'uid-c'),
        (MediaKind.epub, 'elsewhere'),
        (MediaKind.video, 'v1'),
        (MediaKind.video, 'v2'),
        (MediaKind.video, 'a'),
        (MediaKind.srt, 's1'),
      ];
      for (int round = 0; round < 6; round++) {
        final bool userIntent = random.nextBool();
        if (random.nextInt(3) > 0) {
          final List<CollectionMemberAddition> adds =
              <CollectionMemberAddition>[
                for (int i = 0; i < 1 + random.nextInt(6); i++)
                  if (pool[random.nextInt(pool.length)] case (
                    final MediaKind kind,
                    final String key,
                  ))
                    CollectionMemberAddition.of(
                      kind,
                      key,
                      pinnedByUser: <bool?>[
                        null,
                        true,
                        false,
                      ][random.nextInt(3)],
                    ),
              ];
          for (final CollectionMemberAddition m in adds) {
            await dbs[0].addToCollectionRaw(
              ids[0],
              m.mediaType,
              m.entryKey,
              userIntent: userIntent,
              pinnedByUser: m.pinnedByUser,
            );
          }
          await dbs[1].addAllToCollection(ids[1], adds, userIntent: userIntent);
        } else {
          final List<MediaCollectionItemRow> items = await dbs[0]
              .getCollectionItems(ids[0]);
          if (items.length < 2) continue;
          final List<CollectionMemberKey> leaving = <CollectionMemberKey>[
            for (final MediaCollectionItemRow i in items.skip(1))
              if (random.nextBool())
                (mediaType: i.mediaType, entryKey: i.entryKey),
          ];
          for (final CollectionMemberKey m in leaving) {
            await dbs[0].removeFromCollectionRaw(
              ids[0],
              m.mediaType,
              m.entryKey,
              userIntent: userIntent,
            );
          }
          await dbs[1].removeAllFromCollection(
            ids[1],
            leaving,
            userIntent: userIntent,
          );
        }
        expect(
          await _collectionState(dbs[1]),
          await _collectionState(dbs[0]),
          reason: 'seed $seed round $round',
        );
      }
      for (final FushiDatabase db in dbs) {
        await db.close();
      }
    }
  });

  test('skipTombstoned：用户移出过的不加回，墓碑保留；其余照加', () async {
    final FushiDatabase db = _open();
    await _addBook(db, 'a');
    final int id = await db.createMediaCollection('c');
    await db.addAllToCollection(id, <CollectionMemberAddition>[
      CollectionMemberAddition.of(MediaKind.epub, 'uid-a'),
      CollectionMemberAddition.of(MediaKind.video, 'v1'),
      CollectionMemberAddition.of(MediaKind.video, 'v2'),
    ]);
    await db.removeAllFromCollection(id, <CollectionMemberKey>[
      (mediaType: MediaKind.epub.dbValue, entryKey: 'uid-a'),
      (mediaType: MediaKind.video.dbValue, entryKey: 'v1'),
    ]);
    await db.addAllToCollection(
      id,
      <CollectionMemberAddition>[
        CollectionMemberAddition.of(MediaKind.epub, 'uid-a'),
        CollectionMemberAddition.of(MediaKind.video, 'v1'),
        CollectionMemberAddition.of(MediaKind.video, 'v3'),
      ],
      userIntent: false,
      skipTombstoned: true,
    );
    expect(
      <String>[
        for (final MediaCollectionItemRow i in await db.getCollectionItems(id))
          i.entryKey,
      ],
      <String>['v2', 'v3'],
    );
    expect(await db.getAllCollectionMemberTombstones(), hasLength(2));
    await db.close();
  });

  test('自动移出一批：钉住的拒绝，不是成员的照报，移空自删', () async {
    final FushiDatabase db = _open();
    final int id = await db.createMediaCollection('c');
    await db.addAllToCollection(id, <CollectionMemberAddition>[
      CollectionMemberAddition.of(MediaKind.video, 'mine', pinnedByUser: true),
      CollectionMemberAddition.of(MediaKind.video, 'x'),
    ], userIntent: false);
    CollectionMemberKey key(String uid) =>
        (mediaType: MediaKind.video.dbValue, entryKey: uid);
    expect(
      await db.removeAllFromCollectionAutomatically(id, <CollectionMemberKey>[
        key('mine'),
        key('x'),
        key('absent'),
      ]),
      <CollectionMemberKey, CollectionAutoRemoveResult>{
        key('mine'): CollectionAutoRemoveResult.pinned,
        key('x'): CollectionAutoRemoveResult.removed,
        key('absent'): CollectionAutoRemoveResult.notMember,
      },
    );
    await db.removeAllFromCollection(id, <CollectionMemberKey>[key('mine')]);
    expect(await db.getMediaCollectionById(id), isNull);
    await db.close();
  });

  test('setEpubBooksCompleted：语句数与本数无关，各书按自己的旧戳盖新戳', () async {
    final _Statements statements = _Statements();
    final FushiDatabase db = _open(statements);
    final List<String> keys = <String>[for (int i = 0; i < 30; i++) 'b$i'];
    for (final String key in keys) {
      await _addBook(db, key);
    }
    await db.landEpubBookCompleted(
      'b0',
      completedAtMs: 1000,
      stampAt: 5000,
      nowMs: 5000,
    );
    int signals = 0;
    final StreamSubscription<Set<TableUpdate>> sub = db
        .tableUpdates(TableUpdateQuery.onTable(db.epubBooks))
        .listen((_) => signals++);
    final DateTime at = DateTime.fromMillisecondsSinceEpoch(4000);
    statements.log.clear();
    expect(
      await db.setEpubBooksCompleted(
        <String>[...keys, 'gone'],
        at,
        nowMs: 4000,
      ),
      30,
    );
    await _settle();
    expect(statements.count, lessThanOrEqualTo(3));
    expect(signals, 1);
    final Map<String, ({int? completedAtMs, int stampAt})> marks = await db
        .getEpubBookFinishMarks();
    expect(marks, hasLength(30));
    expect(marks['b0']!.stampAt, greaterThan(5000));
    expect(marks['b1']!.stampAt, 4000);
    expect(marks['b0']!.completedAtMs, 4000);
    await sub.cancel();
    await db.close();
  });

  test('批量写口拿到空名单：不碰库', () async {
    final _Statements statements = _Statements();
    final FushiDatabase db = _open(statements);
    await db.getAllMediaCollections();
    statements.log.clear();
    await db.assignVideoBooksSourceIfNull(const <String>[], 1);
    await db.assignVideoBooksSource(const <String>[], 1);
    await db.setVideoBooksGroupingMode(const <String>[], 'folder');
    await db.createMediaCollections(const <MediaCollectionDraft>[]);
    await db.addAllToCollections(
      const <int, Iterable<CollectionMemberAddition>>{
        1: <CollectionMemberAddition>[],
      },
    );
    await db.reorderCollectionsAutomatically(
      const <int, List<CollectionMemberKey>>{},
    );
    expect(statements.log, isEmpty);
    await db.close();
  });

  test('视频行归属来源 / 分组方式：一批一条语句、监听者只收到一次，已有归属的不动', () async {
    final _Statements statements = _Statements();
    final FushiDatabase db = _open(statements);
    final List<int> sources = <int>[
      for (final String name in <String>['one', 'two'])
        await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            mediaKind: 'video',
            label: name,
            rootPath: 'C:/$name',
            createdAt: 1,
          ),
        ),
    ];
    for (int i = 0; i < 30; i++) {
      await db
          .into(db.videoBooks)
          .insert(
            VideoBooksCompanion.insert(
              bookUid: 'v$i',
              title: 'v$i',
              videoPath: rootRegistry.toStored('C:/one/v$i.mkv'),
              sourceId: Value<int?>(i == 0 ? sources[1] : null),
            ),
          );
    }
    final List<String> uids = <String>[for (int i = 0; i < 30; i++) 'v$i'];
    int signals = 0;
    final StreamSubscription<Set<TableUpdate>> sub = db
        .tableUpdates(TableUpdateQuery.onTable(db.videoBooks))
        .listen((_) => signals++);
    for (final (Future<int> Function() write, int rows)
        in <(Future<int> Function(), int)>[
          (() => db.assignVideoBooksSourceIfNull(uids, sources[0]), 29),
          (() => db.assignVideoBooksSource(uids, sources[0]), 30),
          (() => db.setVideoBooksGroupingMode(uids, 'folder'), 30),
        ]) {
      statements.log.clear();
      signals = 0;
      expect(await write(), rows);
      await _settle();
      expect(statements.count, 1);
      expect(signals, 1);
    }
    await sub.cancel();
    await db.close();
  });

  test('writeVideoDownloadJobFiles：只写变了的行，没变不惊动监听者', () async {
    final _Statements statements = _Statements();
    final FushiDatabase db = _open(statements);
    await db.customStatement('PRAGMA foreign_keys=OFF');
    VideoDownloadJobFilesCompanion file(int i) =>
        VideoDownloadJobFilesCompanion(
          jobId: const Value<String>('job'),
          backendFileIndex: Value<int?>(i),
          originalRelativePath: Value<String>('f$i.mkv'),
          currentRelativePath: Value<String>('f$i.mkv'),
          sizeBytes: Value<int?>(i),
          createdAt: const Value<int>(1),
          updatedAt: const Value<int>(1),
        );
    int signals = 0;
    final StreamSubscription<Set<TableUpdate>> sub = db
        .tableUpdates(TableUpdateQuery.onTable(db.videoDownloadJobFiles))
        .listen((_) => signals++);
    expect(
      await db.writeVideoDownloadJobFiles(
        upserts: <VideoDownloadJobFilesCompanion>[
          for (int i = 0; i < 50; i++) file(i),
        ],
      ),
      50,
    );
    await _settle();
    expect(signals, 1);
    final List<VideoDownloadJobFileRow> rows = await db
        .getVideoDownloadJobFiles('job');
    Map<int, VideoDownloadJobFilesCompanion> patches(String path) =>
        <int, VideoDownloadJobFilesCompanion>{
          for (final VideoDownloadJobFileRow row in rows)
            row.id: VideoDownloadJobFilesCompanion(
              currentRelativePath: Value<String>(row.currentRelativePath),
              finalAbsolutePath: Value<StoredPath?>(
                row.backendFileIndex! < 3
                    ? rootRegistry.toStored('$path/${row.id}')
                    : null,
              ),
              sizeBytes: Value<int?>(row.sizeBytes),
              updatedAt: const Value<int>(2),
            ),
        };

    signals = 0;
    statements.log.clear();
    expect(await db.writeVideoDownloadJobFiles(updates: patches('C:/x')), 3);
    await _settle();
    expect(statements.count, 2);
    expect(signals, 1);
    expect(
      <int>[
        for (final VideoDownloadJobFileRow r
            in await db.getVideoDownloadJobFiles('job'))
          if (r.updatedAt == 2) r.backendFileIndex!,
      ],
      <int>[0, 1, 2],
    );

    signals = 0;
    expect(await db.writeVideoDownloadJobFiles(updates: patches('C:/x')), 0);
    await _settle();
    expect(signals, 0);
    await sub.cancel();
    await db.close();
  });
}
