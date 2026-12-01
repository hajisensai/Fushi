// GENERATED-NOTE: extracted from reader_fushi_page.dart (TODO-589 batch8).
part of '../reader_fushi_page.dart';

/// webview (EPUB WebView 构建 / fushi.local 资源拦截 + 净化 / 单 IIFE setup 脚本)
/// 域 helper，经 part-of 抽出（TODO-589 batch8·最后一批）；与主壳共享私有作用域。
/// 行为保持：方法体逐字搬运（含引擎源码构造器整段内联 JS 模板字符串的
/// 反引号/转义/缩进/$ 插值，做过提取前后字节级对比自证），仅做下列扩展不可直接
/// 表达的等价转发改写：
///   (a) `_buildWebView`/`_onChapterLoadComplete` 里两处 `setState(` 改走主壳的
///       `_rebuild(` 转发器（扩展不能调 @protected State.setState）。
///   (d) `_buildWebView` 里调 @protected 的 `prunePopupStack` / `topPopupState`
///       改走主壳新增的 `_webviewPrunePopupStack` / `_webviewTopPopupState` 转发器
///       （扩展不能直接读写基类 @protected 成员），与 caret 域的 `_caret*` 转发同款。
///   (e) `_notFound` / `_forbidden` / `_isValidFontData` /
///       `_stripScriptTags` 五个 static 连同其唯一调用者一起搬来，作扩展 static 保留
///       （裸名可解析）。
/// 样式/主题域（`_buildStyleTag` / `_computeStyleTag` / `_applyStylesLive` 等）被
/// chrome / lyrics / navigation part 广泛引用，属另一域，留在主壳；本 part 通过共享
/// 私有作用域调用它们（如 `_buildSanitizedChapterHtmlBytes` 调 `_buildStyleTag`）。
class _ReaderResourceResponse {
  const _ReaderResourceResponse({
    required this.contentType,
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required this.data,
    this.contentEncoding,
  });

  final String contentType;
  final String? contentEncoding;
  final int statusCode;
  final String reasonPhrase;
  final Map<String, String> headers;
  final Uint8List data;
}

extension _ReaderWebView on _ReaderFushiPageState {
  // ── URL & Resource Serving (mirrors Hoshi Android's fushi.local scheme) ──

  /// 悬停查词背压的宿主侧显式释放（[ReaderSelectionScripts.hoverLookupSettledInvocation]）。
  /// fire-and-forget：半销毁 WebView 上 eval 抛 MissingPluginException 时就地记日志——
  /// 那时 JS 上下文也已随之作废，没有要释放的东西。
  void _settleHoverLookupJs(
    InAppWebViewController controller,
    String invocation,
  ) {
    try {
      controller.evaluateJavascript(source: invocation).catchError((
        Object e,
        StackTrace s,
      ) {
        ErrorLogService.instance.log('ReaderFushi.hoverLookupSettle', e, s);
        return null;
      });
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.hoverLookupSettle', e, stack);
    }
  }

  String _chapterUrl(int index) {
    if (_book == null || index < 0 || index >= _book!.chapters.length) {
      return 'about:blank';
    }
    return ReaderFushiSource.epubUrl(_book!.chapters[index].href);
  }

  Future<void> _loadChapterDirectly(int index) async {
    final String url = _chapterUrl(index);
    // BUG-1280：交给 WebView 的是正文章节文档，清 spread 标记（见字段注释）。
    // spread 的兜底降级路径 `_loadSpreadPage` → `_loadChapterDirectly` 也经过
    // 这里，所以标记不会泄漏成「以为还在双页」。
    if (_spreadDocumentLoaded) {
      _rebuild(() {
        _spreadDocumentLoaded = false;
      });
    }
    _isNavigatingToChapter = true;
    try {
      await _controller!.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    } catch (e) {
      _isNavigatingToChapter = false;
      rethrow;
    }
  }

  static bool get _usesReaderResourceCustomScheme =>
      webViewUsesCustomSchemeTransport;

  static bool _isReaderResourceUrl(WebUri url) {
    if (url.host != ReaderFushiSource.kHost) return false;
    return url.scheme == 'https' ||
        url.scheme == ReaderFushiSource.kResourceScheme;
  }

  static String? _contentEncodingForMime(String mime) {
    if (mime.startsWith('text/') ||
        mime.contains('xml') ||
        mime.contains('xhtml') ||
        mime == 'application/javascript') {
      return 'utf-8';
    }
    return null;
  }

  static _ReaderResourceResponse _notFound(String reason) {
    debugPrint('[ReaderFushi] 404: $reason');
    return _ReaderResourceResponse(
      contentType: 'text/plain',
      contentEncoding: 'utf-8',
      statusCode: 404,
      reasonPhrase: 'Not Found',
      headers: <String, String>{'Access-Control-Allow-Origin': '*'},
      data: Uint8List(0),
    );
  }

  static _ReaderResourceResponse _forbidden(String reason) {
    debugPrint('[ReaderFushi] 403: $reason');
    return _ReaderResourceResponse(
      contentType: 'text/plain',
      contentEncoding: 'utf-8',
      statusCode: 403,
      reasonPhrase: 'Forbidden',
      headers: <String, String>{'Access-Control-Allow-Origin': '*'},
      data: Uint8List(0),
    );
  }

  Future<_ReaderResourceResponse> _readerResourcePayload(WebUri url) async {
    final String path = url.path;

    // BUG-3606：竖排标点子集（随包资产，见 ReaderVerticalPunctuationFont）。只认这一个
    // 固定路径，不按 URL 拼资产 key。正文与歌词 WebView 共用本拦截器。
    if (path == ReaderVerticalPunctuationFont.urlPath) {
      final ByteData asset = await rootBundle.load(
        ReaderVerticalPunctuationFont.assetKey,
      );
      return _ReaderResourceResponse(
        contentType: 'font/woff2',
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: <String, String>{
          'Access-Control-Allow-Origin': '*',
          'Cache-Control': 'max-age=3600',
        },
        data: asset.buffer.asUint8List(
          asset.offsetInBytes,
          asset.lengthInBytes,
        ),
      );
    }

    if (path.startsWith('/fonts/')) {
      final String raw = path.substring('/fonts/'.length);
      final String fontPath = Uri.decodeComponent(raw);
      final String? safeFontPath = ReaderFushiSource.safeCustomFontPath(
        fontPath,
        allowedRoots: <String>[
          AppStorageArea.customFonts.pathUnder(appModel.appDirectory.path),
        ],
      );
      if (safeFontPath == null) {
        return _forbidden('font outside allowed directory: $fontPath');
      }
      final Set<String> allowedPaths =
          (_settings?.customFonts ?? <Map<String, dynamic>>[])
              .map((e) => e['path'] as String?)
              .whereType<String>()
              .map(p.canonicalize)
              .toSet();
      if (!allowedPaths.contains(safeFontPath)) {
        return _forbidden('font not in whitelist: $fontPath');
      }
      final File fontFile = File(safeFontPath);
      if (!fontFile.existsSync()) {
        return _notFound('font not found: $fontPath');
      }
      final Uint8List fileBytes = await fontFile.readAsBytes();
      if (!_isValidFontData(fileBytes)) {
        return _notFound(
          'font corrupted: $fontPath (${fileBytes.length} bytes)',
        );
      }
      // Apple 竖排：错设「x = 0 是竖排基线」的字体整列偏出行盒半个字（见
      // clearVerticalBaselineFlag），下发前清掉。按字体身份缓存、重活在后台 isolate
      // （见 VerticalBaselineFontCache）。
      final VerticalBaselineFontResult fixed =
          await readerVerticalBaselineFontCache.resolve(
            key: VerticalBaselineFontCache.keyFor(
              safeFontPath,
              await fontFile.stat(),
            ),
            data: fileBytes,
          );
      final Uint8List data = fixed.data;
      final String mime = fixed.mime ?? fallbackMimeType(safeFontPath);
      return _ReaderResourceResponse(
        contentType: mime,
        contentEncoding: _contentEncodingForMime(mime),
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: <String, String>{
          'Access-Control-Allow-Origin': '*',
          'Cache-Control': 'max-age=3600',
        },
        data: data,
      );
    }

    if (!path.startsWith('/epub/')) return _notFound('unknown path: $path');
    if (_extractDir == null) return _notFound('extractDir not ready: $path');

    final String epubPath = Uri.decodeComponent(
      path.substring('/epub/'.length),
    );
    // BUG-1218：边界校验用 canonicalize（大小写折叠，`../` 逃逸不被大小写绕过），
    // 真实读取路径用 normalize（**保留大小写**）。拿 canonicalize 的结果去 File()
    // 会把 `OEBPS/Dick_x.htm` 折成 `oebps/dick_x.htm` —— Windows 侥幸能读，
    // Android/Linux 上 existsSync 为 false，每个章节请求都 404。
    // 与 EpubParser._resolveWithinExtract / _safeArchivePath 同款。
    final String joinedPath = p.join(_extractDir!, epubPath);
    final String normExtractDir = p.normalize(_extractDir!);
    final String filePath = p.normalize(joinedPath);
    if (!p.isWithin(p.canonicalize(_extractDir!), p.canonicalize(joinedPath))) {
      return _forbidden('path traversal blocked: $epubPath');
    }
    // 没有取章加载器的网文书（LNReader 下载成的 EPUB）：正文本来就在盘上，
    // 直接交给缺图接线（见 [prepareReaderChapterFile]）。
    await prepareReaderChapterFile(
      filePath: filePath,
      chapterLoader: _onlineChapterLoader,
      missingImages: _onlineMissingImages,
      ensureOnlineChapter: (OnlineNovelChapterLoader loader) =>
          _ensureOnlineChapter(loader, filePath),
    );
    final File file = File(filePath);
    if (!file.existsSync()) {
      return _notFound('resource not found: $epubPath (resolved: $filePath)');
    }

    // BUG-1203：「这是不是一个该走 HTML 处理链的内容文档」以 **EPUB 自己声明的
    // media-type** 为准，扩展名表只在声明缺失/畸形时兜底。EPUB 不规定内容文档的
    // 文件扩展名，只规定 media-type，所以任何扩展名白名单都必然漏（BUG-1199 补了
    // `.htm`/`.xht` 之后，下一本用别的扩展名甚至无扩展名的书会以同样方式空白）。
    //
    // 查找键与 [EpubParser] 建 resources 表时同构造（相对 extractDir 的 posix 相对
    // 路径），所以用已归一化的 filePath 反推，而不是直接拿 URL 里的 epubPath——后者
    // 会被 `./`、百分号编码差异带偏而静默查不到。
    //
    // BUG-1218：两侧同时改成**保留大小写**的 normalize 形式。原先两侧都 canonicalize
    // （都被折成小写）也能互相匹配，但那让 filePath 在大小写敏感平台上根本读不到文件；
    // 现在 parser 的 resources 键与这里的 declaredHref 都是真实大小写，既能读到文件，
    // 也仍然对得上。
    final String declaredHref = p
        .relative(filePath, from: normExtractDir)
        .replaceAll('\\', '/');
    final String extMime = fallbackMimeType(filePath);
    // [EpubBook.mediaType] 自带「manifest 未声明就按扩展名兜底」，故 book 未就绪 /
    // 资源不在 manifest / OPF 缺 media-type 三种情况都自然退回 extMime。
    final String declaredMime = _book?.mediaType(declaredHref) ?? extMime;
    // 两个真相源任一认它是 HTML 就当 HTML：只放宽不收紧，OPF 声明畸形（例如把 xhtml
    // 标成 text/plain）时仍由扩展名兜住，不会比改动前更差。
    final bool isHtmlDocument =
        isHtmlMediaType(declaredMime) || isHtmlMediaType(extMime);
    // ⚠️ 分类归分类，下发的 Content-Type 一律 `text/html`，绝不回
    // `application/xhtml+xml`：那会让渲染器切到严格 XML 解析，出版社 EPUB 常见的
    // well-formedness 瑕疵会变成整页 parse error，且 BUG-079 / BUG-737 的
    // `sanitizeXhtml` 是为 HTML5 解析语义写的补偿，切走后不再防护那两类故障。
    String mime = isHtmlDocument ? 'text/html' : extMime;

    // novel-17d：缓存命中不读盘。分类只看路径与 manifest，不需要字节，所以先查
    // 两份按路径键控的缓存（章节 HTML LRU、样式表净化缓存），命中直接下发；原先先
    // `readAsBytes` 再查缓存，翻回已读章 / 预取命中时整章字节白读一遍。缓存检查放在
    // [_ensureOnlineChapter] 与 404 判定之后：在线书取回正文时那一章的条目已被丢弃，
    // 不会把占位页的缓存当正文发出去。字体分支没有缓存，照常读字节。
    final bool servesStyledHtml = isHtmlDocument && _settings != null;
    final Uint8List? cachedBytes = servesStyledHtml
        ? _cachedChapterHtml(filePath)
        : (mime == 'text/css' ? _sanitizedCssCache[filePath] : null);
    if (cachedBytes != null) {
      return _ReaderResourceResponse(
        contentType: mime,
        contentEncoding: _contentEncodingForMime(mime),
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: const <String, String>{
          'Access-Control-Allow-Origin': '*',
          'Cache-Control': 'no-cache',
        },
        data: cachedBytes,
      );
    }

    Uint8List data = await file.readAsBytes();

    // 书自带的字体同样可能错设「x = 0 是竖排基线」（见 clearVerticalBaselineFlag）。
    if (_isFontMime(mime) || _isFontMime(declaredMime)) {
      final VerticalBaselineFontResult fixed =
          await readerVerticalBaselineFontCache.resolve(
            key: VerticalBaselineFontCache.keyFor(filePath, await file.stat()),
            data: data,
          );
      data = fixed.data;
      mime = fixed.mime ?? mime;
    }

    if (mime == 'text/css') {
      // 插入后按插入序逐出最老条目（[_kSanitizedCssCacheLimit] 封顶，见字段注释）。
      while (_sanitizedCssCache.length >=
              _ReaderFushiPageState._kSanitizedCssCacheLimit &&
          !_sanitizedCssCache.containsKey(filePath)) {
        _sanitizedCssCache.remove(_sanitizedCssCache.keys.first);
      }
      // HBK-AUDIT-118: tolerate non-UTF-8 CSS bytes instead of throwing
      // (decode + rewrite + encode run natively in one FFI call).
      data = ReaderResourceSanitizer.sanitizeCssBytes(data);
      _sanitizedCssCache[filePath] = data;
    }

    if (servesStyledHtml) {
      // BUG-270 (TODO-296 B): repeat chapter visits (forward/back paging,
      // prefetched chapters) are served from the LRU cache above, before the
      // disk read. Here is the cold miss: sanitize + inject once and cache. The
      // cache is dropped on every style change (_invalidateStyleCache), so a
      // cached entry always carries the current styleTag.
      data = _buildAndCacheChapterHtml(filePath, data);
    }

    // TODO-1074 (root cause B): images are immutable on disk and carry no live
    // style injection (unlike HTML/CSS which are re-sanitized per style change),
    // so let the WebView cache the decoded bitmap. Without this, every "text ->
    // image -> text" chapter round-trip re-reads the file off disk and re-decodes
    // it at full resolution (no-cache defeats the WebView bitmap cache). HTML/CSS
    // stay no-cache because their bytes change when the reader style changes.
    final bool isImage = mime.startsWith('image/');
    final String cacheControl = isImage ? 'max-age=3600' : 'no-cache';
    return _ReaderResourceResponse(
      contentType: mime,
      contentEncoding: _contentEncodingForMime(mime),
      statusCode: 200,
      reasonPhrase: 'OK',
      headers: <String, String>{
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': cacheControl,
      },
      data: data,
    );
  }

  /// 在线小说书 / 网页小说书：WebView 要的章节还是占位页就先取正文写回解压树
  /// （按需取章，见 [OnlineNovelChapterLoader]）。换成正文后丢掉这一章的 sanitize
  /// 缓存与 [EpubChapter] 的正文缓存，否则会继续下发 / 计数占位页；并把这一章
  /// 的字数换成正文的（[_adoptOnlineChapterCharCount]，BUG-4809）。取不到（断网
  /// / 站点挂了 / 插件被删）时照常下发占位页，并提示原因——重进这一章会再取。
  ///
  /// 走到这里的不都是导航：连续模式章节无缝衔接在阅读中途用 `fetch` 挂前后邻章，
  /// 请求同样经拦截层。那种取回的字数先记着，等当前单元结算后才换——无缝换章
  /// 在 [_onSeamlessChapterActivated]，整章导航就在这里：导航在飞且账本当前单元
  /// 已空（[_beginNavigation] 结算过了）。
  Future<void> _ensureOnlineChapter(
    OnlineNovelChapterLoader loader,
    String filePath,
  ) async {
    if (_restoreInFlight && _readLedger.current == null) {
      _applyDeferredOnlineChapterCharCounts();
    }
    final int? chapterIndex = loader.chapterIndexForFile(filePath);
    try {
      final OnlineNovelChapterLoaded? loaded = await loader.ensureLoaded(
        filePath,
      );
      _onlineMissingImages?.chapterServed(chapterIndex);
      if (loaded == null) return;
      _sanitizedHtmlCache.remove(filePath);
      final EpubBook? book = _book;
      if (book == null || loaded.index >= book.chapters.length) return;
      book.chapters[loaded.index].discardCachedHtml();
      if (!mounted) return;
      _adoptOnlineChapterCharCount(book, loaded);
      final List<int>? grown = loaded.grownSpineCharacters;
      // novel-d6：取回的是网页小说书末尾那一章、解压树的 spine 末尾又续挂了新
      // 占位。在这次请求放行之前并进已打开的书：随后为这一章装页时下发的无缝
      // 阅读序、「有没有下一章」的判断就已包含新章。
      if (grown != null && grown.length > book.chapters.length) {
        await _adoptGrownOnlineSpine(book, grown);
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.onlineChapter', e, stack);
      if (!mounted) return;
      FushiToast.show(
        // 归一成用户看得懂的一句（断网 / 超时 / HTTP 状态），不甩异常原文；
        // 原文已在上面写进错误日志。
        msg: t.novel_online_chapter_failed(error: describeOnlineSourceError(e)),
        severity: ToastSeverity.error,
      );
    }
  }

  /// 缺图接线（[ReaderMissingImagesWiring]）：章节下发与补到图后的重载都在那里，
  /// 页面只提供状态读取与缓存 / 重载动作。
  ReaderMissingImagesWiring _createOnlineMissingImages(
    OnlineNovelMissingImagesRetrier retrier,
  ) => ReaderMissingImagesWiring(
    retrier: retrier,
    isActive: () => mounted,
    currentChapter: () => _currentChapter,
    restoreInFlight: () => _restoreInFlight,
    discardChapterCaches: _discardOnlineChapterCaches,
    reloadCurrentChapter: _reloadWithCurrentSettings,
    onManualRetryFinished: (OnlineNovelMissingImagesRetry result) {
      if (!mounted) return;
      if (result.remaining == 0) {
        FushiToast.show(
          msg: t.novel_online_images_recovered,
          severity: ToastSeverity.success,
        );
      } else {
        FushiToast.show(
          msg: t.novel_online_images_still_missing(n: result.remaining),
          severity: ToastSeverity.warning,
        );
      }
    },
    onError: (Object error) {
      if (!mounted) return;
      FushiToast.show(
        msg: t.novel_online_images_retry_failed(
          error: describeOnlineSourceError(error),
        ),
        severity: ToastSeverity.error,
      );
    },
  );

  /// 补取到了第 [index] 章的插图（文件已写回）：丢掉这一章的下发缓存与正文缓存。
  /// 书没就绪 / 章号越界返回 false（不重载）。
  bool _discardOnlineChapterCaches(
    int index,
    bool Function(String filePath) inChapter,
  ) {
    final EpubBook? book = _book;
    if (book == null || index >= book.chapters.length) return false;
    _sanitizedHtmlCache.removeWhere(
      (String path, Uint8List _) => inChapter(path),
    );
    book.chapters[index].discardCachedHtml();
    return true;
  }

  Future<WebResourceResponse?> _interceptRequest(WebUri url) async {
    if (!_isReaderResourceUrl(url)) return null;
    _ReaderResourceResponse response;
    try {
      response = await _readerResourcePayload(url);
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.interceptResource', e, stack);
      response = _notFound('resource intercept failed: $url');
    }
    return WebResourceResponse(
      contentType: response.contentType,
      contentEncoding: response.contentEncoding,
      statusCode: response.statusCode,
      reasonPhrase: response.reasonPhrase,
      headers: response.headers,
      data: response.data,
    );
  }

  Future<CustomSchemeResponse> _loadResourceWithCustomScheme(
    WebResourceRequest request,
  ) async {
    _ReaderResourceResponse response;
    try {
      response = _isReaderResourceUrl(request.url)
          ? await _readerResourcePayload(request.url)
          : _notFound('unknown custom scheme URL: ${request.url}');
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.customSchemeResource',
        e,
        stack,
      );
      response = _notFound('custom scheme resource failed: ${request.url}');
    }
    return CustomSchemeResponse(
      contentType: response.contentType,
      contentEncoding: response.contentEncoding ?? '',
      data: response.data,
    );
  }

  // BUG-270 (TODO-296 B): the LRU hit path for the sanitized + style-injected
  // chapter bytes of [filePath]. Looked up *before* any disk read (novel-17d);
  // a hit is moved to most-recently-used.
  Uint8List? _cachedChapterHtml(String filePath) {
    final Uint8List? cached = _sanitizedHtmlCache.remove(filePath);
    if (cached != null) {
      _sanitizedHtmlCache[filePath] = cached; // bump to MRU
    }
    return cached;
  }

  // BUG-270: the cold-miss path — [rawData] is the on-disk bytes the resource
  // branch read after [_cachedChapterHtml] missed; sanitize + inject once and
  // cache the result.
  Uint8List _buildAndCacheChapterHtml(String filePath, Uint8List rawData) {
    final Uint8List built = _buildSanitizedChapterHtmlBytes(
      rawData,
      chapterIndex: _chapterIndexForFilePath(filePath),
    );
    _putChapterHtml(filePath, built);
    return built;
  }

  // TODO-1128: reverse the served on-disk XHTML path back to its spine index so
  // the injection pipeline can look up absorbed single-image chapters. Returns
  // -1 when the path is not a chapter document.
  //
  // 路线图 m1 / novel-17e：查表而不是逐章重算路径（每章两次 canonicalize）。表按书建一次，
  // 章节列表换了（网文追加章节）或解包目录变了才重建，见 [ReaderChapterPathIndex]。
  int _chapterIndexForFilePath(String filePath) {
    final EpubBook? book = _book;
    final String? dir = _extractDir;
    if (book == null || dir == null) return -1;
    final List<EpubChapter> chapters = book.chapters;
    ReaderChapterPathIndex? index = _chapterPathIndex;
    if (index == null ||
        !index.describes(source: chapters, count: chapters.length, dir: dir)) {
      index = ReaderChapterPathIndex.build(
        source: chapters,
        count: chapters.length,
        dir: dir,
        pathOf: _chapterFilePath,
      );
      _chapterPathIndex = index;
    }
    return index.indexOf(filePath);
  }

  // BUG-270: insert into the LRU, evicting the least-recently-used entry when
  // over the size limit. LinkedHashMap preserves insertion order; the oldest key
  // is removed first.
  void _putChapterHtml(String filePath, Uint8List bytes) {
    _sanitizedHtmlCache.remove(filePath);
    _sanitizedHtmlCache[filePath] = bytes;
    while (_sanitizedHtmlCache.length >
        _ReaderFushiPageState._kChapterHtmlCacheLimit) {
      _sanitizedHtmlCache.remove(_sanitizedHtmlCache.keys.first);
    }
  }

  // BUG-270: the sanitize + style-inject pipeline, extracted from
  // _interceptRequest so it can also run during prefetch. The whole chain runs
  // natively in ONE FFI call (native/fushi_compute/src/parse/sanitize.rs, byte
  // for byte the old Dart regex pipeline): decode the raw chapter bytes
  // (UTF-8/BOM tolerant, HBK-AUDIT-118) -> normalize self-closing non-void
  // elements (BUG-079 / BUG-737) -> strip body <img> loading attrs (BUG-3533)
  // -> prepend merged leading illustrations -> inject the FOUC cloak + reader styleTag -> the
  // final UTF-8 bytes served to the WebView.
  Uint8List _buildSanitizedChapterHtmlBytes(
    Uint8List rawData, {
    int chapterIndex = -1,
  }) {
    const String hideUntilReady =
        '<style id="fushi-cloak">body{visibility:hidden!important}</style>';
    return ReaderResourceSanitizer.buildChapterHtmlBytes(
      rawData,
      // 正文插图一律按浏览器默认（eager）加载（连原书自带的 loading="lazy" 也去掉，
      // BUG-3533）：分页 / 连续 / VN 的章节几何都要靠每张图的真实尺寸撑开，未加载的懒图
      // 是 0 尺寸、不占列，而分页的远列永远进不了懒加载视口——章节会被算短，还没翻到插图
      // 末尾就判「到章末」跨到下一章。跨章首开的读图开销由
      // [_prefetchAdjacentChapterImages] 预热下一章图片承担。守卫
      // `test/reader/reader_image_pipeline_guard_test.dart`。
      //
      // TODO-1128 / TODO-1174: when this text chapter absorbs the preceding
      // single-image chapters (merge-image on), their <img> go to the *start*
      // of the flow, so the illustrations render inline at the top of the
      // chapter they introduce instead of each taking their own virtual page.
      // Empty on the common path.
      mergedImagesHtml: _mergedChapterImagesHtml(chapterIndex),
      // Cloak goes early (right after <head>) to hide FOUC. Reader style goes
      // last (before </head>) so it wins over EPUB CSS in !important
      // specificity ties.
      headStart: hideUntilReady,
      // BUG-2639: the viewport meta is served with the document instead of
      // only being added later by the shell's initialize(). Without it
      // WKWebView lays the chapter out at the default 980 CSS px (scale
      // 402/980 ≈ 0.41) until that JS runs; on a real iPhone the vertical
      // scroll mode stayed stuck in that layout (text at 4/10 size, columns
      // only 4/10 of the screen tall).
      headEnd:
          '${ReaderPaginationScripts.readerViewportMetaTag}\n'
          '${_buildStyleTag()}',
    );
  }

  // TODO-1128 / TODO-1174: the absorbed image-only chapters' images to prepend
  // to the *start* of the chapter's <body> when the spread map records this text chapter
  // as absorbing the images that precede it (merge-image on). Each absorbed
  // chapter contributes *all* of its image references (chapterImageSrcs covers
  // <img>, SVG <image>, and CSS background-image — TODO-1174 broadened the
  // classifier, so an SVG-only or multi-image illustration page must re-emit
  // every image or the merge would silently drop illustrations). Each relative
  // src is resolved to an absolute fushi.local /epub URL relative to *that* image
  // chapter's own href, so a text chapter absorbing images from a different
  // directory still points at the right files (the served text chapter's baseURI
  // would otherwise mis-resolve them); already-absolute (data:/scheme) refs pass
  // through untouched. The insertion itself happens in the native chain
  // (ReaderResourceSanitizer.buildChapterHtmlBytes, unit-tested). Empty unless
  // merge is on and the chapter absorbs images.
  String _mergedChapterImagesHtml(int chapterIndex) {
    if (chapterIndex < 0) return '';
    final EpubBook? book = _book;
    final EpubSpreadMap? map = _spreadMap;
    if (book == null || map == null) return '';
    final List<int> merged = map.mergedImagesForChapter(chapterIndex);
    if (merged.isEmpty) return '';

    final StringBuffer figures = StringBuffer();
    for (final int imageChapter in merged) {
      final String chapterDir = p.posix.dirname(
        normalizeHref(book.chapters[imageChapter].href),
      );
      for (final String src in book.chapterImageSrcs(imageChapter)) {
        if (src.trim().isEmpty) continue;
        final bool isAbsolute = src.startsWith('data:') || src.contains('://');
        final String absoluteUrl = isAbsolute
            ? src
            : ReaderFushiSource.epubUrl(
                p.posix.normalize(p.posix.join(chapterDir, src)),
              );
        figures.write(
          '<div class="fushi-merged-image">'
          '<img src="${htmlEscape.convert(absoluteUrl)}" class="block-img"/>'
          '</div>',
        );
      }
    }
    return figures.toString();
  }

  // BUG-270: resolve the absolute on-disk path of chapter [index]'s XHTML, or
  // null when out of range / book not ready. Mirrors the path resolution in
  // _interceptRequest (extractDir + chapter href) so cache keys line up.
  String? _chapterFilePath(int index) {
    final EpubBook? book = _book;
    final String? dir = _extractDir;
    if (book == null || dir == null) return null;
    if (index < 0 || index >= book.chapters.length) return null;
    final String href = normalizeHref(book.chapters[index].href);
    // BUG-1218：必须与 [_readerResourcePayload] 用**同一种**路径形式（normalize，
    // 保留大小写），否则两边算出的 LRU cache key 一个折成小写一个原样，BUG-270 的
    // 章节缓存/预热永远不命中；在大小写敏感平台上更是直接指向不存在的文件。
    final String joined = p.join(dir, href);
    if (!p.isWithin(p.canonicalize(dir), p.canonicalize(joined))) return null;
    return p.normalize(joined);
  }

  // BUG-270: warm the LRU with the next chapter (in reading direction) so a
  // forward page-turn that crosses a chapter boundary hits the cache instead of
  // paying disk read + decode + sanitize + inject. Skips when already cached,
  // already in flight, or settings/book not ready.
  //
  // 调度纪律（渐进重建 phase2）：旧实现用 scheduleMicrotask + 同步读盘——microtask
  // 在当前任务展开后**立刻**执行，读盘+净化全落在同一帧内（还恰好在等
  // onRestoreComplete 的窗口里），「Runs off the UI frame」是错觉；同步执行也让
  // _prefetchingHtmlPath 在飞守卫形同虚设（同步不可能重入）。现改事件队列任务 +
  // 异步 IO：当前帧先收尾，IO 让出主 isolate，净化（单章 ms 级 sync CPU）保留；
  // 真异步后按 _styleEpoch 丢弃跨样式失效的过期结果（styleTag 烤进缓存条目），
  // 在飞守卫此时才真正有防重入意义。
  /// novel-17f：从 [fromChapter] 沿阅读方向（[_chapterAdvanceDirection]，导航 /
  /// 无缝换章时采样）翻过章界后真正会加载的章。原先固定取 `+1`：倒着读时预取的是刚
  /// 离开的下一章，翻上一章照样冷读盘；「插图并入正文」时 `+1` 可能是被吸收的单图章
  /// ——它从不单独加载（导航经 [_resolveNavChapter] 重定向到宿主），预取白做。这里与
  /// 翻页走同一张虚拟页表（[EpubSpreadMap.pageTurnTargetChapter]）；表未就绪时退回
  /// 裸章号 ± 1（与翻页兜底分支一致）。
  int? _htmlPrefetchTarget(int fromChapter) {
    final EpubBook? book = _book;
    if (book == null) return null;
    final int direction = _chapterAdvanceDirection;
    final EpubSpreadMap? map = _spreadMap;
    if (map != null) return map.pageTurnTargetChapter(fromChapter, direction);
    final int target = fromChapter + direction;
    if (target < 0 || target >= book.chapters.length) return null;
    return target;
  }

  void _prefetchAdjacentChapter(int index) {
    if (_settings == null) return;
    final String? filePath = _chapterFilePath(index);
    if (filePath == null) return;
    if (_sanitizedHtmlCache.containsKey(filePath)) return;
    if (_prefetchingHtmlPath == filePath) return;
    _prefetchingHtmlPath = filePath;
    final int styleEpochAtStart = _styleEpoch;
    unawaited(
      Future<void>(() async {
        try {
          if (!mounted || _settings == null) return;
          if (_sanitizedHtmlCache.containsKey(filePath)) return;
          final File file = File(filePath);
          if (!await file.exists()) return;
          final Uint8List raw = await file.readAsBytes();
          if (!mounted || _settings == null) return;
          // 在线小说书还没取正文的章：占位页不进缓存。正文随后由拦截层 /
          // 后台预取写盘，占位页若进了缓存，翻到这一章时会被原样下发。
          if (_onlineChapterLoader != null &&
              utf8
                  .decode(raw, allowMalformed: true)
                  .contains(kLnReaderPendingChapterAttribute)) {
            return;
          }
          final Uint8List built = _buildSanitizedChapterHtmlBytes(
            raw,
            chapterIndex: index,
          );
          if (!mounted || _styleEpoch != styleEpochAtStart) return;
          _putChapterHtml(filePath, built);
        } catch (e, stack) {
          ErrorLogService.instance.log(
            'ReaderFushi._prefetchAdjacentChapter',
            e,
            stack,
          );
        } finally {
          if (_prefetchingHtmlPath == filePath) {
            _prefetchingHtmlPath = null;
          }
        }
      }),
    );
  }

  /// TODO-perf（跨章·图片）：把下一章的插图预热进 WebView 的 HTTP 缓存。
  ///
  /// 实测（`[chapter-perf]`，1600×2400 PNG × 3~4 张的章节）：**首次**进入带插图的章
  /// docLoad 689~717ms，其中 `nav.dcl` 只有 15~20ms——DOM 早就解析完了，剩下 670ms
  /// 全是在等图片读盘+解码；而**再次**进入同一章只要 66ms，因为图片命中了 WebView 缓存
  /// （图片响应带 `Cache-Control: max-age=3600`，见 [_readerResourcePayload]）。
  /// 遮罩正好盖住这整段（setup 脚本挂在 `window.load` 之后），所以带插图的跨章体感是
  /// 「翻一下要大半秒」。
  ///
  /// 这里在**当前章已经读起来之后**，用一个隐藏的 `new Image()` 把下一章的图按同样的
  /// URL 请求一遍：走的是同一个 `fushi.local` 拦截器、同一份缓存条目，等用户真的翻过去
  /// 时那些图已经在缓存里。纯预热，不改 DOM、不参与任何几何计算；失败静默（预热不到就
  /// 退回原来的现付现取）。
  ///
  /// **配额**（PR#469 审查）：预热是把整解码后的位图塞进 WebView 图片缓存，整页插图书
  /// （1600×2400 PNG × N）在移动端是实打实的内存压力，而 HTML 预取那边早有
  /// `_kChapterHtmlCacheLimit` LRU 上限。这里同样封顶：最多
  /// [_ReaderFushiPageState._kImagePrefetchMaxCount] 张、累计原始字节不超过
  /// [_ReaderFushiPageState._kImagePrefetchMaxBytes]（按磁盘文件大小计，读 stat 不读内容），
  /// 超出即停——预热本就是尽力而为，少热几张只是少省一点，不影响正确性。
  void _prefetchAdjacentChapterImages(int index) {
    final EpubBook? book = _book;
    final InAppWebViewController? controller = _controller;
    if (book == null || controller == null) return;
    if (index < 0 || index >= book.chapters.length) return;
    final List<String> srcs = book.chapterImageSrcs(index);
    if (srcs.isEmpty) return;
    final String? extractDir = _extractDir;
    final String chapterDir = p.posix.dirname(
      normalizeHref(book.chapters[index].href),
    );
    final List<String> urls = <String>[];
    int budget = _ReaderFushiPageState._kImagePrefetchMaxBytes;
    for (final String src in srcs) {
      if (urls.length >= _ReaderFushiPageState._kImagePrefetchMaxCount) break;
      if (budget <= 0) break;
      final String trimmed = src.trim();
      if (trimmed.isEmpty) continue;
      // data: / 绝对 URL 不经我们的拦截器，预热无意义。
      if (trimmed.startsWith('data:') || trimmed.contains('://')) continue;
      final String rel = p.posix.normalize(p.posix.join(chapterDir, trimmed));
      budget -= _imageFileSizeBytes(extractDir, rel);
      urls.add(ReaderFushiSource.epubUrl(rel));
    }
    if (urls.isEmpty) return;
    final String json = jsonEncode(urls);
    unawaited(
      controller
          .evaluateJavascript(
            source:
                '(function(){try{var u=$json;'
                'for(var i=0;i<u.length;i++){var im=new Image();'
                'im.decoding="async";im.src=u[i];}}catch(e){}})();',
          )
          .catchError((Object _) => null),
    );
  }

  /// 预热配额用的磁盘体量（只 stat 不读内容）。解出的路径必须仍在 extractDir 内
  /// （与 [_chapterFilePath] 同一条越界判据）；解析不到就按 0 计——配额是保护，不是
  /// 正确性依赖，宁可少扣也不因为一次 stat 失败把整章预热掐掉。
  int _imageFileSizeBytes(String? extractDir, String relativeHref) {
    if (extractDir == null) return 0;
    try {
      // BUG-1218：真实 stat 路径保留大小写（越界判据仍走 canonicalize）。
      final String joined = p.join(extractDir, relativeHref);
      if (!p.isWithin(p.canonicalize(extractDir), p.canonicalize(joined))) {
        return 0;
      }
      final String filePath = p.normalize(joined);
      final File file = File(filePath);
      if (!file.existsSync()) return 0;
      return file.lengthSync();
    } catch (_) {
      return 0;
    }
  }

  static bool _isValidFontData(Uint8List data) => isValidFontData(data);

  /// EPUB 里字体资源的 media-type：`font/*` 与历史上的 `application/font-*`、
  /// `application/x-font-*`、`application/vnd.ms-opentype`。
  static bool _isFontMime(String mime) {
    final String m = mime.toLowerCase();
    return m.startsWith('font/') ||
        m.startsWith('application/font-') ||
        m.startsWith('application/x-font') ||
        m == 'application/vnd.ms-opentype';
  }

  // 振假名四态（off / toggle / hidden / dimmed）不再装任何 JS 监听器：隐藏 / 淡显
  // 都由 CSS 承担，toggle 态的「点一个揭示一个」收进 fushiSelection.selectText
  // （查词入口，命中隐藏注音的 ruby 只揭示、不查词），整页揭示 / dimmed 的临时全亮
  // 走 readerToggleFurigana 快捷键。
  // 旧 `_buildFuriganaJs`（partial 的 click 切换 / toggle 的 dblclick 整页切换）已删。

  // ── Single IIFE setup script (mirrors Hoshi Android's readerSetupScript) ──

  /// BUG-1140 第二阶段①：本次导航的引擎参数。
  ///
  /// 这里聚齐的就是**改动前逐个插进脚本源码的那些值**——现在改成一份小 JSON 随
  /// boot 下发，引擎运行时读取。新增 per-nav 参数一律加在这里，不得回到脚本里插值。
  ReaderEngineConfig _buildReaderEngineConfig({
    required int navigationGeneration,
    String? sentenceAudioCuesJson,
  }) {
    final ReaderSettings s = _settings!;
    // TODO-113 / BUG-滑动翻页不够灵敏：三个滑动阈值随灵敏度缩放（灵敏度越大阈值越
    // 小）。基础值 24px（纯距离触发）/ 12px + 300px/s（快速短滑），对齐
    // Hoshi-Reader-Android 在 3x 屏上的有效阈值，见 swipePageTurnDistThresholds。
    final ({int dist, int fastDist, int fastVelocity}) swipeThresholds =
        ReaderSettings.swipePageTurnDistThresholds(s.swipePageTurnSensitivity);
    // BUG-239: 连续模式靠原生滚动（滚动轴 = 书写轴），章间切换走边界手势 IIFE。
    // _gestureEnd 的 onSwipe（90% 整屏跳页）只在分页模式有意义；连续模式回传会与
    // 原生滚动产生轴向冲突，故注入 continuousMode 标志在 _gestureEnd 内门控。
    final ReaderViewMode viewMode = s.viewMode;
    final bool continuousMode = viewMode == ReaderViewMode.continuous;
    final bool vnMode = viewMode == ReaderViewMode.vn;
    final Size screenSize = MediaQuery.of(context).size;
    // BUG-111: 这就是 JS 分页用的权威宽高（dartPageWidth/Height）。记下来作为
    // content-ready 后的「已分页基线」，供 _syncPageSize 与 settle 后的真实视口比对。
    _paginatedWidth = screenSize.width;
    _paginatedHeight = screenSize.height;
    // 反馈 R7k887yaJI ③：章节无缝衔接只在连续模式 + 开关开 + 非双页文档时下发。
    final ({bool active, int index, List<ReaderSeamlessChapterEntry> order})
    seamless = _seamlessEngineConfig(continuousMode: continuousMode);
    return ReaderEngineConfig(
      navigationGeneration: navigationGeneration,
      viewMode: viewMode,
      vnClickAdvance: vnMode && s.visualNovelClickAdvance,
      scanNonJapaneseText: appModel.scanNonJapaneseText,
      // TODO-756b：是否“鼠标悬停即自动查词”。live 变更经 _applyHoverAutoLookupLive
      // 改同一个 JS 全局，无需整章重注入。
      hoverAutoLookup: ReaderFushiSource.instance.hoverAutoLookup,
      hoverKey: ReaderFushiSource.instance.hoverLookupModifier.jsEventFlag,
      // BUG-2508：macOS 由宿主腿接管悬停查词，关掉文档内 mousemove 腿（判据见
      // [hostOwnsWebViewHoverLookup]，只有 macOS；其余平台 JS 腿不动）。
      hostHoverLookup: hostOwnsWebViewHoverLookup,
      highlightOnTap: ReaderFushiSource.instance.highlightOnTap,
      showChrome: _tapGateChrome,
      debugLogging: DebugLogService.instance.enabled,
      swipeDistThreshold: swipeThresholds.dist,
      swipeFastDistThreshold: swipeThresholds.fastDist,
      swipeFastVelocity: swipeThresholds.fastVelocity,
      wheelGestureQuietMs: ReaderFushiSource.instance.wheelPageTurnInterval
          .clamp(150, 800),
      continuousTurnPullPx: s.continuousChapterTurnResistance.pullPx,
      continuousTurnPinMidGesture:
          s.continuousChapterTurnResistance.pinMidGesture,
      pageTurnAnimation: _effectivePageTurnAnimation.key,
      pageTurnDurationMs: s.pageTurnAnimationSpeed.durationMs,
      pageTurnFollowDrag: s.pageTurnFollowDrag,
      swipeLeftIsForward: _readerSwipeLeftIsForward,
      furiganaMode: s.furiganaMode,
      caretColor: _caretRingColorCss(),
      caretInsetTop: _readerTopOffset,
      // TODO-975：与 chromeBottomInset 同源 _readerBottomReserve（悬浮 0 / 挤压含底栏）。
      caretInsetBottom: _readerBottomReserve,
      initialProgress: _initialProgress,
      initialCharOffset: _initialCharOffset,
      // BUG-461: 收藏句跳转的句尾锚（连续模式横排整句对齐进可见区）；非跳转/无句长 = -1。
      initialCharOffsetEnd: _initialCharOffsetEnd,
      initialFragment: _initialFragment,
      chromeTopInset: _readerTopOffset,
      // TODO-975：单一真相源 _readerBottomReserve（悬浮态 0 / 挤压态含底栏高 + 系统
      // inset），取代旧 `_showChrome ? height+inset : inset` 三元式。
      chromeBottomInset: _readerBottomReserve,
      dartPageWidth: screenSize.width,
      dartPageHeight: screenSize.height,
      marginTop: s.marginTop,
      marginBottom: s.marginBottom,
      marginLeft: s.marginLeft,
      marginRight: s.marginRight,
      blurImages: s.blurImages,
      // TODO-1289：把本次会话已揭开的防剧透图 key 下发，重载时不再重新遮罩。
      revealedKeys: _revealedImageKeys.toList(),
      // TODO-perf（跨章）：JS 侧埋点与 Dart 侧同一个开关。生产下恒 false，
      // perfMark / perfSnapshot 在 JS 里直接 early-return。
      perfTraceEnabled: ReaderChapterPerfTrace.enabled,
      vnRevealSpeed: vnMode ? s.visualNovelRevealSpeed : 0,
      vnScreenMode: s.visualNovelScreenMode,
      vnSentencesPerScreen: s.visualNovelSentencesPerScreen,
      vnPreserveDialogue: s.visualNovelPreserveDialogueBubbles,
      vnMergeCrossScreenSentenceAudioCues:
          s.visualNovelMergeCrossScreenSentenceAudioCues,
      sentenceAudioCuesJson: sentenceAudioCuesJson,
      audiobookLineAlignFollow: _audiobookLineAlignFollow,
      seamlessChapters: seamless.active,
      seamlessChapterIndex: seamless.index,
      seamlessChapterOrder: seamless.order,
    );
  }

  /// BUG-2471：设置热更新时下发给引擎的那一小份（[ReaderEngineConfig.liveUpdateInvocation]），
  /// 与 [_buildReaderEngineConfig] 同一套派生（滑动阈值经
  /// [ReaderSettings.swipePageTurnDistThresholds]、滚轮静默窗同样 clamp），只是不带
  /// 导航 / 视口 / 进度那些必须随 install 走的键。
  String _liveEngineConfigJs() {
    final ReaderSettings s = _settings!;
    final ({int dist, int fastDist, int fastVelocity}) swipeThresholds =
        ReaderSettings.swipePageTurnDistThresholds(s.swipePageTurnSensitivity);
    return ReaderEngineConfig.liveUpdateInvocation(
      marginTop: s.marginTop,
      marginBottom: s.marginBottom,
      marginLeft: s.marginLeft,
      marginRight: s.marginRight,
      swipeDistThreshold: swipeThresholds.dist,
      swipeFastDistThreshold: swipeThresholds.fastDist,
      swipeFastVelocity: swipeThresholds.fastVelocity,
      wheelGestureQuietMs: ReaderFushiSource.instance.wheelPageTurnInterval
          .clamp(150, 800),
      scanNonJapaneseText: appModel.scanNonJapaneseText,
      pageTurnAnimation: _effectivePageTurnAnimation.key,
      pageTurnDurationMs: s.pageTurnAnimationSpeed.durationMs,
      pageTurnFollowDrag: s.pageTurnFollowDrag,
      swipeLeftIsForward: _readerSwipeLeftIsForward,
      continuousTurnPullPx: s.continuousChapterTurnResistance.pullPx,
      continuousTurnPinMidGesture:
          s.continuousChapterTurnResistance.pinMidGesture,
      audiobookLineAlignFollow: _audiobookLineAlignFollow,
    );
  }

  /// 连续模式有声书跟读是否整行对齐（偏好 `audiobook_scroll_follow`，反馈 tUJsiLpL9d）。
  bool get _audiobookLineAlignFollow =>
      ReaderFushiSource.instance.audiobookScrollFollow ==
      kAudiobookScrollFollowLineAlign;

  /// 实际播放的翻页效果：用户所选按墨水屏 / 系统「减弱动态效果」降级（规则唯一出处
  /// [effectivePageTurnAnimation]）。JS 侧只认这个结果，不再自己判减弱动态效果。
  PageTurnAnimation get _effectivePageTurnAnimation =>
      effectivePageTurnAnimation(
        _settings?.pageTurnAnimation ?? ReaderSettings.defaultPageTurnAnimation,
        motionEnabled: _pageTurnMotionEnabled,
      );

  /// 翻页动效是否可播：阅读器墨水屏开关 + [fushiMotionEnabled]（墨水屏主题 / 系统
  /// 「减弱动态效果」）。[didChangeDependencies] 跟踪它的变化并热下发。
  bool get _pageTurnMotionEnabled =>
      pageTurnMotionEnabledOf(context, eink: appModel.einkMode);

  /// 系统「减弱动态效果」（或墨水屏主题）切换时把降级后的翻页配置热下发给已加载的
  /// 正文（与设置热更新同一份 [_liveEngineConfigJs]），不重建文档。
  Future<void> _pushPageTurnMotionLive() async {
    final InAppWebViewController? controller = _controller;
    if (!mounted || controller == null || _settings == null) return;
    try {
      await controller.evaluateJavascript(source: _liveEngineConfigJs());
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.pushPageTurnMotionLive',
        e,
        stack,
      );
    }
  }

  /// 与 onSwipe handler 同一判据（[swipeLeftIsForward]）；拖动跟手据此判断往哪边拖是
  /// 下一页。
  bool get _readerSwipeLeftIsForward => swipeLeftIsForward(
    invert: ReaderFushiSource.instance.invertSwipeDirection,
    rtl: _isRtlReading,
  );

  // ── WebView ──────────────────────────────────────────────────────────

  Widget _buildWebView() {
    // KeyedSubtree carries [_webViewKey] (a GlobalKey) on the InAppWebView's own
    // render subtree so [onDismissBarrierHover] can read the WebView's RenderBox
    // for global→local coordinate mapping (TODO-806), while the ValueKey stays on
    // the InAppWebView itself for the integration-test finders (fushi_webview).
    final Widget webView = InAppWebView(
      key: const ValueKey<String>('fushi_webview'),
      // TODO-954：Windows 的文字选区右键改用 Flutter 菜单（`_showReaderTextContextMenu`，
      // 经 GestureDetector.onSecondaryTapDown 触发），它在 FushiAppUiScale 内能跟随界面
      // 大小缩放；故 Windows 下禁掉平台原生 WebView2 菜单（它不在 Flutter 树里、永远不
      // 缩放）。移动端无 onSecondaryTapDown，仍走原生 ContextMenu。
      // BUG-544：移动端此前不隐藏系统默认项（该标志曾设为 false），保留系统默认项
      // （复制/全选/粘贴），Android ActionMode 契约把自定义 menuItems 追加在系统项之后，
      // 「导出片段」永远垫底、淹没在系统项后。改为隐藏系统默认项、只留自定义项，顺序
      // [查词][导出片段][复制]，把导出提到第二位；因隐藏系统项会一并去掉系统「复制」，
      // 补一条自定义复制项（复用桌面右键菜单 `t.copy` / `t.copied_to_clipboard`，不丢功能）。
      contextMenu: isWindowsPlatform
          ? ContextMenu(
              settings: ContextMenuSettings(
                hideDefaultSystemContextMenuItems: true,
              ),
              menuItems: const [],
            )
          : ContextMenu(
              settings: ContextMenuSettings(
                hideDefaultSystemContextMenuItems: true,
              ),
              menuItems: [
                ContextMenuItem(
                  id: 1,
                  title: t.search,
                  action: () async {
                    final text = await _controller?.getSelectedText();
                    if (text == null || text.isEmpty) return;
                    if (!mounted) return;
                    final size = MediaQuery.of(context).size;
                    final rect = Rect.fromCenter(
                      center: Offset(size.width / 2, size.height / 3),
                      width: 1,
                      height: 1,
                    );
                    _webviewPrunePopupStack(0);
                    // BUG-455：原生菜单查词不经 tap（_handleTextSelected），必须显式把
                    // 原生选区写进查词状态，否则弹窗顶栏「收藏句子」读 currentSentence 为空
                    // → 误报「未选择句子」。句级解析失败也要满足非空契约：退回选中文本。
                    final ReaderSelectionData? sel =
                        await _fillLookupStateFromNativeSelection();
                    if (!mounted) return;
                    if (sel == null) {
                      appModel.currentMediaSource?.setCurrentSentence(
                        selection: FushiTextSelection(text: text),
                      );
                    }
                    // BUG-1344：先保留原生选区完成句子/夹图采集，再在打开弹窗前清除。
                    // WKWebView 否则会把失焦选区绘成灰块并残留到应用切换。
                    await _clearReaderAppSelection();
                    if (!mounted) return;
                    await searchDictionaryResult(
                      searchTerm: text,
                      selectionRect: rect,
                      rubySpans: sel != null && sel.text == text
                          ? sel.rubySpans
                          : const <FushiRubySpan>[],
                    );
                    if (mounted) _checkFavoriteStatus();
                  },
                ),
                // TODO-954：移动端选区右键也提供「导出片段」，与 Windows 一致都从选区
                // 触发；handler 内部判 hasCue/音频，无音频时走 noAudio 兜底 toast。
                // BUG-544：提到第二位（复制之前），不再垫底。
                ContextMenuItem(
                  id: 2,
                  title: t.audiobook_export_clip,
                  action: () async {
                    await _exportAudiobookClipFromSelection();
                  },
                ),
                // BUG-544：补自定义「复制」补偿被隐藏的系统复制项，逻辑与桌面右键菜单
                // 的 'copy' 分支同源（Clipboard.setData + copied_to_clipboard toast）。
                ContextMenuItem(
                  id: 3,
                  title: t.copy,
                  action: () async {
                    final text = await _controller?.getSelectedText();
                    if (text == null || text.isEmpty) return;
                    await Clipboard.setData(ClipboardData(text: text));
                    FushiToast.show(
                      msg: t.copied_to_clipboard,
                      severity: ToastSeverity.success,
                    );
                    // 复制后清掉 ActionMode 残留的原生选区，和桌面右键 'copy' 对齐，
                    // 避免残留选区卡住后续查词。BUG-927。
                    await _clearReaderAppSelection();
                  },
                ),
                if (isAndroidPlatform)
                  ContextMenuItem(
                    id: 4,
                    title: t.share,
                    action: () async {
                      final String? text = await _controller?.getSelectedText();
                      if (text == null || text.isEmpty) return;
                      final bool shared = await SelectionExternalActions
                          .instance
                          .shareText(text);
                      if (mounted && !shared) {
                        FushiToast.show(
                          msg: t.selection_share_failed,
                          severity: ToastSeverity.error,
                        );
                      }
                      await _clearReaderAppSelection();
                    },
                  ),
                if (isAndroidPlatform)
                  ContextMenuItem(
                    id: 5,
                    title: t.selection_web_search,
                    action: () async {
                      final String? text = await _controller?.getSelectedText();
                      if (text == null || text.isEmpty) return;
                      final bool opened = await SelectionExternalActions
                          .instance
                          .searchWeb(text);
                      if (mounted && !opened) {
                        FushiToast.show(
                          msg: t.selection_web_search_unavailable,
                          severity: ToastSeverity.error,
                        );
                      }
                      await _clearReaderAppSelection();
                    },
                  ),
              ],
            ),
      initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
        UserScript(
          source:
              'window.onerror=function(m,s,l,c,e){console.error("__FUSHI_JS_ERROR__ "+m+" at "+s+":"+l+":"+c);return false;};',
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
        WebViewMenuDismissBridge.userScript,
      ]),
      initialSettings: InAppWebViewSettings(
        // BUG-468：Windows 上右键会同时弹两个菜单——Fushi 自定义的 Flutter 菜单
        // （`_showReaderTextContextMenu`，经 onSecondaryTapDown）和 WebView2 原生菜单
        // （复制/打印/更多工具）。上面 `contextMenu` 的 `hideDefaultSystemContextMenuItems`
        // 是跨平台 ContextMenu API，在 WebView2 fork 上并不接到原生菜单开关；fork 里唯一
        // 压制原生菜单的真值是 `disableContextMenu`→`put_AreDefaultContextMenusEnabled`
        // （见 packages/flutter_inappwebview_windows/.../in_app_webview.cpp:231）。
        // 故 Windows 下显式禁掉原生菜单，只留 Flutter 菜单。移动端不设（值 false），原生
        // ContextMenu（查词+导出）仍可用，不回归。
        disableContextMenu: isWindowsPlatform,
        // BUG-2607：iOS 上 TODO-1279「触屏不建原生选区」不能再靠 CSS
        // `user-select: none`——WebKit 对 user-select:none 的文字不绘制任何
        // ::highlight()，查词/划选/收藏/搜索高亮在 iOS 上全部不可见（见
        // ReaderContentStyles._touchNativeSelectionCss）。改用 WKWebView 的原生开关
        // `WKPreferences.isTextInteractionEnabled = false`（iOS 14.5+）关掉文本选择
        // 手势：长按不再起原生选区/放大镜，app 自绘选区（caretRangeFromPoint + Range +
        // CSS Custom Highlight）不受影响。上面的原生 ContextMenu 在触屏本就因 1279
        // 无原生选区而不可达，这里不改变其可达性。其它平台保持默认 true。
        isTextInteractionEnabled: !isIOSPlatform,
        // BUG-3356：WKWebView 的 `allowsBackForwardNavigationGestures` 在 inappwebview
        // 里默认 true——屏幕左 / 右缘横滑是 WebView **自己的历史前进 / 后退**。阅读器
        // 每次跨章都 `loadUrl`，历史里堆着之前的章节 URL，于是用户习惯性的 iOS 侧滑返回
        // 不是退出阅读器（页面 PopScope 已关掉路由侧滑），而是把 WebView 退回上一章 /
        // 上一处 URL，正文位置被跳走（Ee6__I3uxJ 视频）。阅读器的章节导航完全由宿主
        // 拥有，WebView 历史不对应任何阅读动作，关掉。只作用于 iOS / macOS。
        allowsBackForwardNavigationGestures: false,
        mediaPlaybackRequiresUserGesture: false,
        verticalScrollBarEnabled: false,
        horizontalScrollBarEnabled: false,
        // BUG-2578：阅读器自己拥有两条轴的滚动语义——分页模式 `touch-action: none`
        // 根本不走原生滚动；连续模式只沿书写轴原生滚动、到章边界由 onBoundarySwipe
        // 跨章。Android 平台层的过滚回弹（EdgeEffect 辉光 / Android 12+ 拉伸）在任一
        // 轴上都不对应任何阅读动作。默认 IF_CONTENT_SCROLLS 只看「文档比视口高不高」，
        // 不看 CSS 有没有锁轴：竖排连续下 html 已 `overflow-y: hidden`，但章内任一元素
        // 纵向溢出（文档 scrollHeight > 视口）就足以让上下滑动把整页拉伸回弹。
        // Android 专属设置，其它平台忽略。
        overScrollMode: OverScrollMode.NEVER,
        // iOS 需单独关闭 WKWebView 的 UIScrollView.bounces；Android 的
        // overScrollMode 不会传到这里，CSS 锁轴也不会关闭原生橡皮筋回弹。
        // 只禁边界回弹，保留连续模式沿书写轴的原生滚动与边界跨章手势。
        disallowOverScroll: true,
        verticalScrollbarThumbColor: Colors.transparent,
        verticalScrollbarTrackColor: Colors.transparent,
        horizontalScrollbarThumbColor: Colors.transparent,
        horizontalScrollbarTrackColor: Colors.transparent,
        scrollbarFadingEnabled: false,
        databaseEnabled: false,
        domStorageEnabled: false,
        resourceCustomSchemes: _usesReaderResourceCustomScheme
            ? <String>[ReaderFushiSource.kResourceScheme]
            : const <String>[],
        useShouldInterceptRequest: !_usesReaderResourceCustomScheme,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
        useShouldOverrideUrlLoading: true,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
        notifyPopupBodyWebViewChanged();
        _bodyMenuDismiss.attach(controller);
        _openTrace.mark('webViewCreated');
        assert(() {
          // TODO-2603：调试钩子的生命周期属于**本页 State**，不属于单个 WebView
          // 实例。旧判据是「钩子必须为 null」——它把「同一页重装钩子」和「两个阅读器
          // 同时活着」混成一件事。renderer 死后换 key 重建时 State 不重建、
          // `onWebViewCreated` 会第二次触发，那一刻钩子还挂着上一代 controller，旧
          // 断言必炸（这是阅读器不敢走重建路径的硬阻塞之一）。
          //
          // 判据改成**所有者身份**：没有主人（首次安装 / 上一页已 dispose 释放），或
          // 主人就是本 State（重建重装），都合法；主人是**另一个** State 才是真的两个
          // 阅读器同时活着——检测力度与旧断言等价，只是不再误伤重装。
          assert(
            ReaderFushiPage.debugHookOwner == null ||
                identical(ReaderFushiPage.debugHookOwner, this),
            'reader debug hooks are owned by another live reader — a previous '
            'reader did not clear them on dispose, or two readers are live at '
            'once.',
          );
          ReaderFushiPage.debugHookOwner = this;
          ReaderFushiPage.debugEvaluateJavascript = (String source) =>
              controller.evaluateJavascript(source: source);
          ReaderFushiPage.debugCaptureWebView = () =>
              controller.takeScreenshot();
          ReaderFushiPage.debugCallDevToolsProtocol =
              (String method, Map<String, dynamic> params) =>
                  controller.callDevToolsProtocolMethod(
                    methodName: method,
                    parameters: params,
                  );
          ReaderFushiPage.debugCaretSurface = () => _caretSurface.name;
          ReaderFushiPage.debugChapterCharCounts = () =>
              List<int>.unmodifiable(_chapterCharCounts);
          ReaderFushiPage.debugEvaluateTopPopup = (String source) async =>
              _webviewTopPopupState?.debugEval(source);
          ReaderFushiPage.debugInjectAudiobookBridge = () =>
              AudiobookBridge.inject(
                controller,
                primaryColor: _themeSentenceAudioHighlightColor(),
              );
          return true;
        }());
        _startContentReadyTimeout();
        // 覆盖层架构：歌词模式有自己的 WebView（[_buildLyricsWebView]），正文
        // WebView 无论何时创建都装载正文章。
        {
          _restoreInFlight = true;
          // TODO-1128：开书恢复落到被吸收单图片章（如封面 ch0 被吸收进 ch1，或旧存档
          // 停在某图片章后再开启合并）时，重定向到宿主文本章——只加载宿主（图片内联在
          // 顶部）那一份，绝不加载独立单图页（否则往后翻同图又在宿主顶部出现=重复）。
          final int hostChapter = _resolveNavChapter(_currentChapter);
          if (hostChapter != _currentChapter) {
            _currentChapter = hostChapter;
            _lastProgressSection = _currentChapter;
            // 重定向换了章，旧章的恢复锚必须一起归零——否则 _loadChapterDirectly
            // 会拿这三个字段给**宿主章**建恢复脚本（见下方 initialProgress /
            // initialCharOffset / initialCharOffsetEnd 三个参数）。真实存档里这不是
            // 假想值：合并关闭时往回翻到独立插图章会走 _handlePageTurnLimit 的
            // progress:0.99，而纯图片章 totalChars==0 让真实滚动值永远覆盖不掉它，
            // 退出落库 normCharOffset=9900；开启合并后冷开该书就会被甩到宿主正文章
            // 的 ~99% 处，整章正文被跳过。归零口径与另两个重定向点一致
            // （navigation.part.dart 的 _navigateToChapter、chrome.part.dart 的
            // reloadWithCurrentSettings）：宿主顶部就是那张被吸收的图。
            _initialProgress = 0.0;
            _initialCharOffset = -1;
            _initialCharOffsetEnd = -1;
            _lastProgressValue = 0.0;
            _lastProgressCharOffset = -1;
          }
          _loadChapterDirectly(_currentChapter);
        }

        controller.addJavaScriptHandler(
          handlerName: 'onTextSelected',
          callback: (args) async {
            if (args.isEmpty) return;
            String? hoverSettle;
            try {
              final Map<String, dynamic> payload =
                  jsonDecode(args[0] as String) as Map<String, dynamic>;
              hoverSettle = ReaderSelectionScripts.hoverLookupSettledInvocation(
                payload,
              );
              await _handleTextSelected(
                ReaderSelectionData.fromJson(payload),
                controllerLookup: payload['controllerLookup'],
              );
            } catch (e, stack) {
              ErrorLogService.instance.log(
                'ReaderFushi.onTextSelected',
                e,
                stack,
              );
              debugPrint('[ReaderFushi] onTextSelected error: $e');
            } finally {
              // 悬停查词背压的显式释放：不只靠本回调返回时 callHandler 的 Promise。
              if (hoverSettle != null) {
                _settleHoverLookupJs(controller, hoverSettle);
              }
            }
          },
        );

        // TODO-1317: a mobile long-press *drag*-select fires this instead of
        // onTextSelected. Dart shows a selection menu (Copy / Lookup) so a
        // plain-text range selection (copy) and lookup/mining coexist -- the
        // drag no longer forces an immediate lookup (BUG-609 regression).
        // While a grip is moving, the old action bar must not cover its path.
        controller.addJavaScriptHandler(
          handlerName: 'onSelectionDragStarted',
          callback: (_) {
            if (mounted) _removeSelectionActionBar();
            return null;
          },
        );

        // Mirror JS selection teardown without calling JS again (no clear loop).
        controller.addJavaScriptHandler(
          handlerName: 'onSelectionCleared',
          callback: (_) {
            if (mounted) _removeSelectionActionBar();
            return null;
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onSelectionMenu',
          callback: (args) async {
            if (args.isEmpty) return;
            try {
              final Map<String, dynamic> payload =
                  jsonDecode(args[0] as String) as Map<String, dynamic>;
              await _handleSelectionMenu(ReaderSelectionData.fromJson(payload));
            } catch (e, stack) {
              ErrorLogService.instance.log(
                'ReaderFushi.onSelectionMenu',
                e,
                stack,
              );
              debugPrint('[ReaderFushi] onSelectionMenu error: $e');
            }
          },
        );

        // 装章 / 无缝换章那一次注入里某段脚本抛错（[ReaderInjectionBatch]）：
        // args[0] = 段名，args[1] = 错误文本。其余段照常执行，这里只负责不吞。
        controller.addJavaScriptHandler(
          handlerName: kReaderInjectionSegmentFailedHandler,
          callback: (List<dynamic> args) {
            final ReaderInjectionSegment? segment =
                ReaderInjectionSegment.fromWireName(
                  args.isEmpty ? null : args.first,
                );
            final String error = args.length > 1 ? '${args[1]}' : '';
            ErrorLogService.instance.log(
              'ReaderFushi.injection.${segment?.wireName ?? 'unknown'}',
              error,
            );
            debugPrint(
              '[ReaderFushi] injection segment ${segment?.wireName} failed: '
              '$error',
            );
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onRestoreComplete',
          // args[0] = JS 侧 perfSnapshot()；args[1] = 文档安装引擎时捕获的
          // navigationGeneration。代次缺失/失配一律不能完成当前 restore，更不能
          // 消费当前代 pending。
          callback: (List<dynamic> args) {
            final int? generation = readerReportedNavigationGeneration(args, 1);
            if (generation == null) {
              debugPrint(
                '[ReaderFushi] onRestoreComplete missing/invalid generation',
              );
              return;
            }
            _acceptRestoreComplete(
              reportedGeneration: generation,
              perfSnapshot: args.first,
            );
          },
        );

        // gap-readerjs1-2：引擎初始化 / 初次恢复链抛异常时的失败回执。
        // args[0] = 错误描述；args[1] = 文档的 navigationGeneration（同上，缺失/失配丢弃）。
        controller.addJavaScriptHandler(
          handlerName: 'onRestoreFailed',
          callback: (List<dynamic> args) {
            final int? generation = readerReportedNavigationGeneration(args, 1);
            if (generation == null) {
              debugPrint(
                '[ReaderFushi] onRestoreFailed missing/invalid generation',
              );
              return;
            }
            _acceptRestoreFailed(
              reportedGeneration: generation,
              reason: args.isEmpty ? '' : '${args.first}',
            );
          },
        );

        // BUG-493 根因修复：JS 侧 `_reanchorPending` 清旗已单点化（_sharedJs 的
        // `_setReanchorPending`），true→false（重锚 settle）那一刻回调此处。settle 即补
        // 刷一次进度，事件驱动替代旧的 Dart 侧 120ms×8 轮询重试——commit 成功 / gate 不
        // 放行 / begin 采不到锚 / 已有别处重锚在飞等**所有**清旗路径都会通知，进度不再
        // 依赖轮询猜测清旗时机。图片/封面章的 null 稳态仍由 _refreshProgress 内的
        // _applyImagePageProgressFallback 兜底，不受影响。
        // 反馈 R7k887yaJI ③：连续模式章节无缝衔接——JS 已把邻章晋升为活动章（DOM 与
        // 引擎索引都已换好），这里把阅读器状态换到新章并 ack。args = [to, from, seq]。
        controller.addJavaScriptHandler(
          handlerName: 'onSeamlessChapterActivated',
          callback: (List<dynamic> args) =>
              _handleSeamlessChapterActivated(args),
        );

        controller.addJavaScriptHandler(
          handlerName: 'onReanchorSettled',
          callback: (_) {
            if (!mounted) return;
            unawaited(_refreshProgress());
          },
        );

        // BUG-213: 章内原生滚动（连续模式 window 滚动 / 分页模式触摸·trackpad·键盘
        // 箭头落 body 的原生滚动）经 setup 脚本的 scroll reporter 回传，刷新章内进度
        // 条。门控由 readerScrollProgressRefreshAllowed 纯函数统一判定，恢复期/歌词/
        // 未就绪一律不触发（JS 侧已抑制 _reanchorPending 重锚瞬态）。
        controller.addJavaScriptHandler(
          handlerName: 'onReaderScroll',
          callback: (_) => _handleReaderScroll(),
        );

        // 墨水屏「每 N 页全刷」：连续模式每滚过一屏回传一次（JS `_noteEinkScroll`）。
        // 恢复 / 换章在飞时的程序化滚动不是用户翻页，丢弃——翻页跨章由
        // _onRestoreComplete 自己计。
        controller.addJavaScriptHandler(
          handlerName: 'onEinkScrollPage',
          callback: (_) {
            if (!_readerContentReady || _restoreInFlight || _lyricsMode) return;
            _noteEinkPageTurn();
          },
        );

        // BUG-117: primary internal-link path. The JS click interceptor (in the
        // reader setup script) preventDefaults <a> clicks and forwards the
        // browser-resolved absolute href here, so link navigation works on every
        // platform — including the Windows fork, whose shouldOverrideUrlLoading
        // never fires for clicks.
        controller.addJavaScriptHandler(
          handlerName: 'onInternalLink',
          callback: (args) async {
            if (args.isEmpty) return;
            await _handleInternalLinkUrl(args[0] as String);
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onTap',
          callback: (args) {
            if (args.length < 2) return;
            // BUG-2276：抽屉压着正文时，这次点击是「点遮罩关抽屉」，不是正文点击。
            if (_closeSideSheetForWebViewPointer()) return;
            final bool shiftKey = args.length >= 3 && args[2] == true;
            // 挤压态栏收起：这一击只管唤栏（不查词）。点击翻页区域模板（indZkg2A0I）
            // 先认领两侧，中间照旧唤栏。
            if (!shiftKey && !_tapGateChrome) {
              if (_turnPageByTapZone(args, 0)) return;
              _toggleChrome();
              // Tap handed OS focus to the WebView; reclaim it so ESC still
              // exits after a tap-to-toggle-chrome (BUG-136). _toggleChrome()
              // here does not move focus to the bar, so the reader keeps it.
              _focusOwnership.reclaim(FocusReclaimCause.gesture);
              return;
            }
            // GitHub #3088（反馈 6UvuZxRQkW）：「单击查词」关闭时，单击正文与点空白
            // **同一语义**（关弹窗 / 清拖选 / 翻页区域模板 / 悬浮栏唤出收起），查词只剩
            // 长按选词与 Shift。旧实现在这里只 reclaim 焦点就吞掉了这一击——悬浮底栏
            // 下点正文既不唤栏也不翻页，用户只能去找空白处点。
            if (!shiftKey && !ReaderFushiSource.instance.highlightOnTap) {
              _handleReaderBlankTap(args, sizeIndex: 3);
              return;
            }
            final double x = _ReaderFushiPageState._toDouble(args[0]) ?? 0;
            final double y = _ReaderFushiPageState._toDouble(args[1]) ?? 0;
            // Selection → onTextSelected → popup, which takes focus itself; do
            // not reclaim here or we would fight the popup for focus.
            _selectTextAt(x, y);
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onShiftHover',
          callback: (args) {
            if (args.length < 2) return;
            // 连续查词（和鼠标一样）：**不再**门控 isDictionaryShown（旧 TODO-851
            // 放开）。弹窗未出时这里出首弹；某些平台弹窗出现后 WebView DOM 仍收
            // mousemove（barrier 不拦原生视图指针），此时也照常换词——与
            // onDismissBarrierHover 入口一致，防平台事件路由差异漏网。换词经
            // prunePopupStack(0) 复用热槽无缝替换，同词由 JS selectText 的 fromHover
            // 同词短路去重，二者协同不叠层不闪。
            final double x = _ReaderFushiPageState._toDouble(args[0]) ?? 0;
            final double y = _ReaderFushiPageState._toDouble(args[1]) ?? 0;
            // TODO-851：悬停路径传 fromHover:true，命中空白不触发 onTapEmpty。
            _selectTextAt(x, y, fromHover: true);
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onTapEmpty',
          callback: (List<dynamic> args) {
            // BUG-2276：抽屉压着正文时，这次点击是「点遮罩关抽屉」，不是正文点击。
            if (_closeSideSheetForWebViewPointer()) return;
            _handleReaderBlankTap(args, sizeIndex: 2);
          },
        );

        // BUG-1195: VN（视觉小说）模式空白点击的专用桥。JS 只判「这一点落在字面外」，
        // 翻页还是唤出控制栏由 Dart 判（chrome 可见性的真值在 Dart 侧）。
        controller.addJavaScriptHandler(
          handlerName: 'onVnBlankTap',
          callback: (_) {
            // BUG-2276：抽屉压着正文时，这次点击是「点遮罩关抽屉」，不是正文点击。
            if (_closeSideSheetForWebViewPointer()) return;
            _handleVnBlankTap();
          },
        );

        // BUG-1280：双页 spread 空白点击的专用桥，与上面的歌词桥同族。spread 是
        // [buildSpreadPageHtml] 生成的独立文档，HTML 本身不含正文 fushiReader 的
        // onTap/onTapEmpty，自带手势只有「点图片 → onImageTap」（弹图片查看器）。
        // 底栏一收起，spread 页就再没有唤出通道 → 看不到返回按钮 → 退不出书。
        // （修复前 Android 因 baseUrl 被保留而被误注入过正文引擎，见
        // _onChapterLoadComplete 的 spread 守卫；那条误注入已堵掉，本桥现在是两个
        // 平台上唯一且语义一致的唤出通道。）
        // 与歌词同理，这里对隐藏的底栏**无条件唤出/收起**——不看
        // tapEmptyToHideChrome（那开关管的是正文点空白是否收起底栏；spread 没有别的
        // 唤出途径，绝不能被它关死）。收尾 reclaim 阅读焦点：本次 pointer 手势把 OS
        // 焦点交给了 WebView，不夺回 Flutter _focusNode 就收不到 ESC（BUG-136）。
        controller.addJavaScriptHandler(
          handlerName: 'onSpreadTapEmpty',
          callback: (_) {
            // BUG-2276：抽屉压着双页 spread 时，这次点击是「点遮罩关抽屉」。
            if (_closeSideSheetForWebViewPointer()) return;
            if (isDictionaryShown) {
              clearDictionaryResult();
              return;
            }
            if (_anyChromeFloating) {
              _handleFloatingChromeReveal();
            } else {
              _toggleChrome();
            }
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
          },
        );

        // BUG-1426：spread 独立文档的键桥落地点。JS 侧的表由
        // [spreadKeyBridgeTokens] 按注册表当前绑定导出（裸 Space 除外，那条归上面
        // 的 onSpaceKey 桥），所以这里只做「token → 动作」的反解析，解析走的是与
        // Flutter 焦点路径**同一个** resolveKeyboard——改键对两条路一起生效。
        // 收尾 reclaim：这一次按键说明 OS 焦点在 WebView2 手里，不夺回来后续按键
        // 还是只到 DOM（与 onSpaceKey / onSwipe 的 BUG-136 修复同款）。
        //
        // BUG-1442：反解析的 scope **不在这里硬编码**，而是由
        // [resolveSpreadKeyBridgeAction] 从 [kSpreadBridgedActions] 自身导出并逐个
        // 试（页面专属 scope 在前、兜底 scope 在后）。硬编码单 scope 时，往动作集
        // 里加任何非 reader scope 的动作都会静默失效：token 进了 JS 表、按下也回传
        // 到这里，但解析不到动作就早退，桥形同虚设。
        controller.addJavaScriptHandler(
          handlerName: 'onSpreadKey',
          callback: (List<dynamic> args) {
            if (args.isEmpty || _lyricsMode) return;
            final InputBinding? binding = InputBinding.deserialize(
              args[0] as String,
            );
            if (binding == null) return;
            final ShortcutAction? bound = resolveSpreadKeyBridgeAction(
              appModel.shortcutRegistry,
              binding,
            );
            // 裸 ← / → 与键盘焦点路径同一套语义：跟随阅读方向 / 反转开关、有声在场
            // 改作切句（反馈 uz_2m0E_Eu）。此前这里直接执行注册表绑定，竖排书的双页
            // 插图页上 WebView 持焦时左右键方向是反的。
            final ShortcutAction? action =
                _resolveReaderArrowKey(
                  binding.key,
                  modifiers: binding.modifiers,
                  boundAction: bound,
                ) ??
                bound;
            if (action == null) return;
            _executeShortcutAction(action, keyboardTriggerKey: binding.key);
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
          },
        );

        // 卷页跟手（JS 手势转发手指位置，page_curl.part.dart）。
        controller.addJavaScriptHandler(
          handlerName: 'onPageCurlDrag',
          callback: (List<dynamic> args) {
            if (_lyricsMode) return;
            _onPageCurlDrag(args);
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onSwipe',
          callback: (List<dynamic> args) {
            if (args.isEmpty || _lyricsMode) return;
            // The swipe/wheel gesture handed OS focus to the WebView; reclaim it
            // so ESC still exits the book after a page turn (BUG-136).
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
            final String dir = args[0] as String;
            final bool invert = ReaderFushiSource.instance.invertSwipeDirection;
            // BUG-横排滑动翻页方向不随书写方向翻转：滑动/鼠标拖动翻页此前只看
            // invertSwipeDirection 开关，不看书写方向，横排与竖排共用同一套映射。
            // 键盘方向键早已用 `leftIsForward = rtl ^ reverse` 按书写方向翻转
            // （resolveReaderArrowPageTurn），滑动却漏了。改用同构的纯谓词
            // swipeLeftIsForward(invert ^ rtl)：竖排(rtl=true)默认手感不变，横排
            // (rtl=false)整体反转——向左滑=前进（LTR 下一页在右，推内容向左露出）。
            final bool leftIsForward = swipeLeftIsForward(
              invert: invert,
              rtl: _isRtlReading,
            );
            if (dir == 'left') {
              _paginate(
                leftIsForward
                    ? ReaderNavigationDirection.forward
                    : ReaderNavigationDirection.backward,
              );
            } else if (dir == 'right') {
              _paginate(
                leftIsForward
                    ? ReaderNavigationDirection.backward
                    : ReaderNavigationDirection.forward,
              );
            }
          },
        );

        // TODO-737: 分页滚轮翻页专用 handler。JS 回传主轴 delta 的符号
        // (forward = delta>0) 与轴、设备类型；方向由纯谓词 readerWheelTickIsForward
        // 一处决定：鼠标滚轮**不读** invertSwipeDirection（TODO-737 定死）；触控板
        // 两指滑（= 滑动翻页手势）横纵两轴都按该开关折算，横向另看书写方向
        // （BUG-3358；纵向补漏后翻页与 VN 模式的两指上下滑也认开关）。
        // 横向触控板惯性先经跨 document 持久的
        // ReaderWheelGestureGate 聚合为一次手势；纵向鼠标滚轮只走既有固定窗口节流。
        controller.addJavaScriptHandler(
          handlerName: 'onWheelPaginate',
          callback: (List<dynamic> args) {
            if (args.length < 2 || _lyricsMode) return;
            final String dir = args[0] as String;
            final String axis = args[1] as String;
            // BUG-1745：老 shell（或未来别的注入点）可能只传两个参数；缺省按
            // 「横向即触摸板」推断，与本次改动前的行为完全一致。
            final String pointerKind = args.length > 2
                ? args[2] as String
                : (axis == 'horizontal' ? 'trackpad' : 'mouse');
            final int throttleMs =
                ReaderFushiSource.instance.wheelPageTurnInterval;
            // BUG-1380：闸门的 token 消费必须晚于「这一 tick 能不能翻页」的确认。
            // 换章加载/restore 在飞时 _paginate 会直接丢弃这一 tick，若此刻仍认领
            // token，整段惯性的后续 tick 全在闸门早退 → 用户这一次滑动零反馈。
            // canTurnPage=false 时闸门只查询不认领，且仍放行到 _paginate——那里的
            // in-flight 分支要靠这些 tick 续跨章冷却窗（TODO-1229 v2）。
            // BUG-1745：闸门的判据从「轴」改成「输入设备」。
            //
            // 旧判据 `axis == 'horizontal'` 隐含假设「纵向 = 鼠标滚轮」，可
            // macOS 触摸板上下双指滑同样是纵向：一次滑动的惯性流持续 1~1.5 秒，
            // 全部漏过闸门、只受 _paginate 的固定 450ms 窗管，于是一次上下滑
            // 稳定翻 3 页；用户若把「滚轮翻页间隔」调到下限 150ms 就是 10 页。
            // 真正要区分的从来不是轴，而是「离散 tick（鼠标，一格一页）」与
            // 「连续惯性流（触摸板，一次滑动一页）」。
            if (pointerKind == 'trackpad' &&
                !_pagedWheelGestureGate.shouldStartNewGesture(
                  now: DateTime.now(),
                  settleInterval: Duration(milliseconds: throttleMs),
                  canTurnPage: !_paginationInFlight,
                )) {
              return;
            }
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
            if (dir != 'forward' && dir != 'backward') return;
            _paginate(
              readerWheelTickIsForward(
                    deltaPositive: dir == 'forward',
                    horizontal: axis == 'horizontal',
                    trackpad: pointerKind == 'trackpad',
                    rtl: _isRtlReading,
                    invertSwipe:
                        ReaderFushiSource.instance.invertSwipeDirection,
                  )
                  ? ReaderNavigationDirection.forward
                  : ReaderNavigationDirection.backward,
              throttleMs: throttleMs,
            );
          },
        );

        // TODO-1078：内容层捕获的裸 Space（Windows WebView2 抢焦点后 Flutter
        // _focusNode 收不到键，JS 已 preventDefault 掐掉 Chromium 默认 scrollByPage）。
        // 经 _resolveWebViewSpaceAction 走与键盘焦点路径同款解析：有声书激活 →
        // 播放/暂停，否则 → reader scope 裸 Space 的真实绑定（默认翻页）。执行后
        // reclaim 焦点，让后续按键回到 _handleKeyEvent（对齐 onSwipe/onTap 的 BUG-136
        // 修复）。带修饰键 / 文本框 / composing 的空格 JS 侧已放行，不会到这里。
        controller.addJavaScriptHandler(
          handlerName: 'onSpaceKey',
          callback: (List<dynamic> args) {
            if (_lyricsMode) return;
            final ShortcutAction? action = _resolveWebViewSpaceAction();
            if (action == null) return;
            _executeShortcutAction(action);
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onBoundarySwipe',
          callback: (List<dynamic> args) async {
            if (args.isEmpty || _lyricsMode) return;
            // TODO-737 节流分流：连续滚轮跨章直接调 _handlePageTurnLimit、**绕过
            // _paginate 入口闸门**，所以用户配的「滚轮翻页间隔」必须在这里就地补一道，
            // 否则连续模式的跨章不受任何限速。
            //
            // BUG-2424：闸门顺序与 _paginate 入口保持**完全一致**——先节流、再 stamp、
            // 最后才是在飞排队。跨章和章内翻页受同一个用户设置管，两种模式一视同仁；
            // 把节流放到排队之后会让加载期的输入绕过限速直接入队，落定后一次性连翻。
            final int throttleMs =
                ReaderFushiSource.instance.wheelPageTurnInterval;
            if (throttleMs > 0 && _lastPaginateTime != null) {
              final int elapsedMs = DateTime.now()
                  .difference(_lastPaginateTime!)
                  .inMilliseconds;
              if (elapsedMs < throttleMs) return;
            }
            // 过了节流 = 这一次输入被**接受**，占掉一个翻页配额，此刻就 stamp（哪怕它
            // 接着要进队列等重放），否则加载期内每个 tick 都会被接受入队。
            if (throttleMs > 0) {
              _lastPaginateTime = DateTime.now();
            }
            // BUG-2424：导航/恢复在飞时**排队**而不是丢弃——旧实现直接 return，用户在
            // 换章那几百毫秒里拨的滚轮石沉大海。此刻不能就地执行（前一次章加载未落定时
            // 再次跨章 = 跳两章），但意图必须留下：由 [_replayPendingPageTurn] 在新章
            // content-ready 之后重放，走完整 _paginate（章内还有页就翻页，真到边界才
            // 跨章），所以刚落地新章的章首插图页不会被越过。
            if (_paginationInFlight) {
              _pageTurnQueue.push(
                args[0] == 'backward'
                    ? ReaderNavigationDirection.backward
                    : ReaderNavigationDirection.forward,
              );
              return;
            }
            // Boundary swipe → chapter turn also stole focus to the WebView
            // (BUG-136); reclaim it so ESC keeps exiting after a chapter flip.
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
            final String dir = args[0] as String;
            // BUG-1745 起 JS 侧就随 dir 一起回传输入设备（鼠标='wheel'/触摸板=
            // 'trackpad'），但这个 handler 一直只读 args[0] 把它丢了，于是只能对所有
            // 设备一刀切上时间窗。缺省按鼠标推断（老 shell / 触摸边界 IIFE 只传 dir，
            // 它们本就是离散的一次性手势）。
            final String pointerKind = args.length > 1
                ? args[1] as String
                : 'wheel';
            if (!_hasChapterTurnTarget(dir)) return;
            // BUG-2424：触摸板的一次物理滑动会喷出持续 1s+ 的惯性 tick，必须聚合成
            // 一次跨章。**不能靠 JS 侧那道 `startsNewWheelGesture`**——跨章会 loadUrl
            // 换文档，JS 侧的 `_continuousWheelLastTickAt` 随之归零，新章的第一个残余
            // 惯性 tick 会被它误判成「新手势」而放行 → 二次跨章。这正是必须由活在
            // reader State、跨文档持续存在的 gate（BUG-1342 同一实例）来兜的洞。
            //
            // 鼠标滚轮不经这道 gate：一格就是一个 tick、一次明确的翻页意图，它的速率
            // 由上面那道用户可配的节流管，不需要再被聚合成「一次手势」。
            //
            // 被删掉的是**另一道**窗：450ms 跨章冷却窗（`_kChapterTurnCooldown`）。它
            // 不可配置，而且锚点被重 stamp 到新章 content-ready，与节流相加让下一次跨章
            // 最早要等 `T_load + 450ms`，期间输入还被静默丢弃——那正是用户报的「来回
            // 跨章要强制等待、按了没反应」。节流窗保留（用户自己配的限速器，统一管
            // 章内翻页与跨章），冷却窗删除。
            if (pointerKind == 'trackpad' &&
                !_pagedWheelGestureGate.shouldStartNewGesture(
                  now: DateTime.now(),
                  settleInterval: Duration(
                    milliseconds:
                        ReaderFushiSource.instance.wheelPageTurnInterval,
                  ),
                  canTurnPage: true,
                )) {
              return;
            }
            // 反馈 R7k887yaJI 重开：边界换章的意图相对发出它那一刻的章号。截图要 await，
            // 其间文档内换章（无缝晋升 → _onSeamlessChapterActivated 同步换掉
            // _currentChapter）一旦落地，这次意图描述的边界已经不存在，再从新章号跨一章
            // 就是跳两章。
            final int fromChapter = _currentChapter;
            if (!await _prepareContinuousChapterTransition()) return;
            if (!mounted ||
                _paginationInFlight ||
                _currentChapter != fromChapter ||
                !_hasChapterTurnTarget(dir)) {
              _discardIdleChapterTransitionSnapshot();
              return;
            }
            // BUG-369/TODO-656 诊断：跨章手势汇合点（滚轮/触摸/指针都经此）。
            debugPrint(
              '[xchapter] onBoundarySwipe dir=$dir '
              'chapter=$_currentChapter kind=$pointerKind',
            );
            if (dir == 'forward') {
              _handlePageTurnLimit('forward');
            } else if (dir == 'backward') {
              _handlePageTurnLimit('backward');
            }
            // 导航真的开始时 _beginNavigation 已把 _readerContentReady 置 false（同步，
            // 早于本行）；仍为 true 就说明这次跨章被 _handlePageTurnLimit 内部守卫吃掉，
            // 快照没有消费者，必须就地丢弃。
            _discardIdleChapterTransitionSnapshot();
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onImageDetected',
          // 歌词模式下插图停留由歌词插图状态机发起（只认连续播放经过、同一张
          // 一次经过只停一次、红点模式不停，见 lyrics.part.dart
          // `_observeLyricsIllustrations`），正文 WebView 的跨图信号不再重复触发。
          callback: (_) {
            if (_lyricsMode) return;
            _audiobookController?.triggerImagePause();
          },
        );

        // 文字领读：VN 引擎每次换屏回传当前屏的有声书句子首尾。
        controller.addJavaScriptHandler(
          handlerName: 'onTextLeadsScreenCues',
          callback: _onTextLeadsScreenCues,
        );

        // TODO-1289 / BUG-898：JS 揭开防剧透图后回传稳定 key（extractDir 相对归一路径）。
        // 归一化后登记进本次阅读会话内存集（章节重载 _buildReaderHtml 嵌回分页脚本跳过重
        // 遮罩），并持久化到 Drift（跨 app 重启永久 + 图片库双向同步的真相源）。
        controller.addJavaScriptHandler(
          handlerName: 'onImageRevealed',
          callback: (List<dynamic> args) {
            if (args.isEmpty) return;
            final String? key = ImageRevealKey.normalize(
              args[0]?.toString() ?? '',
            );
            if (key == null) return;
            // 仅新揭开才写库（省重复写）；DB 失败不阻塞 UI（内存集已生效）。
            // v82：revealed_images 键 = 书 uid（[_bookUid]）；uid 缺失只留内存
            // 集（本次会话有效），不拿 bookKey 兜底写孤儿行。
            if (_revealedImageKeys.add(key)) {
              final String? bookUid = _bookUid;
              if (bookUid == null) return;
              unawaited(
                appModel.database.markImageRevealed(
                  bookUid,
                  key,
                  DateTime.now().millisecondsSinceEpoch,
                ),
              );
            }
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onImageTap',
          callback: (args) {
            if (args.isEmpty) return;
            // BUG-2276：抽屉压着正文时，点插图同样是「点遮罩关抽屉」——尤其在
            // spread / 图片章，整屏几乎都是 img，不拦就会跳进图片查看器。
            if (_closeSideSheetForWebViewPointer()) return;
            // BUG-1280：点图片同样把 OS 焦点交给了 WebView，不 reclaim 则看完图
            // pop 回来后 ESC 退不出书（BUG-136 同族）。在 spread 页尤其致命：两张
            // 整页图铺满视口，点击几乎必然命中 img，于是「唤不出底栏」与「ESC 失效」
            // 同时成立，两条退出通道一起死——所以本轮先修这一条。
            //
            // 口径更正：onImageTap **不是**「全阅读器唯一没 reclaim 的手势入口」。
            // 同族至今仍有 4 处 JS 桥零 reclaim：onSelectionMenu、onImageRevealed、
            // onImageContextMenu、onImageLongPress（onPointerSeek 已由 BUG-4718、
            // onLyricsPointerSeek 已由 NmpRV-amTY 补上）。其中 onImageRevealed / onImageContextMenu /
            // onImageLongPress 连兄弟桥兜底都没有。本轮只修 spread 退出
            // 路径必经的这一条，其余未覆盖——别把这里当作「此族已清干净」的证据。
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
            _openImageViewer(args[0] as String);
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onImageContextMenu',
          callback: (args) async {
            if (args.isEmpty) return;
            final double x = args.length > 1
                ? (_ReaderFushiPageState._toDouble(args[1]) ?? 0)
                : 0;
            final double y = args.length > 2
                ? (_ReaderFushiPageState._toDouble(args[2]) ?? 0)
                : 0;
            await _showReaderImageContextMenu(args[0] as String, Offset(x, y));
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'onImageLongPress',
          callback: (args) async {
            if (args.isEmpty) return;
            await _showReaderImageActions(args[0] as String);
          },
        );

        controller.addJavaScriptHandler(
          handlerName: 'spreadReady',
          // args[0] = spread 文档装载时冻结的导航代际（buildSpreadPageHtml）。
          callback: (List<dynamic> args) {
            // BUG-3798：与 onRestoreComplete 同一判据——代际缺失 / 不是当前导航的一律
            // 丢弃。旧实现不带代际：被新导航顶掉的 spread 文档晚到的就绪消息会把**当前**
            // 在飞导航判成完成（清兜底计时、摘遮罩、complete(true)），真正的回执反而
            // 失去兜底。
            final int? generation = readerReportedNavigationGeneration(args, 0);
            if (!mounted ||
                generation == null ||
                !isCurrentReaderRestoreCompletion(
                  reportedGeneration: generation,
                  currentGeneration: _navigateGeneration,
                  expectedGeneration: _restoreExpectedGeneration,
                )) {
              debugPrint(
                '[ReaderFushi] stale spreadReady: reported=$generation '
                'current=$_navigateGeneration',
              );
              return;
            }
            _isNavigatingToChapter = false;
            _restoreInFlight = false;
            if (_restoreCompleter != null && !_restoreCompleter!.isCompleted) {
              _restoreCompleter!.complete(true);
            }
            _restoreCompleter = null;
            if (mounted) {
              // BUG-438 / TODO-889：spread 内容就绪，清兜底 deadline，下次导航拿新窗口。
              _clearContentReadyTimeout();
              _rebuild(() {
                _readerContentReady = true;
                // spread(漫画双页)路径只发 'spreadReady'，从不发 'onRestoreComplete'，
                // 故不走 _onRestoreComplete 的 _hasEverLoaded 置位。这里补齐，与另外
                // 三个 content-ready 完成点对齐 —— 否则 spread 书冷开时底栏(有声书条/
                // 设置条)要等 8s _startContentReadyTimeout 兜底才出现。set-once，不复位。
                _hasEverLoaded = true;
              });
              // BUG-2424：spread 内容就绪同样是一个 content-ready 完成点，积压的翻页
              // 意图在这里重放（与 _onRestoreComplete 对齐）。spread 路径从不发
              // onRestoreComplete，漏掉这里积压意图就会一直压到下一次真实导航。
              unawaited(_replayPendingPageTurn());
              // BUG-467：spread 内容就绪同样补下 chrome insets（_hasEverLoaded 刚翻 true，
              // 初始 HTML 漏了底栏预留）。
              _reapplyChromeInsetsAfterFirstLoad();
              // TODO-700 T3：spread 内容就绪确定性落焦到正文（门控见 helper）。
              _focusOwnership.reclaim(FocusReclaimCause.contentReady);
              // BUG-3798：spread 就绪就是这次导航的落地回执，与 _onRestoreComplete 同样
              // 通知有声书控制器（解除跨章守卫、按当前位置重算 cue）。
              _audiobookController?.notifySectionRestoreCompleted(
                currentReaderSection: _currentChapter,
                success: true,
              );
            }
          },
        );

        // 反馈 C9wcnKaPq_：合成书左键点句跳播的 `onCueTap` 桥已删（左键只查词，与
        // EPUB 书一致）；跳到点击句只走下面的位置型 `onPointerSeek`（中键）与触屏
        // 长按选区操作条「从此句播放」（chrome.part.dart `_playFromSelectionSentence`）。
        // 页内鼠标按住连发（[webViewMouseHoldRepeatScript]）的每一跳。返回 false 让页内
        // 停掉连发。
        controller.addJavaScriptHandler(
          handlerName: 'onReaderMouseHoldRepeat',
          callback: (List<dynamic> args) {
            final int button = args.isEmpty
                ? -1
                : (args[0] as num?)?.toInt() ?? -1;
            return _handleReaderWebViewMouseHoldRepeat(button);
          },
        );
        controller.addJavaScriptHandler(
          handlerName: 'onPointerSeek',
          callback: (List<dynamic> args) async {
            if (args.length < 3) return;
            final int button = (args[0] as num?)?.toInt() ?? -1;
            if (button < 0) return;
            // BUG-4718（反馈 mNogI-kBAh）：这次非左键按下已把 OS 键盘焦点交给原生
            // WebView（BUG-136 同族），与它绑的是哪个动作无关——下面 ①②③ 各自早退，
            // 原先全程不收回，右键「跳转到点击句」后快捷键只到 DOM、全部失效。故在任何
            // 按动作分流之前收回一次（歌词文档的 onLyricsPointerSeek 同款）。
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
            final registry = appModel.shortcutRegistry;
            // ① **位置型动作**先行：「seek 到点击句」需要知道点在哪一句上，只有页内
            // JS 拿得到坐标，故它恒由本条路承担（Flutter 侧那个入口会跳过它，判据
            // [isSeekToClickedSentenceButton] 两侧共用）。仅有声书表面有意义，故仍需
            // controller。
            if (isSeekToClickedSentenceButton(registry, button)) {
              if (_audiobookController == null) return;
              final double x = _ReaderFushiPageState._toDouble(args[1]) ?? 0;
              final double y = _ReaderFushiPageState._toDouble(args[2]) ?? 0;
              await _seekToClickedSentence(x, y);
              return;
            }
            // ② 指针归宿主的平台（Windows 的 composition WebView）上，其余绑定由页面
            // 根 [Listener]（[_handleReaderPointerDown]）派发；这里再派一次就是同一次
            // 按下触发两回。判据与漫画、查词弹窗三处共用同一个
            // [hostOwnsWebViewPointerInput]。
            if (hostOwnsWebViewPointerInput) return;
            // ③ 其余一律走与键盘/手柄**完全相同**的执行体。
            //
            // 此前这里硬编码只判两件事（关词典 + seek 到点击句），于是 reader /
            // audiobook scope 明明开着 mouse 通道、设置页也给「添加鼠标按键」入口，
            // 但除这两个动作外**绑什么都没反应**——翻页、振假名、加入暂存……全是死项。
            // 那正是用户复诉的「有的支持鼠标有的没有」在页面内部的那一半。
            final ShortcutAction? action = resolveMouseBindingActionForButton(
              registry: registry,
              button: button,
              ladder: kReaderMouseLadder,
            );
            if (action == null) return;
            _executeShortcutAction(action);
          },
        );
      },
      shouldInterceptRequest: (controller, request) async {
        return await _interceptRequest(request.url);
      },
      onLoadResourceWithCustomScheme: (controller, request) {
        return _loadResourceWithCustomScheme(request);
      },
      shouldOverrideUrlLoading: (controller, action) async {
        final String url = action.request.url?.toString() ?? '';
        if (_isNavigatingToChapter) {
          return NavigationActionPolicy.ALLOW;
        }
        // BUG-117: shouldOverrideUrlLoading is NOT invoked for <a> clicks on the
        // flutter_inappwebview_windows fork (the WebView2 NavigationStarting hook
        // is unwired), so internal links navigated the WebView natively, bypassing
        // our paginated navigation — _currentChapter went stale and onLoadStop
        // then dropped the page as "stale", leaving the reader broken. Link clicks
        // are now intercepted in JS (onInternalLink handler) on every platform, so
        // this callback is only a fallback for non-click navigations (still fires
        // on mobile). Both paths funnel through _handleInternalLinkUrl.
        await _handleInternalLinkUrl(url);
        return NavigationActionPolicy.CANCEL;
      },
      onLoadStop: (controller, url) async {
        _isNavigatingToChapter = false;
        ReaderChapterPerfTrace.mark('docLoad');
        final int chapterSnapshot = _currentChapter;
        debugPrint(
          '[ReaderFushi] onLoadStop: url=$url '
          'chapter=$chapterSnapshot progress=$_initialProgress',
        );
        final String expectedUrl = _chapterUrl(chapterSnapshot);
        if (url != null &&
            Uri.parse(url.toString()).path != Uri.parse(expectedUrl).path) {
          debugPrint(
            '[ReaderFushi] onLoadStop: stale page (expected=$expectedUrl), ignoring',
          );
          return;
        }
        await _onChapterLoadComplete(controller);
      },
      onReceivedError: (controller, request, error) async {
        // TODO-904: native WebView2 实例创建失败（Windows 反复开关书后
        // `Cannot create the InAppWebView instance!`）经 fork 合成的带 sentinel
        // 的 WebResourceError 转交到这里。普通页面加载错误不带 sentinel、不触发
        // 恢复。命中 sentinel 时走与 _initBook 同款可见恢复（toast + 退回书架），
        // 不再永久 spinner。
        if (error.description.contains(kReaderWebViewCreationFailedSentinel)) {
          debugPrint(
            '[ReaderFushi] WebView creation failed: '
            '${error.description}',
          );
          ErrorLogService.instance.log(
            'ReaderFushi.onWebViewCreationFailed',
            error.description,
            null,
          );
          if (!mounted) return;
          FushiToast.show(
            msg: t.reader_open_failed,
            severity: ToastSeverity.error,
          );
          Navigator.of(context).pop();
          return;
        }
        if (request.isForMainFrame ?? false) {
          debugPrint(
            '[ReaderFushi] onReceivedError: ${error.description} '
            'url=${request.url}',
          );
          // Windows 拦截域 (fushi.local) 的 NavigationCompleted 假失败已在 fork
          // 引擎层根治（packages/flutter_inappwebview_windows：主框架已注入 2xx
          // 时按成功走 onLoadStop），此处不再做事后补偿；下面是真实加载失败处理。
          if (_restoreExpectedGeneration != _navigateGeneration) return;
          // BUG-3798：只认**当前导航那份文档**的失败（与 onLoadStop 的陈旧判据同口径：
          // 比路径）。被新导航顶掉的旧加载报的 abort 不是当前导航的结局，拿它收尾会把
          // 正在飞的那次导航（及它持有的有声书跨章守卫）一起错杀。
          if (!_isCurrentChapterDocumentUrl(request.url.toString())) return;
          // 主框架加载失败 = 这次导航的 restore 回执永远不会来。走统一中止收尾
          // [_failNavigation]（含跨章守卫解除）；旧的手写四行只解开导航态，守卫要白等
          // 8s content-ready 兜底计时器才放（BUG-3798）。
          _failNavigation();
        }
      },
      onConsoleMessage: (controller, msg) {
        debugPrint('[WebView] ${msg.message}');
      },
      // 非 null 本身就是救命动作：Android 上 renderer 被 OOM 回收时，
      // `InAppWebViewClientCompat.onRenderProcessGone` 只有拿到非 null 回调才
      // `return true`；否则默认动作是把整个 app 进程一起杀掉。这里的处置刻意
      // **不重建**（见 [_webViewDeathGuard] 的注释：恢复锚陈旧会把进度写回退）。
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(_webViewDeathGuard.handleWebContentTerminated()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(
                _webViewDeathGuard.handleDeath(
                  didCrash: detail.didCrash,
                  rendererPriorityAtExit: detail.rendererPriorityAtExit,
                ),
              ),
    );
    // KeyedSubtree carries [_webViewKey] (a GlobalKey) on the InAppWebView's own
    // render subtree so [onDismissBarrierHover] can read the WebView's RenderBox
    // for global→local coordinate mapping (TODO-806), while the ValueKey stays on
    // the InAppWebView itself for the integration-test finders (fushi_webview).
    //
    // BUG-2508：只在宿主腿平台（[hostOwnsWebViewHoverLookup]，macOS）紧包一层
    // MouseRegion 作宿主侧 Shift-悬停查词的入口（那里 WebView DOM 收不到 mousemove，
    // 见 [_handleWebViewHostHover]）；其余平台不装，连位置都不记——JS 腿是唯一一条。
    // `opaque: false`：只旁听、不改任何命中结果——WebView 本就是 Stack 最底层，弹窗
    // barrier 盖上来时本层自然收到 exit、由 barrier 接力。RenderMouseRegion 与
    // WebView 同尺寸同原点，[_webViewKey] 读到的 RenderBox 几何不变。
    final Widget keyed = KeyedSubtree(
      key: _webViewKey,
      child: hostOwnsWebViewHoverLookup
          ? MouseRegion(
              opaque: false,
              onHover: _handleWebViewHostHover,
              onExit: _handleWebViewHostHoverExit,
              child: webView,
            )
          : webView,
    );
    // TODO-954：Windows 文字选区右键。`HitTestBehavior.translucent` 让左键框选 / 滚动 /
    // 查词点击照常落进 WebView（与 dictionary_popup_webview 的 BUG-261 范式同），只额外
    // 截菜单键弹出 Flutter 菜单——后者随界面大小缩放。BUG-2111 之后「菜单键」由绑定表决定
    // （默认右键），阅读器阶梯里 reader / audiobook 先解析，故右键改绑翻页等动作时菜单让位。
    if (!isWindowsPlatform) return keyed;
    return ContextMenuTrigger(
      // 右键菜单改由绑定表决定唤出键（默认仍是右键）；右键被别的动作占用时自动让位。
      onInvoke: (Offset position) => _showReaderTextContextMenu(position),
      ladder: kReaderMouseLadder,
      child: keyed,
    );
  }

  Future<bool> _isLoadedLyricsDocument(
    InAppWebViewController controller, {
    required int generation,
  }) async {
    try {
      final dynamic result = await controller.evaluateJavascript(
        source:
            '''Boolean(window.__lyricsSetCue && document.getElementById('lc') && window.__fushiLyricsLoadGeneration === $generation)''',
      );
      return result == true || result == 'true' || result == 1 || result == '1';
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.isLoadedLyricsDocument',
        e,
        stack,
      );
      return false;
    }
  }

  Future<bool> _finalizeLyricsDocumentIfReady(
    InAppWebViewController controller, {
    required int generation,
  }) async {
    if (!mounted || !_lyricsMode || generation != _lyricsLoadGeneration) {
      return false;
    }
    if (_lyricsPageReady) return true;
    if (_lyricsReadyFinalizingGeneration == generation) return false;
    _lyricsReadyFinalizingGeneration = generation;
    try {
      if (!await _isLoadedLyricsDocument(controller, generation: generation)) {
        return false;
      }
      if (!mounted || !_lyricsMode || generation != _lyricsLoadGeneration) {
        return false;
      }
      if (!_lyricsPageReady) {
        await _onLyricsDocumentReady(controller, generation: generation);
      }
      if (!mounted || !_lyricsMode || generation != _lyricsLoadGeneration) {
        return false;
      }
      if (_lyricsDocumentLoadGeneration == generation) {
        _lyricsDocumentLoadGeneration = null;
      }
      return _lyricsPageReady;
    } finally {
      if (_lyricsReadyFinalizingGeneration == generation) {
        _lyricsReadyFinalizingGeneration = null;
      }
    }
  }

  int? _lyricsDocumentGenerationFromUrl(String? raw) {
    final Uri? uri = raw == null ? null : Uri.tryParse(raw);
    if (uri == null ||
        !uri.isScheme('https') ||
        uri.host != 'fushi.local' ||
        uri.path != '/lyrics') {
      return null;
    }
    return int.tryParse(uri.queryParameters['generation'] ?? '');
  }

  bool _isCurrentLyricsDocumentUrl(String raw) {
    final int? generation = _lyricsDocumentGenerationFromUrl(raw);
    return _lyricsMode &&
        generation != null &&
        generation == _lyricsDocumentLoadGeneration &&
        generation == _lyricsLoadGeneration;
  }

  /// [url] 是否就是当前导航目标章的那份文档（只比路径，与 `onLoadStop` 的陈旧判据
  /// 同一口径）。
  bool _isCurrentChapterDocumentUrl(String url) =>
      Uri.parse(url).path == Uri.parse(_chapterUrl(_currentChapter)).path;

  Future<void> _onChapterLoadComplete(InAppWebViewController controller) async {
    // BUG-1280（平台分叉守卫）：spread 独立文档绝不注入正文引擎。
    //
    // `_loadSpreadPage` 传给 `loadData` 的 baseUrl 与 `_chapterUrl(_currentChapter)`
    // **逐字相同**，而上面 `onLoadStop` 的陈旧判据只比 `Uri.path`。于是同一份代码
    // 在两个平台走出相反的分支：
    //   - Windows fork 的 `loadData` 原生侧只取 data、丢掉 baseUrl
    //     （`webview_channel_delegate.cpp` → `NavigateToString`），文档 URL 变
    //     `about:blank`，path 为空 → 判 stale → 从来没走到这里；
    //   - Android 的 `loadDataWithBaseURL` 保留 baseUrl，path 完全相等 → 判据放行
    //     → 此前会把整份 `readerEngineSource` 注进 spread 文档。
    // 后果是 spread 文档上同时挂着引擎的 `onTapEmpty` 和本页自带的
    // `onSpreadTapEmpty`：一次空白点两个桥都收到，`onSpreadTapEmpty` 无条件翻转、
    // `onTapEmpty` 在悬浮态/开了「点空白隐藏控制栏」时也翻转一次，两次翻转互相抵消
    // → 底栏还是唤不出来，比没修更难查。
    //
    // 正确的模型是：spread 是独立文档（同歌词、VN），它的就绪与手势由它自己的
    // `spreadReady` / `onSpreadTapEmpty` 桥负责，正文引擎、有声书桥、章节高亮对
    // 「两张整页图、正文 ≤20 字」的 image-only 章都无意义。Windows 早就是这个行为，
    // 这里把 Android 拉齐，而不是给 Android 再加一层特例。
    if (_spreadDocumentLoaded) {
      debugPrint(
        '[ReaderFushi] onChapterLoadComplete: spread document, '
        'skipping body engine injection',
      );
      return;
    }
    final int gen = _navigateGeneration;
    final int chapterSnapshot = _currentChapter;
    try {
      String? sentenceAudioCuesJson;
      if (_audiobookController != null) {
        sentenceAudioCuesJson = await _prepareSentenceAudioCuesJson();
      }
      ReaderChapterPerfTrace.mark('sentenceAudioCues');
      // 装章要注入的其余几块所需的数据（有声书按章 cue、本章收藏）先查齐，再把全部脚本
      // 拼成**一次** evaluateJavascript：引擎（按 view-mode memoized）+ boot config +
      // 光标重锚 + 有声书桥 + 收藏高亮。实测那条通道的固定往返约 7.5ms、与载荷大小几乎
      // 无关；以前这里是串行的五次往返。每段仍是独立的失败域（[ReaderInjectionBatch]）：
      // 引擎 install 抛错不连带有声书桥 / 高亮桥，失败经 onInjectionSegmentFailed 回报。
      final ({String script, void Function() commit})? audiobookBridge =
          _audiobookController != null ? await _prepareAudiobookBridge() : null;
      final List<FavoriteSentence> chapterFavs =
          await _favoriteSentencesForSection(chapterSnapshot);
      ReaderChapterPerfTrace.mark('chapterData');
      if (!mounted ||
          _currentChapter != chapterSnapshot ||
          _navigateGeneration != gen) {
        return;
      }
      final ReaderEngineConfig engineConfig = _buildReaderEngineConfig(
        navigationGeneration: gen,
        sentenceAudioCuesJson: sentenceAudioCuesJson,
      );
      final String setupScript = ReaderInjectionBatch(
        <ReaderInjectionSegment, String>{
          ReaderInjectionSegment.engine: ReaderEngineBundle.source(
            engineConfig.viewMode,
          ),
          ReaderInjectionSegment.boot: ReaderEngineBundle.boot(engineConfig),
          // 引擎每次 install 都重建 window.fushiCaret（未激活）。光标原本在正文上就在新章
          // 重新落位——排到初次恢复落定之后，读的是恢复后的版面。（光标在弹窗上时正文
          // 光标环已隐藏，不动。）
          if (_caretOnReader)
            ReaderInjectionSegment.caretReanchor:
                'window.fushiReader.whenInitialRestoreSettled(function() { '
                '${readerCaretReanchorScript('forward')} });',
          if (audiobookBridge != null)
            ReaderInjectionSegment.audiobookBridge: audiobookBridge.script,
          ReaderInjectionSegment.highlightBridge: HighlightBridge.installScript,
          ReaderInjectionSegment.chapterHighlights: _chapterHighlightsScript(
            chapterFavs,
          ),
        },
      ).script;
      ReaderChapterPerfTrace.mark('buildSetupScript');
      ReaderChapterPerfTrace.noteSize('setupChars', setupScript.length);
      final ReaderInjectionResult injected = ReaderInjectionResult.parse(
        await controller.evaluateJavascript(source: setupScript),
      );
      ReaderChapterPerfTrace.mark('evalSetupScript');
      if (!mounted || _navigateGeneration != gen) return;
      _initialFragment = null;
      // Dart 侧的 cue 装载只在桥那段真的执行成功后才做：桥没装上时认定「桥已就位」
      // 会让跟读对着不存在的 JS 函数发高亮（失败本身已经 onInjectionSegmentFailed 记过）。
      if (injected.succeeded(ReaderInjectionSegment.audiobookBridge)) {
        audiobookBridge?.commit();
      }
      // BUG-111: 基线取「JS 实际分页用的尺寸」(_paginatedWidth/Height)，不是当前
      // MediaQuery——这样后续 resize 才与真正生效的版面宽度比对。
      _lastSyncedWidth = _paginatedWidth;
      _lastSyncedHeight = _paginatedHeight;
      // BUG-270 (TODO-296 B): warm the chapter the next boundary page-turn in
      // the reading direction lands on, so it hits the LRU cache instead of disk
      // read + decode + sanitize + inject. Background, single chapter, dropped
      // if disposed/style-changed. novel-17f: direction + absorbed-image
      // redirect come from [_htmlPrefetchTarget], not a fixed `+1`.
      final int? prefetchTarget = _htmlPrefetchTarget(chapterSnapshot);
      if (prefetchTarget != null) _prefetchAdjacentChapter(prefetchTarget);
      // BUG-785: EPUB 正文首次就绪 + 有声书已挂载 → 恢复「上次退出时在歌词模式」。
      // 此刻正文已加载，切歌词等价用户手动切（已知安全），规避 fresh open 直接整页
      // 加载歌词 HTML 跳过 EPUB 的 iOS 白屏。一次性（下面立即清零）防每章重触发；
      // 无有声书（controller==null）则不恢复（歌词模式依赖音频），意图也一并清掉。
      if (_pendingLyricsRestore) {
        _pendingLyricsRestore = false;
        if (_audiobookController != null && !_lyricsMode) {
          unawaited(_toggleLyricsMode());
        }
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi._onChapterLoadComplete',
        e,
        stack,
      );
      debugPrint('[ReaderFushi] _onChapterLoadComplete failed: $e');
    }
  }
}
