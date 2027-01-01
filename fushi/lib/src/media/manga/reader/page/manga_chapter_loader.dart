import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart'
    show MangaDownloadService;
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/library/online_manga_failure_text.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart'
    show mangaChapterDisplayName;
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/manga_json_writeback.dart'
    show readMangaJsonInBackground;
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/online_manga_reader_session.dart';
import 'package:fushi/src/media/manga/pdf_text_layer_backfill.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';
import 'package:fushi/src/media/manga/reader/page/manga_bookmarks_controller.dart'
    show MangaBookmarkChapterContext;
import 'package:fushi/src/media/manga/reader/page/manga_progress_recorder.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_ocr_controller.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart'
    show isKavitaChapterFinished;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart'
    show desktopWindowFullscreenSupported;
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';
import 'package:fushi_anki/fushi_anki.dart' show CardSourceLink;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:path/path.dart' as p;

/// 「落在末页」的起始页码：远大于任何章的页数，装载链在页数已知处把它钳到
/// `pageCount - 1`（[MangaChapterLoader] 的装载与在线直读落点都是 `clamp(0, n - 1)`）。
/// 换章往回翻时用它，让上一章**一开始**就停在末页，而不是先画第 0 页再跳。
const int kMangaLandOnLastPage = 1 << 30;

/// 漫画打开流程里的预期失败：卡片来源没带章节身份、条目没有章节、章节解析出零页。
///
/// 是源站 / 条目数据的运行期状态，不是编程错误：打开流程的 `on Exception` 错误边界接住它，记日志后进
/// 「加载失败」态 / 失败 toast。
final class MangaOpenException implements Exception {
  const MangaOpenException(this.message);

  final String message;

  @override
  String toString() => 'MangaOpenException: $message';
}

/// 一章装载时一次读定的阅读器设置：全局偏好 + 本书覆盖（[MangaReaderPreferences]
/// 已按覆盖解析好）。页面据此一次写齐自己的设置字段。
typedef MangaLoadedSettings = ({
  MangaSpreadPreference spreadPreference,
  int zoomSensitivity,
  bool widePageSolo,
  bool chromeFloating,
  MangaReaderPreferences readerPreferences,
});

/// [MangaChapterLoader] 装好的一章（不可变快照）：页面在一次 `setState` 里换上它。
final class MangaLoadedChapter {
  const MangaLoadedChapter({
    required this.row,
    required this.payload,
    required this.imagesDir,
    required this.mode,
    required this.spreads,
    required this.restoredSpread,
    required this.restoredPage,
    required this.restoredFraction,
    required this.hasSavedPosition,
    required this.pageSession,
    required this.relativePagePaths,
    required this.streaming,
  });

  /// 挂到页面上的书行（在线章是 `extractDir` 改成章目录的副本）。
  final EpubBookRow row;
  final MokuroPayload payload;
  final String imagesDir;
  final MangaReadingMode mode;
  final List<MangaSpreadEntry> spreads;

  /// 恢复落点：spread 下标、页号与页内 fraction（长条模式）。
  final int restoredSpread;
  final int restoredPage;
  final double restoredFraction;

  /// 落点来自库里存过的书级位置（进度会话据此记基线）。
  final bool hasSavedPosition;

  /// 本章的页会话；交给页面后归页面管（关旧开新）。
  final MangaReaderSession pageSession;

  /// 页图相对路径（页图服务的本地页表）。
  final List<String> relativePagePaths;

  /// 在线直读：阅读器内不触发、不接回任何 OCR（设计稿 2026-09-12 §1.2 / §1.3）。
  final bool streaming;
}

/// 漫画页交给 [MangaChapterLoader] 的最小视图：装载要读的页面状态，以及把装载
/// 结果（设置、已装载章、加载失败、本章未下载）落回页面的出口。
abstract interface class MangaChapterLoaderHost {
  /// 页面还挂着。
  bool get loaderHostAlive;

  /// 卡片来源回看会话（隔离会话：不选章、不写书架当前章）。
  bool get loaderHostSourceReviewActive;

  /// 当前挂着的书行 / 正文 / 页会话（直读页量尺寸回写、到货复核用）。
  EpubBookRow? get loaderHostBookRow;
  MokuroPayload? get loaderHostPayload;
  MangaReaderSession? get loaderHostPageSession;

  /// 当前章是在线直读 / 处于「本章未下载」态 / 正在换章。
  bool get loaderHostStreaming;
  bool get loaderHostChapterNotDownloaded;
  bool get loaderHostSwitchingChapter;

  /// 书架行找到了：书签身份就位、书签列表开始加载。
  void loaderHostBookRowLoaded(EpubBookRow row);
  Future<void> loaderHostCacheManga(EpubBookRow row);

  /// 换章 / 重载正文前清掉只对旧卷有效的页面状态（跨页锚点、朗读页号）。
  void loaderHostResetForNewVolume();

  /// 正文装不出来的唯一落点。
  void loaderHostPresentLoadFailure({EpubBookRow? row});

  /// 一次写齐本章生效的阅读器设置。
  void loaderHostApplySettings(MangaLoadedSettings settings);

  /// 本书覆盖里定了全屏：照覆盖切窗口全屏。
  Future<void> loaderHostSetFullscreen(bool fullscreen);

  /// 按本书生效设置定阅读模式，并按页面当前布局（横竖屏、单双页偏好）拆跨页。
  ({MangaReadingMode mode, List<MangaSpreadEntry> spreads}) loaderHostLayoutFor(
    MokuroPayload payload, {
    required MangaReaderPreferences preferences,
    required bool hasModeOverride,
    String? legacyMode,
  });

  /// 持久化书行的 uid（阅读位置子表键）；null = 无持久行。
  void loaderHostBindBookUid(String? bookUid);

  /// 换上装好的一章（页面 `setState`、关旧页会话、重装窗口文档、接回 OCR / 有声）。
  Future<void> loaderHostAdoptChapter(MangaLoadedChapter chapter);

  /// 书架条目选中了一章（换章前）：「已经是最后一章」提示归零。
  void loaderHostShelfChapterSelected();

  /// Kavita 条目开章对账；返回刚采用的服务器进度页（非 Kavita / 未采用为 null）。
  Future<int?> loaderHostAttachKavita(
    EpubBookRow row,
    OnlineMangaLibraryEntry entry,
    OnlineMangaChapter chapter,
  );

  /// 当前 Kavita 章开章时的落点页（落到末页为 null）。
  void loaderHostNoteKavitaLanding(int? page);

  /// 进「本章未下载」态（直读也没成）：清掉旧章正文。
  void loaderHostPresentNotDownloaded(EpubBookRow row);

  /// 直读页量到真实尺寸后回写正文（不重建、不重排）。
  void loaderHostPatchPayload(MokuroPayload payload);
}

/// 漫画阅读器的「装载 / 换章」：开书（本地卷 / 书架在线条目）、按章装载（已下载走
/// 章目录、未下载在线直读）、阅读器设置与本书覆盖的解析、阅读位置恢复、「本章未下载」
/// 态下的下载监视与到货自动装载。书架在线条目的「章」上下文（服务、条目、当前章）
/// 只在这里写。产出不可变的 [MangaLoadedChapter] 交给页面换正文。与设计系统无关
/// （纯逻辑）。
final class MangaChapterLoader implements MangaBookmarkChapterContext {
  MangaChapterLoader({
    required MangaChapterLoaderHost host,
    required FushiDatabase database,
    required PreferencesRepository prefs,
    required OnlineMangaLibraryService Function(OnlineMangaRuntimeKind runtime)
    libraryService,
    required MangaDownloadService Function() downloads,
    required Directory Function() temporaryDirectory,
    required MangaProgressRecorder progress,
    required MangaReaderOcrController ocr,
    required String bookKey,
    int? initialPage,
    int? initialChapterIndex,
    String? initialChapterKey,
    CardSourceLink? sourceReview,
  }) : _host = host,
       _database = database,
       _prefs = prefs,
       _libraryService = libraryService,
       _downloads = downloads,
       _temporaryDirectory = temporaryDirectory,
       _progress = progress,
       _ocr = ocr,
       _bookKey = bookKey,
       _initialPage = initialPage,
       _initialChapterIndex = initialChapterIndex,
       _initialChapterKey = initialChapterKey,
       _sourceReview = sourceReview;

  final MangaChapterLoaderHost _host;
  final FushiDatabase _database;
  final PreferencesRepository _prefs;
  final OnlineMangaLibraryService Function(OnlineMangaRuntimeKind runtime)
  _libraryService;
  final MangaDownloadService Function() _downloads;
  final Directory Function() _temporaryDirectory;
  final MangaProgressRecorder _progress;
  final MangaReaderOcrController _ocr;

  /// `EpubBooks` 主键，以及调用方点名的起始章 / 页（只作用于首次装载）。
  final String _bookKey;
  final int? _initialPage;
  final int? _initialChapterIndex;
  final String? _initialChapterKey;

  /// 卡片来源定位；它的位置只在首次装载时套用一次（[_sourceLocatorApplied]）。
  final CardSourceLink? _sourceReview;
  bool _sourceLocatorApplied = false;

  // ── 书架在线条目的「章」上下文 ──────────────────────────────────────
  //
  // 只在从书架打开一条在线漫画时非空。三个字段一起构成「我现在读的是这本书的
  // 第几章」，是换章、每章进度落库和读完标记的唯一依据。
  OnlineMangaLibraryService? _shelfService;
  OnlineMangaLibraryEntry? _shelfEntry;
  int _shelfChapterIndex = -1;

  OnlineMangaLibraryService? get shelfService => _shelfService;
  @override
  OnlineMangaLibraryEntry? get shelfEntry => _shelfEntry;
  int get shelfChapterIndex => _shelfChapterIndex;

  /// 当前章在书架体系里的身份；非书架在线条目为 null。
  @override
  String? get shelfChapterKey {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry == null ||
        _shelfChapterIndex < 0 ||
        _shelfChapterIndex >= entry.chapters.length) {
      return null;
    }
    return entry.chapters[_shelfChapterIndex].key;
  }

  /// 栏主标题：书架在线条目 = 章节名；本地卷 = 书名。
  String get chapterTitle {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry != null &&
        _shelfChapterIndex >= 0 &&
        _shelfChapterIndex < entry.chapters.length) {
      return mangaChapterDisplayName(entry.chapters[_shelfChapterIndex]);
    }
    return _host.loaderHostBookRow?.title ?? '';
  }

  /// 栏副标题（第二行）：书架在线条目 = 作品名；本地卷没有第二行。
  String? get seriesTitle {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry != null &&
        _shelfChapterIndex >= 0 &&
        _shelfChapterIndex < entry.chapters.length) {
      return entry.series.title;
    }
    return null;
  }

  /// 整卷标题（OCR 任务名等）：书架在线条目 = `作品 · 章`；本地卷 = 书名。
  String get volumeDisplayTitle {
    final String? series = seriesTitle;
    return series == null ? chapterTitle : '$series · $chapterTitle';
  }

  /// 「本章未下载」态下观察下载表的订阅：任务表一变就复核磁盘判据。
  StreamSubscription<void>? _downloadWatch;

  /// 到货复核的失败提示：同一章同一种失败只提示一次。
  final MangaNavigationNoticeOnce _arrivedReloadNotice =
      MangaNavigationNoticeOnce();

  void dispose() {
    unawaited(_downloadWatch?.cancel());
    _downloadWatch = null;
  }

  // ── 开书 ─────────────────────────────────────────────────────────────

  /// 开书：按书架行分流到书架在线条目（[_loadOnlineBookFromShelf]）或本地卷
  /// （[_loadLocalPayload]）。
  Future<void> loadBook() async {
    EpubBookRow? row = await _database.getEpubBook(_bookKey);
    if (!_host.loaderHostAlive) return;
    if (row == null) {
      // 书架行不存在：以前静默置失败，反馈里只有「打不开」而日志空白（PcMiHjNbaB）。
      ErrorLogService.instance.log(
        'MangaFushiPage.load',
        StateError('manga shelf row missing: bookKey=$_bookKey'),
        StackTrace.current,
      );
      _host.loaderHostPresentLoadFailure();
      return;
    }
    _host.loaderHostBookRowLoaded(row);
    final OnlineMangaLibraryEntry? onlineEntry =
        OnlineMangaLibraryEntry.tryParse(row.sourceMetadata);
    if (onlineEntry != null) {
      await _loadOnlineBookFromShelf(row, onlineEntry);
      return;
    }
    // 来源扫描进来的卷：内容不在本机、又归打开时现取的（占位行 / 「仅索引」来源）先取回来，
    // 其余是空操作。判据只在 cacheMangaVolume 写一次。
    if (row.sourceId != null) {
      try {
        await _host.loaderHostCacheManga(row);
        // 取回时页数 / 封面 / 占位标记都改了，后面用新行。
        row = await _database.getEpubBook(_bookKey) ?? row;
      } on Object catch (error, stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.cacheVolume',
          error,
          stack,
        );
        if (_host.loaderHostAlive) _host.loaderHostPresentLoadFailure(row: row);
        return;
      }
      if (!_host.loaderHostAlive) return;
    }
    // 存储契约（与 PDF 同构）：extractDir/epubPath 指向 manga.json；页图在
    // 同目录的 images/ 下（manga.json 里的 url 是 images/ 内正斜杠相对路径）。
    await _loadLocalPayload(
      row: row,
      mangaJsonPath: p.join(
        rootRegistry.localPathOrEmpty(row.extractDir),
        row.epubPath,
      ),
      start: _initialPage == null ? null : mangaPageStart(_initialPage),
    );
  }

  /// 从一份本地 `manga.json + images/` 装载正文。
  ///
  /// 本地导入卷与**已下载的在线章**共用这一条：后者的章目录就是同一个形状
  /// （设计稿 2026-09-12 §2.1），阅读器不再有第二条「在线」装载路径。[row] 是要挂到
  /// 页面上的行——在线章传的是 `extractDir` 改成章目录的副本，整卷 OCR
  /// 接回、缓存恢复、卡图路径都据此定位。
  ///
  /// [start] 非空 = 调用方已定好起始页（在线章按它那一章的进度算好）；null = 本地
  /// 卷，按它唯一那一章（[kLocalVolumeChapterKey]）的进度恢复。
  ///
  /// [preparsed]：调用方已读并解析过这份 `manga.json`（已下载判据的产物），直接用，
  /// 不再读盘解析第二遍。
  Future<void> _loadLocalPayload({
    required EpubBookRow row,
    required String mangaJsonPath,
    MangaChapterStart? start,
    MokuroPayload? preparsed,
  }) async {
    // 锚点是页索引，只对当前这一卷有效；朗读的页号同理：换章 / 重载正文即停。
    _host.loaderHostResetForNewVolume();
    final File jsonFile = File(mangaJsonPath);
    if (preparsed == null && !jsonFile.existsSync()) {
      ErrorLogService.instance.log(
        'MangaFushiPage.load',
        StateError(
          'manga.json missing: bookKey=${row.bookKey} '
          'extractDir=${rootRegistry.tryResolveNullable(row.extractDir)} '
          'path=$mangaJsonPath',
        ),
        StackTrace.current,
      );
      _host.loaderHostPresentLoadFailure(row: row);
      return;
    }
    final String imagesDir = p.join(p.dirname(mangaJsonPath), 'images');

    // 大书的 manga.json 读 + 解析都在后台 isolate（不卡 UI）。
    MokuroPayload payload =
        preparsed ?? await readMangaJsonInBackground(mangaJsonPath);
    // 由 PDF 转来、还没提取过文字层的卷（加这一步之前导入的）：开书时补一次。
    // 判据先看内存里的版本号，只有确实要补才碰 PDFium。
    if (payload.pdfTextLayerVersion == null &&
        File(
          p.join(p.dirname(mangaJsonPath), PdfImporter.kPdfFileName),
        ).existsSync()) {
      payload =
          await MangaPdfTextLayer.ensure(p.dirname(mangaJsonPath)) ?? payload;
    }
    if (!_host.loaderHostAlive) return;
    await _presentPayload(
      row: row,
      payload: payload,
      imagesDir: imagesDir,
      openSession: (List<String> relativePagePaths) => LocalMangaPageProvider(
        imagesRoot: Directory(imagesDir),
        relativePaths: relativePagePaths,
      ).open(),
      start: start,
    );
  }

  /// 读全局偏好与本书覆盖，交页面一次写齐。返回本书覆盖里**显式**定过阅读模式
  /// （含「自动」）与否、生效的阅读器偏好；页面已卸载返回 null（什么都不写：
  /// 音量键接管不能在页面交还之后再抢回来）。
  Future<({MangaReaderPreferences preferences, bool hasModeOverride})?>
  _applyReaderSettings(EpubBookRow row) async {
    MangaReaderPreferences readerPreferences = _prefs.mangaReaderPreferences;
    // 这本书的覆盖里是否**显式**定过阅读模式（含「自动」）：定过就压过旧列。
    bool readerOverrideHasMode = false;
    bool hasFullscreenOverride = false;
    bool hasKeepScreenOnOverride = false;
    if (row.uid.isNotEmpty) {
      try {
        final MangaReaderOverrideRow? override = await _database
            .getMangaReaderOverride(row.uid);
        if (override != null && !override.deleted) {
          final Object? decoded = jsonDecode(override.overridesJson);
          if (decoded is Map) {
            hasFullscreenOverride = decoded['fullscreen'] is bool;
            hasKeepScreenOnOverride = decoded['keepScreenOn'] is bool;
            readerOverrideHasMode =
                decoded.containsKey('mode') || decoded.containsKey('autoMode');
            readerPreferences = MangaReaderPreferences.resolve(
              readerPreferences,
              decoded.cast<String, Object?>(),
            );
          }
        }
      } on Object catch (error, stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.readerOverride',
          error,
          stack,
        );
      }
    }
    if (!_host.loaderHostAlive) return null;
    _host.loaderHostApplySettings((
      spreadPreference: MangaSpreadPreferenceKey.fromKey(
        _prefs.mangaSpreadPreference,
      ),
      zoomSensitivity: _prefs.mangaZoomSensitivity.clamp(
        kMangaZoomSensitivityMin,
        kMangaZoomSensitivityMax,
      ),
      widePageSolo: _prefs.mangaWidePageSolo,
      chromeFloating: _prefs.mangaChromeFloating,
      readerPreferences: readerPreferences,
    ));
    try {
      // 没有本书覆盖时不碰 wakelock：openMedia 已按全局「保持屏幕常亮」设好，漫画
      // 默认值（true）不能把用户全局关掉的常亮再打开。
      if (hasKeepScreenOnOverride) {
        MediaSessionWakelock.setCurrent(enable: readerPreferences.keepScreenOn);
      }
      if (hasFullscreenOverride && desktopWindowFullscreenSupported) {
        await _host.loaderHostSetFullscreen(readerPreferences.fullscreen);
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.restoreDevicePreferences',
        error,
        stack,
      );
    }
    return (
      preferences: readerPreferences,
      hasModeOverride: readerOverrideHasMode,
    );
  }

  /// 把一份已解析的 [payload] 装进阅读器：偏好 / 覆盖 / 阅读模式 / 进度恢复 / 页会话
  /// 挂接。本地卷、已下载的在线章（[_loadLocalPayload]）与在线直读章
  /// （[_openStreamingChapter]）共用这一条，只有页会话来源不同。
  ///
  /// [streaming] = 在线直读：阅读器内不触发、不接回任何 OCR（设计稿 2026-09-12
  /// §1.2 / §1.3 仍有效；OCR 只对下载完成的章在阅读器外起）。
  Future<void> _presentPayload({
    required EpubBookRow row,
    required MokuroPayload payload,
    required String imagesDir,
    required Future<MangaReaderSession> Function(List<String> relativePagePaths)
    openSession,
    MangaChapterStart? start,
    bool streaming = false,
  }) async {
    final ({MangaReaderPreferences preferences, bool hasModeOverride})?
    settings = await _applyReaderSettings(row);
    if (settings == null || !_host.loaderHostAlive) return;

    // 阅读模式优先级：每作品覆盖 > 旧列 `epub_books.manga_reading_mode` > 全局
    // （autoMode 时按页图长宽比中位数自动判定）。
    //
    // 旧列不能排在覆盖之前：v112 迁移恰恰给「用过旧模式切换按钮」的书写了覆盖行，
    // 若旧列压制覆盖，用户在新面板里选 pagedVertical / webtoonGaps 会写进覆盖却
    // 仍按旧列的 spread/webtoon 渲染——设置看起来没生效。旧列保留为回退，降级回
    // 旧版本照样能读。
    final ({MangaReadingMode mode, List<MangaSpreadEntry> spreads}) layout =
        _host.loaderHostLayoutFor(
          payload,
          preferences: settings.preferences,
          hasModeOverride: settings.hasModeOverride,
          legacyMode: row.mangaReadingMode,
        );
    final MangaReadingMode mode = layout.mode;
    final List<String> relativePagePaths = payload.images
        .map((MokuroImage image) => mangaImageRelativePath(image.url))
        .toList(growable: false);
    final MangaReaderSession pageSession = await openSession(relativePagePaths);
    if (!_host.loaderHostAlive) {
      await pageSession.close();
      return;
    }

    // 恢复进度：sectionIndex = 0-based 页码；webtoon 的页内 fraction 从 charOffset
    // （千分比 0..1000）换算回来。键 = 书行 uid（行在手直接取）。
    final String? bookUid = row.uid.isEmpty ? null : row.uid;
    _host.loaderHostBindBookUid(bookUid);
    int restoredPage = 0;
    double restoredFraction = 0;
    // 单章作品的书级进度（它唯一那一章的状态）既是恢复来源，也是进度会话的基线（指定
    // 起始页时同样要读：会话得知道库里原本是什么，才能裁决之后的写入与外部落地）。
    // 章节式作品没有书级进度，起始页由开章方按那一章的状态带来（[start]）。
    final BookProgressShape shape = row.progressShape;
    final bool bookLevel = bookUid != null && shape.hasBookLevel;
    ReaderPosition? saved;
    if (bookLevel) {
      try {
        final ReaderProgressStore store = ReaderProgressStore(_database);
        // 按存档恢复的才先与服务器对一次；点名了起始页 / 卡片来源回看不等。
        saved = start == null && _sourceReview == null
            ? await store.readForOpening(bookUid)
            : await store.findByBookUid(bookUid);
      } catch (e, stack) {
        ErrorLogService.instance.log('MangaFushiPage.restore', e, stack);
      }
      if (!_host.loaderHostAlive) return;
    }
    _progress.openVolumeSession(
      bookUid: bookLevel ? bookUid : null,
      shape: shape,
      opened: saved,
    );
    if (start != null) {
      final MangaChapterStart landing = clampMangaChapterStart(
        start,
        pageCount: payload.images.length,
        continuous: mode.isContinuous,
      );
      restoredPage = landing.page;
      restoredFraction = landing.fraction;
    } else if (saved != null &&
        saved.sectionIndex >= 0 &&
        saved.sectionIndex < payload.images.length) {
      restoredPage = saved.sectionIndex;
      if (mode.isContinuous) {
        restoredFraction = mangaCharOffsetToWebtoonFraction(saved.charOffset);
      }
    }
    final int? sourcePage = _sourceReview?.pageIndex;
    if (!_sourceLocatorApplied && sourcePage != null) {
      restoredPage = sourcePage;
      if (restoredPage >= payload.images.length) {
        await pageSession.close();
        if (!_host.loaderHostAlive) return;
        _host.loaderHostPresentLoadFailure();
        return;
      }
      restoredFraction = 0;
      _sourceLocatorApplied = true;
    }

    unawaited(_downloadWatch?.cancel());
    _downloadWatch = null;
    await _host.loaderHostAdoptChapter(
      MangaLoadedChapter(
        row: row,
        payload: payload,
        imagesDir: imagesDir,
        mode: mode,
        spreads: layout.spreads,
        restoredSpread: mangaRestoreSpreadFromProgress(
          layout.spreads,
          restoredPage,
        ),
        restoredPage: restoredPage,
        restoredFraction: restoredFraction,
        hasSavedPosition: saved != null,
        pageSession: pageSession,
        relativePagePaths: relativePagePaths,
        streaming: streaming,
      ),
    );
  }

  Future<void> _loadOnlineBookFromShelf(
    EpubBookRow row,
    OnlineMangaLibraryEntry entry,
  ) async {
    try {
      final OnlineMangaLibraryService service = _libraryService(entry.runtime);
      // 书签跳转按章键点名：章下标会随源更新漂移，按键找；找不到就当没点名，
      // 起始页也作废（它属于那一章）。
      final String? requestedKey = _initialChapterKey;
      final int keyedIndex = requestedKey == null
          ? -1
          : entry.indexOfChapterKey(requestedKey);
      final int? explicitPage = requestedKey != null && keyedIndex < 0
          ? null
          : _initialPage;
      int chapterIndex = mangaReaderOpenChapterIndex(
        entry,
        await _database.getMangaChapterStates(row.uid),
        requested: keyedIndex >= 0 ? keyedIndex : _initialChapterIndex,
        target: MangaResumeTargetKey.fromKey(_prefs.mangaResumeTarget),
      );
      final CardSourceLink? sourceReview = _sourceReview;
      if (!_sourceLocatorApplied &&
          sourceReview != null &&
          sourceReview.chapterId == null) {
        throw const MangaOpenException(
          'The card source has no chapter identity',
        );
      }
      if (!_sourceLocatorApplied && sourceReview?.chapterId != null) {
        chapterIndex = entry.chapters.indexWhere(
          (OnlineMangaChapter chapter) =>
              chapter.key == sourceReview!.chapterId,
        );
      }
      if (chapterIndex < 0) {
        throw const MangaOpenException('The manga has no chapters');
      }
      // 一次性目录迁移：旧条目从 `<runtimeRoot>/library` / `fushi_books` 搬进
      // 下载根 `<下载根>/manga/<bookKey>`，章目录才有地方落。
      row = await service.ensureBookDirectory(row);
      if (_host.loaderHostSourceReviewActive) {
        entry = entry.copyWith(currentChapterIndex: chapterIndex);
      } else if (entry.currentChapterIndex != chapterIndex) {
        entry = await service.selectChapter(
          bookKey: row.bookKey,
          entry: entry,
          chapterKey: entry.chapters[chapterIndex].key,
        );
        chapterIndex = entry.currentChapterIndex!;
      }
      await openShelfChapter(
        row: row,
        service: service,
        entry: entry,
        chapterIndex: chapterIndex,
        explicitInitialPage: explicitPage,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.loadOnlineShelf',
        error,
        stack,
      );
      if (_host.loaderHostAlive) _host.loaderHostPresentLoadFailure(row: row);
    }
  }

  // ── 换章 ─────────────────────────────────────────────────────────────

  /// 打开书架条目的第 [chapterIndex] 章。
  ///
  /// 首次进入和「换章」共用这一条路径，所以换章不会走出任何首次进入没走过的
  /// 分支——OCR 接回、进度恢复全部一致。
  ///
  /// 已下载的章（判据只问 [isChapterDownloaded]）从章目录按本地卷装载；未下载的章
  /// 在线直读（[_openStreamingChapter]，2026-09-26 用户撤回设计稿 §1.1「必须先下载
  /// 再读」）。直读失败（源不可用 / 页表为空 / 首屏页取不到）才退到「本章未下载」态，
  /// 由用户入队或换章，下载表一变就复核。
  ///
  /// [landOnLastPage]：往回翻进上一章时直接以末页作为**起始页**装载（BUG-3222）。
  /// 此前是按章级进度（多半是第 0 页）装好、首帧画出来之后再跳页
  /// 翻到末页——用户先看到上一章开头闪一下，再看到它滑到末尾。页数在装载前
  /// 未知，所以用 [kMangaLandOnLastPage] 这个「越界即末页」的页码交给装载链，
  /// 由已知页数的那一层（[_presentPayload] / 直读落点）钳到末页。
  Future<void> openShelfChapter({
    required EpubBookRow row,
    required OnlineMangaLibraryService service,
    required OnlineMangaLibraryEntry entry,
    required int chapterIndex,
    bool landOnLastPage = false,
    int? explicitInitialPage,
  }) async {
    final OnlineMangaChapter chapter = entry.chapters[chapterIndex];
    _shelfService = service;
    _shelfEntry = entry;
    _shelfChapterIndex = chapterIndex;
    _host.loaderHostShelfChapterSelected();
    final Directory chapterDir = mangaChapterDirectory(
      rootRegistry.localPathOrEmpty(row.extractDir),
      chapter.key,
    );
    // 判据解析出的 payload 直接交给装载（manga-4）：判「已下载」本来就要读并
    // 解析整份 manga.json，装载再读一遍是同一份字节的第二次解析。
    final MokuroPayload? downloadedPayload = await readDownloadedChapterPayload(
      chapterDir,
    );
    final bool downloaded = downloadedPayload != null;
    // 每章进度：切回读过一半的旧章要落回原页，而不是从头开始（v88 前
    // selectChapter 会把唯一那行 reader_positions 清零，上一章位置永久丢失）。
    //
    // 书架在线章**一律显式给页码**（读到一半给 lastPage，其余给 0），不能留
    // null：`_loadLocalPayload` 在 `start == null` 时会回落到整本**唯一
    // 那行** `reader_positions`，而那一行装的是**上一章**读到哪。读完第 3 话第
    // 20 页 → 自动换到未读的第 4 话 → 第 4 话从第 20 页开始，整章整章跳过内容。
    // 每章进度的真相源是 `manga_chapter_states`；书级那行只服务单章 / 本地条目。
    //
    // Kavita 条目：读章进度前先与服务器对账（可能改写本章进度，下面照常按章进度
    // 落页）。非 Kavita 直接返回；离线 / 超时放行，永不抛错、不卡开章。
    final int? kavitaAdoptedPage = await _host.loaderHostAttachKavita(
      row,
      entry,
      chapter,
    );
    // 章会话先于起始页的读取开：基线是开章此刻库里那一行，之后落进来的更新都按裁决
    // 处理（先读起始页再开会话，夹在中间的落地会被当成本机翻过页）。
    await _progress.openChapterSession(
      bookUid: row.uid,
      shape: row.progressShape,
      chapterKey: chapter.key,
    );
    if (!_host.loaderHostAlive) return;
    // 落点是阅读器自己挑的（续读点 / 采用的服务器页），不是用户点名或往回翻过来的。
    final bool resumed = explicitInitialPage == null && !landOnLastPage;
    MangaChapterStart start = mangaPageStart(
      landOnLastPage ? kMangaLandOnLastPage : 0,
    );
    if (explicitInitialPage != null) {
      // 调用方点名的页（首次装载）：不再按章级进度挑页。
      start = mangaPageStart(explicitInitialPage);
    } else if (!landOnLastPage &&
        kavitaAdoptedPage != null &&
        !isKavitaChapterFinished(
          page: kavitaAdoptedPage,
          totalPages: switch (chapter.raw['pages']) {
            final int pages => pages,
            _ => 0,
          },
        )) {
      // 刚采用了服务器进度（别的设备读到这一页）：就从这一页开始。本地章若标着
      // 已读，章级续读点会算成 0（重读语义），把刚采用的页吞掉。
      start = mangaPageStart(kavitaAdoptedPage);
    } else if (!landOnLastPage && row.uid.isNotEmpty) {
      final MangaChapterStateRow? state = await _database.getMangaChapterState(
        bookUid: row.uid,
        chapterKey: chapter.key,
      );
      // 读完过的章怎么开由「重新打开时」偏好决定：跳过读完的章节（furthest）=
      // 从头看（「重读」是明确意图）；最后阅读位置 = 落回上次停下的那一页，停在
      // 末尾才从头。
      start = resolveMangaChapterResumePoint(
        state,
        target: MangaResumeTargetKey.fromKey(_prefs.mangaResumeTarget),
      );
    }
    _host.loaderHostNoteKavitaLanding(
      start.page == kMangaLandOnLastPage ? null : start.page,
    );
    if (!_host.loaderHostAlive) return;
    if (!downloaded) {
      if (await _openStreamingChapter(
        row: row,
        service: service,
        entry: entry,
        chapter: chapter,
        chapterDir: chapterDir,
        start: start,
      )) {
        _progress.markChapterPresented(
          presented: _host.loaderHostAlive && _host.loaderHostPayload != null,
          resumed: resumed,
        );
        return;
      }
      if (!_host.loaderHostAlive) return;
      _host.loaderHostPresentNotDownloaded(row);
      _watchDownloadsForCurrentChapter();
      return;
    }
    // 换章：先不再观察旧章的整卷任务（任务本身照跑），装好新章后按目录接回。
    _ocr.detachVolumeObserver();
    final File mangaJson = mangaChapterJsonFile(chapterDir);
    await _loadLocalPayload(
      row: row.copyWith(
        epubPath: p.basename(mangaJson.path),
        extractDir: Value<StoredPath?>(rootRegistry.toStored(chapterDir.path)),
      ),
      mangaJsonPath: mangaJson.path,
      start: start,
      preparsed: downloadedPayload,
    );
    _progress.markChapterPresented(
      presented: _host.loaderHostAlive && _host.loaderHostPayload != null,
      resumed: resumed,
    );
  }

  /// 在线直读 [chapter]：解析页表 → 开 [OnlineMangaReaderSession] → 先取落点页量
  /// 尺寸 → 占位几何的 payload 交给 [_presentPayload]。
  ///
  /// 返回 false = 直读不成（已记日志、已 toast），调用方退到「本章未下载」态；
  /// 页面已卸载时返回 true（调用方什么都不用再做）。
  Future<bool> _openStreamingChapter({
    required EpubBookRow row,
    required OnlineMangaLibraryService service,
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
    required Directory chapterDir,
    required MangaChapterStart start,
  }) async {
    OnlineMangaReaderSession? pendingSession;
    try {
      final OnlineMangaRuntimeAdapter adapter = service.adapter;
      final List<OnlineMangaPageRef> pages = await adapter.resolveChapterPages(
        entry: entry,
        chapter: chapter,
      );
      if (pages.isEmpty) {
        throw const MangaOpenException('The chapter has no pages');
      }
      if (!_host.loaderHostAlive) return true;
      final OnlineMangaPageCancellable? cancellable =
          adapter is OnlineMangaPageCancellable
          ? adapter as OnlineMangaPageCancellable
          : null;
      final OnlineMangaChapterPageRefs pageRefs = OnlineMangaChapterPageRefs(
        adapter: adapter,
        entry: entry,
        chapter: chapter,
        pages: pages,
      );
      late final OnlineMangaReaderSession session;
      session = await OnlineMangaReaderSession.open(
        cacheRoot: Directory(
          AppStorageArea.mangaStreamCacheTemp.pathUnder(
            _temporaryDirectory().path,
          ),
        ),
        bookKey: row.bookKey,
        chapterKey: chapter.key,
        pageIdentities: <String>[
          for (int index = 0; index < pages.length; index++)
            'online\u001f${row.bookKey}\u001f${chapter.key}\u001f$index'
                '\u001f${pages[index].sourceUrl ?? ''}',
        ],
        // 取页引用可能随运行时重启整份作废（桌面 sidecar 装 / 更新 / 卸扩展即重启，
        // BUG-4917）：经页表持有者取，失效时它重解析换新引用；身份串上面已定，不变。
        fetchPage: pageRefs.fetch,
        cancelPages: cancellable == null
            ? null
            : (Iterable<int> indices) => cancellable.cancelChapterPages(
                <OnlineMangaPageRef>[for (final int i in indices) pageRefs[i]],
              ),
        onPageMeasured: (int index, int width, int height) =>
            _onStreamingPageMeasured(session, index, width, height),
      );
      pendingSession = session;
      // 先取落点页：源不可用就在这里失败、退回「本章未下载」态，不留一屏坏图；
      // 顺带拿它的真实比例当全章占位几何（比固定竖版比例更接近，自动阅读模式的
      // 长宽比判定也据此）。其余页的真实尺寸在取到时回写（JS 侧图片 load 时自校正）。
      final int landing = start.page.clamp(0, pages.length - 1);
      final MangaPageBytes first = await session.page(landing);
      if (!_host.loaderHostAlive) {
        await session.close();
        return true;
      }
      final MokuroSize placeholder = first.hasDimensions
          ? MokuroSize(first.width!.toDouble(), first.height!.toDouble())
          : const MokuroSize(1000, 1414);
      final MokuroPayload payload = MokuroPayload(
        images: <MokuroImage>[
          for (int index = 0; index < pages.length; index++)
            MokuroImage(
              url: streamingPageUrl(p.basename(chapterDir.path), index),
              size: placeholder,
              blocks: const <MokuroBlock>[],
            ),
        ],
      );
      // 换章：先不再观察旧章的整卷任务（任务本身照跑）。
      _ocr.detachVolumeObserver();
      // 交出去之后会话归阅读器管（页面挂上或装载链自己关），这里不再关。
      pendingSession = null;
      await _presentPayload(
        row: row.copyWith(
          epubPath: p.basename(mangaChapterJsonFile(chapterDir).path),
          extractDir: Value<StoredPath?>(
            rootRegistry.toStored(chapterDir.path),
          ),
        ),
        payload: payload,
        imagesDir: session.directory.path,
        openSession: (List<String> _) async => session,
        start: start,
        streaming: true,
      );
      return true;
    } on Exception catch (error, stack) {
      await pendingSession?.close();
      ErrorLogService.instance.log(
        'MangaFushiPage.openStreamingChapter',
        error,
        stack,
      );
      if (_host.loaderHostAlive) {
        FushiToast.show(
          // 原始异常已进上面的错误日志；toast 只给归一后的短句。
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
      return false;
    }
  }

  /// 直读页取到真实尺寸：回写内存里的 payload，之后重建窗口 / 单双页判定按真值走。
  /// 不重建 spread——JS 侧图片 load 时已自行校正页框比例。
  void _onStreamingPageMeasured(
    OnlineMangaReaderSession session,
    int index,
    int width,
    int height,
  ) {
    final MokuroPayload? payload = _host.loaderHostPayload;
    if (!_host.loaderHostAlive ||
        !_host.loaderHostStreaming ||
        !identical(session, _host.loaderHostPageSession) ||
        payload == null ||
        index < 0 ||
        index >= payload.images.length) {
      return;
    }
    final MokuroImage previous = payload.images[index];
    if (previous.size.width == width && previous.size.height == height) {
      return;
    }
    final List<MokuroImage> images = List<MokuroImage>.of(payload.images);
    images[index] = MokuroImage(
      url: previous.url,
      size: MokuroSize(width.toDouble(), height.toDouble()),
      blocks: previous.blocks,
    );
    _host.loaderHostPatchPayload(
      MokuroPayload(images: images, ocr: payload.ocr),
    );
  }

  // ── 「本章未下载」态 ─────────────────────────────────────────────────

  /// 「本章未下载」态：把当前章交给下载服务。
  Future<void> enqueueCurrentChapterDownload() async {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry == null ||
        _shelfChapterIndex < 0 ||
        _shelfChapterIndex >= entry.chapters.length) {
      return;
    }
    try {
      await _downloads().enqueueChapter(
        entry: entry,
        chapter: entry.chapters[_shelfChapterIndex],
        autoOcr: false,
      );
      if (_host.loaderHostAlive) {
        FushiToast.show(msg: t.manga_chapter_download_queued);
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.enqueue', error, stack);
      if (_host.loaderHostAlive) {
        FushiToast.show(msg: '$error', severity: ToastSeverity.error);
      }
    }
  }

  /// 「本章未下载」态下盯着下载表：本章下完就自动装载，用户不用退出重进。
  void _watchDownloadsForCurrentChapter() {
    if (_downloadWatch != null) return;
    _downloadWatch = _downloads().watchJobs().listen(
      (_) => unawaited(_reloadIfCurrentChapterArrived()),
      onError: (Object error, StackTrace stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.watchDownloads',
          error,
          stack,
        );
      },
    );
  }

  /// 下载表每变一次就试一次：同一章同一种失败只提示一次（[_arrivedReloadNotice]），日志每次照记。
  Future<void> _reloadIfCurrentChapterArrived() => guardMangaChapterNavigation(
    'reloadArrivedChapter',
    _reloadIfCurrentChapterArrivedUnguarded,
    mounted: () => _host.loaderHostAlive,
    notice: _arrivedReloadNotice,
    noticeScope: shelfChapterKey ?? '',
    // 这一章装上了（不再是「本章未下载」态）：之前记下的失败作废，以后它再失败照常提示。
    succeeded: () =>
        _host.loaderHostAlive && !_host.loaderHostChapterNotDownloaded,
  );

  Future<void> _reloadIfCurrentChapterArrivedUnguarded() async {
    final OnlineMangaLibraryService? service = _shelfService;
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final EpubBookRow? row = _host.loaderHostBookRow;
    final String? chapterKey = shelfChapterKey;
    if (!_host.loaderHostAlive ||
        !_host.loaderHostChapterNotDownloaded ||
        _host.loaderHostSwitchingChapter ||
        service == null ||
        entry == null ||
        row == null ||
        chapterKey == null) {
      return;
    }
    if (!await isChapterDownloaded(
      rootRegistry.localPathOrEmpty(row.extractDir),
      chapterKey,
    )) {
      return;
    }
    if (!_host.loaderHostAlive || !_host.loaderHostChapterNotDownloaded) {
      return;
    }
    await openShelfChapter(
      row: row,
      service: service,
      entry: entry,
      chapterIndex: _shelfChapterIndex,
    );
  }
}
