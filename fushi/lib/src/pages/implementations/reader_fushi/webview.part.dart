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
///   (e) `_notFound` / `_forbidden` /
///       `_stripScriptTags` 等 static 连同其唯一调用者一起搬来，作扩展 static 保留
///       （裸名可解析）。
/// 样式/主题域（`_computeStyleTag` / `_applyStylesLive` 等）被 chrome / lyrics /
/// navigation part 广泛引用，属另一域，留在主壳；本 part 通过共享私有作用域调用它们
/// （如 `_buildSanitizedChapterHtml` 经 `_chapterContent.styleTag(_computeStyleTag)`）。
class _ReaderResourceResponse {
  const _ReaderResourceResponse({
    required this.contentType,
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required Uint8List this.data,
    this.contentEncoding,
  }) : file = null;

  /// 响应体就是磁盘上 [file] 的原样内容（插图等不经处理链的资源）：不在这里读字节，
  /// 由传输决定——Android 拦截直接交路径给 WebView（BUG-5671），其余传输读出字节。
  const _ReaderResourceResponse.file({
    required this.contentType,
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required File this.file,
    this.contentEncoding,
  }) : data = null;

  final String contentType;
  final String? contentEncoding;
  final int statusCode;
  final String reasonPhrase;
  final Map<String, String> headers;

  /// 内存里的响应体；与 [file] 恰有一个非空。
  final Uint8List? data;
  final File? file;

  /// 响应体字节（[file] 时读文件）。
  Future<Uint8List> bytes() async => data ?? await file!.readAsBytes();
}

extension _ReaderWebView on _ReaderFushiPageState {
  // ── URL & Resource Serving (mirrors Hoshi Android's fushi.local scheme) ──

  String _chapterUrl(int index) {
    if (_session.book == null ||
        index < 0 ||
        index >= _session.book!.chapters.length) {
      return 'about:blank';
    }
    return ReaderFushiSource.epubUrl(_session.book!.chapters[index].href);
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
    _dispatchPosition(const DocumentRequested());
    // 新文档从这一刻起才是事件的合法来源：被它替换的文档晚到的事件由 router 丢弃。
    _bodyJsRouter.beginDocument();
    try {
      await _controller!.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    } catch (e) {
      _dispatchPosition(const DocumentLoadEnded());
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

    if (path.startsWith(ReaderEngineScript.urlPrefix)) {
      final ReaderEngineScript? script = ReaderEngineBundle.scriptForUrlPath(
        path,
      );
      if (script == null) return _notFound('unknown engine script: $path');
      const String mime = 'application/javascript';
      return _ReaderResourceResponse(
        contentType: mime,
        contentEncoding: _contentEncodingForMime(mime),
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: const <String, String>{
          'Access-Control-Allow-Origin': '*',
          'Cache-Control': 'public, max-age=31536000, immutable',
        },
        data: script.bytes,
      );
    }

    if (path.startsWith('/fonts/')) {
      final String raw = path.substring('/fonts/'.length);
      final String? fontPath = ReaderFushiSource.fontPathOfUrlSegment(raw);
      if (fontPath == null) return _forbidden('font url undecodable: $raw');
      // 判定与查词弹窗、复习卡面同一份（serveCustomFontFile）；白名单是正文用途启用
      // 的导入文件。
      final CustomFontFileReply reply = await serveCustomFontFile(
        fontPath,
        allowedRoots: <String>[
          AppStorageArea.customFonts.pathUnder(appModel.appDirectory.path),
        ],
        whitelist: enabledFontFilePaths(
          _settings?.fontsForTarget(FontTarget.body) ??
              const <Map<String, dynamic>>[],
        ),
      );
      final CustomFontFileServed served;
      switch (reply) {
        case CustomFontFileRefused(:final int statusCode, :final String reason):
          return statusCode == 403 ? _forbidden(reason) : _notFound(reason);
        case final CustomFontFileServed ok:
          served = ok;
      }
      // Apple 竖排：错设「x = 0 是竖排基线」的字体整列偏出行盒半个字（见
      // clearVerticalBaselineFlag），下发前清掉。只在 CoreText 平台处理、其余原样下发
      // （fontEngineHonoursVerticalBaselineFlag）；按字体身份缓存、重活在后台 isolate
      // （见 VerticalBaselineFontCache）。
      final VerticalBaselineFontResult fixed =
          await readerVerticalBaselineFontCache.resolve(
            key: VerticalBaselineFontCache.keyFor(
              served.health.path,
              await File(served.health.path).stat(),
            ),
            data: served.bytes,
          );
      final Uint8List data = fixed.data;
      final String mime = fixed.mime ?? served.mimeType;
      return _ReaderResourceResponse(
        contentType: mime,
        contentEncoding: _contentEncodingForMime(mime),
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: kCustomFontResponseHeaders,
        data: data,
      );
    }

    // BUG-6206：剥 `/epub/` 与解码只经引擎的单一实现（[epubPathOfResourceUrlPath]），
    // 与解析器 / 图片查看器 / 防剧透 key 同口径；坏转义退回原文（可能正是盘上的字面
    // 文件名），不再让整个请求抛 ArgumentError。
    final String? epubPath = epubPathOfResourceUrlPath(path);
    if (epubPath == null) return _notFound('unknown path: $path');
    final EpubExtractRoot? root = _session.root;
    if (root == null) return _notFound('extractDir not ready: $path');
    // BUG-1218：越界判据与大小写规则只在 [EpubExtractRoot.resolve] 里（校验
    // canonicalize、真实路径保留大小写）；章节 LRU / 样式表缓存的键也是同一个
    // [EpubResolvedPath]，与预取（[_chapterFilePath]）算出的键必然一致。
    final EpubResolvedPath? resolved = root.resolve(epubPath);
    if (resolved == null) {
      return _forbidden('path traversal blocked: $epubPath');
    }
    final String filePath = resolved.path;
    // 没有取章加载器的网文书（LNReader 下载成的 EPUB）：正文本来就在盘上，
    // 直接交给缺图接线（见 [prepareReaderChapterFile]）。
    await prepareReaderChapterFile(
      filePath: filePath,
      chapterLoader: _session.onlineChapterLoader,
      missingImages: _session.missingImages,
      ensureOnlineChapter: (OnlineNovelChapterLoader loader) =>
          _ensureOnlineChapter(loader, resolved),
    );
    final File file = resolved.file;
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
    final String declaredHref = root.relativeHref(resolved);
    final String extMime = fallbackMimeType(filePath);
    // [EpubBook.mediaType] 自带「manifest 未声明就按扩展名兜底」，故 book 未就绪 /
    // 资源不在 manifest / OPF 缺 media-type 三种情况都自然退回 extMime。
    final String declaredMime =
        _session.book?.mediaType(declaredHref) ?? extMime;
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
        ? _chapterContent.takeHtml(resolved)?.bytes
        : (mime == 'text/css' ? _chapterContent.css(resolved) : null);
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
        data: servesStyledHtml ? _withLiveHead(cachedBytes) : cachedBytes,
      );
    }

    final bool isImage = mime.startsWith('image/');
    if (!servesStyledHtml &&
        mime != 'text/css' &&
        !_isFontMime(mime) &&
        !_isFontMime(declaredMime)) {
      // 不经处理链的资源（插图、音视频等）原样下发：不读进内存，由传输交路径或读字节
      // （BUG-5671：整张插图经 Android 平台通道回包是 Java 堆 OOM 的大户）。缓存策略同下。
      return _ReaderResourceResponse.file(
        contentType: mime,
        contentEncoding: _contentEncodingForMime(mime),
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: <String, String>{
          'Access-Control-Allow-Origin': '*',
          'Cache-Control': isImage ? 'max-age=3600' : 'no-cache',
        },
        file: file,
      );
    }

    // 净化（读盘 + 一次 FFI，长章十几毫秒）在后台 isolate，本 isolate 只等成品。
    Uint8List data;
    if (servesStyledHtml) {
      // BUG-270 (TODO-296 B): repeat chapter visits (forward/back paging,
      // prefetched chapters) are served from the LRU cache above, before the
      // disk read. Here is the cold miss: sanitize + inject once and cache; a
      // prefetch of this chapter that is still running is awaited instead of
      // building it twice. The cache is dropped on every style change
      // (invalidateStyle), so a cached entry always carries the current styleTag.
      final SanitizedChapterHtml chapter = await _chapterContent.loadHtml(
        resolved,
        () => _buildSanitizedChapterHtml(
          resolved,
          chapterIndex: _chapterIndexForFilePath(resolved),
        ),
      );
      data = _withLiveHead(chapter.bytes);
    } else if (mime == 'text/css') {
      // HBK-AUDIT-118: tolerate non-UTF-8 CSS bytes instead of throwing
      // (decode + rewrite + encode run natively in one FFI call).
      data = await ReaderResourceSanitizer.sanitizeCssFileOffUi(filePath);
      // 按插入序逐出最老条目（[ReaderChapterContentCache.cssLimit] 封顶）。
      _chapterContent.putCss(resolved, data);
    } else {
      data = await file.readAsBytes();
    }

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

<<<<<<< HEAD
||||||| 47adb9deba2
    if (mime == 'text/css') {
      // HBK-AUDIT-118: tolerate non-UTF-8 CSS bytes instead of throwing
      // (decode + rewrite + encode run natively in one FFI call).
      data = ReaderResourceSanitizer.sanitizeCssBytes(data);
      // 按插入序逐出最老条目（[ReaderChapterContentCache.cssLimit] 封顶）。
      _chapterContent.putCss(resolved, data);
    }

    if (servesStyledHtml) {
      // BUG-270 (TODO-296 B): repeat chapter visits (forward/back paging,
      // prefetched chapters) are served from the LRU cache above, before the
      // disk read. Here is the cold miss: sanitize + inject once and cache. The
      // cache is dropped on every style change (invalidateStyle), so a
      // cached entry always carries the current styleTag.
      data = _buildAndCacheChapterHtml(resolved, data).bytes;
    }

=======
    if (mime == 'text/css') {
      // HBK-AUDIT-118: tolerate non-UTF-8 CSS bytes instead of throwing
      // (decode + rewrite + encode run natively in one FFI call).
      data = ReaderResourceSanitizer.sanitizeCssBytes(data);
      // 按插入序逐出最老条目（[ReaderChapterContentCache.cssLimit] 封顶）。
      _chapterContent.putCss(resolved, data);
    }

    if (servesStyledHtml) {
      // BUG-270 (TODO-296 B): repeat chapter visits (forward/back paging,
      // prefetched chapters) are served from the LRU cache above, before the
      // disk read. Here is the cold miss: sanitize + inject once and cache. The
      // cache is dropped on every style change (invalidateStyle), so a
      // cached entry always carries the current styleTag.
      data = _withLiveHead(_buildAndCacheChapterHtml(resolved, data).bytes);
    }

>>>>>>> refs/rv/5541
    // TODO-1074 (root cause B): images are immutable on disk and carry no live
    // style injection (unlike HTML/CSS which are re-sanitized per style change),
    // so let the WebView cache the decoded bitmap. Without this, every "text ->
    // image -> text" chapter round-trip re-reads the file off disk and re-decodes
    // it at full resolution (no-cache defeats the WebView bitmap cache). HTML/CSS
    // stay no-cache because their bytes change when the reader style changes.
    // (Raw resources that skip the pipeline return earlier as file bodies with the
    // same policy, BUG-5671.)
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

  /// 下发前把章节 `<head>` 里随窗口变的那一半填上（[ReaderChapterHead]）：此刻的几何与
  /// 引擎脚本的引用。
  Uint8List _withLiveHead(Uint8List html) {
    final ReaderSettings? s = _settings;
    // 页面已经关掉：这份响应没有人看，也不再有窗口尺寸可问。
    if (!mounted || s == null) return html;
    final ReaderViewMode mode = s.viewMode;
    return ReaderChapterHead.splice(
      html,
      ReaderChapterHead.liveScripts(
        mode: mode,
        verticalWriting: s.writingMode.startsWith('vertical'),
        geometry: _readerLayoutGeometry(s),
        spread: _viewport.spreadLayout(s),
        columnGapPx: _viewport.columnGap(s) ?? ReaderLayoutDefaults.columnGapPx,
        engineUrl: ReaderFushiSource.engineScriptUrl(
          ReaderEngineBundle.script(mode).urlPath,
        ),
      ),
    );
  }

  /// 此刻的视口几何：章节 `<head>` 与引擎 config 共用这一处取值。
  ReaderLayoutGeometry _readerLayoutGeometry(ReaderSettings s) {
    final Size screenSize = MediaQuery.of(context).size;
    return ReaderLayoutGeometry(
      chromeTopInset: _readerTopOffset,
      // TODO-975：单一真相源 _readerBottomReserve（悬浮态 0 / 挤压态含底栏高 + 系统
      // inset），取代旧 `_showChrome ? height+inset : inset` 三元式。
      chromeBottomInset: _readerBottomReserve,
      chromeLeftInset: _viewport.leftInset,
      chromeRightInset: _viewport.rightInset,
      pageWidth: screenSize.width,
      pageHeight: screenSize.height,
      marginTop: s.marginTop,
      marginBottom: s.marginBottom,
      marginLeft: s.marginLeft,
      marginRight: s.marginRight,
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
    EpubResolvedPath chapterFile,
  ) async {
    final String filePath = chapterFile.path;
    if (_restoreInFlight && _readLedger.current == null) {
      _applyDeferredOnlineChapterCharCounts();
    }
    final int? chapterIndex = loader.chapterIndexForFile(filePath);
    try {
      final OnlineNovelChapterLoaded? loaded = await loader.ensureLoaded(
        filePath,
      );
      _session.missingImages?.chapterServed(chapterIndex);
      if (loaded == null) return;
      _chapterContent.dropHtml(chapterFile);
      final EpubBook? book = _session.book;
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
    final EpubBook? book = _session.book;
    if (book == null || index >= book.chapters.length) return false;
    _chapterContent.dropHtmlWhere(
      (EpubResolvedPath path) => inChapter(path.path),
    );
    book.chapters[index].discardCachedHtml();
    return true;
  }

  Future<WebResourceResponse?> _interceptRequest(WebUri url) async {
    if (!_isReaderResourceUrl(url)) return null;
    _ReaderResourceResponse response;
    try {
      response = await _readerResourcePayload(url);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.interceptResource', e, stack);
      response = _notFound('resource intercept failed: $url');
    }
    // BUG-5671：整章 HTML / 插图经平台通道回包会在 Android 主线程解码成 Java byte[]
    // 撑爆堆；大响应体与原样文件经 [webViewResponse] / [webViewFileResponse] 交路径。
    final File? file = response.file;
    try {
      if (file != null) {
        return await webViewFileResponse(
          file,
          contentType: response.contentType,
          contentEncoding: response.contentEncoding,
          statusCode: response.statusCode,
          reasonPhrase: response.reasonPhrase,
          headers: response.headers,
        );
      }
      return await webViewResponse(
        contentType: response.contentType,
        contentEncoding: response.contentEncoding,
        statusCode: response.statusCode,
        reasonPhrase: response.reasonPhrase,
        headers: response.headers,
        data: response.data!,
      );
    } on FileSystemException catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.interceptResource', e, stack);
      final _ReaderResourceResponse missing = _notFound(
        'resource read failed: $url',
      );
      return webViewEmptyResponse(
        contentType: missing.contentType,
        contentEncoding: missing.contentEncoding,
        statusCode: missing.statusCode,
        reasonPhrase: missing.reasonPhrase,
        headers: missing.headers,
      );
    }
  }

  Future<CustomSchemeResponse> _loadResourceWithCustomScheme(
    WebResourceRequest request,
  ) async {
    _ReaderResourceResponse response;
    Uint8List body;
    try {
      response = _isReaderResourceUrl(request.url)
          ? await _readerResourcePayload(request.url)
          : _notFound('unknown custom scheme URL: ${request.url}');
      body = await response.bytes();
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.customSchemeResource',
        e,
        stack,
      );
      response = _notFound('custom scheme resource failed: ${request.url}');
      body = Uint8List(0);
    }
    return CustomSchemeResponse(
      contentType: response.contentType,
      contentEncoding: response.contentEncoding ?? '',
      data: body,
    );
  }

  // TODO-1128: reverse the served on-disk XHTML path back to its spine index so
  // the injection pipeline can look up absorbed single-image chapters. Returns
  // -1 when the path is not a chapter document.
  //
  // 路线图 m1 / novel-17e：查表而不是逐章重算路径（每章两次 canonicalize）。表按书建一次，
  // 章节列表换了（网文追加章节）或解包目录变了才重建，见 [ReaderChapterPathIndex]。
  int _chapterIndexForFilePath(EpubResolvedPath filePath) {
    final EpubBook? book = _session.book;
    final String? dir = _session.extractDir;
    if (book == null || dir == null) return -1;
    final List<EpubChapter> chapters = book.chapters;
    return _chapterContent.chapterIndexOf(
      filePath,
      chapters: chapters,
      count: chapters.length,
      dir: dir,
      pathOf: _chapterFilePath,
    );
  }

  // BUG-270: the sanitize + style-inject pipeline, extracted from
  // _interceptRequest so it can also run during prefetch. The whole chain runs
  // natively in ONE FFI call (native/fushi_compute/src/parse/sanitize.rs, byte
  // for byte the old Dart regex pipeline): decode the raw chapter bytes
  // (UTF-8/BOM tolerant, HBK-AUDIT-118) -> normalize self-closing non-void
  // elements (BUG-079 / BUG-737) -> strip body <img> loading attrs (BUG-3533)
  // -> prepend merged leading illustrations -> inject the FOUC cloak + reader styleTag -> the
  // final UTF-8 bytes served to the WebView, plus the chapter's coordinate map
  // ([ChapterTextMap]) built from those very bytes in the same call.
  //
  // Disk read + chain run in a background isolate; only the strings that depend
  // on page state are computed here. [flagPending] reports an online-novel
  // placeholder page (see [BuiltChapterHtml.pending]).
  Future<BuiltChapterHtml> _buildSanitizedChapterHtml(
    EpubResolvedPath filePath, {
    int chapterIndex = -1,
    bool flagPending = false,
  }) {
    return ReaderResourceSanitizer.buildChapterFileOffUi(
      filePath.path,
      pendingMarker: flagPending ? kLnReaderPendingChapterAttribute : null,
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
      headStart: ReaderChapterHead.cachedStart,
      // BUG-2639: the viewport meta is served with the document instead of
      // only being added later by the shell's initialize(). Without it
      // WKWebView lays the chapter out at the default 980 CSS px (scale
      // 402/980 ≈ 0.41) until that JS runs; on a real iPhone the vertical
      // scroll mode stayed stuck in that layout (text at 4/10 size, columns
      // only 4/10 of the screen tall).
      headEnd:
          '${ReaderPaginationScripts.readerViewportMetaTag}\n'
          '${_chapterContent.styleTag(_computeStyleTag)}',
      // 书没声明语言（或只写了 HTML 下不生效的 xml:lang）时由本书的内容语言兜底：
      // 字形回退跟书走、不跟系统区域走。内容语言变了会 invalidateStyle，缓存的章随之重建。
      contentLanguage: _session.contentLanguage,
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
  // (ReaderResourceSanitizer.buildChapterHtml, unit-tested). Empty unless
  // merge is on and the chapter absorbs images.
  String _mergedChapterImagesHtml(int chapterIndex) {
    if (chapterIndex < 0) return '';
    final EpubBook? book = _session.book;
    final EpubSpreadMap? map = _session.spreadMap;
    if (book == null || map == null) return '';
    final List<int> merged = map.mergedImagesForChapter(chapterIndex);
    if (merged.isEmpty) return '';

    final StringBuffer figures = StringBuffer();
    for (final int imageChapter in merged) {
      final String chapterHref = book.chapters[imageChapter].href;
      for (final String src in book.chapterImageSrcs(imageChapter)) {
        if (src.trim().isEmpty) continue;
        final bool isAbsolute = src.startsWith('data:') || src.contains('://');
        // BUG-6206：相对 src 经 [resolveImageHref] 解码一次再交 epubUrl 编码，
        // 原文直接编码会把 `%20` 编成 `%2520`，请求的文件不存在。
        final String absoluteUrl = isAbsolute
            ? src
            : ReaderFushiSource.epubUrl(resolveImageHref(chapterHref, src));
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
  // null when out of range / book not ready. BUG-1218：与资源服务
  // （[_readerResourcePayload]）是同一个 [EpubExtractRoot.resolve]，LRU 缓存键
  // 不可能一边折小写一边原样。
  EpubResolvedPath? _chapterFilePath(int index) =>
      _session.chapterFilePath(index);

  // BUG-270: warm the LRU with the next chapter (in reading direction) so a
  // forward page-turn that crosses a chapter boundary hits the cache instead of
  // paying disk read + decode + sanitize + inject. Skips when already cached,
  // already in flight, or settings/book not ready.
  //
  // 调度纪律（渐进重建 phase2）：事件队列任务让当前帧先收尾，读盘与净化整段在后台
  // isolate。去重与跨样式失效都在 [ReaderChapterContentCache.loadHtml]：翻到正在预取的
  // 这一章时拦截层等同一个任务，样式变了旧结果不进缓存。
  /// novel-17f：从 [fromChapter] 沿阅读方向（[ReaderPageTurnController.advanceDirection]，导航 /
  /// 无缝换章时采样）翻过章界后真正会加载的章。原先固定取 `+1`：倒着读时预取的是刚
  /// 离开的下一章，翻上一章照样冷读盘；「插图并入正文」时 `+1` 可能是被吸收的单图章
  /// ——它从不单独加载（导航经 [_resolveNavChapter] 重定向到宿主），预取白做。这里与
  /// 翻页走同一张虚拟页表（[EpubSpreadMap.pageTurnTargetChapter]）；表未就绪时退回
  /// 裸章号 ± 1（与翻页兜底分支一致）。
  int? _htmlPrefetchTarget(int fromChapter) {
    final EpubBook? book = _session.book;
    if (book == null) return null;
    final int direction = _pageTurn.advanceDirection;
    final EpubSpreadMap? map = _session.spreadMap;
    if (map != null) return map.pageTurnTargetChapter(fromChapter, direction);
    final int target = fromChapter + direction;
    if (target < 0 || target >= book.chapters.length) return null;
    return target;
  }

  void _prefetchAdjacentChapter(int index) {
    if (_settings == null) return;
    final EpubResolvedPath? filePath = _chapterFilePath(index);
    if (filePath == null) return;
    final ReaderChapterContentCache content = _chapterContent;
    bool needed() =>
        mounted &&
        _settings != null &&
        !content.hasHtml(filePath) &&
        !content.isBuildingHtml(filePath);
    if (!needed()) return;
    unawaited(
      Future<void>(() async {
        try {
          if (!needed()) return;
          if (!await filePath.file.exists() || !needed()) return;
          await content.loadHtml(
            filePath,
            () => _buildSanitizedChapterHtml(
              filePath,
              chapterIndex: index,
              // 在线小说书还没取正文的章：占位页不进缓存。正文随后由拦截层 /
              // 后台预取写盘，占位页若进了缓存，翻到这一章时会被原样下发。
              flagPending: _session.onlineChapterLoader != null,
            ),
          );
        } on Exception catch (e, stack) {
          ErrorLogService.instance.log(
            'ReaderFushi._prefetchAdjacentChapter',
            e,
            stack,
          );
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
  /// [ReaderChapterContentCache.htmlLimit] LRU 上限。这里同样封顶：最多
  /// [_ReaderFushiPageState._kImagePrefetchMaxCount] 张、累计原始字节不超过
  /// [_ReaderFushiPageState._kImagePrefetchMaxBytes]（按磁盘文件大小计，读 stat 不读内容），
  /// 超出即停——预热本就是尽力而为，少热几张只是少省一点，不影响正确性。
  Future<void> _prefetchAdjacentChapterImages(int index) async {
    final OpenedEpubBook? opened = _session.opened;
    final InAppWebViewController? controller = _controller;
    if (opened == null || controller == null) return;
    final EpubBook book = opened.book;
    if (index < 0 || index >= book.chapters.length) return;
    final List<String> srcs;
    try {
      srcs = await opened.chapterImageSrcs(index);
    } on FormatException {
      return; // 这一章解析不了：没有可预热的图。
    }
    if (srcs.isEmpty) return;
    if (!mounted ||
        !identical(_session.opened, opened) ||
        !identical(_controller, controller)) {
      return;
    }
    final EpubExtractRoot? root = _session.root;
    final String chapterHref = book.chapters[index].href;
    final List<String> urls = <String>[];
    int budget = _ReaderFushiPageState._kImagePrefetchMaxBytes;
    for (final String src in srcs) {
      if (urls.length >= _ReaderFushiPageState._kImagePrefetchMaxCount) break;
      if (budget <= 0) break;
      final String trimmed = src.trim();
      if (trimmed.isEmpty) continue;
      // data: / 绝对 URL 不经我们的拦截器，预热无意义。
      if (trimmed.startsWith('data:') || trimmed.contains('://')) continue;
      final String rel = resolveImageHref(chapterHref, trimmed);
      budget -= _imageFileSizeBytes(root, rel);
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

  /// 预热配额用的磁盘体量（只 stat 不读内容）。解出的路径必须仍在解压根内
  /// （[EpubExtractRoot.resolve]）；解析不到就按 0 计——配额是保护，不是正确性依赖，
  /// 宁可少扣也不因为一次 stat 失败把整章预热掐掉。
  int _imageFileSizeBytes(EpubExtractRoot? root, String relativeHref) {
    final File? file = root?.resolve(relativeHref)?.file;
    if (file == null) return 0;
    try {
      if (!file.existsSync()) return 0;
      return file.lengthSync();
    } catch (_) {
      return 0;
    }
  }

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
    // 横滑是否翻页等手势差异由引擎各 mode 的策略方法回答（swipeTurnsPage 等），
    // 这里只把 viewMode 交给引擎；continuousMode 只用于章节无缝衔接的下发判据。
    final ReaderViewMode viewMode = s.viewMode;
    final bool continuousMode = viewMode == ReaderViewMode.continuous;
    final bool vnMode = viewMode == ReaderViewMode.vn;
    final Size screenSize = MediaQuery.of(context).size;
    // BUG-111: 这就是 JS 分页用的权威宽高（dartPageWidth/Height）。记下来作为
    // content-ready 后的「已分页基线」，供 _syncPageSize 与 settle 后的真实视口比对。
    _viewport.notePaginatedSize(screenSize);
    // 反馈 R7k887yaJI ③：章节无缝衔接只在连续模式 + 开关开 + 非双页文档时下发。
    final ({bool active, int index, List<ReaderSeamlessChapterEntry> order})
    seamless = _seamlessEngineConfig(continuousMode: continuousMode);
    return ReaderEngineConfig(
      navigationGeneration: navigationGeneration,
      viewMode: viewMode,
      vnClickAdvance: vnMode && s.visualNovelClickAdvance,
      scanNonJapaneseText: appModel.prefsRepo.scanNonJapaneseText,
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
      initialProgress: _position.state.target.progress,
      initialCharOffset: _position.state.target.charOffset,
      // BUG-461: 收藏句跳转的句尾锚（连续模式横排整句对齐进可见区）；非跳转/无句长 = -1。
      initialCharOffsetEnd: _position.state.target.charOffsetEnd,
      initialFragment: _position.state.target.fragment,
      layout: _readerLayoutGeometry(s),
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
      audiobookPageLineAdvance: _audiobookPageLineAdvance,
      seamlessChapters: seamless.active,
      seamlessChapterIndex: seamless.index,
      seamlessChapterOrder: seamless.order,
      textMapTotals: _servedTextMapTotals(),
    );
  }

  /// 当前文档（[_currentChapter] 的章节文件，经资源分支下发时已连同映射表进
  /// [_chapterContent]）的映射表总数，交引擎 install 时对账。只认**实际下发**的那份
  /// 条目：不在缓存里就不对账，不拿原始章节 HTML 现算（对账要比的是下发给 WebView 的 DOM）。
  ({int studyUnits, int matchableLength})? _servedTextMapTotals() {
    final EpubResolvedPath? path = _chapterFilePath(_currentChapter);
    final ChapterTextMap? map = path == null
        ? null
        : _chapterContent.servedHtml(path)?.textMap;
    if (map == null) return null;
    return (
      studyUnits: map.studyUnitCount,
      matchableLength: map.matchableLength,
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
      scanNonJapaneseText: appModel.prefsRepo.scanNonJapaneseText,
      pageTurnAnimation: _effectivePageTurnAnimation.key,
      pageTurnDurationMs: s.pageTurnAnimationSpeed.durationMs,
      pageTurnFollowDrag: s.pageTurnFollowDrag,
      swipeLeftIsForward: _readerSwipeLeftIsForward,
      continuousTurnPullPx: s.continuousChapterTurnResistance.pullPx,
      continuousTurnPinMidGesture:
          s.continuousChapterTurnResistance.pinMidGesture,
      audiobookLineAlignFollow: _audiobookLineAlignFollow,
      audiobookPageLineAdvance: _audiobookPageLineAdvance,
    );
  }

  /// 连续模式有声书跟读是否整行对齐（偏好 `audiobook_scroll_follow`，反馈 tUJsiLpL9d）。
  bool get _audiobookLineAlignFollow =>
      ReaderFushiSource.instance.audiobookScrollFollow ==
      kAudiobookScrollFollowLineAlign;

  /// 分页模式有声书跟读是否按行推进（偏好 `audiobook_page_split_follow`，拍板 WAOxWX1qp3）。
  bool get _audiobookPageLineAdvance =>
      ReaderFushiSource.instance.audiobookPageSplitFollow ==
      kAudiobookPageSplitLineAdvance;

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
      pageTurnMotionEnabledOf(context, eink: appModel.themeNotifier.einkMode);

  /// 系统「减弱动态效果」（或墨水屏主题）切换时把降级后的翻页配置热下发给已加载的
  /// 正文（与设置热更新同一份 [_liveEngineConfigJs]），不重建文档。
  Future<void> _pushPageTurnMotionLive() async {
    final InAppWebViewController? controller = _controller;
    if (!mounted || controller == null || _settings == null) return;
    try {
      await controller.evaluateJavascript(source: _liveEngineConfigJs());
    } on Exception catch (e, stack) {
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
        // BUG-6140：能力闭包必须最先跑（抓好原语、在 window 捕获阶段最先听到输入），只经
        // 用户脚本下发——写进章节 HTML 的话书内脚本 fetch(location.href) 就能读回秘密。
        UserScript(
          source: readerCapabilityScript(
            _readerBridge,
            chapterUrlPrefix: ReaderFushiSource.epubUrl(''),
          ),
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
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
        _selection.menuDismiss.attach(controller);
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
        // 引擎挂上：进入恢复态（武装看门狗），首个文档的恢复回执由位置机判代际。
        _dispatchPosition(EngineAttached(now: DateTime.now()));
        // 覆盖层架构：歌词模式有自己的 WebView（[_buildLyricsWebView]），正文
        // WebView 无论何时创建都装载正文章。
        {
          // TODO-1128：开书恢复落到被吸收单图片章（如封面 ch0 被吸收进 ch1，或旧存档
          // 停在某图片章后再开启合并）时，重定向到宿主文本章——只加载宿主（图片内联在
          // 顶部）那一份，绝不加载独立单图页（否则往后翻同图又在宿主顶部出现=重复）。
          // 恢复目标与可信位置一起归到宿主章首（[SectionRedirected]）：真实存档里旧章的
          // 锚不是假想值——合并关闭时往回翻到独立插图章会走 _handlePageTurnLimit 的
          // progress:0.99，开启合并后冷开该书就会被甩到宿主正文章的 ~99% 处。
          final int hostChapter = _resolveNavChapter(_currentChapter);
          if (hostChapter != _currentChapter) {
            _dispatchPosition(SectionRedirected(section: hostChapter));
          }
          _loadChapterDirectly(_currentChapter);
        }

        _bodyJsRouter.attach(controller);
      },
      shouldInterceptRequest: (controller, request) async {
        return await _interceptRequest(request.url);
      },
      onLoadResourceWithCustomScheme: (controller, request) {
        return _loadResourceWithCustomScheme(request);
      },
      shouldOverrideUrlLoading: (controller, action) async {
        final String url = action.request.url?.toString() ?? '';
        // BUG-117: shouldOverrideUrlLoading did not fire for <a> clicks on the
        // Windows fork, so link clicks are intercepted in JS on every platform
        // (onInternalLink, a gated pageActivation event); this callback handles
        // the navigations that are not link clicks.
        // BUG-6140：书内脚本 / <meta refresh> / location= 发起的导航都会到这里。能不能交系统
        // 只由平台上报的手势判（_handleInternalLinkUrl → webViewMayEscape）；子框架导航既不
        // 拉起外部应用也不带阅读器换章；外链换章途中也不在正文里加载。
        final WebUri? requestUrl = action.request.url;
        switch (readerNavigationVerdict(
          url: url,
          isForMainFrame: action.isForMainFrame,
          awaitingDocument: _position.state.awaitingDocument,
          isExternal: ReaderFushiSource.isExternalUrl(url),
          isReaderResource:
              requestUrl != null && _isReaderResourceUrl(requestUrl),
        )) {
          case ReaderNavigationVerdict.allow:
            return NavigationActionPolicy.ALLOW;
          case ReaderNavigationVerdict.followLink:
            await _handleInternalLinkUrl(
              url,
              activation: webViewPlatformActivation(
                hasGesture: action.hasGesture,
                request: WebViewEscapeRequest.navigation,
              ),
            );
          case ReaderNavigationVerdict.cancel:
            break;
        }
        return NavigationActionPolicy.CANCEL;
      },
      // BUG-6140：书内脚本 window.open / target=_blank 不开新窗口（不开窗的应答只经
      // [declineWebViewNewWindow]，BUG-5963）。真实点击的链接由链接拦截经网关处理。
      onCreateWindow:
          (InAppWebViewController controller, CreateWindowAction action) =>
              declineWebViewNewWindow(controller, action),
      onLoadStop: (controller, url) async {
        _dispatchPosition(const DocumentLoadEnded());
        ReaderChapterPerfTrace.mark('docLoad');
        final int chapterSnapshot = _currentChapter;
        debugPrint(
          '[ReaderFushi] onLoadStop: url=$url '
          'chapter=$chapterSnapshot target=${_position.state.target}',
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
          // BUG-3798：只认**当前导航那份文档**的失败（与 onLoadStop 的陈旧判据同口径：
          // 比路径）。被新导航顶掉的旧加载报的 abort 不是当前导航的结局，拿它收尾会把
          // 正在飞的那次导航（及它持有的有声书跨章守卫）一起错杀。
          if (!_isCurrentChapterDocumentUrl(request.url.toString())) return;
          // 主框架加载失败 = 这次导航的 restore 回执永远不会来。走统一失败收尾
          // （含跨章守卫解除），立刻撤遮罩提示，不等看门狗（BUG-3798）。
          _abandonNavigation(RestoreAbandonCause.documentLoadFailed);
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
      surface: ShortcutSurface.reader,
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
    if (!mounted || !_lyrics.mode || !_lyrics.isCurrentLoad(generation)) {
      return false;
    }
    if (_lyrics.pageReady) return true;
    if (!_lyrics.beginFinalizing(generation)) return false;
    try {
      if (!await _isLoadedLyricsDocument(controller, generation: generation)) {
        return false;
      }
      if (!mounted || !_lyrics.mode || !_lyrics.isCurrentLoad(generation)) {
        return false;
      }
      if (!_lyrics.pageReady) {
        await _onLyricsDocumentReady(controller, generation: generation);
      }
      if (!mounted || !_lyrics.mode || !_lyrics.isCurrentLoad(generation)) {
        return false;
      }
      _lyrics.endDocumentRequest(generation);
      return _lyrics.pageReady;
    } finally {
      _lyrics.endFinalizing(generation);
    }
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
    // 失败归因只在 [runReaderChapterInstall] 里写一次：只有恢复链（发送口 / 引擎 /
    // boot）没装上算这一代的恢复失败；其余段与 Dart 侧旁路各自兜住、只记日志，恢复由
    // 引擎的异步回执落定。
    await runReaderChapterInstall(
      position: _position,
      generation: gen,
      isCurrent: () => mounted && _navigateGeneration == gen,
      installEngine: () async {
        String? sentenceAudioCuesJson;
        if (_audiobook.controller != null) {
          sentenceAudioCuesJson = await _prepareSentenceAudioCuesJson();
        }
        ReaderChapterPerfTrace.mark('sentenceAudioCues');
        // 装章要注入的其余几块所需的数据（有声书按章 cue、本章收藏）先查齐，再把全部
        // 脚本拼成**一次** evaluateJavascript：发送口 + boot config + 光标重锚 + 有声书桥
        // + 收藏高亮（引擎源码由章节 `<head>` 引用的静态脚本带来）。实测那条通道的固定往返约
        // 7.5ms、与载荷大小几乎无关；以前这里是串行的五次往返。每段各自隔离运行时
        // 异常（[ReaderInjectionBatch]）：旁路段抛错不连带引擎，失败经
        // onInjectionSegmentFailed 回报；恢复链各段须在成败表上都确认成功才算装上，
        // 否则（含任一段语法错误使整批不执行、成败表读不出来）由流水线归引擎没装上。
        // 旁路段的数据查不出来只少装那一段，不拦引擎。
        final ({String script, void Function() commit})? audiobookBridge =
            await _prepareInjectionSideData(
              'audiobookBridge',
              () async => _audiobook.controller != null
                  ? await _prepareAudiobookBridge()
                  : null,
            );
        final List<FavoriteSentence>? chapterFavs =
            await _prepareInjectionSideData(
              'chapterHighlights',
              () => _mining.favoritesForSection(chapterSnapshot),
            );
        ReaderChapterPerfTrace.mark('chapterData');
        if (_currentChapter != chapterSnapshot || _navigateGeneration != gen) {
          return ReaderEngineInstallOutcome.superseded;
        }
        final ReaderEngineConfig engineConfig = _buildReaderEngineConfig(
          navigationGeneration: gen,
          sentenceAudioCuesJson: sentenceAudioCuesJson,
        );
        // 这份文档的事件发送口（带信封 {doc, gen}），先于一切会发事件的段装好。文档
        // id 由发起这次装载的导航（_loadChapterDirectly / _navigateToSpread）铸好；这里
        // 没有 = 装章前置条件被破坏，不在半路另铸一个把它掩盖掉，按引擎没装上收尾。
        final int? documentId = _bodyJsRouter.currentDocument;
        if (documentId == null) {
          _logChapterInstallFailure(
            'bridgeDocument',
            StateError('chapter install without a begun body document'),
            StackTrace.current,
          );
          return ReaderEngineInstallOutcome.failed;
        }
        final Map<ReaderInjectionSegment, String>
        segments = <ReaderInjectionSegment, String>{
          ReaderInjectionSegment.boot: ReaderEngineBundle.boot(engineConfig),
          // 引擎每次 install 都重建 window.fushiCaret（未激活）。光标原本在正文上就在
          // 新章重新落位——排到初次恢复落定之后，读的是恢复后的版面；晚到的异常经
          // deferred 记在本段名下回报。（光标在弹窗上时正文光标环已隐藏，不动。）
          if (_caretOnReader)
            ReaderInjectionSegment.caretReanchor:
                'window.fushiReader.whenInitialRestoreSettled('
                'deferred(function() { '
                '${readerCaretReanchorScript('forward')} }));',
          if (audiobookBridge != null)
            ReaderInjectionSegment.audiobookBridge: audiobookBridge.script,
          ReaderInjectionSegment.highlightBridge: HighlightBridge.installScript,
          if (chapterFavs != null)
            ReaderInjectionSegment.chapterHighlights: _chapterHighlightsScript(
              chapterFavs,
            ),
        };
        // 章节 <head> 引用的引擎脚本是否真的就位由文档自己回报；没就位才补发源码。
        final (
          :ReaderEngineInstallOutcome outcome,
          :ReaderInjectionResult injected,
        ) = await injectReaderChapterEngine(
          bridge: _bodyJsRouter.bridgeScript(doc: documentId, gen: gen),
          engine: ReaderEngineBundle.script(engineConfig.viewMode),
          segments: segments,
          isCurrent: () =>
              mounted &&
              _currentChapter == chapterSnapshot &&
              _navigateGeneration == gen,
          evaluate: (String setupScript) async {
            ReaderChapterPerfTrace.mark('buildSetupScript');
            ReaderChapterPerfTrace.noteSize('setupChars', setupScript.length);
            final Object? result = await controller.evaluateJavascript(
              source: setupScript,
            );
            ReaderChapterPerfTrace.mark('evalSetupScript');
            return result;
          },
          onEngineMissing: ({required bool referenced}) {
            // 没引用的（SVG 页等不经样式化管线的文档）本来就靠补发，不是故障。
            if (!referenced) return;
            _logChapterInstallFailure(
              'engineScriptMissing',
              StateError('the engine script referenced by <head> did not run'),
              StackTrace.current,
            );
          },
        );
        // Dart 侧的 cue 装载只在桥那段真的执行成功后才做：桥没装上时认定「桥已就位」
        // 会让跟读对着不存在的 JS 函数发高亮（失败本身已经 onInjectionSegmentFailed 记过）。
        if (injected.succeeded(ReaderInjectionSegment.audiobookBridge)) {
          audiobookBridge?.commit();
        }
        return outcome;
      },
      revealDocument: () => _revealBodyDocument(controller),
      sideSteps: <ReaderChapterSideStep>[
        ReaderChapterSideStep(
          'restoreFragmentConsumed',
          () => _dispatchPosition(const RestoreFragmentConsumed()),
        ),
        ReaderChapterSideStep('prefetch', () {
          // BUG-111: 基线取「JS 实际分页用的尺寸」(notePaginatedSize 记下的)，不是
          // 当前 MediaQuery——这样后续 resize 才与真正生效的版面宽度比对。
          _viewport.adoptPaginatedBaseline();
          // BUG-270 (TODO-296 B): warm the chapter the next boundary page-turn in
          // the reading direction lands on, so it hits the LRU cache instead of disk
          // read + decode + sanitize + inject. Background, single chapter, dropped
          // if disposed/style-changed. novel-17f: direction + absorbed-image
          // redirect come from [_htmlPrefetchTarget], not a fixed `+1`.
          final int? prefetchTarget = _htmlPrefetchTarget(chapterSnapshot);
          if (prefetchTarget != null) _prefetchAdjacentChapter(prefetchTarget);
        }),
        // BUG-785: EPUB 正文首次就绪 + 有声书已挂载 → 恢复「上次退出时在歌词模式」。
        // 此刻正文已加载，切歌词等价用户手动切（已知安全），规避 fresh open 直接整页
        // 加载歌词 HTML 跳过 EPUB 的 iOS 白屏。一次性（下面立即清零）防每章重触发；
        // 无有声书（controller==null）则不恢复（歌词模式依赖音频），意图也一并清掉。
        ReaderChapterSideStep('lyricsRestore', () {
          if (!_lyrics.takePendingRestore()) return;
          if (_audiobook.controller != null && !_lyrics.mode) {
            unawaited(_toggleLyricsMode());
          }
        }),
      ],
      logFailure: _logChapterInstallFailure,
    );
  }

  /// 摘掉章节文档自带的遮罩（[ReaderChapterHead.revealScript]）：引擎没装上时没有别人会摘。
  Future<void> _revealBodyDocument(InAppWebViewController controller) =>
      controller.evaluateJavascript(source: ReaderChapterHead.revealScript);

  /// 装章流水线里某一步失败的日志口（[runReaderChapterInstall] 的 `logFailure`）。
  void _logChapterInstallFailure(String step, Object e, StackTrace stack) {
    ErrorLogService.instance.log(
      'ReaderFushi._onChapterLoadComplete.$step',
      e,
      stack,
    );
    debugPrint('[ReaderFushi] _onChapterLoadComplete $step failed: $e');
  }

  /// 装章注入里旁路段（有声书桥、本章收藏高亮）要的数据。查不出来只记日志、返回
  /// null（那一段不装），不拦恢复链上的引擎——与旁路段在 JS 里抛错同一个失败域。
  Future<T?> _prepareInjectionSideData<T>(
    String step,
    Future<T?> Function() prepare,
  ) async {
    try {
      return await prepare();
    } on Exception catch (e, stack) {
      _logChapterInstallFailure(step, e, stack);
      return null;
    }
  }

  /// 正文 WebView（章节文档与双页 spread 文档）事件的落地点：[_bodyJsRouter] 剥完信封、
  /// 丢掉过期文档的事件、解码成 [ReaderJsEvent] 后交到这里。返回值原样交回 JS。
  FutureOr<Object?> _onBodyJsEvent(ReaderJsEvent event) {
    switch (event) {
      case ReaderTextSelected():
        // 悬停查词背压的显式释放由 router 在这之后统一做（[ReaderJsRouter]）。
        return _handleTextSelected(
          event.selection,
          controllerLookup: event.controllerLookup,
        );

      // TODO-1317: a mobile long-press *drag*-select fires this instead of
      // onTextSelected. Dart shows a selection menu (Copy / Lookup) so a
      // plain-text range selection (copy) and lookup/mining coexist -- the
      // drag no longer forces an immediate lookup (BUG-609 regression).
      // While a grip is moving, the old action bar must not cover its path.
      case ReaderSelectionDragStarted():
        if (mounted) _selection.removeActionBar();
        return null;

      // Mirror JS selection teardown without calling JS again (no clear loop).
      case ReaderSelectionCleared():
        if (mounted) _selection.removeActionBar();
        return null;

      case ReaderSelectionMenu():
        return _handleSelectionMenu(event.selection);

      case ReaderTextMapMismatch():
        // 映射表与运行时 DOM 失步：有声书 / 收藏 / 统计的坐标换算会一起错。
        ErrorLogService.instance.log(
          'ReaderFushi.textMap',
          'chapter $_currentChapter (${event.traversal}): study '
              '${event.expectedStudyUnits} vs ${event.actualStudyUnits}, '
              'matchable ${event.expectedMatchableLength} vs '
              '${event.actualMatchableLength}',
        );
        return null;

      // 装章 / 无缝换章那一次注入里某段脚本抛错（[ReaderInjectionBatch]）。其余段照常
      // 执行，这里只负责不吞。
      case ReaderInjectionSegmentFailed():
        ErrorLogService.instance.log(
          'ReaderFushi.injection.${event.segment}',
          event.error,
        );
        debugPrint(
          '[ReaderFushi] injection segment ${event.segment} failed: '
          '${event.error}',
        );
        return null;

      // 代次取自信封（文档发回执那一刻的导航代次）。代次失配一律不能完成当前 restore，
      // 更不能消费当前代 pending。
      case ReaderRestoreComplete():
        _acceptRestoreComplete(
          reportedGeneration: event.generation,
          perfSnapshot: event.perfSnapshot,
        );
        return null;

      // gap-readerjs1-2：引擎初始化 / 初次恢复链抛异常时的失败回执。
      case ReaderRestoreFailed():
        _acceptRestoreFailed(
          reportedGeneration: event.generation,
          reason: event.reason,
        );
        return null;

      // 反馈 R7k887yaJI ③：连续模式章节无缝衔接——JS 已把邻章晋升为活动章（DOM 与
      // 引擎索引都已换好），这里把阅读器状态换到新章并 ack。
      case ReaderSeamlessChapterActivated():
        unawaited(
          _onSeamlessChapterActivated(
            to: event.to,
            from: event.from,
            seq: event.seq,
          ),
        );
        return null;

      // BUG-493 根因修复：JS 侧 `_reanchorPending` 清旗已单点化（_setReanchorPending），
      // true→false（重锚 settle）那一刻回调此处。settle 即补刷一次进度，事件驱动替代旧
      // 的 Dart 侧轮询重试——commit 成功 / gate 不放行 / begin 采不到锚 / 已有别处重锚
      // 在飞等**所有**清旗路径都会通知。图片/封面章的 null 稳态仍由 _refreshProgress
      // 内的 _applyImagePageProgressFallback 兜底。
      case ReaderReanchorSettled():
        if (!mounted) return null;
        unawaited(_refreshProgress());
        return null;

      // BUG-213: 章内原生滚动（连续模式 window 滚动 / 分页模式触摸·trackpad·键盘箭头落
      // body 的原生滚动）经 scroll reporter 回传，刷新章内进度条。采不采样由位置机判
      // （[ScrollReported]），恢复期/歌词/未就绪/settle 窗一律不采（JS 侧已抑制
      // _reanchorPending 重锚瞬态）。
      case ReaderScrolled():
        _handleReaderScroll();
        return null;

      // 墨水屏「每 N 页全刷」：连续模式每滚过一屏回传一次（JS `_noteEinkScroll`）。
      // 恢复 / 换章在飞时的程序化滚动不是用户翻页，丢弃——翻页跨章由
      // _onRestoreComplete 自己计。
      case ReaderEinkScrollPage():
        if (!_readerContentReady || _restoreInFlight || _lyrics.mode) {
          return null;
        }
        _noteEinkPageTurn();
        return null;

      // BUG-117: primary internal-link path. The JS click interceptor
      // preventDefaults <a> clicks and forwards the browser-resolved absolute
      // href here, so link navigation works on every platform — including the
      // Windows fork, whose shouldOverrideUrlLoading never fires for clicks.
      // BUG-6140: onInternalLink is a pageActivation event — it only reaches the
      // host through the capability gate after a trusted user activation.
      case ReaderInternalLink():
        return _handleInternalLinkUrl(
          event.url,
          activation: WebViewActivation.verified,
        );

      case ReaderTap():
        _onBodyTap(event);
        return null;

      case ReaderShiftHover():
        // 连续查词（和鼠标一样）：**不再**门控 isDictionaryShown（旧 TODO-851 放开）。
        // 弹窗未出时这里出首弹；某些平台弹窗出现后 WebView DOM 仍收 mousemove（barrier
        // 不拦原生视图指针），此时也照常换词——与 onDismissBarrierHover 入口一致。换词
        // 经 prunePopupStack(0) 复用热槽无缝替换，同词由 JS selectText 的 fromHover
        // 同词短路去重，二者协同不叠层不闪。
        // TODO-851：悬停路径传 fromHover:true，命中空白不触发 onTapEmpty。
        _selectTextAt(event.x, event.y, fromHover: true);
        return null;

      case ReaderTapEmpty():
        // BUG-2276：抽屉压着正文时，这次点击是「点遮罩关抽屉」，不是正文点击。
        if (_closeSideSheetForWebViewPointer()) return null;
        _handleReaderBlankTap(
          x: event.x,
          y: event.y,
          viewportWidth: event.viewportWidth,
          viewportHeight: event.viewportHeight,
        );
        return null;

      // BUG-1195: VN（视觉小说）模式空白点击的专用桥。JS 只判「这一点落在字面外」，
      // 翻页还是唤出控制栏由 Dart 判（chrome 可见性的真值在 Dart 侧）。
      case ReaderVnBlankTap():
        // BUG-2276：抽屉压着正文时，这次点击是「点遮罩关抽屉」，不是正文点击。
        if (_closeSideSheetForWebViewPointer()) return null;
        _handleVnBlankTap();
        return null;

      // BUG-1280：双页 spread 空白点击的专用桥。spread 是 [buildSpreadPageHtml] 生成的
      // 独立文档，HTML 本身不含正文 fushiReader 的 onTap/onTapEmpty，自带手势只有
      // 「点图片 → onImageTap」。底栏一收起，spread 页就再没有唤出通道 → 看不到返回
      // 按钮 → 退不出书。这里对隐藏的底栏**无条件唤出/收起**——不看
      // tapEmptyToHideChrome（spread 没有别的唤出途径，绝不能被它关死）。收尾 reclaim
      // 阅读焦点：本次 pointer 手势把 OS 焦点交给了 WebView（BUG-136）。
      case ReaderSpreadTapEmpty():
        // BUG-2276：抽屉压着双页 spread 时，这次点击是「点遮罩关抽屉」。
        if (_closeSideSheetForWebViewPointer()) return null;
        if (isDictionaryShown) {
          clearDictionaryResult();
          return null;
        }
        if (_anyChromeFloating) {
          _handleFloatingChromeReveal();
        } else {
          _toggleChrome();
        }
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        return null;

      // BUG-1426：spread 独立文档的键桥落地点。JS 侧的表由 [spreadKeyBridgeTokens] 按
      // 注册表当前绑定导出（裸 Space 除外，那条归 onSpaceKey 桥），所以这里只做
      // 「token → 动作」的反解析，解析走的是与 Flutter 焦点路径**同一个**
      // resolve——改键对两条路一起生效。收尾 reclaim（BUG-136 同款）。
      //
      // BUG-1442：反解析的 scope **不在这里硬编码**，而是由
      // [resolveSpreadKeyBridgeAction] 走阅读器分派计划（[ShortcutSurface.reader]）。
      case ReaderSpreadKey():
        // BUG-6140：键桥只装在 spread 文档里；章节文档（书内脚本所在）发来的 onSpreadKey
        // 一律不认——它能直达任意快捷键动作。
        if (_lyrics.mode || !_spreadDocumentLoaded) return null;
        final InputBinding? binding = InputBinding.deserialize(event.token);
        if (binding == null) return null;
        final ShortcutAction? bound = resolveSpreadKeyBridgeAction(
          appModel.shortcutRegistry,
          binding,
        );
        // 裸 ← / → 与键盘焦点路径同一套语义：跟随阅读方向 / 反转开关、有声在场改作
        // 切句（反馈 uz_2m0E_Eu）。
        final ShortcutAction? action =
            _resolveReaderArrowKey(
              binding.key,
              modifiers: binding.modifiers,
              boundAction: bound,
            ) ??
            bound;
        if (action == null) return null;
        _executeShortcutAction(action, keyboardTriggerKey: binding.key);
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        return null;

      // 卷页跟手（JS 手势转发手指位置，page_curl.part.dart）。
      case ReaderPageCurlDrag():
        if (_lyrics.mode) return null;
        _onPageCurlDrag(event);
        return null;

      case ReaderSwipe():
        _onBodySwipe(event.direction);
        return null;

      case ReaderWheelPaginate():
        _onBodyWheelPaginate(event);
        return null;

      // TODO-1078：内容层捕获的裸 Space（Windows WebView2 抢焦点后 Flutter _focusNode
      // 收不到键，JS 已 preventDefault 掐掉 Chromium 默认 scrollByPage）。经
      // _resolveWebViewSpaceAction 走与键盘焦点路径同款解析：有声书激活 → 播放/暂停，
      // 否则 → reader scope 裸 Space 的真实绑定（默认翻页）。执行后 reclaim 焦点（对齐
      // onSwipe/onTap 的 BUG-136 修复）。带修饰键 / 文本框 / composing 的空格 JS 侧已
      // 放行，不会到这里。
      case ReaderSpaceKey():
        if (_lyrics.mode) return null;
        final ShortcutAction? action = _resolveWebViewSpaceAction();
        if (action == null) return null;
        _executeShortcutAction(action);
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        return null;

      case ReaderBoundarySwipe():
        return _onBodyBoundarySwipe(event);

      // 歌词模式下插图停留由歌词插图状态机发起（只认连续播放经过、同一张一次经过只停
      // 一次、红点模式不停，见 lyrics.part.dart `_observeLyricsIllustrations`），正文
      // WebView 的跨图信号不再重复触发。
      case ReaderImageDetected():
        if (_lyrics.mode) return null;
        _audiobook.controller?.triggerImagePause();
        return null;

      // 文字领读：VN 引擎每次换屏回传当前屏的有声书句子首尾。
      case ReaderTextLeadsScreenCues():
        _onTextLeadsScreenCues(event);
        return null;

      // TODO-1289 / BUG-898：JS 揭开防剧透图后回传稳定 key（extractDir 相对归一路径）。
      // 归一化后登记进本次阅读会话内存集（章节重载跳过重遮罩），并持久化到 Drift
      // （跨 app 重启永久 + 图片库双向同步的真相源）。
      case ReaderImageRevealed():
        final String? key = ImageRevealKey.normalize(event.key);
        if (key == null) return null;
        // 仅新揭开才写库（省重复写）；DB 失败不阻塞 UI（内存集已生效）。
        // v82：revealed_images 键 = 书 uid（[_session.uid]）；uid 缺失只留内存集（本次会话
        // 有效），不拿 bookKey 兜底写孤儿行。
        if (_revealedImageKeys.add(key)) {
          final String? bookUid = _session.uid;
          if (bookUid == null) return null;
          unawaited(
            appModel.database.markImageRevealed(
              bookUid,
              key,
              DateTime.now().millisecondsSinceEpoch,
            ),
          );
        }
        return null;

      case ReaderImageTap():
        // BUG-2276：抽屉压着正文时，点插图同样是「点遮罩关抽屉」——尤其在 spread /
        // 图片章，整屏几乎都是 img，不拦就会跳进图片查看器。
        if (_closeSideSheetForWebViewPointer()) return null;
        // BUG-1280：点图片同样把 OS 焦点交给了 WebView，不 reclaim 则看完图 pop 回来后
        // ESC 退不出书（BUG-136 同族）。在 spread 页尤其致命：两张整页图铺满视口，点击
        // 几乎必然命中 img，于是「唤不出底栏」与「ESC 失效」同时成立。
        //
        // 口径：onImageTap 不是「全阅读器唯一没 reclaim 的手势入口」。同族至今仍有
        // onSelectionMenu、onImageRevealed、onImageContextMenu、onImageLongPress 零
        // reclaim（onPointerSeek 已由 BUG-4718、onLyricsPointerSeek 已由 NmpRV-amTY 补上）。
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        _openImageViewer(event.url);
        return null;

      case ReaderImageContextMenu():
        return _showReaderImageContextMenu(event.url, Offset(event.x, event.y));

      case ReaderImageLongPress():
        return _showReaderImageActions(event.url);

      // spread 文档的就绪就是它这次导航的落地回执（spread 路径从不发
      // onRestoreComplete）。代际取自信封；是不是当前导航由位置机判（BUG-3798：被新
      // 导航顶掉的 spread 文档晚到的就绪消息不能把当前在飞导航判成完成）。
      case ReaderSpreadReady():
        _acceptSpreadReady(reportedGeneration: event.generation);
        return null;

      // 页内鼠标按住连发（[webViewMouseHoldRepeatScript]）的每一跳。返回 false 让页内
      // 停掉连发。
      case ReaderMouseHoldRepeat():
        return _handleReaderWebViewMouseHoldRepeat(event.button);

      case ReaderPointerSeek():
        return _onBodyPointerSeek(event);

      // 歌词表面的事件：正文 router 不注册（[ReaderJsEvent.specsFor]），到不了这里。
      case LyricsTapEmpty() ||
          LyricsPointerSeek() ||
          LyricsFollowResume() ||
          LyricsKey() ||
          LyricsCueTap() ||
          LyricsReady() ||
          LyricsEdge() ||
          LyricsBrowse() ||
          LyricsVisible() ||
          LyricsBrowseDiag():
        return null;
    }
  }

  void _onBodyTap(ReaderTap event) {
    // BUG-2276：抽屉压着正文时，这次点击是「点遮罩关抽屉」，不是正文点击。
    if (_closeSideSheetForWebViewPointer()) return;
    // 挤压态栏收起：这一击只管唤栏（不查词）。点击翻页区域模板（indZkg2A0I）先认领两侧，
    // 中间照旧唤栏。
    if (!event.shiftKey && !_tapGateChrome) {
      if (_turnPageByTapZone(
        x: event.x,
        y: event.y,
        viewportWidth: event.viewportWidth,
        viewportHeight: event.viewportHeight,
      )) {
        return;
      }
      _toggleChrome();
      // Tap handed OS focus to the WebView; reclaim it so ESC still exits after
      // a tap-to-toggle-chrome (BUG-136). _toggleChrome() here does not move
      // focus to the bar, so the reader keeps it.
      _focusOwnership.reclaim(FocusReclaimCause.gesture);
      return;
    }
    // GitHub #3088（反馈 6UvuZxRQkW）：「单击查词」关闭时，单击正文与点空白**同一语义**
    // （关弹窗 / 清拖选 / 翻页区域模板 / 悬浮栏唤出收起），查词只剩长按选词与 Shift。
    if (!event.shiftKey && !ReaderFushiSource.instance.highlightOnTap) {
      _handleReaderBlankTap(
        x: event.x,
        y: event.y,
        viewportWidth: event.viewportWidth,
        viewportHeight: event.viewportHeight,
      );
      return;
    }
    // Selection → onTextSelected → popup, which takes focus itself; do not
    // reclaim here or we would fight the popup for focus.
    _selectTextAt(event.x, event.y);
  }

  void _onBodySwipe(String dir) {
    if (_lyrics.mode) return;
    // The swipe/wheel gesture handed OS focus to the WebView; reclaim it so ESC
    // still exits the book after a page turn (BUG-136).
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    final bool invert = ReaderFushiSource.instance.invertSwipeDirection;
    // BUG-横排滑动翻页方向不随书写方向翻转：滑动/鼠标拖动翻页此前只看
    // invertSwipeDirection 开关，不看书写方向。改用与键盘方向键同构的纯谓词
    // swipeLeftIsForward(invert ^ rtl)：竖排(rtl=true)默认手感不变，横排(rtl=false)
    // 整体反转——向左滑=前进（LTR 下一页在右，推内容向左露出）。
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
  }

  // TODO-737: 分页滚轮翻页。JS 回传主轴 delta 的符号 (forward = delta>0) 与轴、设备
  // 类型；方向由纯谓词 readerWheelTickIsForward 一处决定：鼠标滚轮**不读**
  // invertSwipeDirection（TODO-737 定死）；触控板两指滑（= 滑动翻页手势）横纵两轴都按
  // 该开关折算，横向另看书写方向（BUG-3358）。横向触控板惯性先经跨 document 持久的
  // ReaderWheelGestureGate 聚合为一次手势；纵向鼠标滚轮只走既有固定窗口节流。
  void _onBodyWheelPaginate(ReaderWheelPaginate event) {
    if (_lyrics.mode) return;
    final int throttleMs = ReaderFushiSource.instance.wheelPageTurnInterval;
    // BUG-1380：闸门的 token 消费必须晚于「这一 tick 能不能翻页」的确认。换章加载 /
    // restore 在飞时 _paginate 会直接丢弃这一 tick，若此刻仍认领 token，整段惯性的后续
    // tick 全在闸门早退 → 用户这一次滑动零反馈。canTurnPage=false 时闸门只查询不认领，
    // 且仍放行到 _paginate——那里的 in-flight 分支要靠这些 tick 续跨章冷却窗
    // （TODO-1229 v2）。
    //
    // BUG-1745：闸门的判据是「输入设备」而不是「轴」：macOS 触摸板上下双指滑同样是
    // 纵向，一次滑动的惯性流持续 1~1.5 秒；真正要区分的是「离散 tick（鼠标，一格一页）」
    // 与「连续惯性流（触摸板，一次滑动一页）」。
    if (event.pointerKind == 'trackpad' &&
        !_pageTurn.wheelGate.shouldStartNewGesture(
          now: DateTime.now(),
          settleInterval: Duration(milliseconds: throttleMs),
          canTurnPage: !_paginationInFlight,
        )) {
      return;
    }
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    if (event.direction != 'forward' && event.direction != 'backward') return;
    _paginate(
      readerWheelTickIsForward(
            deltaPositive: event.direction == 'forward',
            horizontal: event.axis == 'horizontal',
            trackpad: event.pointerKind == 'trackpad',
            rtl: _isRtlReading,
            invertSwipe: ReaderFushiSource.instance.invertSwipeDirection,
          )
          ? ReaderNavigationDirection.forward
          : ReaderNavigationDirection.backward,
      throttleMs: throttleMs,
    );
  }

  Future<void> _onBodyBoundarySwipe(ReaderBoundarySwipe event) async {
    if (_lyrics.mode) return;
    // TODO-737 节流分流：连续滚轮跨章直接调 _handlePageTurnLimit、**绕过 _paginate
    // 入口闸门**，所以用户配的「滚轮翻页间隔」必须在这里就地补一道，否则连续模式的
    // 跨章不受任何限速。
    //
    // BUG-2424：闸门顺序与 _paginate 入口保持**完全一致**——先节流、再 stamp、最后才是
    // 在飞排队。跨章和章内翻页受同一个用户设置管，两种模式一视同仁。
    final int throttleMs = ReaderFushiSource.instance.wheelPageTurnInterval;
    // 过了节流 = 这一次输入被**接受**，占掉一个翻页配额，此刻就 stamp（哪怕它接着要进
    // 队列等重放），否则加载期内每个 tick 都会被接受入队。
    if (!_pageTurn.acceptPageTurnInput(throttleMs)) return;
    final String dir = event.direction;
    // BUG-2424：导航/恢复在飞时**排队**而不是丢弃。此刻不能就地执行（前一次章加载未
    // 落定时再次跨章 = 跳两章），但意图必须留下：由 [_replayPendingPageTurn] 在新章
    // content-ready 之后重放，走完整 _paginate（章内还有页就翻页，真到边界才跨章）。
    if (_paginationInFlight) {
      _pageTurn.enqueue(
        dir == 'backward'
            ? ReaderNavigationDirection.backward
            : ReaderNavigationDirection.forward,
      );
      return;
    }
    // Boundary swipe → chapter turn also stole focus to the WebView (BUG-136);
    // reclaim it so ESC keeps exiting after a chapter flip.
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    final String pointerKind = event.pointerKind;
    if (!_hasChapterTurnTarget(dir)) return;
    // BUG-2424：触摸板的一次物理滑动会喷出持续 1s+ 的惯性 tick，必须聚合成一次跨章。
    // **不能靠 JS 侧那道 `startsNewWheelGesture`**——跨章会 loadUrl 换文档，JS 侧的
    // `_continuousWheelLastTickAt` 随之归零，新章的第一个残余惯性 tick 会被它误判成
    // 「新手势」而放行 → 二次跨章。必须由活在 reader State、跨文档持续存在的 gate
    // （BUG-1342 同一实例）来兜。鼠标滚轮不经这道 gate：一格就是一次明确的翻页意图，
    // 速率由上面那道用户可配的节流管。
    if (pointerKind == 'trackpad' &&
        !_pageTurn.wheelGate.shouldStartNewGesture(
          now: DateTime.now(),
          settleInterval: Duration(milliseconds: throttleMs),
          canTurnPage: true,
        )) {
      return;
    }
    // 反馈 R7k887yaJI 重开：边界换章的意图相对发出它那一刻的章号。截图要 await，其间
    // 文档内换章（无缝晋升 → _onSeamlessChapterActivated 同步换掉 _currentChapter）一旦
    // 落地，这次意图描述的边界已经不存在，再从新章号跨一章就是跳两章。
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
    // 导航真的开始时 _beginNavigation 已把 _readerContentReady 置 false（同步，早于
    // 本行）；仍为 true 就说明这次跨章被 _handlePageTurnLimit 内部守卫吃掉，快照没有
    // 消费者，必须就地丢弃。
    _discardIdleChapterTransitionSnapshot();
  }

  Future<void> _onBodyPointerSeek(ReaderPointerSeek event) async {
    final int button = event.button;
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
      if (_audiobook.controller == null) return;
      await _seekToClickedSentence(event.x, event.y);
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
      surface: ShortcutSurface.reader,
    );
    if (action == null) return;
    _executeShortcutAction(action);
  }
}
