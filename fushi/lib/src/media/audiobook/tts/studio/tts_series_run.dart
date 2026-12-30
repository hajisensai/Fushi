/// 「按系列跑」：按系列顺序给每本书 / 每卷漫画标注（逐本串行）和 / 或排制作任务
/// （进现有的 [TtsRenderQueue]，由队列自己一本本做）。小说与漫画共用这一个运行：
/// [TtsSeriesRun.kind] 决定每本怎么标注（小说 = 逐章标说话人 [TtsCastAnnotateTasks]；漫画 =
/// 三遍看图标注 [MangaAudioAnnotateSession]）、排哪种任务（[TtsRenderJobKind]）。
///
/// 一次只跑一个（[activeTtsSeriesRun]），离开制作台不中断；制作台订阅它显示进度。
/// 每本的标注经进程级任务表跑（小说 [TtsCastAnnotateTasks]，与制作台 / 命令行同一张；漫画
/// [MangaAnnotateTasks]，与复核页的单卷标注同一张）：
/// 同卷已有单卷标注在跑就等它跑完再标剩下的页，不并行标同一卷；复核页打开着也能看到
/// 这一卷的进度。
/// 标注时每本书的角色表学回系列（经 `SeriesCastStore.update` 串行写入），后面的书接着
/// 用前面认出的人。某本标注失败就跳过它、不排它的生成；整体性失败（没配 AI、鉴权、
/// 取消）停下整个运行。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart'
    show kMangaAudioPagesUpdating;
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/ai/ai_manga_audio_assistant.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart'
    show
        MangaVolumeBusy,
        MangaVolumeBusyException,
        kMangaPackageExportingCode,
        kMangaPackageImportingCode;

import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotate_tasks.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 按系列跑做哪几步。
enum TtsSeriesRunMode {
  annotate,
  render,
  both;

  bool get annotates => this != TtsSeriesRunMode.render;
  bool get renders => this != TtsSeriesRunMode.annotate;
}

/// 制作任务的参数（与制作台「开始制作」同一套）。
typedef TtsSeriesRenderOptions = ({
  String presetId,
  bool verify,
  String pausePreset,
  bool normalizeLoudness,
});

/// 一本书没做成的原因（标注失败码 / `book_missing` / `internal`）。
typedef TtsSeriesRunFailure = ({String bookKey, String code});

/// 标注失败里哪些是整体性的（后面的书也必然失败），遇到就停下整个运行。漫画标注的
/// 中止（[MangaAnnotateAbort]：鉴权 / 4xx 这类非临时失败）记成 `abort:<码>`，同样停下。
bool ttsSeriesRunStopsOn(String code) =>
    code == 'no_ai_provider' ||
    code == 'cancelled' ||
    code.startsWith(kTtsSeriesRunAbortPrefix);

const String kTtsSeriesRunAbortPrefix = 'abort:';

/// 漫画卷标注后还有失败页（记在标注账本里，复核界面可重试）：不排它的生成。
const String kTtsSeriesRunMangaIncomplete = 'manga_annotate_incomplete';

TtsSeriesRun? _active;

/// 正在跑（或刚跑完、还没被新运行替换）的按系列跑。
TtsSeriesRun? get activeTtsSeriesRun => _active;

class TtsSeriesRun extends ChangeNotifier {
  TtsSeriesRun._({
    required this.appModel,
    required this.seriesKey,
    required this.books,
    required this.mode,
    required this.render,
    required this.opus,
    required this.kind,
  });

  /// 开始一次按系列跑；已有在跑的直接返回那个。
  static TtsSeriesRun start({
    required AudioProductionHost appModel,
    required String seriesKey,
    required List<String> books,
    required TtsSeriesRunMode mode,
    required TtsSeriesRenderOptions render,
    bool opus = false,
    TtsRenderJobKind kind = TtsRenderJobKind.book,
  }) {
    final TtsSeriesRun? running = _active;
    if (running != null && running.running) return running;
    final TtsSeriesRun run = TtsSeriesRun._(
      appModel: appModel,
      seriesKey: seriesKey,
      books: List<String>.unmodifiable(books),
      mode: mode,
      render: render,
      opus: opus,
      kind: kind,
    );
    _active = run;
    run._future = run._run();
    return run;
  }

  final AudioProductionHost appModel;
  final String seriesKey;
  final List<String> books;
  final TtsSeriesRunMode mode;
  final TtsSeriesRenderOptions render;
  final bool opus;

  /// 小说（[TtsRenderJobKind.book]）还是漫画（[TtsRenderJobKind.manga]）。
  final TtsRenderJobKind kind;

  Future<void>? _future;
  bool _cancelled = false;

  bool running = true;

  /// 正在处理第几本（0 起）。
  int index = 0;

  /// 当前这本的标题。
  String title = '';

  /// 当前这本标注进度（章）。
  int annotateDone = 0;
  int annotateTotal = 0;

  /// 标注成功的书（只标注 / 先标后排都记）。
  final List<String> annotated = <String>[];

  /// 已排进制作队列的书。
  final List<String> queued = <String>[];

  /// 漫画：已排进生成的卷里，有字却没进演出稿的页数（bookKey → 页数，只记大于 0 的；
  /// 这些页生成后静音，见 `MangaAudioVolume.unscriptedPages`）。只用于结束时提示，
  /// 不拦生成。
  final Map<String, int> unscripted = <String, int>{};
  final List<TtsSeriesRunFailure> failures = <TtsSeriesRunFailure>[];

  Future<void> get done => _future ?? Future<void>.value();

  /// 漫画：正在标的那一卷（在 [MangaAnnotateTasks] 里）。
  MangaAnnotateTask? _mangaTask;

  /// 小说：正在标的那一本（在 [TtsCastAnnotateTasks] 里）。
  TtsCastAnnotateTask? _castTask;

  void cancel() {
    _cancelled = true;
    final MangaAnnotateTask? task = _mangaTask;
    if (task != null) mangaAnnotateTasksFor(appModel).cancel(task.bookKey);
    final TtsCastAnnotateTask? castTask = _castTask;
    if (castTask != null) {
      ttsCastAnnotateTasksFor(appModel).cancel(castTask.bookKey);
    }
    notifyListeners();
  }

  bool get cancelled => _cancelled;

  Future<void> _run() =>
      kind == TtsRenderJobKind.manga ? _runManga() : _runBooks();

  /// 漫画：逐卷看图标注（只标还没标过的页），再排整卷生成任务。
  Future<void> _runManga() async {
    final TtsRenderQueue queue = ttsRenderQueueFor(appModel);
    final AiProviderConfig? provider = mode.annotates
        ? resolveMangaAudioProvider(appModel)
        : null;
    try {
      if (mode.annotates && provider == null) {
        failures.add((bookKey: seriesKey, code: 'no_ai_provider'));
        return;
      }
      for (index = 0; index < books.length; index++) {
        if (_cancelled) break;
        final String bookKey = books[index];
        annotateDone = 0;
        annotateTotal = 0;
        final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
        if (row == null) {
          failures.add((bookKey: bookKey, code: 'book_missing'));
          notifyListeners();
          continue;
        }
        title = row.title.isEmpty ? bookKey : row.title;
        notifyListeners();
        if (provider != null) {
          final String? code = await _annotateManga(bookKey, provider);
          if (code != null) {
            failures.add((bookKey: bookKey, code: code));
            notifyListeners();
            if (ttsSeriesRunStopsOn(code)) break;
            continue;
          }
          annotated.add(bookKey);
        }
        if (mode.renders && !_cancelled) {
          final MangaAudioVolume? volume = await loadMangaAudioVolume(
            appModel,
            bookKey,
          );
          final String? blocker = volume == null
              ? 'book_missing'
              : mangaRenderBlocker(volume);
          if (blocker != null) {
            failures.add((bookKey: bookKey, code: blocker));
            notifyListeners();
            continue;
          }
          try {
            await queue.enqueue(
              bookKey: bookKey,
              title: title,
              presetId: render.presetId,
              kind: TtsRenderJobKind.manga,
            );
          } on TtsRenderRejected catch (e) {
            // 这一卷正被导出包的导入占着：跳过它，接着排下一卷。
            failures.add((bookKey: bookKey, code: e.reason));
            notifyListeners();
            continue;
          }
          queued.add(bookKey);
          // 不补稿、不拦：只记下排进去的卷里有几页有字却没进稿（这些页静音），结束时提示。
          final int silent = volume!.unscriptedPages.length;
          if (silent > 0) unscripted[bookKey] = silent;
          notifyListeners();
        }
      }
    } finally {
      running = false;
      notifyListeners();
    }
  }

  /// 标注一卷（只标还没标过的页）；返回失败码，成功 null。
  Future<String?> _annotateManga(
    String bookKey,
    AiProviderConfig provider,
  ) async {
    final MangaAnnotateTasks tasks = mangaAnnotateTasksFor(appModel);
    // 这一卷已有单卷标注在跑：等它跑完再接着标剩下的页（不并行标同一卷）。
    for (
      MangaAnnotateTask? busy = tasks.runningFor(bookKey);
      busy != null;
      busy = tasks.runningFor(bookKey)
    ) {
      await busy.finished;
      if (_cancelled) return 'cancelled';
    }
    final MangaAnnotateTask task;
    try {
      task = tasks.start(
        MangaAnnotateRequest.annotate(bookKey: bookKey, provider: provider),
        announce: false,
      );
    } on MangaVolumeBusyException catch (e) {
      // 这一卷正被导出包的导入 / 导出占着，或页号还没对完：记失败、跳过这一卷。
      return switch (e.busy) {
        MangaVolumeBusy.exporting => kMangaPackageExportingCode,
        MangaVolumeBusy.updatingPages => kMangaAudioPagesUpdating,
        _ => kMangaPackageImportingCode,
      };
    }
    _mangaTask = task;
    void onTask() {
      annotateDone = task.progressDone;
      annotateTotal = task.progressTotal;
      notifyListeners();
    }

    task.addListener(onTask);
    try {
      await task.finished;
    } finally {
      task.removeListener(onTask);
      _mangaTask = null;
    }
    return switch (task.status) {
      MangaAnnotateTaskStatus.completed =>
        (task.summary?.failedPages.isEmpty ?? true)
            ? null
            : kTtsSeriesRunMangaIncomplete,
      MangaAnnotateTaskStatus.cancelled => 'cancelled',
      MangaAnnotateTaskStatus.aborted =>
        '$kTtsSeriesRunAbortPrefix${task.errorCode}',
      MangaAnnotateTaskStatus.failed => task.errorCode ?? 'internal',
      MangaAnnotateTaskStatus.running => 'internal',
    };
  }

  Future<void> _runBooks() async {
    final TtsServices tts = TtsServices.of(appModel.prefsRepo);
    final TtsRenderQueue queue = ttsRenderQueueFor(appModel);
    try {
      for (index = 0; index < books.length; index++) {
        if (_cancelled) break;
        final String bookKey = books[index];
        annotateDone = 0;
        annotateTotal = 0;
        final ({EpubBookRow row, EpubBook book})? loaded =
            await loadEpubForStudio(appModel.database, bookKey);
        if (loaded == null) {
          failures.add((bookKey: bookKey, code: 'book_missing'));
          notifyListeners();
          continue;
        }
        title = loaded.row.title.isEmpty ? loaded.book.title : loaded.row.title;
        notifyListeners();
        if (mode.annotates) {
          final String? code = await _annotate(bookKey, loaded.book, tts);
          if (code != null) {
            failures.add((bookKey: bookKey, code: code));
            notifyListeners();
            if (ttsSeriesRunStopsOn(code)) break;
            // 标注没做完的书不排制作：多声优会用残缺的选角表念。
            continue;
          }
          annotated.add(bookKey);
        }
        if (mode.renders && !_cancelled) {
          try {
            await queue.enqueue(
              bookKey: bookKey,
              title: title,
              presetId: render.presetId,
              verify: render.verify,
              pausePreset: render.pausePreset,
              opus: opus,
              normalizeLoudness: render.normalizeLoudness,
            );
          } on TtsRenderRejected catch (e) {
            // 这一本正在导入 / 导出或被 AI 标注：跳过它，接着排下一本。
            failures.add((bookKey: bookKey, code: e.reason));
            notifyListeners();
            continue;
          }
          queued.add(bookKey);
          notifyListeners();
        }
      }
    } finally {
      running = false;
      notifyListeners();
    }
  }

  /// 标注一本（跳过已标的章）；返回失败码，成功 null。
  Future<String?> _annotate(
    String bookKey,
    EpubBook book,
    TtsServices tts,
  ) async {
    final TtsCastAnnotateTasks tasks = ttsCastAnnotateTasksFor(appModel);
    final TtsCastAnnotateTask task;
    try {
      final TtsBookPlan plan = await buildStudioPlan(book, tts);
      // 这一本别处（制作台 / 命令行）正在标：等它跑完再标剩下的章，不并行标同一本。
      for (
        TtsCastAnnotateTask? busy = tasks.runningFor(bookKey);
        busy != null;
        busy = tasks.runningFor(bookKey)
      ) {
        await busy.finished;
      }
      if (_cancelled) return 'cancelled';
      task = tasks.start(TtsCastAnnotateRequest(bookKey: bookKey, plan: plan));
    } on TtsCastEditBlocked catch (e) {
      return e.code;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('TtsSeriesRun.annotate($bookKey)', e, stack);
      return 'internal';
    }
    _castTask = task;
    void onTask() {
      annotateDone = task.done;
      annotateTotal = task.total;
      notifyListeners();
    }

    task.addListener(onTask);
    try {
      await task.finished;
    } finally {
      task.removeListener(onTask);
      _castTask = null;
    }
    return switch (task.status) {
      TtsCastAnnotateStatus.completed => null,
      TtsCastAnnotateStatus.cancelled => 'cancelled',
      TtsCastAnnotateStatus.failed ||
      TtsCastAnnotateStatus.running => task.failure?.code ?? 'internal',
    };
  }
}
