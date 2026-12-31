// `peer.book.list` / `peer.book.download`：真库 + 真下载管理器 + 真任务表，只换掉网络来源、
// 落盘位置与导入器。
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_remote_book_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi/src/settings/settings_cli_tasks.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/own_library_remote_sources.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_book_download.dart';
import 'package:fushi/src/sync/remote_book_download_receipt.dart';
import 'package:fushi/src/sync/remote_library_cache.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteDownloadCancelled;

class _Client implements RemoteBookClient {
  _Client(this.books, {this.id = 'interconnect'});

  List<RemoteBookInfo> books;
  final String id;
  Object? listError;
  Object? downloadError;
  int lists = 0;

  /// 非 null = 下载停在这里，等它完成或被取消。
  Completer<void>? hold;

  /// 云盘那类来源：收到取消信号不停。
  bool ignoresCancel = false;

  /// 传输已经开始（下载之前要落凭据、建目录，都是真磁盘 IO）。
  final Completer<void> started = Completer<void>();
  RemoteBookProgress progress = RemoteBookProgress.empty;

  @override
  String get remoteLibrarySourceId => id;

  @override
  RemoteBookSourceKind get remoteSourceKind => id == 'interconnect'
      ? RemoteBookSourceKind.interconnect
      : RemoteBookSourceKind.cloud;

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async {
    lists++;
    if (listError case final Object e) {
      Error.throwWithStackTrace(e, StackTrace.current);
    }
    return books;
  }

  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    onProgress?.call(0.5);
    if (!started.isCompleted) started.complete();
    if (hold case final Completer<void> gate) {
      final bool cancelled = await Future.any(<Future<bool>>[
        gate.future.then((_) => false),
        if (cancelSignal != null && !ignoresCancel)
          cancelSignal.then((_) => true),
      ]);
      if (cancelled) throw const RemoteDownloadCancelled();
    }
    if (downloadError case final Object e) {
      Error.throwWithStackTrace(e, StackTrace.current);
    }
    await destination.writeAsString('book');
  }

  @override
  Future<RemoteBookProgress> remoteBookProgress(String bookKey) async =>
      progress;

  @override
  Future<void> putRemoteBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {}
}

const RemoteBookInfo _book = RemoteBookInfo(
  title: 'Kokoro',
  bookKey: 'Kokoro',
  hasContent: true,
);

void main() {
  late Directory dir;
  late FushiDatabase db;
  late InterconnectDownloadManager manager;
  late SettingsCliTaskRegistry tasks;
  late _Client client;
  late List<RemoteBookClient> sources;
  late List<OwnLibraryRemoteSourceFailure> failures;
  late String? overrideTitle;
  late String? reading;
  late Object? importError;
  void Function()? beforeDestination;
  late List<FushiOp> ops;

  /// 往库里插一本内容在盘上的书。
  Future<String> insertBook(String key) async {
    final Directory extract = Directory(p.join(dir.path, 'books', key));
    final File container = File(
      p.join(extract.path, 'META-INF', 'container.xml'),
    );
    await container.create(recursive: true);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: '$key.epub',
        extractDir: rootRegistry.toStored(extract.path),
        chapterCount: 1,
        chaptersJson: '["a"]',
        importedAt: 5,
      ),
    );
    return key;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fushi_remote_book_ops');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    manager = InterconnectDownloadManager();
    tasks = SettingsCliTaskRegistry();
    client = _Client(<RemoteBookInfo>[_book]);
    sources = <RemoteBookClient>[client];
    failures = <OwnLibraryRemoteSourceFailure>[];
    overrideTitle = null;
    reading = null;
    importError = null;
    beforeDestination = null;
    final RemoteLibraryCache cache = RemoteLibraryCache();
    ops = buildRemoteBookOpsFor(
      RemoteBookOpsDeps(
        gates: OpGates.fake(
          moduleOn: (ModuleId _) => true,
          readonly: () => false,
        ),
        database: () => db,
        sources: ({required bool createRootFolder}) async =>
            OwnLibraryRemoteSources<RemoteBookClient>(
              sources: sources,
              failures: failures,
            ),
        cache: () => cache,
        manager: () => manager,
        downloader: () => RemoteBookDownloader(
          db: db,
          manager: manager,
          audiobookRoot: () => dir,
          adoptDisplayTitle:
              ({
                required String bookKey,
                required String title,
                required int updatedAt,
              }) async => overrideTitle = title,
          destination: (_) async {
            beforeDestination?.call();
            return File(p.join(dir.path, 'dl.epub'));
          },
          importer: (File file) async {
            if (importError case final Object e) {
              Error.throwWithStackTrace(e, StackTrace.current);
            }
            return insertBook('Kokoro');
          },
        ),
        receipts: () =>
            RemoteBookDownloadReceipts(Directory(p.join(dir.path, 'receipts'))),
        tasks: () => tasks,
        customization: (_) => <Object?>[overrideTitle],
        clearCustomization: (_) async => overrideTitle = null,
        readingBookKey: () => reading,
        refreshShelf: () {},
      ),
    );
  });

  tearDown(() async {
    manager.dispose();
    await db.close();
    await dir.delete(recursive: true);
  });

  FushiOp op(OpSpec spec) => ops.singleWhere((FushiOp o) => o.id == spec.id);

  Future<Map<String, Object?>> call(
    OpSpec spec, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) async =>
      (await OpInvoker(OpCatalog(ops)).invoke(spec.id, args)).result!
          as Map<String, Object?>;

  Matcher fails(int status, [String? code]) => throwsA(
    isA<CtlFailure>()
        .having((CtlFailure f) => f.status, 'status', status)
        .having((CtlFailure f) => f.code, 'code', code ?? anything),
  );

  /// 起一次下载，返回它的任务与撤销载荷。
  Future<(SettingsCliTask, Map<String, Object?>)> start([
    String id = 'Kokoro',
  ]) async {
    final OpInvocation result = await OpInvoker(OpCatalog(ops)).invoke(
      RemoteBookOps.download.id,
      <String, Object?>{'id': id},
      captureUndo: true,
    );
    final Map<Object?, Object?> data = result.result! as Map<Object?, Object?>;
    return (tasks.byId(data['id']! as String)!, result.undo!.storagePayload);
  }

  Future<OpUndoStatus> undo(Map<String, Object?> payload) async =>
      (await OpCatalog(
        ops,
      )['peer.book.download']!.undo!.revert(payload)).status;

  test('列书：各来源的书、能不能下、本机有没有；一个来源连不上不拖累另一个', () async {
    await insertBook('Local');
    client.books = <RemoteBookInfo>[
      _book,
      const RemoteBookInfo(title: 'Local', hasContent: true),
      const RemoteBookInfo(title: 'Empty', hasContent: false),
      const RemoteBookInfo(
        title: 'Online',
        hasContent: false,
        format: 'manga',
        hasMangaChapters: true,
      ),
      const RemoteBookInfo(title: 'Secret', hasContent: true, locked: true),
    ];
    sources.add(
      _Client(const <RemoteBookInfo>[], id: 'cloud:webDav')
        ..listError = const SocketException('token=abc123 refused'),
    );
    final Map<String, Object?> data = await call(RemoteBookOps.list);
    final List<Map<Object?, Object?>> books = <Map<Object?, Object?>>[
      ...(data['books']! as List<Object?>).cast<Map<Object?, Object?>>(),
    ];
    Map<Object?, Object?> row(String id) =>
        books.singleWhere((Map<Object?, Object?> b) => b['id'] == id);
    expect(row('Kokoro')['unavailable'], isNull);
    expect(row('Kokoro')['localKey'], isNull);
    expect(row('Local')['localKey'], 'book:Local');
    expect(row('Empty')['unavailable'], isNotNull);
    expect(row('Online')['unavailable'], isNotNull);
    expect(books.map((Map<Object?, Object?> b) => b['id']), hasLength(4));
    final List<Object?> listed = data['sources']! as List<Object?>;
    expect((listed.first! as Map<Object?, Object?>)['error'], isNull);
    // 对端上锁的那本不在列表里，数目也不带上它。
    expect((listed.first! as Map<Object?, Object?>)['books'], 4);
    expect((listed.last! as Map<Object?, Object?>)['error'], isNotNull);
    expect('$data', isNot(contains('abc123')));
  });

  test('下载：任务到终态，书入库，进度与任务挂在下载管理器上', () async {
    client.progress = const RemoteBookProgress(
      sectionIndex: 0,
      normCharOffset: 100,
      charOffset: -1,
      updatedAtMs: 1000,
    );
    client.hold = Completer<void>();
    final (SettingsCliTask task, _) = await start();
    await client.started.future;
    final String managed = InterconnectDownloadManager.bookTaskId('Kokoro');
    expect(manager.isRunning(managed), isTrue);
    expect(task.progress, 0.5);
    client.hold!.complete();
    await task.whenDone;
    expect(task.status, SettingsCliTaskStatus.done, reason: '${task.error}');
    expect(task.toJson()['detail'], containsPair('key', 'book:Kokoro'));
    expect(await db.getEpubBook('Kokoro'), isNotNull);
    expect(
      (await op(RemoteBookOps.download).taskStatus!(task.id.value)).succeeded,
      isTrue,
    );
  });

  test('失败码：没有来源 / 来源不存在 / 连不上 / 书不存在 / 没内容 / 本机已有', () async {
    Future<void> expectFails(
      Matcher matcher, {
      String id = 'Kokoro',
      String? source,
    }) => expectLater(
      call(RemoteBookOps.download, <String, Object?>{
        'id': id,
        'source': ?source,
      }),
      matcher,
    );

    await expectLater(call(RemoteBookOps.download), fails(400));
    await expectFails(fails(404), source: 'cloud:ftp');
    // 清单里没有的，强制重取一次再下结论。
    await expectFails(fails(404), id: 'nope');
    expect(client.lists, 2);
    client.books = <RemoteBookInfo>[
      const RemoteBookInfo(title: 'Empty', hasContent: false),
      const RemoteBookInfo(title: 'New', hasContent: true),
    ];
    await expectFails(fails(422, 'remote_book_unavailable'), id: 'Empty');
    await insertBook('New');
    await expectFails(fails(409, 'remote_book_already_local'), id: 'New');
    client.listError = const SocketException('down');
    await expectFails(fails(409, 'remote_book_source_unreachable'), id: 'gone');
    sources = <RemoteBookClient>[];
    await expectFails(fails(409, 'remote_book_no_source'));
    // 来源解析本身出错时不能说「没有来源」。
    failures = <OwnLibraryRemoteSourceFailure>[
      (error: const SocketException('down'), stack: StackTrace.empty),
    ];
    await expectFails(fails(409, 'remote_book_source_unreachable'));
    expect(tasks.tasks, isEmpty);
  });

  test('只按书名对上的本机书上锁：清单与下载都当作对端没有这本', () async {
    addTearDown(MediaLockSession.instance.resetForTest);
    await insertBook('Secret');
    client.books = <RemoteBookInfo>[
      const RemoteBookInfo(
        title: 'Secret',
        bookKey: 'other-key',
        hasContent: true,
      ),
    ];
    await db.setMediaLocked(TagHostKind.epub, 'Secret', true);
    final Map<String, Object?> listed = await call(RemoteBookOps.list);
    expect(listed['books'], isEmpty);
    expect(
      (listed['sources']! as List<Object?>).single,
      containsPair('books', 0),
    );
    final Map<String, Object?> args = <String, Object?>{'id': 'other-key'};
    await expectLater(call(RemoteBookOps.download, args), fails(404));
    MediaLockSession.instance.unlock();
    await expectLater(
      call(RemoteBookOps.download, args),
      fails(409, 'remote_book_already_local'),
    );
  });

  test('已在下载：再起拒绝；没结束不能撤销；取消后没有入库，撤销无事可做', () async {
    client.hold = Completer<void>();
    final (SettingsCliTask task, Map<String, Object?> payload) = await start();
    await expectLater(
      call(RemoteBookOps.download, <String, Object?>{'id': 'Kokoro'}),
      fails(409, 'remote_book_downloading'),
    );
    await client.started.future;
    expect(await undo(payload), OpUndoStatus.failed);
    expect(task.cancellable, isTrue);
    tasks.cancel(task);
    await task.whenDone;
    expect(task.status, SettingsCliTaskStatus.cancelled);
    expect(await db.getEpubBook('Kokoro'), isNull);
    expect(await undo(payload), OpUndoStatus.done);
  });

  test('云盘来源不认取消、被掐断后抛网络错误：任务记成取消，不是失败', () async {
    client.ignoresCancel = true;
    client.hold = Completer<void>();
    client.downloadError = const SocketException('connection closed');
    final (SettingsCliTask task, _) = await start();
    await client.started.future;
    tasks.cancel(task);
    client.hold!.complete();
    await task.whenDone;
    expect(task.status, SettingsCliTaskStatus.cancelled);
    expect(task.error, isNull);
  });

  test('起任务的空档里书架先下了同一本：任务报失败，不冒充下完', () async {
    client.hold = Completer<void>();
    final Completer<void> shelfDone = Completer<void>();
    // 凭据落盘与建目录之后、登记进管理器之前，书架起了同一本。
    beforeDestination = () {
      beforeDestination = null;
      unawaited(
        manager
            .startBookDownload(
              downloadId: 'Kokoro',
              title: 'Kokoro',
              dest: File(p.join(dir.path, 'shelf.epub')),
              run: (File _, {void Function(double)? onProgress}) =>
                  shelfDone.future,
            )
            .then((_) {}),
      );
    };
    final (SettingsCliTask task, Map<String, Object?> payload) = await start();
    await task.whenDone;
    expect(task.status, SettingsCliTaskStatus.failed);
    expect(task.error, contains('已经在别处开始下载'));
    expect(task.toJson()['detail'], isNot(contains('key')));
    expect(await undo(payload), OpUndoStatus.done);
    shelfDone.complete();
  });

  test('下载 / 导入失败：任务以错误收尾，撤销无事可做', () async {
    client.downloadError = const SocketException('reset');
    final (SettingsCliTask first, _) = await start();
    await first.whenDone;
    expect(first.status, SettingsCliTaskStatus.failed);
    expect(first.error, isNotEmpty);

    client.downloadError = null;
    importError = const FormatException('not an epub');
    final (SettingsCliTask second, Map<String, Object?> payload) =
        await start();
    await second.whenDone;
    expect(second.status, SettingsCliTaskStatus.failed);
    expect(await undo(payload), OpUndoStatus.done);
  });

  group('撤销', () {
    Future<Map<String, Object?>> downloaded() async {
      final (SettingsCliTask task, Map<String, Object?> payload) =
          await start();
      await task.whenDone;
      expect(task.status, SettingsCliTaskStatus.done, reason: '${task.error}');
      return payload;
    }

    test('没动过：删掉新建的书，对端带来的进度不算用过', () async {
      client.progress = const RemoteBookProgress(
        sectionIndex: 0,
        normCharOffset: 100,
        charOffset: -1,
        updatedAtMs: 1000,
      );
      final Map<String, Object?> payload = await downloaded();
      expect(await undo(payload), OpUndoStatus.done);
      expect(await db.getEpubBook('Kokoro'), isNull);
      // 已经删了，再撤一次不是「又删了一本」。
      expect(await undo(payload), OpUndoStatus.superseded);
    });

    test('撤销后重新下载的同名书不归上一次管', () async {
      final Map<String, Object?> first = await downloaded();
      await undo(first);
      await downloaded();
      expect(await undo(first), OpUndoStatus.superseded);
      expect(await db.getEpubBook('Kokoro'), isNotNull);
    });

    test('读过 / 打了标签 / 改了名 / 正开着：整本留下', () async {
      final Map<String, Object?> payload = await downloaded();
      reading = 'Kokoro';
      expect(await undo(payload), OpUndoStatus.superseded);
      reading = null;
      overrideTitle = 'mine';
      expect(await undo(payload), OpUndoStatus.superseded);
      overrideTitle = null;
      final String uid = (await db.getEpubBook('Kokoro'))!.uid;
      await ReaderProgressStore(db).commit(
        AdoptedProgressWrite(
          bookUid: uid,
          sectionIndex: 0,
          normCharOffset: 500,
          charAnchor: ReaderCharAnchor.none,
          sourceStamp: 2000,
          guard: const SourceNewer(),
        ),
      );
      expect(await undo(payload), OpUndoStatus.superseded);
      expect(await db.getEpubBook('Kokoro'), isNotNull);
    });

    test('落到本机原有的那一行：不删', () async {
      // 行还在、内容文件没了的书允许重新下载；导入复用原行。
      await insertBook('Kokoro');
      await Directory(p.join(dir.path, 'books')).delete(recursive: true);
      ops = buildRemoteBookOpsFor(
        RemoteBookOpsDeps(
          gates: OpGates.fake(
            moduleOn: (ModuleId _) => true,
            readonly: () => false,
          ),
          database: () => db,
          sources: ({required bool createRootFolder}) async =>
              OwnLibraryRemoteSources<RemoteBookClient>(
                sources: sources,
                failures: failures,
              ),
          cache: RemoteLibraryCache.new,
          manager: () => manager,
          downloader: () => RemoteBookDownloader(
            db: db,
            manager: manager,
            audiobookRoot: () => dir,
            adoptDisplayTitle:
                ({
                  required String bookKey,
                  required String title,
                  required int updatedAt,
                }) async {},
            destination: (_) async => File(p.join(dir.path, 'dl.epub')),
            importer: (_) async => 'Kokoro',
          ),
          receipts: () => RemoteBookDownloadReceipts(
            Directory(p.join(dir.path, 'receipts')),
          ),
          tasks: () => tasks,
          customization: (_) => const <Object?>[],
          clearCustomization: (_) async {},
          readingBookKey: () => null,
          refreshShelf: () {},
        ),
      );
      final Map<String, Object?> payload = await downloaded();
      expect(await undo(payload), OpUndoStatus.superseded);
      expect(await db.getEpubBook('Kokoro'), isNotNull);
    });

    test('凭据没收尾（app 中途退出）或已不在：不删', () async {
      final RemoteBookDownloadReceipts receipts = RemoteBookDownloadReceipts(
        Directory(p.join(dir.path, 'receipts')),
      );
      final String key = await insertBook('Kokoro');
      final String uid = (await db.getEpubBook(key))!.uid;
      await receipts.write(
        'gone-1',
        RemoteBookDownloadReceipt(
          finished: false,
          landing: (bookKey: key, uid: uid, created: true),
        ),
      );
      expect(
        await undo(<String, Object?>{'runId': 'gone-1', 'bookId': key}),
        OpUndoStatus.superseded,
      );
      expect(
        await undo(<String, Object?>{'runId': 'gone-2', 'bookId': key}),
        OpUndoStatus.superseded,
      );
      expect(await db.getEpubBook(key), isNotNull);
    });
  });
}
