import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());
  Future<int?> adopt(
    String remote,
    int index, {
    String? local,
    MediaKind kind = MediaKind.video,
  }) => db.adoptRemoteCollectionMember(
    name: 'Series',
    collectionType: 'collection',
    mediaType: kind,
    remoteEntryKey: remote,
    sortIndex: index,
    localEntryKey: local,
  );

  test('concurrent adoption creates one shell with remote order', () async {
    final List<int?> ids = await Future.wait(<Future<int?>>[
      adopt('episode-2', 20),
      adopt('episode-1', 10),
      adopt('episode-2', 99),
    ]);
    expect(ids.toSet(), hasLength(1));
    expect(await db.getAllMediaCollections(), hasLength(1));
    final List<MediaCollectionItemRow> rows = await db.getCollectionItems(
      ids.first!,
    );
    expect(rows.map((MediaCollectionItemRow r) => r.entryKey), [
      'episode-1',
      'episode-2',
    ]);
    expect(rows.map((MediaCollectionItemRow r) => r.sortIndex), [10, 20]);
  });
  test(
    'natural key reuses minimum ID without changing other memberships',
    () async {
      final int first = await db.createMediaCollection('Series');
      final int duplicate = await db
          .into(db.mediaCollections)
          .insert(
            MediaCollectionsCompanion.insert(name: 'Series', createdAt: 1),
          );
      final int other = await db.createMediaCollection('Other');
      await db.addToCollection(other, MediaKind.video, 'local');
      expect(await adopt('wire', 3, local: 'local'), first);
      expect(await db.getCollectionItems(duplicate), isEmpty);
      expect((await db.getCollectionItems(other)).single.entryKey, 'local');
    },
  );
  test('promotion preserves manual slot and appends new entries', () async {
    final int cid = (await adopt('wire', 10))!;
    await adopt('second', 20);
    await db.setCollectionOrderUpdatedAt(cid, 123);
    await adopt('wire', -10, local: 'local');
    await adopt('third', -20);
    final List<MediaCollectionItemRow> rows = await db.getCollectionItems(cid);
    expect(rows.map((MediaCollectionItemRow r) => r.entryKey), [
      'local',
      'second',
      'third',
    ]);
    expect(rows.map((MediaCollectionItemRow r) => r.sortIndex), [10, 20, 21]);
    expect((await db.getMediaCollectionById(cid))!.orderUpdatedAt, 123);
    expect(await db.getAllCollectionMemberTombstones(), isEmpty);
  });
  test(
    'promotion preserves existing local order and removes only matching wire',
    () async {
      final int cid = (await adopt('wire', 10))!;
      await db.upsertCollectionItemAt(cid, 'video', 'local', 2);
      await adopt('other-wire', 30);
      await Future.wait(
        List<Future<int?>>.generate(
          5,
          (int _) => adopt('wire', 99, local: 'local'),
        ),
      );
      final List<MediaCollectionItemRow> rows = await db.getCollectionItems(
        cid,
      );
      expect(rows.map((MediaCollectionItemRow r) => r.entryKey), [
        'local',
        'other-wire',
      ]);
      expect(rows.first.sortIndex, 2);
      expect(await db.getAllCollectionMemberTombstones(), isEmpty);
    },
  );
  for (final String key in <String>['', 'wire', 'local']) {
    test(
      'tombstone for ${key.isEmpty ? 'collection' : key} blocks adoption',
      () async {
        await db.upsertCollectionMemberTombstone(
          collectionName: 'Series',
          deletedAt: 1,
          collectionType: 'collection',
          mediaType: key.isEmpty
              ? FushiDatabase.collectionTombstoneSentinel
              : 'video',
          entryKey: key,
        );
        expect(await adopt('wire', 0, local: 'local'), isNull);
        expect(await db.getAllMediaCollections(), isEmpty);
        expect(
          (await db.getAllCollectionMemberTombstones()).single.entryKey,
          key,
        );
      },
    );
  }
  test(
    'EPUB local bookKey tombstone blocks differing remote identity',
    () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'local-book-key',
          title: 'Comic',
          epubPath: '/comic.epub',
          extractDir: rootRegistry.toStored('/comic'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          uid: const Value<String>('local-uid'),
        ),
      );
      await db.upsertCollectionMemberTombstone(
        collectionName: 'Series',
        deletedAt: 1,
        collectionType: 'collection',
        mediaType: 'epub',
        entryKey: 'local-book-key',
      );
      expect(
        await adopt(
          'remote-book-key',
          0,
          local: 'local-uid',
          kind: MediaKind.epub,
        ),
        isNull,
      );
      expect(await db.getAllMediaCollections(), isEmpty);
      expect(await db.getAllCollectionMemberTombstones(), hasLength(1));
    },
  );
  test(
    'online manga removal records canonical wire key but local lookup stays local',
    () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'local-hash',
          uid: const Value<String>('comic-uid'),
          title: 'Comic',
          epubPath: '/comic.epub',
          extractDir: rootRegistry.toStored('/comic'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          sourceMetadata: const Value<String>(
            '{'
            '"type":"hibiki-online-manga",'
            '"version":3,"runtime":"interconnect","extensionPackage":"fushi.interconnect",'
            '"sourceId":"library","series":{"key":"canonical-wire"}}',
          ),
        ),
      );
      final int cid = (await adopt(
        'canonical-wire',
        0,
        local: 'comic-uid',
        kind: MediaKind.epub,
      ))!;
      await db.removeFromCollection(cid, MediaKind.epub, 'comic-uid');
      expect(
        (await db.getAllCollectionMemberTombstones()).single.entryKey,
        'canonical-wire',
      );
      expect(await db.resolveEpubBookKeyByUid('comic-uid'), 'local-hash');
      expect(
        await adopt(
          'canonical-wire',
          0,
          local: 'comic-uid',
          kind: MediaKind.epub,
        ),
        isNull,
      );
    },
  );
  test(
    'persisted aliases keep first canonical identity and cannot steal live books',
    () async {
      for (final String uid in <String>['a', 'b']) {
        await db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: 'key-$uid',
            uid: Value<String>(uid),
            title: uid,
            epubPath: '/$uid.epub',
            extractDir: rootRegistry.toStored('/$uid'),
            chapterCount: 1,
            chaptersJson: '[]',
            importedAt: 1,
          ),
        );
      }
      await db.setCollectionBookAlias('a', 'wire');
      await db.setCollectionBookAlias('a', 'different');
      await db.setCollectionBookAlias('b', 'wire');
      await db.setCollectionBookAlias('missing', 'ghost');
      expect(await db.getCollectionBookAliases(), <String, String>{
        'wire': 'a',
      });
      final int cid = (await adopt(
        'wire',
        0,
        local: 'a',
        kind: MediaKind.epub,
      ))!;
      await db.removeFromCollection(cid, MediaKind.epub, 'a');
      expect(
        (await db.getAllCollectionMemberTombstones()).single.entryKey,
        'wire',
      );
      await db.deleteEpubBook('key-a');
      expect(await db.getCollectionBookAliases(), isEmpty);
      expect(
        await db.customSelect('SELECT * FROM collection_book_aliases').get(),
        isEmpty,
      );
      await db.setCollectionBookAlias('b', 'wire');
      expect(await db.getCollectionBookAliases(), <String, String>{
        'wire': 'b',
      });
    },
  );
  test(
    'stale aliases are hidden and reclaimed without stealing valid identities',
    () async {
      await db.customStatement(
        "INSERT INTO collection_book_aliases(local_uid, remote_key) VALUES ('gone', 'wire')",
      );
      expect(await db.getCollectionBookAliases(), isEmpty);
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'new-book',
          uid: const Value<String>('new-uid'),
          title: 'New',
          epubPath: '/new.epub',
          extractDir: rootRegistry.toStored('/new'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
      await Future.wait(
        List<Future<void>>.generate(
          4,
          (int _) => db.setCollectionBookAlias('new-uid', 'wire'),
        ),
      );
      expect(await db.getCollectionBookAliases(), <String, String>{
        'wire': 'new-uid',
      });
    },
  );

  // BUG-5016：用户显式加入 / 下载 = 撤销合集删除；成员级墓碑仍拦。
  test('userIntent clears the collection deletion tombstone and recreates '
      'the collection', () async {
    await db.upsertCollectionMemberTombstone(
      collectionName: 'Series',
      deletedAt: 1,
      collectionType: 'collection',
      mediaType: FushiDatabase.collectionTombstoneSentinel,
      entryKey: FushiDatabase.collectionTombstoneSentinel,
    );
    expect(await adopt('wire', 0, local: 'local'), isNull);
    final int? id = await db.adoptRemoteCollectionMember(
      name: 'Series',
      collectionType: 'collection',
      mediaType: MediaKind.video,
      remoteEntryKey: 'wire',
      sortIndex: 0,
      localEntryKey: 'local',
      userIntent: true,
    );
    expect(id, isNotNull);
    expect(
      await db.hasCollectionDeletionTombstone('Series', 'collection'),
      isFalse,
    );
    expect(
      (await db.getCollectionItems(
        id!,
      )).map((MediaCollectionItemRow r) => r.entryKey),
      <String>['local'],
    );
    // 墓碑清掉后被动收养也照常归进来。
    expect(await adopt('other', 1, local: 'other'), id);
  });

  test('userIntent still respects a member removal tombstone', () async {
    await db.upsertCollectionMemberTombstone(
      collectionName: 'Series',
      deletedAt: 1,
      collectionType: 'collection',
      mediaType: 'video',
      entryKey: 'local',
    );
    final int? id = await db.adoptRemoteCollectionMember(
      name: 'Series',
      collectionType: 'collection',
      mediaType: MediaKind.video,
      remoteEntryKey: 'wire',
      sortIndex: 0,
      localEntryKey: 'local',
      userIntent: true,
    );
    expect(id, isNull);
    expect(await db.getAllMediaCollections(), isEmpty);
  });

  group('BUG-5518 organizerRemovedKeys', () {
    Future<int?> adoptSeries(
      String key, {
      bool userIntent = false,
      Map<String, int> organizerRemovedKeys = const <String, int>{},
    }) => db.adoptRemoteCollectionMember(
      name: 'Series',
      collectionType: 'playlist',
      mediaType: MediaKind.video,
      remoteEntryKey: key,
      sortIndex: 1,
      localEntryKey: key,
      userIntent: userIntent,
      organizerRemovedKeys: organizerRemovedKeys,
    );

    test('只在 userIntent 时清，且只清列出的键', () async {
      final int cid = (await adoptSeries('ep1'))!;
      await adoptSeries('ep2');
      await adoptSeries('ep3');
      for (final String k in <String>['ep1', 'ep2']) {
        await db.removeFromCollectionAutomatically(
          cid,
          MediaKind.video.dbValue,
          k,
        );
      }
      await db.removeFromCollection(cid, MediaKind.video, 'ep3');
      final int runEnd = DateTime.now().millisecondsSinceEpoch;

      // 被动收养：不清。
      expect(
        await adoptSeries(
          'ep1',
          organizerRemovedKeys: <String, int>{'ep1': runEnd},
        ),
        isNull,
      );
      // 用户意图：清列出的 AI 移出墓碑，用户自己移出的 ep3 仍拦。
      for (final String k in <String>['ep1', 'ep2', 'ep3']) {
        await adoptSeries(
          k,
          userIntent: true,
          organizerRemovedKeys: <String, int>{'ep1': runEnd, 'ep2': runEnd},
        );
      }
      final MediaCollectionRow c = (await db.getMediaCollectionByNaturalKey(
        'Series',
        'playlist',
      ))!;
      expect(
        (await db.getCollectionItems(
          c.id,
        )).map((MediaCollectionItemRow r) => r.entryKey).toSet(),
        <String>{'ep1', 'ep2'},
      );
      expect(
        await db.collectionMemberTombstoneKeysFor('Series', 'playlist'),
        contains(isA<String>().having((String k) => k, 'key', endsWith('ep3'))),
      );
    });

    test('只清不晚于运行结束的墓碑：用户之后亲手移出的照常拦', () async {
      final int cid = (await adoptSeries('ep1'))!;
      await adoptSeries('ep2');
      await db.removeFromCollectionAutomatically(
        cid,
        MediaKind.video.dbValue,
        'ep2',
      );
      // AI 那次运行在用户亲手加回 + 移出之前结束。
      final int runEnd = DateTime.now().millisecondsSinceEpoch;
      await db.addToCollection(cid, MediaKind.video, 'ep2');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.removeFromCollection(cid, MediaKind.video, 'ep2');

      expect(
        await adoptSeries(
          'ep2',
          userIntent: true,
          organizerRemovedKeys: <String, int>{'ep2': runEnd},
        ),
        isNull,
      );
      expect(
        await db.collectionMemberTombstoneKeysFor('Series', 'playlist'),
        contains(isA<String>().having((String k) => k, 'key', endsWith('ep2'))),
      );
    });
  });

  group('BUG-5468 pinMember', () {
    Future<int?> adoptSeries(String key, {bool pinMember = false}) =>
        db.adoptRemoteCollectionMember(
          name: 'Series',
          collectionType: 'playlist',
          mediaType: MediaKind.video,
          remoteEntryKey: key,
          sortIndex: 1,
          localEntryKey: key,
          pinMember: pinMember,
        );

    test('钉住新成员，也补钉已在的成员', () async {
      final int cid = (await adoptSeries('ep1'))!;
      expect((await db.getCollectionItems(cid)).single.pinnedByUser, isFalse);
      await adoptSeries('ep1', pinMember: true);
      await adoptSeries('ep2', pinMember: true);
      expect(
        (await db.getCollectionItems(
          cid,
        )).map((MediaCollectionItemRow r) => r.pinnedByUser),
        <bool>[true, true],
      );
    });
  });
}
