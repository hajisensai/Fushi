/// 在线漫画书架契约（[OnlineMangaRuntimeAdapter]）在 Mihon 扩展宿主上的实现。
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart' show BuildContext, Navigator;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/manga/online/mokuro_sidecar_fetch.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/manga_global_search_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_solver.dart';
import 'package:fushi/src/media/manga/mihon/mihon_enabled_sources.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime_factory.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_url.dart';
import 'package:fushi/src/media/manga/mihon/quirks/comico_magazine_comic_quirk.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_login.dart';

/// 从一个已就绪的 [MihonManager] 直接建服务。
///
/// 源浏览页手上本来就有 manager，没必要为了「加入书架」再绕一次 AppModel；而
/// 跨运行时的分派（书架/作品页只有 bookKey，不知道该找谁）走
/// `OnlineSourcesHost.onlineMangaLibraryService`。
OnlineMangaLibraryService mihonOnlineLibraryService(MihonManager manager) =>
    OnlineMangaLibraryService(
      database: manager.database,
      rootDirectory: manager.rootDirectory,
      adapter: MihonLibraryAdapter(manager),
    );

/// Mihon：取图必须经扩展自己的 OkHttp 客户端（拦截器、cookie、按请求头）。
class MihonMangaPageRef extends OnlineMangaPageRef {
  const MihonMangaPageRef({
    required super.index,
    required this.context,
    required this.page,
  });

  final MihonSourceContext context;
  final MihonPage page;

  /// 优先扩展原样给的图片地址：桌面上 [MihonPage.resolvedUrl] 是 sidecar 进程内的
  /// 代理地址，既对不上 OCR sidecar 里的源站地址，也每次重启都变。
  @override
  String? get sourceUrl {
    final String? original = page.sourceImageUrl;
    return original != null && original.isNotEmpty
        ? original
        : page.resolvedUrl;
  }

  @override
  String? get pageKey => page.pageKey;
}

class MihonLibraryAdapter
    implements
        OnlineMangaRuntimeAdapter,
        MangaOcrSidecarProvider,
        OnlineMangaLoginCapable,
        OnlineMangaWebUrlCapable,
        OnlineMangaLanguageScoped,
        OnlineMangaSourceSearchCapable,
        OnlineMangaPageCancellable,
        OnlineMangaChallengeSolver {
  const MihonLibraryAdapter(
    this.manager, {
    this.presetContext,
    this.comicoQuirk,
  });

  final MihonManager manager;

  @override
  Object get challengeRuntime => manager.runtime;

  @override
  bool canSolveChallenge(Object? error) =>
      canSolveMihonCloudflare(runtime: manager.runtime, error: error);

  @override
  Future<bool> solveChallenge(Object? error) =>
      solveMihonCloudflare(runtime: manager.runtime, error: error);

  @override
  Future<String?> fetchChapterOcrSidecar({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) async {
    final MihonSourceContext context = await _context(entry);
    return fetchMokuroSidecar(
      entry,
      chapter,
      sourceName: context.source.name,
      sourceBaseUrl: context.source.baseUrl,
    );
  }

  /// 测试缝：null = 生产装配（走应用代理出口的 http 客户端）。
  final ComicoMagazineComicQuirk? comicoQuirk;

  ComicoMagazineComicQuirk get _comico =>
      comicoQuirk ?? ComicoMagazineComicQuirk();

  /// 调用方**已经解析好**的源上下文。
  ///
  /// 源浏览页手上本来就有一份（网格就是用它拉出来的），书架条目没有。给了就直接
  /// 用，不给才从 manager 现解析。
  ///
  /// 这不是优化，是正确性：`_sourceRow` 要求该源已在库里登记且启用，而**预览态**
  /// （`MihonPreviewTarget`，试用一个还没安装的扩展）根本没有库行——现解析必然抛
  /// SOURCE_DISABLED。此外现解析还要等 manager 的本地就绪段（读库），纯展示
  /// 用不着。
  final MihonSourceContext? presetContext;

  @override
  OnlineMangaRuntimeKind get kind => OnlineMangaRuntimeKind.mihon;

  /// 上下文已经预置好时，「本平台能不能自己造运行时」这条限制不适用。
  @override
  bool get isSupportedOnThisPlatform =>
      presetContext != null || MihonRuntimeFactory.isSupported;

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async {
    try {
      return _sourceRow(entry).name;
    } on OnlineMangaUnavailable {
      return null;
    }
  }

  @override
  OnlineMangaLoginTarget? loginTarget(OnlineMangaLibraryEntry entry) {
    final MihonSourceContext? preset = presetContext;
    String name;
    String baseUrl;
    if (preset != null) {
      name = preset.source.name;
      baseUrl = preset.source.baseUrl;
    } else {
      try {
        final MangaOnlineSourceRow row = _sourceRow(entry);
        name = row.name;
        baseUrl = row.baseUrl;
      } on OnlineMangaUnavailable {
        return null;
      }
    }
    final Object runtime = manager.runtime;
    if (mihonLoginTarget(runtime: runtime, baseUrl: baseUrl) == null) {
      return null;
    }
    return (runtime: runtime, sourceName: name, baseUrl: baseUrl);
  }

  @override
  Future<bool> logIn(BuildContext context, OnlineMangaLoginTarget target) =>
      openMihonWebLogin(
        context,
        runtime: target.runtime,
        sourceName: target.sourceName,
        baseUrl: target.baseUrl,
      );

  @override
  bool hasOtherSources(OnlineMangaLibraryEntry entry) =>
      enabledMangaOnlineSources(manager).any(
        (MangaOnlineSourceRow row) =>
            row.extensionPackage != entry.extensionPackage ||
            row.sourceId != entry.sourceId,
      );

  @override
  Future<void> searchOtherSources(BuildContext context, String title) =>
      Navigator.of(context).push(
        adaptivePageRoute<void>(
          context: context,
          builder: (BuildContext context) => MangaGlobalSearchPage(
            mihonManager: manager,
            mihonSources: enabledMangaOnlineSources(manager),
            initialQuery: title,
          ),
        ),
      );

  @override
  Future<Uri?> webUrl(OnlineMangaLibraryEntry entry) async {
    final MihonSourceContext context;
    try {
      context = await _context(entry);
    } on OnlineMangaUnavailable {
      return null;
    }
    return resolveMihonMangaWebUrl(
      runtime: manager.runtime,
      context: context,
      manga: MihonManga.fromJson(entry.series.raw),
    );
  }

  @override
  OnlineMangaLoginTarget? loginTargetForChapter(
    OnlineMangaLibraryEntry entry,
    OnlineMangaChapter chapter,
  ) => ComicoMagazineComicQuirk.ownsChapter(chapter.raw)
      ? null
      : loginTarget(entry);

  /// Mihon 里「不按语言取章」的源语言值：多语言单源扩展用这些占位。
  static const Set<String> _languageAgnostic = <String>{'', 'all', 'multi'};

  @override
  OnlineMangaSourceLanguageScope? languageScope(OnlineMangaLibraryEntry entry) {
    final MihonSourceContext? preset = presetContext;
    final String language;
    if (preset != null) {
      language = preset.source.language;
    } else {
      try {
        language = _sourceRow(entry).language;
      } on OnlineMangaUnavailable {
        return null;
      }
    }
    if (_languageAgnostic.contains(language.toLowerCase())) return null;
    return OnlineMangaSourceLanguageScope(
      language: language,
      siblings: siblingSourcesOf(
        manager.sources,
        extensionPackage: entry.extensionPackage,
        language: language,
      ),
    );
  }

  /// 同扩展、其它语言、已启用的源，每种语言留一个（镜像站不重复出 chip），
  /// 按语言码排序。
  ///
  /// 本源语言由调用方给而不是从 [sources] 反查：预览态（试用未安装的扩展）
  /// 本源根本不在库里，反查会漏掉「同语言镜像」这条过滤。
  static List<OnlineMangaSiblingSource> siblingSourcesOf(
    Iterable<MangaOnlineSourceRow> sources, {
    required String extensionPackage,
    required String language,
  }) {
    final Map<String, OnlineMangaSiblingSource> byLanguage =
        <String, OnlineMangaSiblingSource>{};
    final String own = language.toLowerCase();
    for (final MangaOnlineSourceRow row in sources) {
      final String candidate = row.language.toLowerCase();
      if (!row.enabled ||
          row.extensionPackage != extensionPackage ||
          candidate == own ||
          _languageAgnostic.contains(candidate)) {
        continue;
      }
      byLanguage.putIfAbsent(
        candidate,
        () => OnlineMangaSiblingSource(
          sourceId: row.sourceId,
          name: row.name,
          language: row.language,
        ),
      );
    }
    return byLanguage.values.toList(growable: false)..sort(
      (OnlineMangaSiblingSource a, OnlineMangaSiblingSource b) =>
          a.language.compareTo(b.language),
    );
  }

  @override
  Future<({OnlineMangaRuntimeAdapter adapter, OnlineMangaLibraryEntry seed})>
  siblingOf(
    OnlineMangaLibraryEntry entry,
    OnlineMangaSiblingSource sibling,
  ) async {
    final OnlineMangaLibraryEntry seed = OnlineMangaLibraryEntry(
      runtime: OnlineMangaRuntimeKind.mihon,
      extensionPackage: entry.extensionPackage,
      sourceId: sibling.sourceId,
      series: entry.series,
      chapters: const <OnlineMangaChapter>[],
    );
    // 用一个**没有** preset 的 adapter 去解析 sibling 的上下文：查库行、
    // initialise、把 EXTENSION_DISABLED 之类包成 OnlineMangaUnavailable 全在
    // `_context` 一处；本 adapter 若带 preset，`_context` 会早退回本源的上下文。
    final MihonSourceContext context = await MihonLibraryAdapter(
      manager,
    )._context(seed);
    return (
      adapter: MihonLibraryAdapter(manager, presetContext: context),
      seed: seed,
    );
  }

  @override
  Future<OnlineMangaRefreshResult> refresh(
    OnlineMangaLibraryEntry entry,
  ) async {
    final MihonSourceContext context = await _context(entry);
    final MihonManga request = MihonManga.fromJson(entry.series.raw);
    // 三个阶段共用一个 catch，桥接层对它们返回的 code 可能完全一样，所以必须
    // 自己记住断在哪一步（BUG-1767）。
    String stage = 'details';
    try {
      final MihonManga details = await manager.runtime.getDetails(
        context.extension,
        context.source,
        request,
        preferences: context.preferences,
      );
      stage = 'chapters';
      final List<OnlineMangaChapter> chapters = await _chapters(
        context,
        details,
        seriesKey: entry.series.key,
      );
      return OnlineMangaRefreshResult(
        // `mangaDetailsParse` 返回的是增量、可能不带 url（BUG-1767），所以身份
        // 一律用手上这条已知条目的 key，不读返回值的 url。
        series: _seriesFrom(details, fallbackKey: entry.series.key),
        chapters: chapters,
      );
    } on Object catch (error) {
      throw OnlineMangaUnavailable(
        OnlineMangaUnavailableReason.runtimeFailure,
        '$error',
        cause: error,
        stage: stage,
        sourceLabel: context.source.name,
      );
    }
  }

  /// 扩展拉章节；コミコ `magazine_comic` 作品扩展报 Not Found 时换本仓的
  /// quirk 路由再拉一次（BUG-2514），产出的章带标记、取页也走 quirk。
  Future<List<OnlineMangaChapter>> _chapters(
    MihonSourceContext context,
    MihonManga details, {
    required String seriesKey,
  }) async {
    try {
      final List<MihonChapter> chapters = await manager.runtime.getChapters(
        context.extension,
        context.source,
        details,
        preferences: context.preferences,
      );
      return <OnlineMangaChapter>[
        for (final MihonChapter chapter in chapters) _chapterFrom(chapter),
      ];
    } on Object catch (error) {
      final int? contentId = ComicoMagazineComicQuirk.contentIdOf(seriesKey);
      if (contentId == null ||
          !ComicoMagazineComicQuirk.matches(context.source) ||
          !ComicoMagazineComicQuirk.isNotFound(error)) {
        rethrow;
      }
      final List<MihonChapter> chapters;
      try {
        chapters = await _comico.chapters(
          contentId: contentId,
          baseUrl: context.source.baseUrl,
          language: context.source.language,
        );
      } on Object catch (quirkError, stack) {
        // quirk 也失败（普通 comic 被下架之类）：对用户抛**扩展的原始错误**
        // （带原生堆栈的诊断），quirk 自己的失败只记日志——否则诊断框里只剩
        // 一条 /magazine_comic 的 404，真正的线索没了。
        ErrorLogService.instance.log(
          'MihonLibraryAdapter.comicoQuirk',
          quirkError,
          stack,
        );
        // ignore: only_throw_errors — 原样抛回扩展那份，类型由扩展决定。
        throw error;
      }
      return <OnlineMangaChapter>[
        for (final MihonChapter chapter in chapters)
          _chapterFrom(
            chapter,
            extraRaw: const <String, Object?>{
              ComicoMagazineComicQuirk.rawMarkerKey:
                  ComicoMagazineComicQuirk.rawMarkerValue,
            },
          ),
      ];
    }
  }

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) async {
    final MihonSourceContext context = await _context(entry);
    final MihonChapter native = MihonChapter.fromJson(chapter.raw);
    try {
      if (ComicoMagazineComicQuirk.ownsChapter(chapter.raw)) {
        final List<String> urls = await _comico.pageUrls(
          chapterUrl: native.url,
          baseUrl: context.source.baseUrl,
          language: context.source.language,
        );
        return <OnlineMangaPageRef>[
          for (int index = 0; index < urls.length; index++)
            HttpMangaPageRef(
              index: index,
              url: urls[index],
              referer: context.source.baseUrl,
            ),
        ];
      }
      final List<MihonPage> pages = await manager.runtime.getPages(
        context.extension,
        context.source,
        native,
        preferences: context.preferences,
      );
      if (pages.isEmpty) {
        throw const MihonRuntimeException(
          'EMPTY_CHAPTER',
          'The source returned no pages for this chapter',
        );
      }
      return <OnlineMangaPageRef>[
        for (int index = 0; index < pages.length; index++)
          MihonMangaPageRef(index: index, context: context, page: pages[index]),
      ];
    } on Object catch (error) {
      throw OnlineMangaUnavailable(
        OnlineMangaUnavailableReason.runtimeFailure,
        '$error',
        cause: error,
        stage: 'pages',
        sourceLabel: context.source.name,
      );
    }
  }

  /// [HttpMangaPageRef] 是 quirk 产出、扩展不认识的页（URL 自带签名），例外
  /// 走裸 https。其余走 [CancellableMihonRuntime.fetchImageRequest]（请求可被
  /// runtime 侧登记）；不支持的 runtime 退回 [MihonRuntime.fetchImage]——两者都
  /// 经扩展自己的 OkHttp 客户端，不能换成裸 HTTP，会丢掉扩展拦截器、cookie 与
  /// 按请求头。
  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) async {
    if (page is HttpMangaPageRef) {
      // 目前只有コミコ一个 quirk 产出这种页；再来一个时给 ref 加 quirk 标识分派。
      return _comico.fetchImage(page.url, baseUrl: page.referer);
    }
    if (page is! MihonMangaPageRef) {
      throw ArgumentError.value(page, 'page', 'not a Mihon page reference');
    }
    final MihonHostRuntime runtime = manager.runtime;
    try {
      if (runtime is CancellableMihonRuntime) {
        return await (runtime as CancellableMihonRuntime).fetchImageRequest(
          page.context.extension,
          page.context.source,
          page.page,
          requestId: mihonPageRequestId(page),
          preferences: page.context.preferences,
        );
      }
      return await runtime.fetchImage(
        page.context.extension,
        page.context.source,
        page.page,
        preferences: page.context.preferences,
      );
    } on MihonRuntimeException catch (error) {
      if (error.code != kMihonStalePageReferenceCode) rethrow;
      throw OnlineMangaPageRefExpired(error.message, cause: error);
    }
  }

  @override
  Future<void> cancelChapterPages(Iterable<OnlineMangaPageRef> pages) async {
    final MihonHostRuntime runtime = manager.runtime;
    if (runtime is! CancellableMihonRuntime) return;
    final List<String> requestIds = <String>[
      for (final OnlineMangaPageRef page in pages)
        if (page is MihonMangaPageRef) mihonPageRequestId(page),
    ];
    if (requestIds.isEmpty) return;
    await (runtime as CancellableMihonRuntime).cancelImageRequests(requestIds);
  }

  /// 同一个页引用对象 → 同一个运行时请求号（取消要对得上）；不同的页引用对象 →
  /// 一定不同的请求号。
  ///
  /// 旧实现拿 `identityHashCode` 拼号：它不唯一，两个同页号的活引用撞上同一个号时，
  /// 桌面运行时按请求号登记的取图客户端被后一个顶掉（前一个请求被直接关掉），
  /// 取消也会取消错页。现在按引用对象发单调递增序号（[Expando] 随引用回收）。
  @visibleForTesting
  static String mihonPageRequestId(MihonMangaPageRef page) =>
      _pageRequestIds[page] ??= 'page-${_nextPageRequestId++}-${page.index}';

  static final Expando<String> _pageRequestIds = Expando<String>(
    'mihonPageRequestId',
  );
  static int _nextPageRequestId = 0;

  @override
  Future<List<int>> fetchCover(
    OnlineMangaLibraryEntry entry,
    String url,
  ) async {
    final MihonSourceContext context = await _context(entry);
    return manager.runtime.fetchSourceImage(
      context.extension,
      context.source,
      url,
      preferences: context.preferences,
    );
  }

  MangaOnlineSourceRow _sourceRow(OnlineMangaLibraryEntry entry) {
    for (final MangaOnlineSourceRow row in manager.sources) {
      if (row.extensionPackage == entry.extensionPackage &&
          row.sourceId == entry.sourceId &&
          row.enabled) {
        return row;
      }
    }
    throw const OnlineMangaUnavailable(
      OnlineMangaUnavailableReason.sourceDisabled,
      'The manga source is missing or disabled',
    );
  }

  Future<MihonSourceContext> _context(OnlineMangaLibraryEntry entry) async {
    final MihonSourceContext? preset = presetContext;
    if (preset != null) return preset;
    // 不再按 `MihonRuntimeFactory.isSupported` 静态判平台：[manager] 手里已经是
    // 一个具体的 [MihonHostRuntime]（生产只在 `OnlineSourcesHost.mihonManager` 过了平台门、
    // `MihonRuntimeFactory.create` 成功后才会有 manager），它的存在就是能力证明；
    // 在这里再问一遍 `Platform` 只会把注入了 runtime 的用例在 Linux CI 上误判成
    // platformUnsupported（develop@4846ea1 的 mihon_language_scope_test 红）。
    // 只等本地就绪段：[MihonManager.contextForSource] 只用已装扩展与库里的源
    // 偏好，不需要仓库目录。等完整 `initialise()` 会让冷启动后第一次开在线章
    // 陪着等仓库索引 + 下载量的网络请求（仓库多 / 连不上时以分钟计）。
    await manager.ensureLocalReady();
    final MangaOnlineSourceRow row = _sourceRow(entry);
    try {
      return await manager.contextForSource(row);
    } on Object catch (error) {
      throw OnlineMangaUnavailable(
        OnlineMangaUnavailableReason.sourceDisabled,
        '$error',
        cause: error,
      );
    }
  }

  static OnlineMangaSeries _seriesFrom(
    MihonManga manga, {
    required String fallbackKey,
  }) {
    final Map<String, Object?> raw = manga.toJson();
    final String key = manga.url.isEmpty ? fallbackKey : manga.url;
    // raw 要能被 MihonManga.fromJson 吃回来并保住身份，所以缺 url 时补上。
    raw['url'] = key;
    return OnlineMangaSeries(
      key: key,
      title: manga.title,
      coverUrl: manga.coverUrl,
      author: manga.author,
      artist: manga.artist,
      description: manga.description,
      genre: manga.genre,
      raw: raw,
    );
  }

  static OnlineMangaChapter _chapterFrom(
    MihonChapter chapter, {
    Map<String, Object?> extraRaw = const <String, Object?>{},
  }) => OnlineMangaChapter(
    key: chapter.url,
    name: chapter.name,
    scanlator: chapter.scanlator,
    number: chapter.number,
    uploadedAt: chapter.uploadedAt <= 0 ? null : chapter.uploadedAt,
    locked: OnlineMangaChapter.isLockedChapterName(chapter.name),
    raw: <String, Object?>{...chapter.toJson(), ...extraRaw},
  );

  /// 供源浏览页在「加入书架」时把已在手的原生对象直接归一化。
  static OnlineMangaSeries seriesOf(MihonManga manga) =>
      _seriesFrom(manga, fallbackKey: manga.url);

  static OnlineMangaChapter chapterOf(MihonChapter chapter) =>
      _chapterFrom(chapter);
}
