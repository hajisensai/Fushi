/// Dual-screen companion: the manga reader's side ([MangaCompanionHook]).
///
/// L4 拆漫画页 State 第三轮：原先是 `manga_fushi/companion.part.dart` 里的
/// `_MangaCompanionReader` 与 `_MangaCompanion` 扩展加 State 上的 `_companion` 字段，
/// 现整块收进 [MangaCompanionController]（它自己就是 [MangaCompanionReader]）；页面只经
/// [MangaCompanionHost] 给它正文、页会话代次与 OCR 引擎入口。
///
/// Nothing here runs while the companion is not up (the hook's link builds
/// snapshots only while active; lookups fall back to the in-page popup).
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart'
    show mangaChapterDisplayName;
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart'
    show mangaBlockTextLayout;
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/manga_companion_hook.dart';
import 'package:fushi/src/media/manga/reader/manga_lookup_pause.dart'
    show MangaLookupSource;
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_jump_history_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_read_aloud_support.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_ocr_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/second_screen/companion/companion_cover_files.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';
import 'package:fushi_core/fushi_core.dart' show EpubBookRow, FushiDatabase;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart' show Route;

/// 伴屏控制器向页面要的东西：页面还在不在、当前路由、书行 / 正文 / 页图目录 /
/// 页会话代次、页面自己的查词计数，以及 OCR 引擎与 Lens 上传告知。
abstract interface class MangaCompanionHost {
  /// 页面还挂着（`State.mounted`）。
  bool get companionHostAlive;

  /// 页面所在路由（伴屏按它判前后台）。
  Route<Object?>? get companionHostRoute;

  /// 当前书行。
  EpubBookRow? get companionHostBookRow;

  /// 当前正文。
  MokuroPayload? get companionHostPayload;

  /// 当前页图目录。
  String? get companionHostImagesDir;

  /// 当前页会话代次（页键 / 迟到识别结果的作废判据）。
  int get companionHostPageSessionGeneration;

  /// 页面自己的查词计数（[BaseSourcePageState.recordCompanionLookup]）。
  void companionHostCountLookup();

  /// 可用的 OCR 引擎（与页面整卷 / 直读识别同一份）。
  MangaOcrWizardEngines companionHostOcrEngines();

  /// Google Lens 上传告知（用户同意才上传）。
  Future<bool> companionHostConfirmLensUpload();
}

/// 伴屏的阅读器侧：认领上下文、快照与面板命令。
class MangaCompanionController implements MangaCompanionReader {
  MangaCompanionController({
    required MangaCompanionHost host,
    required MangaReaderInputController input,
    required MangaReaderNavigator navigator,
    required MangaChapterLoader loader,
    required MangaReaderSettingsController settings,
    required MangaReaderOcrController ocr,
    required MangaJumpHistoryController jump,
    required MangaReadAloudSupport readAloud,
    required PreferencesRepository prefs,
    required FushiDatabase database,
    required String bookKey,
    required String? itemImageUrl,
    required File? Function()? itemCoverOverride,
  }) : _host = host,
       _input = input,
       _nav = navigator,
       _loader = loader,
       _settings = settings,
       _ocr = ocr,
       _jump = jump,
       _readAloud = readAloud,
       _prefs = prefs,
       _database = database,
       _bookKey = bookKey,
       _itemImageUrl = itemImageUrl,
       _itemCoverOverride = itemCoverOverride;

  final MangaCompanionHost _host;
  final MangaReaderInputController _input;
  final MangaReaderNavigator _nav;
  final MangaChapterLoader _loader;
  final MangaReaderSettingsController _settings;
  final MangaReaderOcrController _ocr;
  final MangaJumpHistoryController _jump;
  final MangaReadAloudSupport _readAloud;
  final PreferencesRepository _prefs;
  final FushiDatabase _database;
  final String _bookKey;

  /// 媒体项自带的封面图（媒体库条目才有）。
  final String? _itemImageUrl;

  /// 用户给媒体项换的封面（媒体库条目才有）。
  final File? Function()? _itemCoverOverride;

  /// Dual-screen companion (claim, snapshot, panel commands); idle while the
  /// companion is not up.
  late final MangaCompanionHook _hook = MangaCompanionHook(reader: this);

  void dispose() => _hook.dispose();

  /// 立刻推一次快照（翻页 / 换章 / 识别落定）。
  void publishNow() => _hook.publishNow();

  /// Claims the manga context with the current title (the hook skips
  /// repeats). Called from didChangeDependencies and after a chapter loads.
  void syncClaim() {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    final String title = entry != null && _loader.shelfChapterIndex >= 0
        ? entry.series.title
        : (_host.companionHostBookRow?.title ?? '');
    _hook.claim(title, route: _host.companionHostRoute);
  }

  // ── MangaCompanionReader ─────────────────────────────────────────────

  @override
  MangaCompanionReadState? readState() {
    final MokuroPayload? payload = _host.companionHostPayload;
    if (!_host.companionHostAlive ||
        payload == null ||
        payload.images.isEmpty) {
      return null;
    }
    final int page = _nav.currentPage.clamp(0, payload.images.length - 1);
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    final bool online =
        entry != null &&
        _loader.shelfChapterIndex >= 0 &&
        _loader.shelfChapterIndex < entry.chapters.length;
    final OnlineMangaSeries? series = online ? entry.series : null;
    final EpubBookRow? row = _host.companionHostBookRow;
    return MangaCompanionReadState(
      title: series?.title ?? row?.title ?? _loader.chapterTitle,
      pageKey: '${_host.companionHostPageSessionGeneration}/$page',
      page: page,
      pageCount: payload.images.length,
      chapter: online ? _loader.chapterTitle : null,
      author: series?.byline ?? row?.author,
      description: series?.description,
      genres: series?.genreLabels ?? const <String>[],
      rtl: _settings.spreadDirection == 'rtl',
      chapterNames: online
          ? <String>[
              for (final OnlineMangaChapter chapter in entry.chapters)
                mangaChapterDisplayName(chapter),
            ]
          : const <String>[],
      currentChapterIndex: online ? _loader.shelfChapterIndex : -1,
      pageTexts: <String>[
        for (final MokuroBlock block in payload.images[page].blocks)
          mangaBlockTextLayout(block).text,
      ],
      readerOcrBusy: _ocr.busy,
    );
  }

  @override
  void previousPage() => _input.execute(
    MangaReaderInputAction.previous,
    source: MangaReaderInputSource.remote,
  );

  @override
  void nextPage() => _input.execute(
    MangaReaderInputAction.next,
    source: MangaReaderInputSource.remote,
  );

  @override
  void previousChapter() => unawaited(_nav.goToAdjacentChapter(forward: false));

  @override
  void nextChapter() => unawaited(_nav.goToAdjacentChapter(forward: true));

  @override
  void goToChapter(int index) => unawaited(_goToChapter(index));

  /// The page's own counter ([BaseSourcePageState.recordCompanionLookup]),
  /// so companion lookups count for this manga.
  @override
  void countLookup() {
    if (_host.companionHostAlive) _host.companionHostCountLookup();
  }

  /// The same "pause on lookup" as the in-page popup (BUG-4908).
  @override
  void lookupOpened() {
    if (_host.companionHostAlive) {
      _readAloud.lookupOpened(MangaLookupSource.companion);
    }
  }

  @override
  void lookupClosed({required bool resume}) {
    if (_host.companionHostAlive) {
      _readAloud.lookupClosed(MangaLookupSource.companion, resume: resume);
    }
  }

  /// Cover + cached rating for the companion's info card: the library's
  /// cover (user override, else the item's own local image, else the shelf
  /// row's cover file) and the `CollectionScrapeMeta` rating of the volume's
  /// collection. Local data only.
  @override
  Future<MangaCompanionInfo?> loadInfo() async {
    if (!_host.companionHostAlive) return null;
    final File? Function()? itemOverride = _itemCoverOverride;
    String cover = itemOverride == null
        ? ''
        : companionCoverFilePath(
            override: itemOverride,
            imageUrl: _itemImageUrl,
          );
    final EpubBookRow? row = _host.companionHostBookRow;
    final String? rowCover = row?.coverPath;
    if (cover.isEmpty && rowCover != null && rowCover.isNotEmpty) {
      cover = companionCoverFilePath(
        override: () => File(rowCover),
        imageUrl: null,
      );
    }
    final ({double rating, int? votes})? rating =
        await loadMangaCompanionRating(
          _database,
          bookKey: _bookKey,
          bookUid: row?.uid,
        );
    if (cover.isEmpty && rating == null) return null;
    return MangaCompanionInfo(
      cover: cover.isEmpty ? null : cover,
      rating: rating?.rating,
      votes: rating?.votes,
    );
  }

  /// 伴屏点章（fire-and-forget）：一次导航边界（[guardMangaChapterNavigation]）。
  Future<void> _goToChapter(int index) => guardMangaChapterNavigation(
    'companionGoToChapter',
    () => _goToChapterUnguarded(index),
    mounted: () => _host.companionHostAlive,
  );

  Future<void> _goToChapterUnguarded(int index) async {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    if (!_host.companionHostAlive ||
        entry == null ||
        _nav.switchingChapter ||
        index < 0 ||
        index >= entry.chapters.length ||
        index == _loader.shelfChapterIndex) {
      return;
    }
    _jump.recordDeparture(source: JumpSource.chapter);
    await _nav.switchToChapter(index);
  }

  /// "OCR this page" from the companion: the page's text through the
  /// reader's existing OCR paths, never started any other way.
  ///
  /// - The page already has text (volume OCR, mokuro, streaming OCR, PDF
  ///   text layer): nothing to run.
  /// - The reader's own OCR is running (whole-volume job / streaming page
  ///   OCR): point it at this page; its result lands like every other page.
  /// - Otherwise the page-level entry used by streaming chapters
  ///   ([prepareMangaStreamOcr]: same engine choice and Lens upload consent)
  ///   recognises just this page, and the result is put into the page (and
  ///   its tap-to-look-up overlay). Local ONNX writes the same per-page cache
  ///   the volume job uses, so the page is recovered on the next open; other
  ///   engines' results live for this reading session.
  @override
  Future<MangaCompanionOcrOutcome> recognizePage(int page) async {
    final MokuroPayload? payload = _host.companionHostPayload;
    final String? imagesDir = _host.companionHostImagesDir;
    if (!_host.companionHostAlive ||
        payload == null ||
        imagesDir == null ||
        page < 0 ||
        page >= payload.images.length) {
      return const MangaCompanionOcrOutcome(MangaCompanionOcrResult.failed);
    }
    final int existing = payload.images[page].blocks.length;
    if (existing > 0) {
      return MangaCompanionOcrOutcome(
        MangaCompanionOcrResult.recognized,
        blocks: existing,
      );
    }
    if (_ocr.delegatePage(page)) {
      return const MangaCompanionOcrOutcome(MangaCompanionOcrResult.delegated);
    }
    final int generation = _host.companionHostPageSessionGeneration;
    try {
      final File? file = await _nav.pageFileAt(page);
      if (!_host.companionHostAlive) {
        return const MangaCompanionOcrOutcome(MangaCompanionOcrResult.failed);
      }
      if (file == null || !await file.exists()) {
        return MangaCompanionOcrOutcome(
          MangaCompanionOcrResult.failed,
          error: t.reader_image_file_unavailable,
        );
      }
      if (!_host.companionHostAlive) {
        return const MangaCompanionOcrOutcome(MangaCompanionOcrResult.failed);
      }
      final MangaStreamOcrSetup setup = await prepareMangaStreamOcr(
        imageDirPath: imagesDir,
        engines: _host.companionHostOcrEngines().withoutAiRefinement(),
        preference: MangaOcrEnginePreferenceKey.fromKey(
          _prefs.mangaOcrEnginePreference,
        ),
        lensLanguage: _prefs.mangaOcrLanguageFor(
          bookLanguage: _host.companionHostBookRow?.language,
        ),
        confirmLensUpload: () async {
          if (!_host.companionHostAlive) return false;
          return _host.companionHostConfirmLensUpload();
        },
      );
      switch (setup) {
        case MangaStreamOcrReady(:final MangaStreamPageRecognizer recognizer):
          final MokuroImage image;
          try {
            image = await recognizer.recognize(file);
          } finally {
            await recognizer.close();
          }
          if (_host.companionHostAlive &&
              generation == _host.companionHostPageSessionGeneration) {
            _ocr.putRecognizedPage(page, image);
          }
          return MangaCompanionOcrOutcome(
            MangaCompanionOcrResult.recognized,
            blocks: image.blocks.length,
          );
        case MangaStreamOcrNoEngine():
          return const MangaCompanionOcrOutcome(
            MangaCompanionOcrResult.noEngine,
          );
        case MangaStreamOcrLensDeclined():
          return const MangaCompanionOcrOutcome(
            MangaCompanionOcrResult.declined,
          );
        case MangaStreamOcrUnsupported():
          return const MangaCompanionOcrOutcome(
            MangaCompanionOcrResult.unsupported,
          );
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.companionOcr', error, stack);
      return MangaCompanionOcrOutcome(
        MangaCompanionOcrResult.failed,
        error: '$error',
      );
    }
  }
}
