/// 控制通道里 `kind=novel` 那一支（路由与参数校验见 `ops/ctl_online_routes.dart`）。
library;

import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;
import 'package:fushi_core/fushi_core.dart' show EpubBookRow;
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/utils/net/app_http.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/acquisition/media_acquisition_backends.dart';
import 'package:fushi/src/media/novel/online/lnreader_acquisition_backend.dart';
import 'package:fushi/src/media/novel/online/lnreader_book_download.dart';
import 'package:fushi/src/media/novel/online/lnreader_ctl_filters.dart';
import 'package:fushi/src/media/novel/online/lnreader_host_access.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_online_book.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_book_descriptor.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show fushiBooksProvider, srtBooksProvider;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_ai_download_session.dart';
import 'package:fushi/src/ops/ctl_online_support.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/restricted/online_novel_feature.dart';
import 'package:fushi/src/restricted/online_novel_ops_feature.dart';

class LnReaderOpsFeature implements OnlineNovelOpsFeature {
  const LnReaderOpsFeature();

  @override
  OnlineNovelCtl ctl(OpContext context) => _LnReaderCtl(context);

  /// 走 CLI 的可查进度 / 可取消整本下载（与 `source dl --kind novel` 同一处，不弹 app 内
  /// 对话框）。
  @override
  Future<CtlMediaAcquireOutcome>? startAcquisitionTask(
    OpContext context,
    MediaAcquisitionCandidate candidate,
  ) => switch (candidate.payload) {
    final LnReaderAcquisitionHit hit => _LnReaderCtl(context)._acquire(hit),
    _ => null,
  };
}

class _LnReaderCtl implements OnlineNovelCtl {
  _LnReaderCtl(this.context);

  static final String _kind = OnlineSourceKind.novel.name;

  final OpContext context;

  AppModel get _appModel => context.appModel;

  LnReaderManager get _manager => _appModel.onlineSourcesHost.lnReaderManager;

  Future<LnReaderReady> _ready() => lnReaderReadyForCtl(_manager);

  LnReaderInstalledPlugin _plugin(LnReaderReady ready, String id) {
    final LnReaderInstalledPlugin? plugin = ready.installedById(id);
    if (plugin == null) throw CtlFailure.notFound('没有安装这个插件：$id');
    if (!plugin.enabled) throw CtlFailure.rejected('插件 $id 已停用');
    return plugin;
  }

  /// 已启用插件的取数会话（已 prepare）。
  Future<LnReaderSourceSession> _session(String id) async {
    final LnReaderReady ready = await _ready();
    final LnReaderSourceSession session = LnReaderSourceSession(
      manager: ready.manager,
      plugin: _plugin(ready, id),
    );
    await session.prepare();
    return session;
  }

  LnReaderBookDownload _download(LnReaderManager manager) =>
      LnReaderBookDownload(
        manager: manager,
        database: _appModel.database,
        httpClientFactory: createAppHttpClient,
      );

  LnReaderOnlineLibrary _library(LnReaderManager manager) =>
      LnReaderOnlineLibrary(
        manager: manager,
        database: _appModel.database,
        download: _download(manager),
      );

  /// 书架列表随新书刷新（与小说作品页 `_ensureShelfBook` 同两条 invalidate）。
  void _refreshBookShelf() {
    context.ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    context.ref.invalidate(srtBooksProvider);
  }

  /// 已启用插件 [sourceId] 的作品 [url]。
  Future<
    ({
      LnReaderManager manager,
      LnReaderInstalledPlugin plugin,
      LnReaderNovel novel,
    })
  >
  _fetch(String sourceId, String url) async {
    final LnReaderReady ready = await _ready();
    final LnReaderManager manager = ready.manager;
    final LnReaderInstalledPlugin plugin = _plugin(ready, sourceId);
    await manager.load(plugin);
    final LnReaderNovel novel = await manager.runtime.novel(plugin.id, url);
    return (manager: manager, plugin: plugin, novel: novel);
  }

  @override
  Future<OnlineNovelHost> readyHost() async => (await _ready()).manager;

  @override
  Future<Map<String, Object?>> listSources() async {
    final LnReaderReady ready = await _ready();
    return <String, Object?>{
      'kind': _kind,
      'sources': <Map<String, Object?>>[
        for (final LnReaderInstalledPlugin p in ready.installed)
          <String, Object?>{
            'id': p.id,
            'name': p.name,
            'lang': p.lang,
            'site': p.site,
            'enabled': p.enabled,
            'pinned': p.pinned,
          },
      ],
    };
  }

  @override
  Future<Map<String, Object?>> search(
    String sourceId,
    String query, {
    required int page,
  }) async {
    final LnReaderSourceSession session = await _session(sourceId);
    final OnlineBrowsePageResult<LnReaderNovelItem> result = await session
        .fetch(OnlineBrowseQuery.search(query), page);
    return <String, Object?>{
      'kind': _kind,
      'source': session.plugin.id,
      'page': page,
      'items': ctlOnlineItemsJson(session, result.items),
    };
  }

  @override
  Future<Map<String, Object?>> work(String sourceId, String url) async {
    final (
      :LnReaderManager manager,
      :LnReaderInstalledPlugin plugin,
      :LnReaderNovel novel,
    ) = await _fetch(
      sourceId,
      url,
    );
    final EpubBookRow? shelf = await _library(
      manager,
    ).findBook(plugin.id, novel.path);
    return <String, Object?>{
      'kind': _kind,
      'source': plugin.id,
      'url': novel.path,
      'title': novel.name,
      'author': novel.author,
      'status': novel.status,
      'genres': novel.genres,
      'summary': novel.summary,
      'cover': novel.cover,
      'bookKey': shelf?.bookKey,
      'chapters': <Map<String, Object?>>[
        for (int i = 0; i < novel.chapters.length; i++)
          <String, Object?>{
            'index': i + 1,
            'name': novel.chapters[i].name,
            'url': novel.chapters[i].path,
            'released': novel.chapters[i].releaseTime,
          },
      ],
    };
  }

  /// 作品页「加入书架」：占位 EPUB 入库，章节阅读时按需抓取。
  @override
  Future<Map<String, Object?>> addToShelf(String sourceId, String url) async {
    final (
      :LnReaderManager manager,
      :LnReaderInstalledPlugin plugin,
      :LnReaderNovel novel,
    ) = await _fetch(
      sourceId,
      url,
    );
    if (novel.chapters.isEmpty) {
      throw const CtlFailure.rejected('作品没有章节，无法加入书架');
    }
    final LnReaderOnlineLibrary library = _library(manager);
    final OnlineShelfWrite<String> shelf =
        await captureOnlineShelfWrite<String>(
          library.database,
          () => library.ensureBook(
            plugin: plugin,
            novel: novel,
            pendingText: t.novel_online_chapter_pending,
          ),
          (String key) => key,
        );
    _refreshBookShelf();
    return <String, Object?>{
      'kind': _kind,
      'bookKey': shelf.result,
      ...shelf.receipt,
      'title': novel.name,
      'chapters': novel.chapters.length,
    };
  }

  /// 小说整本下载：与作品页下载对话框同一个 [LnReaderBookDownload.run]，只是没有
  /// 对话框承载进度——放进 [CtlOnlineTaskRegistry]，用 `source task` 查。重名按
  /// 程序化入库口径留副本（[DuplicatePolicy.suffix]，与「加入书架」的占位书一致）。
  @override
  Future<Map<String, Object?>> download(
    String sourceId,
    String url, {
    String? chapters,
  }) async {
    final (
      :LnReaderManager manager,
      :LnReaderInstalledPlugin plugin,
      :LnReaderNovel novel,
    ) = await _fetch(
      sourceId,
      url,
    );
    if (novel.chapters.isEmpty) {
      throw const CtlFailure.rejected('作品没有章节');
    }
    final List<int> picked = parseCtlIndexRanges(
      chapters,
      novel.chapters.length,
    );
    return startCtlNovelDownloadTask(
      download: _download(manager),
      plugin: plugin,
      novel: novel,
      chapters: <LnReaderChapter>[
        for (final int i in picked) novel.chapters[i],
      ],
      onShelfChanged: _refreshBookShelf,
    ).toJson();
  }

  Future<CtlMediaAcquireOutcome> _acquire(LnReaderAcquisitionHit hit) async {
    final LnReaderManager manager = _manager;
    await manager.load(hit.plugin);
    final LnReaderNovel novel = await manager.runtime.novel(
      hit.plugin.id,
      hit.item.path,
    );
    if (novel.chapters.isEmpty) {
      return const CtlMediaAcquireOutcome(started: false, message: '作品没有章节');
    }
    final CtlOnlineTask task = startCtlNovelDownloadTask(
      download: _download(manager),
      plugin: hit.plugin,
      novel: novel,
      chapters: novel.chapters,
      onShelfChanged: _refreshBookShelf,
    );
    return CtlMediaAcquireOutcome(
      started: true,
      taskId: task.id,
      message:
          '整本 ${novel.chapters.length} 章（fushi_cli source task ${task.id}）',
    );
  }

  LnReaderInstalledPlugin _installed(LnReaderReady ready, String sourceId) =>
      ready.installedById(sourceId) ??
      (throw CtlFailure.notFound('没有安装这个插件：$sourceId'));

  @override
  Future<Map<String, Object?>> setSourceSettings(
    String sourceId, {
    bool? enabled,
    bool? pinned,
  }) async {
    final LnReaderReady ready = await _ready();
    final LnReaderManager manager = ready.manager;
    final LnReaderInstalledPlugin plugin = _installed(ready, sourceId);
    if (enabled != null) await manager.setExtensionEnabled(plugin, enabled);
    if (pinned != null) {
      await manager.setPinned(ready.installedById(sourceId) ?? plugin, pinned);
    }
    final LnReaderInstalledPlugin updated =
        ready.installedById(sourceId) ?? plugin;
    return <String, Object?>{
      'kind': _kind,
      'id': updated.id,
      'enabled': updated.enabled,
      'pinned': updated.pinned,
    };
  }

  /// 插件的 `@libs/storage`：登录态 / token。
  @override
  Future<void> clearSourceData(String sourceId) async {
    final LnReaderReady ready = await _ready();
    await ready.manager.clearData(_installed(ready, sourceId));
  }

  @override
  Future<Map<String, Object?>> filters(String sourceId) async {
    final LnReaderSourceSession session = await _session(sourceId);
    return <String, Object?>{
      'kind': _kind,
      'source': session.plugin.id,
      'appliesTo': 'listing',
      'filters': ctlLnReaderFiltersJson(session.filters),
    };
  }

  @override
  Future<Map<String, Object?>> browse(
    String sourceId, {
    required int page,
    String? listing,
    String? query,
    required Map<String, String> filters,
  }) async {
    final LnReaderSourceSession session = await _session(sourceId);
    final OnlineBrowseQuery browse;
    if (query != null) {
      browse = OnlineBrowseQuery.search(query);
    } else if (filters.isEmpty) {
      // 与浏览页同口径：没动过筛选时让插件用它自己的默认值。
      browse = OnlineBrowseQuery.listing(listing ?? 'popular');
    } else {
      session.filters = applyCtlLnReaderFilters(session.filters, filters);
      browse = OnlineBrowseQuery.listing(listing ?? 'popular').withFiltered();
    }
    final OnlineBrowsePageResult<LnReaderNovelItem> result = await session
        .fetch(browse, page);
    return <String, Object?>{
      'kind': _kind,
      'source': session.plugin.id,
      'listing': query != null ? 'search' : (listing ?? 'popular'),
      'page': page,
      // LNReader 插件不报「还有下一页」：与浏览页同口径，一页有条目就认为还有。
      'hasNextPage': result.items.isNotEmpty,
      'items': ctlOnlineItemsJson(session, result.items),
    };
  }
}

/// CLI 发起的 LNReader 整本下载：与作品页下载对话框同一个 [LnReaderBookDownload.run]，
/// 只是没有对话框承载进度——登记进 [CtlOnlineTaskRegistry]，`source task` 查进度、
/// `source task <id> --cancel` 取消（章节之间的检查点，同对话框「取消」）。重名按
/// 程序化入库口径留副本（[DuplicatePolicy.suffix]，与「加入书架」的占位书一致）。
///
/// `source dl --kind novel` 与 AI 下载会话里确认的小说候选共用这一处。
CtlOnlineTask startCtlNovelDownloadTask({
  required LnReaderBookDownload download,
  required LnReaderInstalledPlugin plugin,
  required LnReaderNovel novel,
  required List<LnReaderChapter> chapters,
  required void Function() onShelfChanged,
  CtlOnlineTaskRegistry? registry,
}) {
  final CtlOnlineTaskRegistry tasks =
      registry ?? CtlOnlineTaskRegistry.instance;
  final CtlOnlineTask task = tasks.start(
    kind: OnlineSourceKind.novel.name,
    title: novel.name,
    total: chapters.length,
  );
  unawaited(() async {
    try {
      final OnlineShelfWrite<String> shelf =
          await captureOnlineShelfWrite<String>(
            download.database,
            () => download.run(
              plugin: plugin,
              novel: novel,
              chapters: chapters,
              policy: const DuplicatePolicy.suffix(),
              onProgress: (int done, int total) => task.done = done,
              isCancelled: () => task.cancelRequested,
            ),
            (String key) => key,
          );
      onShelfChanged();
      tasks.finish(
        task,
        status: 'done',
        resultKey: shelf.result,
        bookReceipt: shelf.receipt,
      );
    } on LnReaderDownloadCancelled {
      tasks.finish(task, status: 'cancelled');
    } on LnReaderChapterDownloadException catch (error) {
      tasks.finish(
        task,
        status: 'failed',
        error: '${error.chapter.name}: ${error.cause}',
      );
    } on Object catch (error) {
      tasks.finish(task, status: 'failed', error: '$error');
    }
  }());
  return task;
}

/// 控制通道取 LNReader 的就绪视图。旧状态导入（`m2/lnreader_import`）没完成时回
/// 类型化的 503 `lnreader_state_unavailable`，而不是空列表——AI / CLI 不能把
/// 「没读出来」当成「没有已装源」。
Future<LnReaderReady> lnReaderReadyForCtl(LnReaderManager manager) async {
  try {
    return await manager.requireReady();
  } on LnReaderStateUnavailable catch (error) {
    throw CtlFailure(
      503,
      'lnreader_state_unavailable',
      '小说源状态读取失败（旧状态导入未完成）：${error.cause}',
    );
  }
}
