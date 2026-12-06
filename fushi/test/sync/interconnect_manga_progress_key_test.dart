/// BUG-5352：经互联收进本机的漫画行，书级进度要用**对端键**读写 host。
///
/// 真 [FushiSyncServer] + [LocalLibraryHostService] + 真 [InterconnectSyncBackend]：
/// host 上是一本单卷漫画（bookKey = 对端键），client 上是经
/// [InterconnectMangaCatalog.entryFor] 收下的书架行（bookKey = `interconnect-…`）。
/// 修复前进度读写都拿本机键，host 永远回空、推上去判 missing。
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/sync/interconnect_book_progress_sync.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';
import '../support/app_host_test_assembly.dart';

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

const String _peerKey = 'mihon-573c-peer-volume';

Future<EpubBookRow> _seedHostVolume(FushiDatabase db) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: _peerKey,
      title: 'Peer volume',
      epubPath: '',
      extractDir: rootRegistry.toStored('/tmp/$_peerKey'),
      chapterCount: 0,
      chaptersJson: '[]',
      importedAt: 1,
      format: const Value<String>('manga'),
    ),
  );
  return (await db.getEpubBook(_peerKey))!;
}

/// client 收下对端 [_peerKey] 后的书架行（与 `addOnlineMangaShelfRow` 同一份身份推导）。
Future<EpubBookRow> _seedClientShelfRow(
  FushiDatabase db, {
  required bool chaptered,
}) async {
  final OnlineMangaLibraryEntry entry = InterconnectMangaCatalog.entryFor(
    RemoteBookInfo(
      title: 'Peer volume',
      hasContent: false,
      bookKey: _peerKey,
      format: 'manga',
      hasMangaContent: !chaptered,
      hasMangaChapters: chaptered,
    ),
  );
  final String localKey = InterconnectMangaCatalog.localBookKeyFor(_peerKey);
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: localKey,
      title: 'Peer volume',
      epubPath: '',
      extractDir: null,
      chapterCount: 0,
      chaptersJson: '[]',
      importedAt: 1,
      format: const Value<String>('manga'),
      sourceMetadata: Value<String?>(entry.encode()),
    ),
  );
  return (await db.getEpubBook(localKey))!;
}

/// 书级进度写入：单卷漫画落它唯一那一章的章状态（host 本地卷 = `fushi:volume`，client
/// 收下的互联单卷 = 对端键），没有第二份书级行（设计 §3.9）。
Future<void> _setPage(FushiDatabase db, EpubBookRow book, int page, int at) =>
    db.putBookPosition(
      BookPosition(
        bookUid: book.uid,
        sectionIndex: page,
        normCharOffset: 0,
        charOffset: 0,
        updatedAt: at,
      ),
    );

void main() {
  late Directory work;
  late FushiSyncServer server;
  late FushiDatabase hostDb;
  late LocalLibraryHostService host;
  late FushiDatabase clientDb;
  late InterconnectSyncBackend backend;
  const String token = 'interconnect-manga-progress-key';

  setUp(() async {
    work = await Directory.systemTemp.createTemp('ic_manga_progress_key_');
    hostDb = _memDb();
    host = partialLibraryHost(
      database: () => hostDb,
      dictionaryResourceRoot: Directory(work.path),
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
    );
    server = partialSyncServer(
      syncDataDir: p.join(work.path, 'server_data'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: host,
    );
    await server.start();
    clientDb = _memDb();
    final SyncRepository repo = SyncRepository(clientDb);
    await repo.setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(url: 'http://127.0.0.1:${server.port}', enabled: true),
    ]);
    await repo.applyManualFushiClientToken(token);
    backend = InterconnectSyncBackend.withProbe(
      (String u, String t) async => true,
    );
    await backend.restoreAuth(repo);
    await backend.authenticate(repo: repo);
  });

  tearDown(() async {
    await server.stop();
    await hostDb.close();
    await clientDb.close();
    if (work.existsSync()) await work.delete(recursive: true);
  });

  InterconnectBookProgressSync newSync() =>
      InterconnectBookProgressSync(db: clientDb, backend: backend);

  test('单卷互联漫画：host 读到第 44 页 → client 拉到本机，章级进度也落到同一页', () async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final EpubBookRow hostBook = await _seedHostVolume(hostDb);
    await _setPage(hostDb, hostBook, 43, now - 1000);
    final EpubBookRow book = await _seedClientShelfRow(
      clientDb,
      chaptered: false,
    );
    expect(book.bookKey, isNot(_peerKey));
    expect(InterconnectBookProgressSync.hostBookKeyOf(book), _peerKey);

    final InterconnectBookProgressSync sync = newSync();
    final RemoteBookProgress remote = await sync.remoteValue(book);
    expect(remote.sectionIndex, 43);
    expect(remote.updatedAtMs, now - 1000);

    final RegisterSyncStep<RemoteBookProgress> step = await sync.syncOne(
      book,
      remote: remote,
    );
    expect(step.action, RegisterSyncAction.applyRemote);
    expect(step.localChanged, isTrue);
    expect((await clientDb.getBookPosition(book.uid))!.sectionIndex, 43);
    // 单卷的进度只有一份：唯一一章（key = 对端键）的章状态，reader_positions 没有行。
    expect(await clientDb.getReaderPosition(book.uid), isNull);
    final MangaChapterStateRow? chapter = await clientDb.getMangaChapterState(
      bookUid: book.uid,
      chapterKey: InterconnectMangaCatalog.chapterFor(_peerKey).key,
    );
    expect(chapter, isNotNull);
    expect(chapter!.lastPage, 43);
  });

  test('sweep 批量快照按对端键取 host 进度', () async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final EpubBookRow hostBook = await _seedHostVolume(hostDb);
    await _setPage(hostDb, hostBook, 43, now - 1000);
    final EpubBookRow book = await _seedClientShelfRow(
      clientDb,
      chaptered: false,
    );

    final List<Future<RemoteBookProgressRead>> reads = await newSync()
        .readRemoteForSweep(<EpubBookRow>[book]);
    final RemoteBookProgressRead read = await reads.single;
    expect(read.error, isNull);
    expect(read.progress!.sectionIndex, 43);
  });

  test('单卷互联漫画：client 往后读了 → 推给 host 的对端那一行', () async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final EpubBookRow hostBook = await _seedHostVolume(hostDb);
    await _setPage(hostDb, hostBook, 43, now - 5000);
    final EpubBookRow book = await _seedClientShelfRow(
      clientDb,
      chaptered: false,
    );
    final InterconnectBookProgressSync sync = newSync();
    await sync.syncOne(book, remote: await sync.remoteValue(book));

    await _setPage(clientDb, book, 60, now);
    final RegisterSyncStep<RemoteBookProgress> step = await sync.syncOne(
      book,
      remote: await sync.remoteValue(book),
    );

    expect(step.action, RegisterSyncAction.pushLocal);
    expect(step.push, LivePushStatus.confirmed);
    expect((await host.getBookProgress(_peerKey)).sectionIndex, 60);
  });

  // BUG-5358（书级行与章级行两次写之间被本机翻页插队、章级退回旧页）在单表下结构上
  // 不再可能：单卷的书级进度就是那一章的状态，同步落地是对这一行的一次比较后写入。
  test('单卷互联漫画：落地前本机翻了页 → 比较后写入落空，本机新页不被 host 旧页覆盖', () async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final EpubBookRow hostBook = await _seedHostVolume(hostDb);
    await _setPage(hostDb, hostBook, 43, now - 1000);
    final EpubBookRow book = await _seedClientShelfRow(
      clientDb,
      chaptered: false,
    );
    final String chapterKey = InterconnectMangaCatalog.chapterFor(_peerKey).key;
    final InterconnectBookProgressSync sync = newSync();
    final RemoteBookProgress remote = await sync.remoteValue(book);
    final RemoteBookProgress local = await sync.localValue(book);
    expect(
      await sync.decide(book, local: local, remote: remote),
      RegisterSyncAction.applyRemote,
    );

    // 判定与落地之间本机阅读器翻到 0 基第 60 页（写的就是那唯一一章的章状态）。
    await clientDb.saveMangaChapterState(
      bookUid: book.uid,
      chapterKey: chapterKey,
      lastPage: 60,
    );

    expect(await sync.applyRemote(book, remote, local: local), isFalse);
    expect((await clientDb.getBookPosition(book.uid))!.sectionIndex, 60);
    expect(await clientDb.getReaderPosition(book.uid), isNull);
    expect(await sync.baseline(book), isNull, reason: '落空的落地不记基线');
  });

  test('章节式互联漫画：书级位置不带章身份，不参与书级进度同步', () async {
    final EpubBookRow book = await _seedClientShelfRow(
      clientDb,
      chaptered: true,
    );
    expect(InterconnectBookProgressSync.hostBookKeyOf(book), isNull);
    expect(book.progressShape.hasBookLevel, isFalse);
    expect(() => newSync().remoteValue(book), throwsA(isA<ArgumentError>()));
  });

  test('普通书：wire 键就是本机键', () async {
    await clientDb.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'plain-book',
        title: 'plain',
        epubPath: '/tmp/plain.epub',
        extractDir: rootRegistry.toStored('/tmp/plain'),
        chapterCount: 1,
        chaptersJson: '["a"]',
        importedAt: 1,
      ),
    );
    final EpubBookRow book = (await clientDb.getEpubBook('plain-book'))!;
    expect(InterconnectBookProgressSync.hostBookKeyOf(book), 'plain-book');
  });
}
