import 'package:flutter/widgets.dart';
import 'package:fushi_core/fushi_core.dart'
    show EpubBookRow, MangaOnlineSourceRow;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/acquisition/media_acquisition_backends.dart';
import 'package:fushi/src/media/download_tasks/download_start_result.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_enabled_sources.dart';
import 'package:fushi/src/media/manga/mihon/mihon_library_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/media/online/online_sources_search_runner.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

class _MihonHit {
  const _MihonHit(this.context, this.manga);

  final MihonSourceContext context;
  final MihonManga manga;
}

/// 已启用的 Mihon 漫画源（与搜全部来源同一个 [searchOnlineSources]）。
class MihonMangaAcquisitionBackend implements MediaAcquisitionBackend {
  MihonMangaAcquisitionBackend({required this.appModel});

  final AppModel appModel;

  MihonManager get _manager => appModel.onlineSourcesHost.mihonManager.manager;

  @override
  Future<List<MediaAcquisitionCandidate>> search(String query) async {
    final MihonManager manager = _manager;
    final List<MangaOnlineSourceRow> rows = enabledMangaOnlineSources(manager);
    if (rows.isEmpty) return const <MediaAcquisitionCandidate>[];
    final List<OnlineSearchRun<MihonSourceSession>> runs =
        <OnlineSearchRun<MihonSourceSession>>[
          for (final MangaOnlineSourceRow row in rows)
            OnlineSearchRun<MihonSourceSession>(
              session: MihonSourceSession.forRow(manager, row),
              name: row.name,
            ),
        ];
    await searchOnlineSources<MihonSourceSession>(
      runs: runs,
      query: query,
      isCancelled: () => false,
      onRunUpdated: (_) {},
    );
    return <MediaAcquisitionCandidate>[
      for (final (int index, MangaOnlineSourceRow row) in rows.indexed)
        for (final MihonManga manga
            in runs[index].items.whereType<MihonManga>().take(
              kMediaAcquisitionPerSourceLimit,
            ))
          MediaAcquisitionCandidate(
            id:
                'm:mihon:${row.extensionPackage}:${row.sourceId}:'
                '${manga.url}',
            title: manga.title,
            sourceLabel: row.name,
            backend: this,
            payload: _MihonHit(runs[index].session.context, manga),
            details: <String>[
              if (row.language.isNotEmpty) row.language,
              if ((manga.author ?? '').trim().isNotEmpty) manga.author!.trim(),
            ],
          ),
    ];
  }

  /// 加入书架 → 拉章节 → 全部未锁章节入队（与作品页「加入书架」+「下载全部」
  /// 同一服务与同一跳过规则）。
  @override
  Future<DownloadStartResult> acquire(
    BuildContext context,
    MediaAcquisitionCandidate candidate,
  ) async {
    final _MihonHit hit = candidate.payload as _MihonHit;
    try {
      final OnlineMangaLibraryEntry seed = OnlineMangaLibraryEntry(
        runtime: OnlineMangaRuntimeKind.mihon,
        extensionPackage: hit.context.extension.packageName,
        sourceId: hit.context.source.id,
        series: MihonLibraryAdapter.seriesOf(hit.manga),
        chapters: const <OnlineMangaChapter>[],
      );
      final OnlineMangaRefreshResult refreshed = await MihonLibraryAdapter(
        _manager,
        presetContext: hit.context,
      ).refresh(seed);
      final OnlineMangaLibraryEntry fetched = seed.copyWith(
        series: refreshed.series,
        chapters: refreshed.chapters,
      );
      final OnlineMangaLibraryService service = appModel.onlineSourcesHost
          .onlineMangaLibraryService(OnlineMangaRuntimeKind.mihon);
      final EpubBookRow row = await service.add(fetched);
      final OnlineMangaLibraryEntry entry =
          OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) ?? fetched;
      final List<OnlineMangaChapter> pending = <OnlineMangaChapter>[
        for (final OnlineMangaChapter chapter in entry.chapters.reversed)
          if (!chapter.locked) chapter,
      ];
      final int locked = entry.chapters.length - pending.length;
      final List<DownloadStartNotice> notices = <DownloadStartNotice>[
        if (locked > 0)
          DownloadStartNotice(
            t.manga_series_download_all_locked_skipped(count: locked),
            ToastSeverity.neutral,
          ),
      ];
      if (pending.isEmpty) {
        return DownloadStartResult.failed(<DownloadStartNotice>[
          ...notices,
          if (locked == 0)
            DownloadStartNotice(
              t.manga_series_download_all_none,
              ToastSeverity.neutral,
            ),
        ]);
      }
      await appModel.mangaDownloadService.enqueueChapters(
        entry: entry,
        chapters: pending,
        autoOcr: appModel.prefsRepo.mangaDownloadAutoOcr,
      );
      return DownloadStartResult.started(<DownloadStartNotice>[
        ...notices,
        DownloadStartNotice.success(
          t.manga_series_download_all_queued(count: pending.length),
        ),
      ]);
    } on Exception catch (error, stack) {
      return DownloadStartResult.failed(<DownloadStartNotice>[
        DownloadStartNotice.error(
          describeOnlineSourceError(
            error,
            logTag: 'MediaAcquisition.mihon',
            stackTrace: stack,
          ),
        ),
      ]);
    }
  }
}
