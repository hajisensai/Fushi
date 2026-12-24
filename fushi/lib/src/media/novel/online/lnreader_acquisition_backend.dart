import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/acquisition/media_acquisition_backends.dart';
import 'package:fushi/src/media/download_tasks/download_start_result.dart';
import 'package:fushi/src/media/novel/online/lnreader_book_download.dart';
import 'package:fushi/src/media/novel/online/lnreader_host_access.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_novel_detail_page.dart'
    show
        LnReaderDownloadAborted,
        LnReaderDownloadDialog,
        LnReaderDownloadFailed,
        LnReaderDownloadOutcome,
        LnReaderDownloadSucceeded;
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show fushiBooksProvider, srtBooksProvider;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/misc/bounded_concurrency.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

/// LNReader 候选的 payload（插件 + 搜索条目）。公开是为了让桌面控制通道把它交给
/// 可查进度 / 可取消的整本下载任务，而不是弹 app 内的下载对话框。
class LnReaderAcquisitionHit {
  const LnReaderAcquisitionHit(this.plugin, this.item);

  final LnReaderInstalledPlugin plugin;
  final LnReaderNovelItem item;
}

/// 已启用的 LNReader 插件（逐插件搜第 1 页，限流并发）。
class LnReaderNovelAcquisitionBackend implements MediaAcquisitionBackend {
  LnReaderNovelAcquisitionBackend({required this.appModel});

  final AppModel appModel;

  LnReaderManager get _manager => appModel.onlineSourcesHost.lnReaderManager;

  @override
  Future<List<MediaAcquisitionCandidate>> search(String query) async {
    // 已装列表只在就绪视图上：旧状态导入没完成时 requireReady 抛
    // LnReaderStateUnavailable。按本接口「单源失败自己吞掉（记日志）」的契约记下
    // 这次失败，而不是把空占位当成「没有已装源」去搜。
    final LnReaderReady ready;
    try {
      ready = await _manager.requireReady();
    } on LnReaderStateUnavailable catch (error, stack) {
      ErrorLogService.instance.log('MediaAcquisition.lnreader', error, stack);
      return const <MediaAcquisitionCandidate>[];
    }
    final List<LnReaderInstalledPlugin> plugins = <LnReaderInstalledPlugin>[
      for (final LnReaderInstalledPlugin plugin in ready.installed)
        if (plugin.enabled) plugin,
    ];
    final List<List<MediaAcquisitionCandidate>> perPlugin =
        List<List<MediaAcquisitionCandidate>>.filled(
          plugins.length,
          const <MediaAcquisitionCandidate>[],
        );
    await runBoundedTasks(
      List<int>.generate(plugins.length, (int i) => i),
      maxConcurrent: 4,
      task: (int i) async {
        final LnReaderInstalledPlugin plugin = plugins[i];
        try {
          // 与源浏览页、AI 操作目录同一个取数会话（装载插件 → 搜索）。
          final LnReaderSourceSession session = LnReaderSourceSession(
            manager: _manager,
            plugin: plugin,
          );
          await session.prepare();
          final List<LnReaderNovelItem> items = (await session.fetch(
            OnlineBrowseQuery.search(query),
            1,
          )).items;
          perPlugin[i] = <MediaAcquisitionCandidate>[
            for (final LnReaderNovelItem item in items.take(
              kMediaAcquisitionPerSourceLimit,
            ))
              MediaAcquisitionCandidate(
                id: 'n:${plugin.id}:${item.path}',
                title: item.name,
                sourceLabel: plugin.name,
                backend: this,
                payload: LnReaderAcquisitionHit(plugin, item),
                details: <String>[if (plugin.lang.isNotEmpty) plugin.lang],
              ),
          ];
        } on Object catch (error, stack) {
          ErrorLogService.instance.log(
            'MediaAcquisition.lnreader.${plugin.id}',
            error,
            stack,
          );
        }
      },
    );
    return <MediaAcquisitionCandidate>[
      for (final List<MediaAcquisitionCandidate> list in perPlugin) ...list,
    ];
  }

  /// 拉作品全章 → 作品页同一个整本下载对话框（带进度、可取消），下完入书架。
  @override
  Future<DownloadStartResult> acquire(
    BuildContext context,
    MediaAcquisitionCandidate candidate,
  ) async {
    final LnReaderAcquisitionHit hit =
        candidate.payload as LnReaderAcquisitionHit;
    final LnReaderNovel novel;
    try {
      await _manager.load(hit.plugin);
      novel = await _manager.runtime.novel(hit.plugin.id, hit.item.path);
    } on Object catch (error, stack) {
      return DownloadStartResult.failed(<DownloadStartNotice>[
        DownloadStartNotice.error(
          describeOnlineSourceError(
            error,
            logTag: 'MediaAcquisition.lnreader',
            stackTrace: stack,
          ),
        ),
      ]);
    }
    if (novel.chapters.isEmpty) {
      return DownloadStartResult.failed(<DownloadStartNotice>[
        DownloadStartNotice(
          t.manga_series_download_all_none,
          ToastSeverity.neutral,
        ),
      ]);
    }
    if (!context.mounted) {
      return const DownloadStartResult.declined('页面已关闭');
    }
    final LnReaderDownloadOutcome? outcome =
        await showAppDialog<LnReaderDownloadOutcome>(
          context: context,
          barrierDismissible: false,
          builder: (BuildContext _) => LnReaderDownloadDialog(
            download: LnReaderBookDownload(
              manager: _manager,
              database: appModel.database,
              httpClientFactory: createAppHttpClient,
            ),
            plugin: hit.plugin,
            novel: novel,
            chapters: novel.chapters,
          ),
        );
    switch (outcome) {
      case LnReaderDownloadSucceeded():
        if (context.mounted) {
          final ProviderContainer container = ProviderScope.containerOf(
            context,
            listen: false,
          );
          container.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
          container.invalidate(srtBooksProvider);
        }
        return DownloadStartResult.started(<DownloadStartNotice>[
          DownloadStartNotice.success(t.novel_download_done(title: novel.name)),
        ]);
      case LnReaderDownloadFailed(:final Object error):
        return DownloadStartResult.failed(<DownloadStartNotice>[
          DownloadStartNotice.error(
            error is LnReaderChapterDownloadException
                ? t.novel_download_failed(
                    chapter: error.chapter.name,
                    error: '${error.cause}',
                  )
                : '$error',
          ),
        ]);
      case LnReaderDownloadAborted():
        return DownloadStartResult.failed(<DownloadStartNotice>[
          DownloadStartNotice(
            t.novel_download_cancelled,
            ToastSeverity.neutral,
          ),
        ]);
      case null:
        return const DownloadStartResult.declined('下载对话框已关闭');
    }
  }
}
