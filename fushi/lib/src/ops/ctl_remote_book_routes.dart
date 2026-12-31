import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';

import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart' show redactCtlSecrets;
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_manage_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_task_status.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/settings/settings_cli_tasks.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/hidden_remote_books.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/own_library_remote_sources.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_book_download.dart';
import 'package:fushi/src/sync/remote_book_download_receipt.dart';
import 'package:fushi/src/sync/remote_library_cache.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteDownloadCancelled;
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 远端书库列书 / 下载一本的操作实现（声明见 [RemoteBookOps]）。下载走书架页同一个
/// [RemoteBookDownloader]，任务挂在 app 级 [InterconnectDownloadManager] 上，界面的
/// 后台任务与书架卡片看得到它；对外另登记一条 [SettingsCliTaskRegistry] 任务，
/// `fushi_cli task get|cancel` 直接能用。
List<FushiOp> buildRemoteBookOps(OpContext context) =>
    buildRemoteBookOpsFor(RemoteBookOpsDeps.of(context));

/// 实现用到的依赖（测试换成假件）。
class RemoteBookOpsDeps {
  const RemoteBookOpsDeps({
    required this.gates,
    required this.database,
    required this.sources,
    required this.cache,
    required this.manager,
    required this.downloader,
    required this.receipts,
    required this.tasks,
    required this.customization,
    required this.clearCustomization,
    required this.readingBookKey,
    required this.refreshShelf,
  });

  factory RemoteBookOpsDeps.of(OpContext context) {
    InterconnectDownloadManager manager() =>
        context.ref.read(interconnectDownloadManagerProvider);
    ReaderFushiSource source() => ReaderFushiSource.instance;
    return RemoteBookOpsDeps(
      gates: context.gates,
      database: () => context.appModel.database,
      sources: ({required bool createRootFolder}) =>
          resolveShelfRemoteBookSources(
            context.appModel.database,
            createRootFolder: createRootFolder,
          ),
      cache: () => context.ref.read(remoteLibraryCacheProvider),
      manager: manager,
      downloader: () => RemoteBookDownloader(
        db: context.appModel.database,
        manager: manager(),
        audiobookRoot: () => Directory(
          EngineStorageArea.audiobooks.pathUnder(
            context.appModel.appDirectory.path,
          ),
        ),
        adoptDisplayTitle: source().adoptBookDisplayTitle,
      ),
      receipts: () => RemoteBookDownloadReceipts(
        Directory(
          AppStorageArea.remoteBookUndo.pathUnder(
            context.appModel.databaseDirectory.path,
          ),
        ),
      ),
      tasks: () => SettingsCliTaskRegistry.instance,
      customization: (String bookKey) {
        final MediaItem item = source().overrideTitleMediaItemForBookKey(
          bookKey,
        );
        final File? cover = source().resolveOverrideThumbnailFile(
          appModel: context.appModel,
          item: item,
        );
        return <Object?>[
          source().overrideTitleForBookKey(bookKey),
          cover?.lastModifiedSync().millisecondsSinceEpoch,
        ];
      },
      clearCustomization: (String bookKey) => source().clearOverrideTitle(
        source().overrideTitleMediaItemForBookKey(bookKey),
      ),
      readingBookKey: () =>
          readerSessionRemotes.current.value?.snapshot()?.bookKey,
      refreshShelf: () => refreshLibraryShelf(context, tags: true),
    );
  }

  final OpGates gates;
  final FushiDatabase Function() database;

  /// 当前能用的远端来源（互联优先）。[createRootFolder] = 允许在云盘上建同步根，
  /// 只读的列表不许。
  final Future<OwnLibraryRemoteSources<RemoteBookClient>> Function({
    required bool createRootFolder,
  })
  sources;
  final RemoteLibraryCache Function() cache;
  final InterconnectDownloadManager Function() manager;
  final RemoteBookDownloader Function() downloader;
  final RemoteBookDownloadReceipts Function() receipts;
  final SettingsCliTaskRegistry Function() tasks;

  /// 用户给这本书设的、不在书行里的东西（自定义书名 / 封面），撤销时比对。
  final List<Object?> Function(String bookKey) customization;

  /// 撤销删书之后清掉下载时收养的自定义书名。
  final Future<void> Function(String bookKey) clearCustomization;

  /// 正开着的阅读器里的书。
  final String? Function() readingBookKey;
  final void Function() refreshShelf;
}

/// 任务种类（`fushi_cli task ls --kind`）。
const String kRemoteBookDownloadTaskKind = 'peer-book-download';

List<FushiOp> buildRemoteBookOpsFor(RemoteBookOpsDeps deps) {
  final _RemoteBookCtl ctl = _RemoteBookCtl(deps);
  final OpGate gate = allGates(<OpGate>[
    deps.gates.module(ModuleId.books, '书架模块已在设置里关闭'),
    deps.gates.module(ModuleId.sync, '同步与互联模块已在设置里关闭'),
  ]);
  return <FushiOp>[
    RemoteBookOps.list.bind(availability: gate, handler: ctl.list),
    RemoteBookOps.download.bind(
      availability: gate,
      availabilityFor: deps.gates.writes,
      handler: ctl.download,
      taskIdOf: opTaskIdFromId,
      taskStatus: ctl.taskStatus,
      undo: opCustomUndo(
        ownedFields: const <String>{'book'},
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  'runId': opTaskIdFromId(result),
                  'bookId': call.optString(RemoteBookOps.book.name),
                },
        describe: (Map<String, Object?> p) =>
            'downloaded remote book ${p['bookId']}',
        restore: ConditionalRestore(ctl.undo),
      ),
    ),
  ];
}

/// 一个来源的清单，或拉不到的原因。
typedef _Listing = ({
  RemoteBookClient client,
  List<RemoteBookInfo> books,
  Object? error,
});

/// 来源抛的错 → 给人看的原因。连接错误原文里可能带地址参数，凭据一律涂掉。
String _errorText(Object error) =>
    redactCtlSecrets(friendlySyncErrorDetail(error));

/// 下不了的原因；null = 能下。
String? _unavailable(RemoteBookInfo book) {
  if (book.hasMangaChapters) return '对端的在线漫画没有整卷包，请在书架里加入后逐章下载';
  if (book.isSubtitleBookBody) return '这是有声书自带的字幕正文，要下的是那本有声书';
  if (!book.hasBookShelfContent && !book.hasMangaContent) return '来源没有这本书的内容文件';
  return null;
}

class _RemoteBookCtl {
  const _RemoteBookCtl(this.deps);

  final RemoteBookOpsDeps deps;

  Future<_Listing> _listing(
    RemoteBookClient client, {
    bool forceRefresh = false,
  }) async {
    try {
      final List<RemoteBookInfo> books = await deps.cache().read(
        sourceId: client.remoteLibrarySourceId,
        key: RemoteLibraryCacheKeys.books,
        forceRefresh: forceRefresh,
        fetch: client.listRemoteBooks,
      );
      return (client: client, books: books, error: null);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('RemoteBookOps.list', e, stack);
      return (client: client, books: const <RemoteBookInfo>[], error: e);
    }
  }

  /// 本次要看的来源。
  Future<OwnLibraryRemoteSources<RemoteBookClient>> _sources(
    OpArgs args, {
    required bool createRootFolder,
  }) async {
    final OwnLibraryRemoteSources<RemoteBookClient> all = await deps.sources(
      createRootFolder: createRootFolder,
    );
    final String? wanted = args.text(RemoteBookOps.source);
    if (all.sources.isEmpty && all.failures.isEmpty) {
      throw const CtlFailure(
        409,
        'remote_book_no_source',
        '没有可用的远端书库：先连上一台互联对端（fushi_cli peer pair），或在设置里开启云备份并登录',
      );
    }
    if (wanted == null) return all;
    final List<RemoteBookClient> matching = <RemoteBookClient>[
      for (final RemoteBookClient c in all.sources)
        if (c.remoteLibrarySourceId == wanted) c,
    ];
    // 解析失败的来源不知道是哪一个：点名的那个可能就是它，不能说「没有这个来源」。
    if (matching.isEmpty && all.failures.isEmpty) {
      throw CtlFailure.notFound(
        '没有来源「$wanted」（现有：'
        '${all.sources.map((RemoteBookClient c) => c.remoteLibrarySourceId).join('、')}）',
      );
    }
    return OwnLibraryRemoteSources<RemoteBookClient>(
      sources: matching,
      failures: all.failures,
    );
  }

  /// 本机认一本远端书用的键，口径同书架去重：对端键、或书名派生键。
  static Set<String> _localKeysOf(RemoteBookInfo book) => <String>{
    book.downloadId,
    ?book.bookKey,
    sanitizeTtuFilename(book.title),
  };

  /// [books] 在本机的对应书行，按 [_localKeysOf] 的键索引；书行一次取回，不逐本查库。
  Future<Map<String, EpubBookRow>> _localRows(
    Iterable<RemoteBookInfo> books,
  ) async {
    final Map<String, String> uidByKey =
        (await CollectionBookIdentityIndex.load(
          deps.database(),
          withGames: false,
        )).uidByKey;
    final Map<String, String> wanted = <String, String>{
      for (final RemoteBookInfo book in books)
        for (final String key in _localKeysOf(book)) key: ?uidByKey[key],
    };
    final Map<String, EpubBookRow> rows = await deps
        .database()
        .getEpubBooksByUids(wanted.values.toSet());
    return <String, EpubBookRow>{
      for (final MapEntry<String, String> e in wanted.entries)
        e.key: ?rows[e.value],
    };
  }

  /// 这本远端书按不按锁藏：它自己（对端标了 / 同键的本机书上锁），或本机对上的那一本上锁。后者
  /// 可能只按书名对上、键不同，只看远端键会漏，再报「本机已有」就说出了那本上锁的书。
  bool _hidden(
    RemoteBookInfo book,
    MediaVisibility visibility,
    Map<String, EpubBookRow> localRows,
  ) =>
      visibility.hidesRemoteBook(book) ||
      _localKeysOf(book)
          .map((String key) => localRows[key])
          .nonNulls
          .any(
            (EpubBookRow row) => visibility.hidesReading(bookKey: row.bookKey),
          );

  /// 本机已有的同一本书（内容还在），没有为 null。
  EpubBookRow? _localBook(
    RemoteBookInfo book,
    Map<String, EpubBookRow> localRows,
  ) => _localKeysOf(book)
      .map((String key) => localRows[key])
      .nonNulls
      .where(localBookHasContent)
      .firstOrNull;

  String _wire(String bookKey) =>
      LibraryCtlKey(LibraryCtlStore.book, bookKey).wire;

  bool _downloading(RemoteBookInfo book) =>
      deps.manager().isRunning(
        InterconnectDownloadManager.bookTaskId(book.downloadId),
      ) ||
      // 刚起、还没登记进任务表的那一小段。
      deps.tasks().tasks.any(
        (SettingsCliTask t) =>
            t.kind == kRemoteBookDownloadTaskKind &&
            !t.isTerminal &&
            t.detail['bookId'] == book.downloadId,
      );

  Future<Object?> list(OpArgs args) async {
    final OwnLibraryRemoteSources<RemoteBookClient> resolved = await _sources(
      args,
      createRootFolder: false,
    );
    final MediaVisibility visibility = await MediaVisibility.load(
      deps.database(),
    );
    final List<_Listing> listings = await Future.wait(<Future<_Listing>>[
      for (final RemoteBookClient c in resolved.sources) _listing(c),
    ]);
    final Map<String, EpubBookRow> localRows = await _localRows(
      listings.expand((_Listing l) => l.books),
    );
    // 上锁的书连数目也不报。
    final List<({RemoteBookClient client, RemoteBookInfo book})> visible =
        <({RemoteBookClient client, RemoteBookInfo book})>[
          for (final _Listing l in listings)
            for (final RemoteBookInfo book in l.books)
              if (!_hidden(book, visibility, localRows))
                (client: l.client, book: book),
        ];
    return <String, Object?>{
      'sources': <Object?>[
        for (final _Listing l in listings)
          <String, Object?>{
            'id': l.client.remoteLibrarySourceId,
            'kind': l.client.remoteSourceKind.name,
            'books': visible
                .where(
                  (({RemoteBookClient client, RemoteBookInfo book}) v) =>
                      identical(v.client, l.client),
                )
                .length,
            if (l.error case final Object e) 'error': _errorText(e),
          },
        for (final OwnLibraryRemoteSourceFailure f in resolved.failures)
          <String, Object?>{'error': _errorText(f.error)},
      ],
      'books': <Object?>[
        for (final (:RemoteBookClient client, :RemoteBookInfo book) in visible)
          _bookJson(book, client, localRows),
      ],
    };
  }

  Map<String, Object?> _bookJson(
    RemoteBookInfo book,
    RemoteBookClient client,
    Map<String, EpubBookRow> localRows,
  ) => <String, Object?>{
    'id': book.downloadId,
    'source': client.remoteLibrarySourceId,
    'title': book.displayName,
    'format': book.format,
    'hasAudiobook': book.hasAudiobook,
    if (_localBook(book, localRows) case final EpubBookRow row)
      'localKey': _wire(row.bookKey),
    if (_downloading(book)) 'downloading': true,
    'unavailable': ?_unavailable(book),
  };

  /// 按 id 找书：先看缓存的清单，都没有再向能连上的来源重取一次。
  Future<({RemoteBookInfo book, RemoteBookClient client})> _find(
    OpArgs args,
  ) async {
    final String id = args.requiredText(RemoteBookOps.book);
    final OwnLibraryRemoteSources<RemoteBookClient> resolved = await _sources(
      args,
      createRootFolder: true,
    );
    final MediaVisibility visibility = await MediaVisibility.load(
      deps.database(),
    );
    Object? error = resolved.failures.firstOrNull?.error;
    for (final bool forceRefresh in const <bool>[false, true]) {
      for (final RemoteBookClient client in resolved.sources) {
        final _Listing l = await _listing(client, forceRefresh: forceRefresh);
        error = l.error ?? error;
        for (final RemoteBookInfo book in l.books) {
          if (book.downloadId == id &&
              !_hidden(
                book,
                visibility,
                await _localRows(<RemoteBookInfo>[book]),
              )) {
            return (book: book, client: client);
          }
        }
      }
      if (error != null) break;
    }
    // 有来源没连上时不能断言「没有这本」。
    if (error != null) {
      throw CtlFailure(
        409,
        'remote_book_source_unreachable',
        '远端书库连不上：${_errorText(error)}',
      );
    }
    throw CtlFailure.notFound('远端书库里没有「$id」（peer book-ls 列出的 id）');
  }

  Future<Object?> download(OpArgs args) async {
    final (:RemoteBookInfo book, :RemoteBookClient client) = await _find(args);
    if (_unavailable(book) case final String reason) {
      throw CtlFailure(422, 'remote_book_unavailable', reason);
    }
    final EpubBookRow? local = _localBook(
      book,
      await _localRows(<RemoteBookInfo>[book]),
    );
    if (local != null) {
      throw CtlFailure(
        409,
        'remote_book_already_local',
        '本机已有这本书：${_wire(local.bookKey)}',
      );
    }
    // 从判断到登记之间没有 await：并发的两次请求只有一次能起。
    if (_downloading(book)) {
      throw CtlFailure(
        409,
        'remote_book_downloading',
        '「${book.displayName}」已经在下载',
      );
    }
    return deps
        .tasks()
        .start(
          kind: kRemoteBookDownloadTaskKind,
          run: (SettingsCliTask task) => _run(task, book, client),
          describe: (Object e) => switch (e) {
            RemoteBookAudiobookException(:final Object cause) =>
              '书已入库，有声书没下成：${_errorText(cause)}',
            RemoteBookDownloadBusy() => '「${book.displayName}」已经在别处开始下载',
            _ => _errorText(e),
          },
          isCancellation: (Object e) => e is RemoteDownloadCancelled,
        )
        .toJson();
  }

  Future<Map<String, Object?>> _run(
    SettingsCliTask task,
    RemoteBookInfo book,
    RemoteBookClient client,
  ) async {
    final InterconnectDownloadManager manager = deps.manager();
    final RemoteBookDownloadReceipts receipts = deps.receipts();
    final String runId = task.id.value;
    final String managed = InterconnectDownloadManager.bookTaskId(
      book.downloadId,
    );
    task.detail.addAll(<String, Object?>{
      'bookId': book.downloadId,
      'source': client.remoteLibrarySourceId,
      'title': book.displayName,
    });
    task
      ..cancelGate = (() =>
          manager.isRunning(managed) && manager.canCancel(managed))
      ..onCancel = () => unawaited(_cancel(manager, managed));
    void report() {
      final InterconnectDownloadTask? now = manager.taskFor(managed);
      if (now == null || !now.isRunning) return;
      task.report(phase: now.stage?.name, progress: now.progress);
    }

    RemoteBookLanding? landing;
    manager.addListener(report);
    try {
      await receipts.write(
        runId,
        const RemoteBookDownloadReceipt(finished: false),
      );
      await deps.downloader().download(
        book,
        client,
        onLanded: (RemoteBookLanding landed) async {
          // 任务结束后又在界面上点了重试：那是另一次下载，不改这次的凭据。
          if (task.isTerminal) return;
          landing = landed;
          task.detail['key'] = _wire(landed.bookKey);
          await receipts.write(
            runId,
            RemoteBookDownloadReceipt(finished: false, landing: landed),
          );
          deps.refreshShelf();
        },
      );
      return <String, Object?>{
        if (landing case final RemoteBookLanding l) ...<String, Object?>{
          'key': _wire(l.bookKey),
          'created': l.created,
        },
        'title': book.displayName,
      };
    } finally {
      manager.removeListener(report);
      await receipts.write(
        runId,
        RemoteBookDownloadReceipt(
          finished: true,
          landing: landing,
          digest: await _digestOf(landing),
        ),
      );
      await receipts.prune();
      deps.refreshShelf();
    }
  }

  Future<String?> _digestOf(RemoteBookLanding? landing) async =>
      landing == null || !landing.created
      ? null
      : remoteBookStateDigest(
          deps.database(),
          landing.bookKey,
          extra: deps.customization(landing.bookKey),
        );

  /// 停下传输并清半成品。结局由任务自己的状态给，这里只记清理失败。
  Future<void> _cancel(
    InterconnectDownloadManager manager,
    String managed,
  ) async {
    try {
      await manager.cancel(managed);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('RemoteBookOps.cancel', e, stack);
    }
  }

  Future<OpTaskStatus> taskStatus(String id) async {
    final SettingsCliTask? task = deps.tasks().byId(id);
    if (task == null) {
      return const OpTaskStatus(terminal: true, summary: '任务已不在');
    }
    return OpTaskStatus(
      terminal: task.isTerminal,
      succeeded: task.status == SettingsCliTaskStatus.done,
      summary:
          '${task.kind} ${task.status.name}'
          '${task.error == null ? '' : ': ${task.error}'}',
      data: task.toJson(),
    );
  }

  Future<OpUndoOutcome> undo(
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final Object? runId = payload['runId'];
    if (runId is! String) return const OpUndoOutcome.failed('撤销记录里没有任务 id');
    if (deps.tasks().byId(runId)?.isTerminal == false) {
      return const OpUndoOutcome.failed('下载还在进行，结束或取消之后再撤销');
    }
    final RemoteBookDownloadReceipt? receipt = await deps.receipts().read(
      runId,
    );
    if (receipt == null) {
      return const OpUndoOutcome.superseded('这次下载的撤销凭据已不在（只留最近几十次）');
    }
    if (!receipt.finished) {
      return const OpUndoOutcome.superseded('下载时 app 中途退出，无法核对这本书之后有没有动过');
    }
    final RemoteBookLanding? landing = receipt.landing;
    if (landing == null) return const OpUndoOutcome.done('这次下载没有新增书');
    if (!landing.created) {
      return const OpUndoOutcome.superseded('这本书在下载之前就在本机，不删');
    }
    final String? digest = receipt.digest;
    if (digest == null || deps.readingBookKey() == landing.bookKey) {
      return const OpUndoOutcome.superseded(_kChanged);
    }
    if (deps.manager().isBookDownloadRunning(landing.bookKey)) {
      return const OpUndoOutcome.failed('这本书正在下载有声书，结束之后再撤销');
    }
    if (!await removeDownloadedBookIfUnchanged(
      deps.database(),
      landing: landing,
      digest: digest,
      extra: () => deps.customization(landing.bookKey),
    )) {
      return const OpUndoOutcome.superseded(_kChanged);
    }
    await deps.clearCustomization(landing.bookKey);
    deps.refreshShelf();
    return const OpUndoOutcome.done();
  }
}

const String _kChanged = '这本书下载之后已经读过、改过或移走，整本保留';
