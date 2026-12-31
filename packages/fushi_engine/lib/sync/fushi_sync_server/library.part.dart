part of '../fushi_sync_server.dart';

/// 库 REST 域（B3 按域拆出）：资产 id 穿越闸门、资产包下载、词典 / 书 / 本地音频 / 有声书清单与下载。
/// 视频在 video.part.dart；方法逐字搬自 FushiSyncServer。
extension _FushiSyncServerLibrary on FushiSyncServer {
  /// HBK-AUDIT-012 路径穿越闸门：资产名绝不能含路径分隔符或 `..`，否则能逃出 host
  /// 的资产根目录（DELETE 最危险）。合法返回 null；非法直接返回要回给客户端的响应。
  ///
  /// 此前这段判断在四个域 + 三个 position/progress 子路由里逐字重复了 7 遍。安全闸门
  /// 靠复制粘贴维持，抄漏一处就是真漏洞——收敛成一处后新端点只能显式调用它。
  ///
  /// 注意：视频域**不用**本闸门——视频 id 形如 `video/xxx`，合法地含 `/`，它有自己的
  /// `_extractVideoId` 校验。不要把视频接进来。
  ///
  /// [address] 是规范化路径里的地址段（[LibraryItemAddress]），过闸后用
  /// [LibraryItemAddress.idOf] 取名字。字面写法照旧不许有分隔符；不透明标识里的名字可以有
  /// （`12/12 第一卷`），但含 `..` 段的一样拒：名字只查库，这一道是纵深防御。
  shelf.Response? _rejectUnsafeAssetId(String address, String label) {
    if (address.isEmpty) return shelf.Response.notFound('Missing $label');
    final bool unsafe = LibraryItemAddress.isOpaque(address)
        ? hasParentSegment(LibraryItemAddress.idOf(address))
        : address.contains('/') || _isTraversalId(address);
    return unsafe ? shelf.Response.forbidden('Invalid $label') : null;
  }

  /// 「按名字取 / 存 / 删一个资产包」端点的共同骨架：词典 / 书 / 本地音频 / 有声书
  /// 四个域在这一层**逐字相同**，只差叫什么名字、临时文件用什么扩展名、调 service
  /// 的哪三个方法。
  ///
  /// 此前是四份约 60 行的复制粘贴（TODO-2120），加一个新媒体域就要再抄一遍——而这
  /// 段代码里含导出缓存 + ETag/Range 续传、上传临时目录的必清理、IOSink 的双重关闭
  /// 保护，抄漏任何一处都是真事故（泄漏临时目录 / 续传验证器失效 / socket 不回收）。
  ///
  /// [id] 必须已经过 [_rejectUnsafeAssetId]。
  ///
  /// [vetoPush]（可选）：PUT 落盘前的删除墓碑闸门（反馈 Et3pmRzo0k，见
  /// [_peerPushVetoed]）。返回 true → 409，body 照读照丢（让推送方干净地收到状态码，
  /// 而不是半途被断开的连接），不导入，host 墓碑原样保留。
  ///
  /// [refuseUploaded]（可选）：body 落到临时文件之后、导入之前按**内容**拒收（本 host 没装能收这种
  /// 内容的模块）。返回非 null 即原样回给对端，不导入。
  Future<shelf.Response> _serveAssetPackage(
    shelf.Request request,
    String method, {
    required String id,
    required String cacheKind,
    required String notFoundMessage,
    required String tempPrefix,
    required String tempExtension,
    required Future<File> Function() export,
    required Future<void> Function(File tmp) import,
    required Future<void> Function() delete,
    Future<bool> Function()? vetoPush,
    Future<shelf.Response?> Function(File tmp)? refuseUploaded,
    Future<String?> Function()? contentVersion,
  }) async {
    switch (method) {
      case 'GET':
        return _serveExportedPackage(
          request,
          id: id,
          cacheKind: cacheKind,
          notFoundMessage: notFoundMessage,
          export: export,
          contentVersion: contentVersion,
        );

      case 'PUT':
        if (vetoPush != null && await vetoPush()) {
          return _peerPushVetoedResponse(request);
        }
        final Directory tmpDir = await createScratchTemp(tempPrefix);
        // 临时目录已按本次请求独占，落盘用固定安全文件名、不把原始 URL id 拼进路径：
        // 原始书名/词典名可含 Windows 非法字符（`?` `:` `*` `"` `<` `>` `|`）、保留设备名
        // 或超长路径；逻辑身份通过参数显式透传给各域导入器（与 video.part.dart 同契约）。
        final File tmp = File(p.join(tmpDir.path, 'upload$tempExtension'));
        final IOSink sink = tmp.openWrite();
        // 提前挂上错误监听：文件打开或流写入失败时 `sink.done` 会异步 reject，未挂监听
        // 会把同一错误额外漏进 Zone.handleUncaughtError；`await sink.close()` 仍照常抛给 catch。
        unawaited(sink.done.catchError((Object _, StackTrace _) {}));
        try {
          await sink.addStream(request.read());
          await sink.close();
          final shelf.Response? refused = await refuseUploaded?.call(tmp);
          if (refused != null) return refused;
          await import(tmp);
          // 导入后的内容版本回给推送方（[kAssetContentRevisionHeader]）：它据此当场记下
          // 两端对齐，不必再拉一次清单。算不出（没装版本能力 / 查无此项）就不回。
          final String? revision = await contentVersion?.call();
          return shelf.Response(
            200,
            headers: <String, String>{
              if (revision != null && revision.isNotEmpty)
                kAssetContentRevisionHeader: revision,
            },
          );
        } catch (e) {
          try {
            await sink.close();
          } catch (_) {
            // best-effort
          }
          // 拒绝安装、原来那份没动（BUG-6374）：给推送方可判别的状态码，不当成导入失败。
          return switch (e) {
            AudiobookInUseException() => shelf.Response(423, body: '$e'),
            AudiobookChangedException() => shelf.Response(412, body: '$e'),
            AudiobookReuseMissingException() => shelf.Response(
              kAudiobookReuseMissingStatus,
              body: '$e',
            ),
            // 包本身不合格（资源名越界、包里的书不是 URL 上那本）：错在请求，不是 host 故障。
            FormatException() => shelf.Response(400, body: 'Bad package: $e'),
            _ => shelf.Response(500, body: 'Import failed: $e'),
          };
        } finally {
          try {
            await tmpDir.delete(recursive: true);
          } catch (_) {
            // best-effort
          }
        }

      case 'DELETE':
        try {
          await PeerDeleteOperation.receive(
            request.headers[PeerDeleteOperation.header],
            delete,
          );
        } on ArgumentError {
          return shelf.Response.forbidden('Invalid item address');
        }
        return shelf.Response(204);

      default:
        return shelf.Response(405);
    }
  }

  /// 发一份现打的包：[_serveAssetPackage] 的 GET，与有声书增量包的下载共用。
  Future<shelf.Response> _serveExportedPackage(
    shelf.Request request, {
    required String id,
    required String cacheKind,
    required String notFoundMessage,
    required Future<File> Function() export,
    Future<String?> Function()? contentVersion,
  }) async {
    // 经导出缓存 + Range/If-Range：TTL 内的续传钉在同一份字节上（ETag 作验证器）；
    // 旧 client 不发 Range 收到 200 全量，行为不变。扩展名保留 → Content-Type
    // 仍由 _guessContentType 按扩展名判定。
    // `?fresh=1`：client 显式「重新下载」——host 上的内容刚改过（重新转录 /
    // 换字幕），TTL 内的旧导出不能再当成新的发出去。普通下载 / 续传不带它，
    // 照旧钉在同一份字节上。
    final ExportPackageCache exportCache = _exportCache.value;
    if (request.url.queryParameters['fresh'] == '1') {
      await exportCache.invalidate(cacheKind, id);
    }
    // [contentVersion]（可选）：这一项此刻的内容版本，缓存只在同版本时命中
    // （[ExportPackageCache] 类注释「内容版本」）。host 上内容一换，下一次普通
    // 下载就拿到新包；正在传的旧包照常发完，它的续传因 ETag 不匹配收 200 新包。
    File file;
    try {
      final String? version = await contentVersion?.call();
      file = await exportCache.obtain(cacheKind, id, export, version: version);
    } on StateError {
      return shelf.Response.notFound(notFoundMessage);
    } on ArgumentError {
      // 这个域的键不可能长这样（服务层拒收）：是请求的问题，不是 host 故障。
      return shelf.Response.forbidden('Invalid item address');
    }
    final String etag;
    try {
      etag = await ExportPackageCache.etagFor(file);
    } on FileSystemException {
      return shelf.Response.notFound(notFoundMessage);
    }
    final shelf.Response served = await serveFileWithRange(
      file,
      request,
      etag: etag,
      reprDigest: exportCache.reprDigestFor(file),
    );
    // 流式发送期间每出一块就给缓存续期（滑动 TTL）：长传输断在第 20 分钟时，
    // 续传仍命中同一份字节，而不是撞上过期重导出从 0 重来（Sn4fYseBt4）。
    return served.change(
      body: served.read().map((List<int> chunk) {
        exportCache.markUsed(cacheKind, id);
        return chunk;
      }),
    );
  }

  /// 对端推送是否被 host 的同步删除墓碑否决（反馈 Et3pmRzo0k）。
  ///
  /// 对端「本端有 ∧ host 无」就推，而 host「无」可能正是某台设备「从所有设备删除」的
  /// 结果；host 入库路径会把重新入库当新的加入意图、清掉墓碑，于是一次推送就静默撤销
  /// 了那次删除。这里在导入前把关：推送方经 [kPeerPushPresentSinceHeader] 报来的本端
  /// 存在起始时刻晚于删除才放行（删后重新加入），早于或缺失（旧版 client）一律拒收。
  ///
  /// host 没装 [PeerPushDeletionGate] 模块（测试 fake）→ 不把关，行为与旧版一致。
  Future<bool> _peerPushVetoed(
    shelf.Request request, {
    required List<SyncTombstoneKind> kinds,
    required String itemKey,
  }) async {
    final PeerPushDeletionGate? svc =
        _libraryModules?.peerPushDeletionGate.valueOrNull;
    if (svc == null) return false;
    final int? presentSinceAt = int.tryParse(
      _interconnectHeaderValue(request, kPeerPushPresentSinceHeader) ?? '',
    );
    return svc.vetoesPeerPush(
      kinds: kinds,
      itemKey: itemKey,
      presentSinceAt: presentSinceAt,
    );
  }

  /// [_peerPushVetoed] 否决后的响应：先把 body 读完丢掉再回 409。不读就回，推送方
  /// 还在 `addStream` 时连接被关，看到的是 socket 错误而不是这条可读的拒收原因。
  Future<shelf.Response> _peerPushVetoedResponse(shelf.Request request) async {
    await request.read().drain<void>();
    return shelf.Response(
      409,
      body: 'Deleted on all devices; push rejected to keep the deletion',
    );
  }

  Future<shelf.Response> _handleLibraryDictionaries(
    shelf.Request request,
    String method,
    String reqPath,
    FushiLibraryHostService svc,
  ) async {
    if (reqPath == '/api/library/dictionaries') {
      if (method != 'GET') return shelf.Response(405);
      final List<RemoteDictionaryInfo> list = await svc.listDictionaries();
      return shelf.Response.ok(
        jsonEncode(<Map<String, Object?>>[
          for (final RemoteDictionaryInfo d in list) d.toJson(),
        ]),
        headers: <String, String>{'Content-Type': 'application/json'},
      );
    }

    // reqPath 已在 _handleRequest 经 Uri.decodeFull 解码，此处无需再解码。
    // 原先的 Uri.decodeComponent 调用会对已解码的 CJK 字符再次解析，
    // 导致 "Illegal percent encoding in URI"（Dart 不接受非 ASCII 作为
    // decodeComponent 输入）。直接 substring 即可得到正确的词典名。
    final String name = reqPath.substring('/api/library/dictionaries/'.length);
    // HBK-AUDIT-012 路径穿越闸门（收敛到 _rejectUnsafeAssetId），覆盖下面三个方法。
    final shelf.Response? unsafe = _rejectUnsafeAssetId(
      name,
      'dictionary name',
    );
    if (unsafe != null) return unsafe;

    return _serveAssetPackage(
      request,
      method,
      id: name,
      cacheKind: 'dict',
      notFoundMessage: 'Dictionary not found',
      tempPrefix: 'fushi_dict_in',
      tempExtension: '.fushidict',
      export: () => svc.exportDictionary(name),
      import: svc.importDictionary,
      delete: () => svc.deleteDictionary(name),
    );
  }

  /// `GET` [kBookProgressBatchPath]：host 全部书的阅读进度一次下发（反馈
  /// kM-Gb_Xnu-）。body 是 `{bookKey: RemoteBookProgress.toJson()}`；没有进度的书
  /// 不出现（与逐本端点回 empty 同义）。host 不实现 [BookProgressBatchHost] → 404，
  /// client 回落逐本 GET。只读：写入仍走逐本 `PUT /books/<bookKey>/progress`。
  Future<shelf.Response> _handleLibraryBookProgressBatch(
    String method,
    BookProgressBatchHost svc,
  ) async {
    if (method != 'GET') return shelf.Response(405);
    final Map<String, RemoteBookProgress> all = await svc.getAllBookProgress();
    return shelf.Response.ok(
      jsonEncode(<String, Object?>{
        for (final MapEntry<String, RemoteBookProgress> e in all.entries)
          e.key: e.value.toJson(),
      }),
      // bookKey 含 CJK：charset 必带（同 _handleLibraryAggregate）。
      headers: <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        ..._liveWriteHeaders(),
      },
    );
  }

  /// `GET` [kProgressOnlyPositionsPath]`?kind=audiobook|video`：host 上这一种的全部
  /// progress-only 播放位置记录（[ProgressOnlyHost]）。没装这个模块由端点表回「没装」的 404；
  /// `kind` 缺失或不认识 → 400。只读：写入走各条目自己的位置 `PUT`。
  Future<shelf.Response> _handleProgressOnlyPositions(
    shelf.Request request,
    ProgressOnlyHost host,
  ) async {
    final ProgressOnlyPositionKind? kind = ProgressOnlyPositionKind.fromWire(
      request.url.queryParameters['kind'],
    );
    if (kind == null) return shelf.Response(400, body: 'Unknown kind');
    final Map<String, ({int positionMs, int updatedAtMs})> all = await host
        .getProgressOnlyPositions(kind);
    return shelf.Response.ok(
      jsonEncode(<String, Object?>{
        kProgressOnlyPositionsKey: <String, Object?>{
          for (final MapEntry<String, ({int positionMs, int updatedAtMs})> e
              in all.entries)
            e.key: <String, Object?>{
              'positionMs': e.value.positionMs,
              'positionUpdatedAtMs': e.value.updatedAtMs,
            },
        },
      }),
      headers: <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        ..._liveWriteHeaders(),
      },
    );
  }

  /// progress-only 记录模块（[ProgressOnlyHost]）；没装回 null。
  ProgressOnlyHost? get _progressOnly =>
      _libraryModules?.progressOnly.valueOrNull;

  /// live 位置写入的回执 / 前置条件模块（BUG-4431）；没装回 null。
  LivePositionWriteHost? get _livePositionWrite =>
      _libraryModules?.livePositionWrite.valueOrNull;

  /// 装了 [LivePositionWriteHost] 模块的 host 在 live 位置端点响应上加的能力宣告头
  /// （BUG-4431）；没装的 host 不加，client 据此走兼容层。
  Map<String, String> _liveWriteHeaders() => _livePositionWrite != null
      ? const <String, String>{kLiveWriteHeader: '1'}
      : const <String, String>{};

  /// live 写入 `PUT` 的回执响应（BUG-4431）：前置条件不符回 409，其余 200；体是
  /// 回执 JSON，带 [kLiveWriteHeader]。
  shelf.Response _liveWriteResponse(
    LiveWriteResult result,
    Map<String, Object?> body,
  ) => shelf.Response(
    result == LiveWriteResult.preconditionFailed ? 409 : 200,
    body: jsonEncode(body),
    headers: const <String, String>{
      'Content-Type': 'application/json',
      kLiveWriteHeader: '1',
    },
  );

  Future<shelf.Response> _handleLibraryBooks(
    shelf.Request request,
    String method,
    String reqPath,
    FushiLibraryHostService svc,
  ) async {
    if (reqPath == '/api/library/books') {
      if (method != 'GET') return shelf.Response(405);
      final List<RemoteBookInfo> list = await svc.listBooks();
      return shelf.Response.ok(
        jsonEncode(<Map<String, Object?>>[
          for (final RemoteBookInfo b in list)
            _remoteBookJsonForRequest(b, request),
        ]),
        headers: <String, String>{'Content-Type': 'application/json'},
      );
    }

    // reqPath 已在 _handleRequest 经 Uri.decodeFull 解码，此处无需再解码。
    const String bookPrefix = '/api/library/books/';
    const String coverSuffix = '/cover';
    if (reqPath.startsWith(bookPrefix) && reqPath.endsWith(coverSuffix)) {
      if (method != 'GET') return shelf.Response(405);
      final String coverAddress = reqPath.substring(
        bookPrefix.length,
        reqPath.length - coverSuffix.length,
      );
      final shelf.Response? unsafeCoverBookId = _rejectUnsafeAssetId(
        coverAddress,
        'book title',
      );
      if (unsafeCoverBookId != null) return unsafeCoverBookId;
      final File? cover = await _resolveBookCover(
        svc,
        LibraryItemAddress.idOf(coverAddress),
      );
      if (cover == null) return shelf.Response.notFound('Book cover not found');
      return serveFileWithRange(cover, request);
    }

    // GET/PUT /api/library/books/<bookKey>/progress — 跨设备阅读进度（TODO-767）。
    // GET 让 client 拉取 host 真相源进度；PUT 让 client 上报本端进度（host 取较新者）。
    // 与 video /position 分支对称，但落 host 自己的 reader_positions DB（非 prefs）。
    const String progressSuffix = '/progress';
    if (reqPath.startsWith(bookPrefix) && reqPath.endsWith(progressSuffix)) {
      final String progressAddress = reqPath.substring(
        bookPrefix.length,
        reqPath.length - progressSuffix.length,
      );
      final shelf.Response? unsafeProgressBookKey = _rejectUnsafeAssetId(
        progressAddress,
        'book key',
      );
      if (unsafeProgressBookKey != null) return unsafeProgressBookKey;
      final String progressBookKey = LibraryItemAddress.idOf(progressAddress);
      switch (method) {
        case 'GET':
          final RemoteBookProgress progress = await svc.getBookProgress(
            progressBookKey,
          );
          return shelf.Response.ok(
            jsonEncode(progress.toJson()),
            headers: <String, String>{
              'Content-Type': 'application/json',
              ..._liveWriteHeaders(),
            },
          );
        case 'PUT':
          final String body = await readBoundedBodyString(request);
          Map<String, dynamic> json;
          try {
            json = jsonDecode(body) as Map<String, dynamic>;
          } catch (_) {
            return shelf.Response(400, body: 'Invalid JSON');
          }
          final RemoteBookProgress incoming = RemoteBookProgress.fromJson(
            json.cast<String, Object?>(),
          );
          // BUG-4431：实现 [LivePositionWriteHost] 的 host 回结果回执、接受可选前置
          // 条件（不符 → 409 不写）并宣告 [kLiveWriteHeader]；否则照旧 200 空体。
          final LivePositionWriteHost? liveHost = _livePositionWrite;
          if (liveHost == null) {
            await svc.putBookProgress(progressBookKey, incoming);
            return shelf.Response(200);
          }
          final List<BookProgressBaseline>? expected;
          final bool createProgressOnly;
          try {
            expected = parseLiveExpectedBookProgress(
              json[kLiveExpectedBookProgressKey],
            );
            createProgressOnly = parseLiveCreateProgressOnly(
              json[kLiveCreateProgressOnlyKey],
            );
          } on FormatException catch (e) {
            return shelf.Response(400, body: e.message);
          }
          final LiveBookProgressWriteOutcome outcome = await liveHost
              .putBookProgressChecked(
                progressBookKey,
                incoming,
                expected: expected,
                createProgressOnly: createProgressOnly,
              );
          return _liveWriteResponse(outcome.result, outcome.toJson());
        default:
          return shelf.Response(405);
      }
    }

    final String address = reqPath.substring(bookPrefix.length);
    final shelf.Response? unsafe = _rejectUnsafeAssetId(address, 'book title');
    if (unsafe != null) return unsafe;
    final String bookId = LibraryItemAddress.idOf(address);

    final PdfBookImportHost? pdfBooks = _libraryModules?.pdfBooks.valueOrNull;
    // 注：`.epub` 扩展名保留 → Content-Type 仍是 application/epub+zip
    // （见 _guessContentType）。
    return _serveAssetPackage(
      request,
      method,
      id: bookId,
      cacheKind: 'book',
      notFoundMessage: 'Book not found',
      tempPrefix: 'fushi_book_in',
      tempExtension: '.epub',
      export: () => svc.exportBook(bookId),
      // BUG-1503：body 是裸 .epub，推送方用户改的书名走 header 随行（视频推送的
      // [kVideoTitleHeader] 同一先例）。旧 client 不发 → 两参 null/0 → 与
      // 原来的 `svc.importBook` tear-off 逐字同行为，故不必动
      // [_serveAssetPackage] 的四域共用签名。
      // 反馈 Jq1_ujHa4t：PDF 原件与 EPUB / 漫画包同端点推来，按内容嗅探分流（tmp 文件名恒
      // `<URL 书名>.epub`，扩展名不可信）。PDF 归 `pdfBooks` 模块收；本 host 没装这个模块（装配
      // 没接 PDF 导入器）就在这里拒收——能力位也没宣称，新 client 不会推，走到这里只能是协议外
      // 的调用。
      refuseUploaded: (File bookFile) async =>
          pdfBooks == null && await isPdfFile(bookFile)
          ? shelf.Response(415, body: 'This host cannot import PDF books')
          : null,
      import: (File bookFile) async {
        final String? displayTitle = _decodeHeaderValue(
          request,
          kBookDisplayTitleHeader,
        );
        final int displayTitleAt =
            int.tryParse(
              _interconnectHeaderValue(request, kBookDisplayTitleAtHeader) ??
                  '',
            ) ??
            0;
        if (pdfBooks != null && await isPdfFile(bookFile)) {
          // 标题 = URL 原始书名（不从临时文件名反推），host 端 bookKey 由它派生，与 EPUB / 漫画包同口径。
          return pdfBooks.importPdfBook(
            bookFile,
            title: bookId,
            displayTitle: displayTitle,
            displayTitleAt: displayTitleAt,
          );
        }
        return svc.importBook(
          bookFile,
          title: bookId,
          displayTitle: displayTitle,
          displayTitleAt: displayTitleAt,
        );
      },
      delete: () => svc.deleteBook(bookId),
      // host 对推来的书按 `sanitizeTtuFilename(<URL 书名>)` 派生 bookKey（tmp 文件名即
      // URL 书名，EpubImporter / 漫画包导入同此），墓碑也按这个键记。
      vetoPush: () => _peerPushVetoed(
        request,
        kinds: const <SyncTombstoneKind>[SyncTombstoneKind.book],
        itemKey: sanitizeTtuFilename(bookId),
      ),
    );
  }

  Map<String, Object?> _remoteBookJsonForRequest(
    RemoteBookInfo book,
    shelf.Request request,
  ) {
    final Map<String, Object?> json = book.toJson()
      ..remove('coverUrl')
      ..remove('hasCover');
    // coverPath 由 host 服务出清单时已按「磁盘上真存在」解析好（见
    // [RemoteBookInfo.coverPath]），这里不再逐本同步 stat：清单端点每本书一次
    // existsSync，封面在网络盘上时整份清单会冻结 host 所在 isolate（BUG-3756）。
    // 清单之后被删掉的封面由封面端点自己 async 判 404。
    if (book.coverPath?.isNotEmpty ?? false) {
      json['hasCover'] = true;
      json['coverUrl'] = request.requestedUri
          .replace(
            pathSegments: <String>[
              'api',
              'library',
              'books',
              LibraryItemAddress.segmentText(book.downloadId),
              'cover',
            ],
            queryParameters: <String, String>{},
          )
          .toString();
    }
    return json;
  }

  Future<File?> _resolveBookCover(
    FushiLibraryHostService service,
    String bookId,
  ) async {
    // 单行直查（bookCoverPath 按 bookKey 优先、title 兜底），不再每张封面重跑
    // 整份 listBooks()（逐书标签/有声书/合集重活），与 [_resolveVideoCover] 对称。
    return await _coverFile(await service.bookCoverPath(bookId));
  }

  /// 互联漫画源：页表 + 按页取图（**只读**，GET only）。
  ///
  /// 两条路径都在 `/api/library/manga/<bookKey>/` 下：
  /// * `…/manifest` → [RemoteMangaManifest]（一本 = 一卷 = 一章的页表）
  /// * `…/pages/<index>` → 该页图字节（`serveFileWithRange`，与封面 / 视频同款）
  ///
  /// 与书域 `/api/library/books/<id>` 的整卷 zip 下载**并存不重叠**：那条是「把这本
  /// 搬过来」，这条是「我在你那儿翻页」。老 host 没有本路径 → 404，新 client 据此
  /// 显示「对端版本过低」，不会退化成静默空列表。
  ///
  /// 鉴权：端点表上的常规 Basic 门（与词典 / 书 / 封面同门槛），**没有**视频
  /// `…/stream?token=` 那种豁免——页图由 client 自己的 HTTP 栈按序取，不经外部播放器，
  /// 不需要可外泄的短时 token。
  Future<shelf.Response> _handleLibraryManga(
    shelf.Request request,
    String method,
    String reqPath,
    // 能力协商（host 是不是 [MangaLibraryHost]）与 `/api/capabilities` 的 `manga` 位读同一份功能声明
    // （host_routes.part 的 `manga`）。
    MangaLibraryHost svc,
  ) async {
    if (method != 'GET') return shelf.Response(405);

    const String prefix = '/api/library/manga/';
    final String rest = reqPath.substring(prefix.length);
    const String manifestSuffix = '/manifest';
    const String pagesMarker = '/pages/';
    const String chaptersMarker = '/chapters/';
    // 客户端以为这一页是谁（HBK-AUDIT-205）：host 在同一份页表上核对，对不上回 409。
    final String? expectedKeyDigest =
        switch (request.url.queryParameters[kMangaPageKeyQuery]) {
          final String digest when digest.isNotEmpty => digest,
          _ => null,
        };

    // 章节式在线漫画（BUG-2474）：`<bookKey>/chapters/<digest>/manifest` 与
    // `<bookKey>/chapters/<digest>/pages/<i>`。digest 是 24 位十六进制目录名，形状
    // 校验在 host 服务里（`ArgumentError` → 403），这里只切路径段。
    final int chapterAt = rest.indexOf(chaptersMarker);
    if (chapterAt > 0) {
      final String bookKey = rest.substring(0, chapterAt);
      final shelf.Response? unsafe = _rejectUnsafeAssetId(bookKey, 'book key');
      if (unsafe != null) return unsafe;
      final String tail = rest.substring(chapterAt + chaptersMarker.length);
      if (tail.endsWith(manifestSuffix)) {
        final String digest = tail.substring(
          0,
          tail.length - manifestSuffix.length,
        );
        try {
          final RemoteMangaManifest manifest = await svc.mangaChapterManifest(
            bookKey,
            digest,
          );
          return shelf.Response.ok(
            jsonEncode(manifest.toJson()),
            headers: <String, String>{'Content-Type': 'application/json'},
          );
        } on StateError {
          return shelf.Response.notFound('Manga chapter not found');
        } on ArgumentError {
          return shelf.Response.forbidden('Invalid chapter digest');
        }
      }
      final int pageAt = tail.indexOf(pagesMarker);
      if (pageAt > 0) {
        final String digest = tail.substring(0, pageAt);
        final int? index = int.tryParse(
          tail.substring(pageAt + pagesMarker.length),
        );
        if (index == null) return shelf.Response.notFound('Missing page index');
        try {
          final File page = await svc.mangaChapterPageFile(
            bookKey,
            digest,
            index,
            expectedKeyDigest: expectedKeyDigest,
          );
          return await serveFileWithRange(page, request);
        } on MangaPageChanged catch (error) {
          return shelf.Response(409, body: error.message);
        } on StateError {
          return shelf.Response.notFound('Manga chapter page not found');
        } on ArgumentError {
          return shelf.Response.forbidden('Invalid chapter digest');
        }
      }
      return shelf.Response.notFound('Unknown manga chapter route');
    }

    if (rest.endsWith(manifestSuffix)) {
      final String bookKey = rest.substring(
        0,
        rest.length - manifestSuffix.length,
      );
      final shelf.Response? unsafe = _rejectUnsafeAssetId(bookKey, 'book key');
      if (unsafe != null) return unsafe;
      try {
        final RemoteMangaManifest manifest = await svc.mangaManifest(bookKey);
        return shelf.Response.ok(
          jsonEncode(manifest.toJson()),
          headers: <String, String>{'Content-Type': 'application/json'},
        );
      } on StateError {
        return shelf.Response.notFound('Manga not found');
      } on ArgumentError {
        return shelf.Response.forbidden('Invalid book key');
      }
    }

    final int marker = rest.indexOf(pagesMarker);
    if (marker > 0) {
      final String bookKey = rest.substring(0, marker);
      final shelf.Response? unsafe = _rejectUnsafeAssetId(bookKey, 'book key');
      if (unsafe != null) return unsafe;
      final int? index = int.tryParse(
        rest.substring(marker + pagesMarker.length),
      );
      if (index == null) return shelf.Response.notFound('Missing page index');
      try {
        final File page = await svc.mangaPageFile(
          bookKey,
          index,
          expectedKeyDigest: expectedKeyDigest,
        );
        return await serveFileWithRange(page, request);
      } on MangaPageChanged catch (error) {
        return shelf.Response(409, body: error.message);
      } on StateError {
        return shelf.Response.notFound('Manga page not found');
      } on ArgumentError {
        return shelf.Response.forbidden('Invalid book key');
      }
    }

    return shelf.Response.notFound('Unknown manga route');
  }

  Future<shelf.Response> _handleLibraryLocalAudio(
    shelf.Request request,
    String method,
    String reqPath,
    FushiLibraryHostService svc,
  ) async {
    if (reqPath == '/api/library/localaudio') {
      if (method != 'GET') return shelf.Response(405);
      final List<RemoteLocalAudioInfo> list = await svc.listLocalAudio();
      return shelf.Response.ok(
        jsonEncode(<Map<String, Object?>>[
          for (final RemoteLocalAudioInfo a in list) a.toJson(),
        ]),
        headers: <String, String>{'Content-Type': 'application/json'},
      );
    }

    // reqPath 已在 _handleRequest 经 Uri.decodeFull 解码，此处无需再解码。
    final String address = reqPath.substring('/api/library/localaudio/'.length);
    final shelf.Response? unsafe = _rejectUnsafeAssetId(address, 'displayName');
    if (unsafe != null) return unsafe;
    final String displayName = LibraryItemAddress.idOf(address);

    return _serveAssetPackage(
      request,
      method,
      id: displayName,
      cacheKind: 'localaudio',
      notFoundMessage: 'Local audio not found',
      tempPrefix: 'fushi_localaudio_in',
      tempExtension: '.localaudio',
      export: () => svc.exportLocalAudio(displayName),
      import: svc.importLocalAudio,
      delete: () => svc.deleteLocalAudio(displayName),
    );
  }

  Future<shelf.Response> _handleLibraryAudiobooks(
    shelf.Request request,
    String method,
    String reqPath,
    FushiLibraryHostService svc,
  ) async {
    if (reqPath == '/api/library/audiobooks') {
      if (method != 'GET') return shelf.Response(405);
      final List<RemoteAudiobookInfo> list = await svc.listAudiobooks();
      return shelf.Response.ok(
        jsonEncode(<Map<String, Object?>>[
          for (final RemoteAudiobookInfo ab in list) ab.toJson(),
        ]),
        headers: <String, String>{'Content-Type': 'application/json'},
      );
    }

    // reqPath 已在 _handleRequest 经 Uri.decodeFull 解码，此处无需再解码。
    // GET/PUT /api/library/audiobooks/<bookKey>/position — 跨设备有声书播放断点
    // (BUG-471)。GET 让 client 拉取 host 真相源进度；PUT 让 client 上报本端进度
    // (host 取较新者)。与 video /position 分支对称。必须在下面的整包 bookKey 提取
    // 之前匹配，否则 `<key>/position` 会被当成含 `/` 的非法 bookKey 拒绝。
    const String audiobookPrefix = '/api/library/audiobooks/';
    const String positionSuffix = '/position';
    if (reqPath.startsWith(audiobookPrefix) &&
        reqPath.endsWith(positionSuffix)) {
      final String positionBookKey = reqPath.substring(
        audiobookPrefix.length,
        reqPath.length - positionSuffix.length,
      );
      final shelf.Response? unsafePositionBookKey = _rejectUnsafeAssetId(
        positionBookKey,
        'bookKey',
      );
      if (unsafePositionBookKey != null) return unsafePositionBookKey;
      // 先确认该有声书在 host DB 真实存在，防任意 key 写脏 prefs；与视频 position
      // 先 resolveVideoFile 同语义。BUG-471a：改用廉价的 audiobookExists（单次 DB
      // 查询）替代旧的 exportAudiobook 打包探测——旧实现每次 GET/PUT position 都把整
      // 本有声书音频/字幕/封面打成 .fushiaudio 临时文件再删，live sweep 对每本共享
      // 有声书每轮触发一次造成大量无谓 zip I/O + CPU。
      //
      // 例外（progress-only 记录，[ProgressOnlyHost]）：host 没有这本有声书时断点读写
      // 交给记录——GET 有记录就回记录、没有照旧 404；PUT 交给
      // [LivePositionWriteHost.putAudiobookPositionChecked]，由它按「已有照常更新 /
      // 带 createProgressOnly 才新建 / 否则 missing」回执（与视频 /position 同口径）。
      final bool exists;
      try {
        exists = await svc.audiobookExists(positionBookKey);
      } on ArgumentError {
        return shelf.Response.forbidden('Invalid bookKey');
      }
      // 记录读写要两个模块都装着：读走 [ProgressOnlyHost]，写走 [LivePositionWriteHost]。
      final ProgressOnlyHost? progressOnly = _livePositionWrite == null
          ? null
          : _progressOnly;
      if (!exists && progressOnly == null) {
        return shelf.Response.notFound('Audiobook not found');
      }
      switch (method) {
        case 'GET':
          final ({int positionMs, int updatedAtMs})? p = exists
              ? await svc.getAudiobookPosition(positionBookKey)
              : await progressOnly!.getProgressOnlyPosition(
                  ProgressOnlyPositionKind.audiobook,
                  positionBookKey,
                );
          if (p == null) return shelf.Response.notFound('Audiobook not found');
          return shelf.Response.ok(
            jsonEncode(<String, Object?>{
              'positionMs': p.positionMs,
              'positionUpdatedAtMs': p.updatedAtMs,
            }),
            headers: <String, String>{
              'Content-Type': 'application/json',
              ..._liveWriteHeaders(),
            },
          );
        case 'PUT':
          final String body = await readBoundedBodyString(request);
          Map<String, dynamic> json;
          try {
            json = jsonDecode(body) as Map<String, dynamic>;
          } catch (_) {
            return shelf.Response(400, body: 'Invalid JSON');
          }
          final int posMs = (json['positionMs'] as num?)?.toInt() ?? 0;
          final int updatedAtMs =
              (json['positionUpdatedAtMs'] as num?)?.toInt() ?? 0;
          // BUG-4431：回执 + 可选前置条件（见书进度 PUT 同段注释）。
          final LivePositionWriteHost? liveHost = _livePositionWrite;
          if (liveHost == null) {
            await svc.putAudiobookPosition(positionBookKey, posMs, updatedAtMs);
            return shelf.Response(200);
          }
          final List<int>? expected;
          final bool createProgressOnly;
          try {
            expected = parseLiveExpectedPositionsMs(
              json[kLiveExpectedPositionsKey],
            );
            createProgressOnly = parseLiveCreateProgressOnly(
              json[kLiveCreateProgressOnlyKey],
            );
          } on FormatException catch (e) {
            return shelf.Response(400, body: e.message);
          }
          final LivePositionWriteOutcome outcome = await liveHost
              .putAudiobookPositionChecked(
                positionBookKey,
                posMs,
                updatedAtMs,
                expectedPositionsMs: expected,
                createProgressOnly: createProgressOnly,
              );
          return _liveWriteResponse(outcome.result, outcome.toJson());
        default:
          return shelf.Response(405);
      }
    }

    // GET/PUT /api/library/audiobooks/<identity>/delay — 有声书调轴跨设备同步
    // （互联完整支持批次；与视频 /delay、上面的 /position 分支对称）。同样必须在
    // 整包 bookKey 提取之前匹配。老 host 无此分支 → 404，client best-effort 降级。
    const String delaySuffix = '/delay';
    if (reqPath.startsWith(audiobookPrefix) && reqPath.endsWith(delaySuffix)) {
      final String delayIdentity = reqPath.substring(
        audiobookPrefix.length,
        reqPath.length - delaySuffix.length,
      );
      final shelf.Response? unsafeDelayIdentity = _rejectUnsafeAssetId(
        delayIdentity,
        'bookKey',
      );
      if (unsafeDelayIdentity != null) return unsafeDelayIdentity;
      final AudiobookDelayHost? delayHost = _features.audiobookDelay.resolve();
      if (delayHost == null) return _features.audiobookDelay.notInstalled;
      try {
        if (!await svc.audiobookExists(delayIdentity)) {
          return shelf.Response.notFound('Audiobook not found');
        }
      } on ArgumentError {
        return shelf.Response.forbidden('Invalid bookKey');
      }
      switch (method) {
        case 'GET':
          final ({int delayMs, int updatedAtMs}) d = await delayHost
              .getAudiobookDelay(delayIdentity);
          return jsonResponse(<String, dynamic>{
            'delayMs': d.delayMs,
            'delayUpdatedAtMs': d.updatedAtMs,
          });
        case 'PUT':
          final String body = await readBoundedBodyString(request);
          Map<String, dynamic> json;
          try {
            json = jsonDecode(body) as Map<String, dynamic>;
          } catch (_) {
            return shelf.Response(400, body: 'Invalid JSON');
          }
          final int delayMs = (json['delayMs'] as num?)?.toInt() ?? 0;
          final int updatedAtMs =
              (json['delayUpdatedAtMs'] as num?)?.toInt() ?? 0;
          await delayHost.putAudiobookDelay(
            delayIdentity,
            delayMs,
            updatedAtMs,
          );
          return shelf.Response(200);
        default:
          return shelf.Response(405);
      }
    }

    // GET /api/library/audiobooks/<identity>/subtitles — 只打字幕侧（对齐文件 +
    // 字幕 + token sidecar + cue，不含音频），供 client「只更新字幕」。同样必须在
    // 整包 bookKey 提取之前匹配。不走导出缓存：包很小，且这条端点存在的意义就是
    // 「host 刚改了字幕、马上拉新的」——TTL 内回旧字节等于没拉。host 不实现
    // [AudiobookSubtitleHost] → 404，client 提示改走整本重下。
    const String subtitlesSuffix = '/subtitles';
    if (reqPath.startsWith(audiobookPrefix) &&
        reqPath.endsWith(subtitlesSuffix)) {
      if (method != 'GET') return shelf.Response(405);
      final String identity = reqPath.substring(
        audiobookPrefix.length,
        reqPath.length - subtitlesSuffix.length,
      );
      final shelf.Response? unsafeIdentity = _rejectUnsafeAssetId(
        identity,
        'bookKey',
      );
      if (unsafeIdentity != null) return unsafeIdentity;
      final AudiobookSubtitleHost? subtitleHost = _features.audiobookSubtitles
          .resolve();
      if (subtitleHost == null) {
        return _features.audiobookSubtitles.notInstalled;
      }
      final File pkg;
      try {
        pkg = await subtitleHost.exportAudiobookSubtitles(identity);
      } on StateError {
        return shelf.Response.notFound('Audiobook not found');
      } on ArgumentError {
        return shelf.Response.forbidden('Invalid bookKey');
      }
      try {
        final List<int> bytes = await pkg.readAsBytes();
        return shelf.Response.ok(
          bytes,
          headers: <String, String>{
            'Content-Type': 'application/octet-stream',
            'Content-Length': '${bytes.length}',
          },
        );
      } finally {
        try {
          await pkg.parent.delete(recursive: true);
        } catch (_) {
          // best-effort：导出方的临时父目录
        }
      }
    }

    final String bookKey = reqPath.substring('/api/library/audiobooks/'.length);
    final shelf.Response? unsafe = _rejectUnsafeAssetId(bookKey, 'bookKey');
    if (unsafe != null) return unsafe;

    // 有声书包是 Range 续传的最大受益者（包最大）。导入要带 bookKeyOverride：
    // 落地时必须钉在 URL 上的这个 key，不能让包里的自述 key 改写身份（BUG-414）。
    return _serveAssetPackage(
      request,
      method,
      id: bookKey,
      cacheKind: 'audiobook',
      notFoundMessage: 'Audiobook not found',
      tempPrefix: 'fushi_audiobook_in',
      tempExtension: '.audiobook',
      export: () => svc.exportAudiobook(bookKey),
      import: (File tmp) {
        final AudiobookExpectedContent? expected =
            AudiobookExpectedContent.fromWire(
              _interconnectHeaderValue(request, kExpectedContentRevisionHeader),
            );
        final AudiobookContentRevisionHost? revisions =
            _libraryModules?.audiobookContentRevision.valueOrNull;
        return expected == null || revisions == null
            ? svc.importAudiobook(tmp, bookKeyOverride: bookKey)
            : revisions.importAudiobookIfUnchanged(
                tmp,
                bookKeyOverride: bookKey,
                expected: expected,
              );
      },
      delete: () => svc.deleteAudiobook(bookKey),
      // 内容版本与清单的 `contentRevision` 同源：host 上换过音频 / 字幕（库根重扫、
      // 换字幕、对端推送）后，下一次普通下载就重新打包，不回 TTL 内的旧包。
      contentVersion: _audiobookVersion(bookKey),
      // 有声书与 EPUB 共享 bookKey：删书（只立 `book` 墓碑）会连带删掉 host 上的有声书，
      // 推回来的有声书包会在 host 落成一条无书可绑的孤儿。纯字幕书身份是 uid，同一端点。
      vetoPush: () => _peerPushVetoed(
        request,
        kinds: const <SyncTombstoneKind>[
          SyncTombstoneKind.audiobook,
          SyncTombstoneKind.srtbook,
          SyncTombstoneKind.book,
        ],
        itemKey: bookKey,
      ),
    );
  }

  /// 有声书 [identity] 此刻的内容版本，给导出缓存用；host 没装版本能力 → null。
  Future<String?> Function()? _audiobookVersion(String identity) =>
      switch (_libraryModules?.audiobookContentRevision.valueOrNull) {
        final AudiobookContentRevisionHost revisions =>
          () => revisions.audiobookContentRevision(identity),
        null => null,
      };

  /// `POST /api/library/audiobooks/<身份>/resource-check`：推送方问哪些文件不用传（协议见
  /// `audiobook_partial_package.dart`）。推回来的增量包没有单独的端点：它就是一份包，走整包
  /// 的 PUT。
  Future<shelf.Response> _handleAudiobookResourceCheck(
    shelf.Request request,
    String path,
    AudiobookPartialPackageHost host,
  ) => _withAudiobookFilesHere(
    request,
    path,
    host,
    (String _, Set<AudiobookPackageFile> have) async => jsonResponse(
      <String, Object?>{'have': encodeAudiobookPackageFiles(have)},
    ),
  );

  /// `POST /api/library/audiobooks/<身份>/partial-package`：下载方报已有的文件，换一个包 id
  /// （一个都用不上 → null）。
  Future<shelf.Response> _handleAudiobookPartialPrepare(
    shelf.Request request,
    String path,
    AudiobookPartialPackageHost host,
  ) => _withAudiobookFilesHere(request, path, host, (
    String identity,
    Set<AudiobookPackageFile> have,
  ) async {
    if (have.isEmpty) return jsonResponse(<String, Object?>{'id': null});
    final ({String id, List<String> evicted}) plan = _audiobookPartialPlans
        .register(identity, have);
    for (final String id in plan.evicted) {
      await _exportCache.value.invalidate(_kPartialAudiobookCacheKind, id);
    }
    return jsonResponse(<String, Object?>{'id': plan.id});
  });

  /// 读出请求体里的文件清单，把其中 host 这本书已有的交给 [answer]。
  Future<shelf.Response> _withAudiobookFilesHere(
    shelf.Request request,
    String path,
    AudiobookPartialPackageHost host,
    Future<shelf.Response> Function(
      String identity,
      Set<AudiobookPackageFile> have,
    )
    answer,
  ) async {
    final String identity = _audiobookSubpath(path).first;
    final shelf.Response? unsafe = _rejectUnsafeAssetId(identity, 'bookKey');
    if (unsafe != null) return unsafe;
    final Set<AudiobookPackageFile> offered;
    try {
      offered = parseAudiobookPackageFiles(
        (await readJsonObjectBody(
          request,
          maxBytes: kAudiobookPartialBodyMaxBytes,
        ))?['files'],
      );
    } on FormatException catch (e) {
      return shelf.Response(400, body: e.message);
    }
    final Set<AudiobookPackageFile>? have = await host.checkAudiobookFiles(
      identity,
      offered,
    );
    return have == null
        ? shelf.Response.notFound('Audiobook not found')
        : answer(identity, have);
  }

  /// `GET /api/library/audiobooks/<身份>/partial-package/<id>`：下载准备好的增量包。
  Future<shelf.Response> _handleAudiobookPartialDownload(
    shelf.Request request,
    String path,
    AudiobookPartialPackageHost host,
  ) async {
    final List<String> parts = _audiobookSubpath(path);
    final String identity = parts.first;
    final String id = parts.last;
    final AudiobookPartialPlan? plan = _audiobookPartialPlans.of(identity, id);
    if (plan == null) return shelf.Response.notFound('Package not found');
    return _serveExportedPackage(
      request,
      id: id,
      cacheKind: _kPartialAudiobookCacheKind,
      notFoundMessage: 'Audiobook not found',
      export: () => host.exportAudiobookPartial(identity, omit: plan.omit),
      contentVersion: _audiobookVersion(identity),
    );
  }
}

const String _kPartialAudiobookCacheKind = 'audiobook-partial';

/// `/api/library/audiobooks/` 之后的路径段：身份、子端点……。按段分、不按后缀切，所以恰好
/// 叫 `partial-package` 的书仍是一本书。
List<String> _audiobookSubpath(String path) => path.split('/').sublist(4);

bool _isAudiobookSubpath(String path, String endpoint, {required int length}) {
  final List<String> parts = path.split('/');
  return parts.length == 4 + length && parts[5] == endpoint;
}

/// 端点表登记增量包三条路由用的路径谓词。
bool _isAudiobookResourceCheckPath(String path) =>
    _isAudiobookSubpath(path, kAudiobookResourceCheckSegment, length: 2);

bool _isAudiobookPartialPreparePath(String path) =>
    _isAudiobookSubpath(path, kAudiobookPartialPackageSegment, length: 2);

bool _isAudiobookPartialDownloadPath(String path) =>
    _isAudiobookSubpath(path, kAudiobookPartialPackageSegment, length: 3);
