import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show AudiobookRepository, AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/remote_collection_adoption_service.dart';

void main() {
  late FushiDatabase db;
  late RemoteCollectionAdoptionService service;
  const RemoteCollectionMembership collection = RemoteCollectionMembership(
    collectionName: 'Series',
    collectionType: 'playlist',
    sortIndex: 5,
  );
  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    service = RemoteCollectionAdoptionService(db);
  });
  tearDown(() => db.close());
  Future<EpubBookRow> insertBook(String key, {bool online = false}) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: 'book.epub',
        extractDir: rootRegistry.toStored('/tmp/$key'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        sourceMetadata: online
            ? Value(
                jsonEncode({
                  'type': 'hibiki-online-manga',
                  'version': 3,
                  'runtime': 'interconnect',
                  'extensionPackage': 'fushi.interconnect',
                  'sourceId': 'library',
                  'series': {'key': 'remote'},
                }),
              )
            : const Value.absent(),
      ),
    );
    return (await db.getEpubBook(key))!;
  }

  test(
    'video directory and repeated download use the stable video ID',
    () async {
      const RemoteVideoInfo video = RemoteVideoInfo(
        id: 'video-id',
        title: 'Video',
        collection: collection,
      );
      await service.adoptVideo(video);
      await service.adoptVideo(video);
      expect((await db.getAllCollectionItems()).single.entryKey, video.id);
    },
  );
  test('整份视频清单批量收养：与逐条同一结果，无归属的跳过，第二轮零写入', () async {
    const List<RemoteVideoInfo> videos = <RemoteVideoInfo>[
      RemoteVideoInfo(id: 'ep-2', title: 'Ep 2', collection: collection),
      RemoteVideoInfo(id: 'loose', title: 'Loose'),
      RemoteVideoInfo(
        id: 'ep-1',
        title: 'Ep 1',
        collection: RemoteCollectionMembership(
          collectionName: 'Series',
          collectionType: 'playlist',
          sortIndex: 1,
        ),
      ),
    ];
    expect(await service.adoptVideos(videos), 2);
    final List<MediaCollectionItemRow> rows = await db.getAllCollectionItems();
    expect(rows.map((MediaCollectionItemRow r) => r.entryKey).toSet(), <String>{
      'ep-1',
      'ep-2',
    });
    expect(await service.adoptVideos(videos), 0);
    expect(await db.getAllCollectionItems(), hasLength(2));
  });
  test('BUG-3443 同类：无合集归属的下载书也记下落地键与对端键的对应，'
      '删除墓碑据此写对端键 / 把对端墓碑换算回本机', () async {
    const RemoteBookInfo book = RemoteBookInfo(
      title: '吾輩は猫である',
      bookKey: '吾輩は猫である(2)',
      hasContent: true,
    );
    final EpubBookRow row = await insertBook('吾輩は猫である');
    // 目录刷新（无 localBook）不建立对应：按对端键反查本来就查不到本机行。
    await service.adoptBook(book);
    expect(await db.getCollectionBookAliases(), isEmpty);
    await service.adoptBook(book, localBook: row);
    expect(await db.getAllCollectionItems(), isEmpty);
    expect(await db.syncDeletionBookKeyOf('吾輩は猫である'), '吾輩は猫である(2)');
    expect(await db.getPeerToLocalBookKeys(), <String, String>{
      '吾輩は猫である(2)': '吾輩は猫である',
    });
    // 没有对应的书照旧写本机键。
    await insertBook('Kokoro');
    expect(await db.syncDeletionBookKeyOf('Kokoro'), 'Kokoro');
  });
  test('BUG-3429：删了又重新下载（落地键≠对端键）撤销那条对端键墓碑；'
      '目录刷新不算重新入库、不碰墓碑', () async {
    const RemoteBookInfo book = RemoteBookInfo(
      title: '吾輩は猫である',
      bookKey: '吾輩は猫である(2)',
      hasContent: true,
    );
    Future<Set<String>> pendingBookTombstones() async => <String>{
      for (final SyncDeletionTombstoneRow r
          in await db.getSyncDeletionTombstonesOfType(
            SyncTombstoneKind.book.dbValue,
          ))
        r.itemKey,
    };
    // 上一次「从所有设备删除」写下的对端键墓碑（还没推给 host）+ 一条无关的。
    await db.writeSyncDeletionTombstone(
      SyncTombstoneKind.book.dbValue,
      '吾輩は猫である(2)',
      100,
    );
    await db.writeSyncDeletionTombstone(
      SyncTombstoneKind.book.dbValue,
      'Other',
      100,
    );
    final EpubBookRow row = await insertBook('吾輩は猫である');

    await service.adoptBook(book);
    expect(await pendingBookTombstones(), <String>{
      '吾輩は猫である(2)',
      'Other',
    }, reason: '目录刷新没有重新入库，不得撤销删除');

    await service.adoptBook(book, localBook: row);
    expect(await pendingBookTombstones(), <String>{
      'Other',
    }, reason: '重新下载入库后那条对端键墓碑若留着，下一轮会推给 host 把书删掉');
  });
  test('BUG-3429：重新给落地键≠对端键的书配上有声书，撤销那条对端键有声书墓碑', () async {
    // deleteAudiobook 的尾活会回收持久目录：把文档根钉到临时目录。
    final Directory docs = await Directory.systemTemp.createTemp(
      'fushi-adopt-ab-',
    );
    AudiobookStorage.documentsRootResolver = () async => docs;
    addTearDown(() async {
      AudiobookStorage.documentsRootResolver = null;
      if (await docs.exists()) await docs.delete(recursive: true);
    });
    final EpubBookRow row = await insertBook('Neko');
    await db.setCollectionBookAlias(row.uid, 'Neko(2)');
    final AudiobookRepository audiobooks = AudiobookRepository(db);
    await audiobooks.ensureAudiobook('Neko');
    await audiobooks.deleteAudiobookIdentity(
      audiobookIdForBook('Neko'),
      propagateDeletion: true,
    );
    Future<Set<String>> pending() async => <String>{
      for (final SyncDeletionTombstoneRow r
          in await db.getSyncDeletionTombstonesOfType(
            SyncTombstoneKind.audiobook.dbValue,
          ))
        r.itemKey,
    };
    expect(await pending(), <String>{'Neko(2)'});

    await audiobooks.ensureAudiobook('Neko');
    expect(await pending(), isEmpty);
  });
  for (final String format in ['epub', 'manga']) {
    test(
      '$format placeholder promotes using actual imported row UID',
      () async {
        final RemoteBookInfo book = RemoteBookInfo(
          title: 'Remote',
          bookKey: 'remote',
          hasContent: true,
          format: format,
          collection: collection,
        );
        await service.adoptBook(book);
        expect((await db.getAllCollectionItems()).single.entryKey, 'remote');
        final EpubBookRow row = await insertBook('remote');
        await service.adoptBook(book, localBook: row);
        await service.adoptBook(book);
        expect((await db.getAllCollectionItems()).single.entryKey, row.uid);
        expect(await db.getAllCollectionMemberTombstones(), isEmpty);
      },
    );
  }
  test(
    'online manga refresh heals existing hashed orphan and never recreates placeholder',
    () async {
      final EpubBookRow row = await insertBook('local-hash', online: true);
      const RemoteBookInfo book = RemoteBookInfo(
        title: 'Remote',
        bookKey: 'remote',
        hasContent: false,
        hasMangaChapters: true,
        format: 'manga',
        collection: collection,
      );
      await service.adoptBook(book);
      await service.adoptBook(book);
      expect((await db.getAllCollectionItems()).single.entryKey, row.uid);
    },
  );
  test(
    'missing membership is a no-op and never removes other relationships',
    () async {
      final EpubBookRow row = await insertBook('remote');
      final int other = await db.createMediaCollection('Other');
      await db.addToCollection(other, MediaKind.epub, row.uid);
      await service.adoptBook(
        const RemoteBookInfo(
          title: 'Remote',
          bookKey: 'remote',
          hasContent: true,
        ),
      );
      expect((await db.getAllCollectionItems()).single.collectionId, other);
    },
  );
  test(
    'different imported key remains promoted after refresh and full sync',
    () async {
      const RemoteBookInfo book = RemoteBookInfo(
        title: 'Remote',
        bookKey: 'remote',
        hasContent: true,
        collection: collection,
      );
      await service.adoptBook(book);
      final EpubBookRow row = await insertBook('actual-imported-key');
      await service.adoptBook(book, localBook: row);
      await service.adoptBook(book);
      expect((await db.getAllCollectionItems()).single.entryKey, row.uid);
      final CollectionManifest local = await loadLocalCollectionManifest(db);
      expect(local.collections.single.members.single.entryKey, 'remote');
      await applyCollectionLocalChanges(
        db,
        CollectionLocalChanges(local.collections),
      );
      expect((await db.getAllCollectionItems()).single.entryKey, row.uid);
      await db.removeFromCollection(
        (await db.getAllMediaCollections()).single.id,
        MediaKind.epub,
        row.uid,
      );
      await service.adoptBook(book);
      expect(await db.getAllCollectionItems(), isEmpty);
      expect(
        (await db.getAllCollectionMemberTombstones()).single.entryKey,
        'remote',
      );
    },
  );
}
