import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/src/diagnostics/manga_page_diag.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart';
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';
import 'package:fushi/src/media/manga/reader/manga_upscale_controller.dart'
    show kMangaUpscaleQueryParam;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/webview/webview_resource_response.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:path/path.dart' as p;

/// 漫画页交给 [MangaPageResourceServer] 的最小视图：当前页源、本地卷图片根、
/// 页表与超分缓存。
abstract interface class MangaPageResourceHost {
  /// 当前页源（本地卷 / 已下载章 / 在线直读章）；换章装载前可能为空。
  MangaReaderSession? get resourcePageSession;

  /// 本地卷图片根目录（相对路径解析的根）；未装载时为空。
  String? get resourceImagesDir;

  /// 当前载荷的页表（文字感知 Gamma 校正取页内 OCR 文字框）。
  List<MokuroImage>? get resourcePageImages;

  /// 页源代际：每换一次页源推进一次，降采样 LRU 键带上它，旧页源的缓存不串用。
  int get resourceSessionGeneration;

  /// [pageIndex] 是否属于屏上的当前跨页（转码队列插队用，manga-6）。
  bool resourcePageOnScreen(int pageIndex);

  /// URL 上的 `sr=` 标签对应的超分结果文件（没有 / 被淘汰 / 超分已关返回 null）。
  String? upscaleCachedPath(int pageIndex, String tag);

  /// 拦截器看到本页以 [fitWidth] 的显示宽度被请求：显示得比原图大才值得超分。
  void noteUpscaleDemand(
    int pageIndex,
    int? fitWidth,
    Future<Uint8List> Function() loadSource,
  );
}

/// 漫画阅读 WebView 的页图服务（`manga.local` 拦截与 `fushi-manga` 自定义 scheme
/// 两条传输共用一个实现）：页源取字节、按显示宽度降采样（BUG-4704，
/// [MangaPageFitter]）、超分结果替换、本地卷路径穿越拦截与 MIME 推断都在这里。
final class MangaPageResourceServer {
  MangaPageResourceServer({required MangaPageResourceHost host}) : _host = host;

  final MangaPageResourceHost _host;

  /// 本地页图按显示尺寸降采样（BUG-4704，见 [MangaPageFitter]）：页面 JS 在页图 URL
  /// 上挂 `fit=<像素宽>`，拦截器经它交出同宽高比的显示尺寸 JPEG。
  final MangaPageFitter _pageFitter = MangaPageFitter();

  /// 本地卷相对页图路径（规范化）→ 页号；命中的请求走页源，其余按图片根读文件。
  Map<String, int> _localPageIndices = const <String, int>{};

  /// 换了页源：登记它的相对页图路径表（下标即页号）。
  void bindLocalPages(List<String> relativePagePaths) {
    _localPageIndices = <String, int>{
      for (int index = 0; index < relativePagePaths.length; index++)
        _localPageKey(relativePagePaths[index]): index,
    };
  }

  void dispose() => _pageFitter.dispose();

  static WebResourceResponse _notFound(String reason) {
    debugPrint('[MangaFushi] 404: $reason');
    return webViewEmptyResponse(
      contentType: 'text/plain',
      statusCode: 404,
      reasonPhrase: 'Not Found',
      headers: <String, String>{'Access-Control-Allow-Origin': '*'},
    );
  }

  static WebResourceResponse _forbidden(String reason) {
    debugPrint('[MangaFushi] 403: $reason');
    return webViewEmptyResponse(
      contentType: 'text/plain',
      statusCode: 403,
      reasonPhrase: 'Forbidden',
      headers: <String, String>{'Access-Control-Allow-Origin': '*'},
    );
  }

  /// `shouldInterceptRequest`：只接 `manga.local` 主机，其余交还 WebView。
  Future<WebResourceResponse?> interceptRequest(WebUri url) async {
    if (url.host != kMangaHost) return null;
    // 在飞数与窗口汇总进内存采样时间轴（拍板台 rResx7cznQ：iOS 4K 图集崩溃缺证据）。
    MangaPageDiag.begin();
    try {
      return await _interceptPage(url);
    } finally {
      MangaPageDiag.end();
    }
  }

  Future<WebResourceResponse?> _interceptPage(WebUri url) async {
    final String path = url.path;
    if (!path.startsWith('/img/')) return _notFound('unknown path: $path');
    final String? decodedRelative = decodeMangaImagePath(
      path.substring('/img/'.length),
    );
    if (decodedRelative == null) return _notFound('bad encoding: $path');
    final MangaReaderSession? pageSession = _host.resourcePageSession;
    final int? pageIndex = _localPageIndices[_localPageKey(decodedRelative)];
    final int generation = _host.resourceSessionGeneration;
    if (pageSession != null && pageIndex != null) {
      try {
        final int? fitWidth = mangaFitWidthOf(url);
        MangaPageBytes? page;
        int sourceBytes = 0;
        Future<Uint8List> loadSource() async {
          final Uint8List bytes = (page ??= await pageSession.page(
            pageIndex,
          )).bytes;
          sourceBytes = bytes.length;
          return bytes;
        }

        // 低清页 AI 超分：URL 带 `sr=` 且结果还在缓存里就以超分图为源（要 `fit=` 的照常按显示宽度
        // 缩放）；结果被淘汰了退回原图并不让 WebView 缓存，重新排队。
        final String? srTag = url.queryParameters[kMangaUpscaleQueryParam];
        final String? srPath = srTag == null
            ? null
            : _host.upscaleCachedPath(pageIndex, srTag);
        if (srPath != null) {
          final Uint8List? srBytes = await _readUpscaled(srPath);
          if (srBytes != null) {
            final Uint8List? srFitted = await _fitPageBytes(
              '$generation|$pageIndex|$kMangaUpscaleQueryParam=$srTag',
              fitWidth,
              () async => srBytes,
              quality: mangaFitQualityOf(url),
              pageIndex: pageIndex,
            );
            MangaPageDiag.notePage(
              kind: srFitted != null
                  ? MangaPageServe.fitted
                  : MangaPageServe.raw,
              sourceBytes: srBytes.length,
              servedBytes: (srFitted ?? srBytes).length,
              noFitParam: fitWidth == null,
            );
            return await webViewResponse(
              contentType: 'image/jpeg',
              statusCode: 200,
              reasonPhrase: 'OK',
              headers: <String, String>{
                'Access-Control-Allow-Origin': '*',
                'Cache-Control': 'private, max-age=3600',
              },
              data: srFitted ?? srBytes,
            );
          }
        }
        _host.noteUpscaleDemand(pageIndex, fitWidth, loadSource);
        final Uint8List? fitted = await _fitPageBytes(
          '$generation|$pageIndex',
          fitWidth,
          loadSource,
          pageIndex: pageIndex,
          quality: mangaFitQualityOf(url),
        );
        final Uint8List served = fitted ?? await loadSource();
        MangaPageDiag.notePage(
          kind: fitted != null ? MangaPageServe.fitted : MangaPageServe.raw,
          sourceBytes: sourceBytes,
          servedBytes: served.length,
          noFitParam: fitWidth == null,
        );
        return await webViewResponse(
          contentType: fitted != null
              ? 'image/jpeg'
              : (page ??= await pageSession.page(pageIndex)).contentType,
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: <String, String>{
            'Access-Control-Allow-Origin': '*',
            'Cache-Control': srTag == null
                ? 'private, max-age=3600'
                : 'no-store',
          },
          data: served,
        );
      } on Object catch (error, stackTrace) {
        ErrorLogService.instance.log('MangaFushiPage.page', error, stackTrace);
        return webViewEmptyResponse(
          contentType: 'text/plain',
          statusCode: 502,
          reasonPhrase: 'Bad Gateway',
        );
      }
    }
    final String? imagesDir = _host.resourceImagesDir;
    if (imagesDir == null) {
      return _notFound('imagesDir not ready: ${url.path}');
    }
    final String? filePath = resolveMangaResource(imagesDir, decodedRelative);
    if (filePath == null) {
      // 区分穿越（403）与缺文件（404）：与上面同一条穿越守卫，越界即穿越企图。
      if (MangaStorage.pageFileCandidate(imagesDir, decodedRelative) == null) {
        return _forbidden('path traversal blocked: $decodedRelative');
      }
      return _notFound('resource not found: $decodedRelative');
    }
    final int? localFitWidth = mangaFitWidthOf(url);
    int localSourceBytes = 0;
    final Uint8List? fitted = await _fitPageBytes(
      p.join(imagesDir, decodedRelative),
      localFitWidth,
      () async {
        final Uint8List bytes = await File(filePath).readAsBytes();
        localSourceBytes = bytes.length;
        return bytes;
      },
      pageIndex: pageIndex,
      quality: mangaFitQualityOf(url),
    );
    const Map<String, String> localHeaders = <String, String>{
      'Access-Control-Allow-Origin': '*',
      'Cache-Control': 'max-age=3600',
    };
    // 不缩且没读过（URL 没要 fit=）的原图只量文件大小，不为诊断读字节。
    final int localSourceLength = localSourceBytes > 0
        ? localSourceBytes
        : await File(filePath).length();
    MangaPageDiag.notePage(
      kind: fitted != null ? MangaPageServe.fitted : MangaPageServe.raw,
      sourceBytes: localSourceLength,
      servedBytes: fitted?.length ?? localSourceLength,
      noFitParam: localFitWidth == null,
    );
    if (fitted == null) {
      // 不缩的原图：Android 上直接交路径给 WebView 读（BUG-5671），不经 Dart 内存。
      return webViewFileResponse(
        File(filePath),
        contentType: _mangaMimeForPath(filePath),
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: localHeaders,
      );
    }
    return webViewResponse(
      contentType: 'image/jpeg',
      statusCode: 200,
      reasonPhrase: 'OK',
      headers: localHeaders,
      data: fitted,
    );
  }

  /// `onLoadResourceWithCustomScheme`：`fushi-manga` scheme 走同一个服务体。
  Future<CustomSchemeResponse?> loadCustomScheme(
    WebResourceRequest request,
  ) async {
    if (request.url.scheme != kMangaResourceScheme) {
      return null;
    }
    final WebResourceResponse? response = await interceptRequest(request.url);
    if (response == null) return null;
    return CustomSchemeResponse(
      data: await webViewResponseBody(response),
      contentType: response.contentType ?? 'application/octet-stream',
      contentEncoding: response.contentEncoding ?? 'binary',
    );
  }

  /// 读超分结果文件；读的瞬间被 LRU 淘汰了返回 null（调用方退回原图）。
  Future<Uint8List?> _readUpscaled(String path) async {
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  /// 页图在 [fitWidth] 档的降采样 JPEG（BUG-4704）；URL 没要、不值得缩、或转码
  /// 失败都返回 null，由调用方交出原图——降采样只是省内存，任何失败都不能让页白掉。
  /// [key] 是页在本页面内的稳定身份（LRU 键），[loadSource] 只在未命中时读原图。
  /// [quality] 是页图 URL 上的画质档（`fq=`），决定读头分流与转码的判据并分开缓存。
  /// [pageIndex] 已知时，这一页在转码队列出队那一刻若在屏上（当前跨页），就插到
  /// 预热邻页之前（manga-6）；它也给文字感知 Gamma 校正取本页 OCR 文字框（取当下的
  /// 页表，后台 OCR 补框后页面 JS 会换 `tb=` 重取）。页号不明时按无框处理（整页 sRGB）。
  Future<Uint8List?> _fitPageBytes(
    String key,
    int? fitWidth,
    Future<Uint8List> Function() loadSource, {
    required MangaFitQuality quality,
    int? pageIndex,
  }) async {
    if (fitWidth == null) return null;
    final List<MokuroImage>? images = _host.resourcePageImages;
    final Float32List? textBoxes =
        quality == MangaFitQuality.enhancedTextGamma &&
            images != null &&
            pageIndex != null &&
            pageIndex >= 0 &&
            pageIndex < images.length
        ? mangaTextBoxesOf(images[pageIndex])
        : null;
    try {
      return await _pageFitter.fit(
        key,
        fitWidth,
        loadSource,
        quality: quality,
        textBoxes: textBoxes,
        urgent: pageIndex == null
            ? null
            : () => _host.resourcePageOnScreen(pageIndex),
      );
    } on Object catch (error, stackTrace) {
      MangaPageDiag.noteFitFailed();
      ErrorLogService.instance.log('MangaFushiPage.fitPage', error, stackTrace);
      return null;
    }
  }

  static String _localPageKey(String path) =>
      p.normalize(path.replaceAll(r'\', '/')).replaceAll(r'\', '/');

  static String _mangaMimeForPath(String path) {
    final String ext = p.extension(path).toLowerCase();
    switch (ext) {
      case '.png':
        return 'image/png';
      case '.webp':
        return 'image/webp';
      case '.gif':
        return 'image/gif';
      case '.avif':
        // WebView（WebView2 / Android WebView / WKWebView iOS 16+）自己解 AVIF，
        // 但标成 image/jpeg 时部分内核按声明类型拒绝渲染。
        return 'image/avif';
      case '.jpg':
      case '.jpeg':
      default:
        return 'image/jpeg';
    }
  }
}
