library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_protocol.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

final Uri kGoogleLensEndpoint = Uri.parse(
  'https://lensfrontend-pa.googleapis.com/v1/crupload',
);
const String _kChromiumLensApiKey = 'AIzaSyDr2UxVnv_U85AbhhY8XSHSIavUW0DC-sY';
const String _kChromiumUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/120.0.0.0 Safari/537.36';

class GoogleLensOcrException implements Exception {
  const GoogleLensOcrException(this.code, [this.detail]);

  final String code;
  final String? detail;

  @override
  String toString() =>
      detail == null ? 'GoogleLensOcrException($code)' : '$code: $detail';
}

abstract interface class GoogleLensTransport {
  Future<Uint8List> post(Uint8List body);
}

class HttpGoogleLensTransport implements GoogleLensTransport {
  HttpGoogleLensTransport({
    Uri? endpoint,
    HttpClient? client,
    this.timeout = const Duration(seconds: 60),
  }) : endpoint = endpoint ?? kGoogleLensEndpoint,
       _client = client ?? createAppHttpClient() {
    _client.connectionTimeout = timeout;
    _client.userAgent = _kChromiumUserAgent;
    _client.maxConnectionsPerHost = 2;
  }

  final Uri endpoint;
  final Duration timeout;
  final HttpClient _client;

  @override
  Future<Uint8List> post(Uint8List body) async {
    try {
      final HttpClientRequest request = await _client
          .postUrl(endpoint)
          .timeout(timeout);
      request.headers.contentType = ContentType(
        'application',
        'x-protobuf',
        charset: null,
      );
      request.headers.set('X-Goog-Api-Key', _kChromiumLensApiKey);
      request.headers.set(HttpHeaders.userAgentHeader, _kChromiumUserAgent);
      request.contentLength = body.length;
      request.add(body);
      final HttpClientResponse response = await request.close().timeout(
        timeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw GoogleLensOcrException(
          'service_unavailable',
          'HTTP ${response.statusCode}',
        );
      }
      if (response.contentLength > kGoogleLensMaximumResponseBytes) {
        await response.drain<void>();
        throw const GoogleLensOcrException('invalid_response', 'too large');
      }
      final BytesBuilder result = BytesBuilder(copy: false);
      int received = 0;
      await for (final List<int> chunk in response.timeout(timeout)) {
        received += chunk.length;
        if (received > kGoogleLensMaximumResponseBytes) {
          throw const GoogleLensOcrException('invalid_response', 'too large');
        }
        result.add(chunk);
      }
      return result.takeBytes();
    } on GoogleLensOcrException {
      rethrow;
    } on TimeoutException {
      throw const GoogleLensOcrException('request_failed', 'timeout');
    } on SocketException catch (error) {
      throw GoogleLensOcrException('request_failed', error.message);
    } on HttpException catch (error) {
      throw GoogleLensOcrException('request_failed', error.message);
    }
  }

  void close() => _client.close(force: true);
}

/// Google Lens 的「识别一页」。整卷编排（页表、逐页缓存、取消、改道、manga.json）
/// 不在这里：所有逐页引擎共用 fushi_engine 的 `MangaOcrVolume`，Lens 只注入识别。
abstract interface class GoogleLensMangaOcrRunner {
  /// 识别一张已取到的页图（在线直读章的逐页识别用；不读写任何缓存）。
  Future<MokuroImage> recognizePageBytes(
    Uint8List source, {
    required String relativeUrl,
    required String language,
  });

  /// 识别一整页内存像素（视频暂停 OCR 的播放器截帧）：不解码，直接缩放编 JPEG 上传。
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  });
}

class GoogleLensMangaOcrService implements GoogleLensMangaOcrRunner {
  GoogleLensMangaOcrService({GoogleLensTransport? transport})
    : this._(transport, transport == null ? HttpGoogleLensTransport() : null);

  GoogleLensMangaOcrService._(
    GoogleLensTransport? injected,
    HttpGoogleLensTransport? owned,
  ) : _transport = injected ?? owned!,
      _ownedTransport = owned;

  final GoogleLensTransport _transport;

  /// 本服务自建的 HTTP 传输；注入的 transport 生命周期归调用方，不在这里关。
  final HttpGoogleLensTransport? _ownedTransport;

  /// 关闭自建的 HTTP 连接池（宿主 dispose 时调用）。
  void close() => _ownedTransport?.close();

  /// Recognize a single already-fetched page.
  ///
  /// Online Mihon chapters use this entry point so page download, Lens upload
  /// and per-page cache publication remain one serial current-page-first job.
  /// Image decoding/resizing stays off the Flutter UI isolate, matching
  /// Niratan's detached preparation task.
  @override
  Future<MokuroImage> recognizePageBytes(
    Uint8List source, {
    required String relativeUrl,
    required String language,
  }) async {
    final GoogleLensPreparedImage prepared =
        await runIsolateWithRoots<GoogleLensPreparedImage>(
          () => GoogleLensProtocol.prepareImage(source),
        );
    return _recognizePrepared(
      prepared,
      relativeUrl: relativeUrl,
      language: language,
    );
  }

  @override
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  }) async {
    final GoogleLensPreparedImage prepared =
        await runIsolateWithRoots<GoogleLensPreparedImage>(
          () => GoogleLensProtocol.prepareRgba(image),
        );
    return _recognizePrepared(
      prepared,
      relativeUrl: relativeUrl,
      language: language,
    );
  }

  Future<MokuroImage> _recognizePrepared(
    GoogleLensPreparedImage prepared, {
    required String relativeUrl,
    required String language,
  }) async {
    final String normalizedLanguage = normalizeLensLanguage(language);
    final Uint8List request = GoogleLensProtocol.makeRequest(
      imageData: prepared.data,
      width: prepared.width,
      height: prepared.height,
      language: normalizedLanguage,
    );
    final Uint8List response = await _transport.post(request);
    final List<GoogleLensParagraph> paragraphs;
    try {
      // 归一化坐标与 rotation 都是相对**送检图**的，宽高比必须取 prepared 尺寸。
      paragraphs = GoogleLensProtocol.decodeResponse(
        response,
        language: normalizedLanguage,
        imageWidth: prepared.width,
        imageHeight: prepared.height,
      );
    } on GoogleLensProtocolException catch (error) {
      throw GoogleLensOcrException('invalid_response', error.message);
    }
    final double width = prepared.originalWidth.toDouble();
    final double height = prepared.originalHeight.toDouble();
    final List<MokuroBlock> blocks = <MokuroBlock>[];
    for (int index = 0; index < paragraphs.length; index++) {
      final GoogleLensParagraph paragraph = paragraphs[index];
      final MokuroRect blockRect = _toPixels(
        paragraph.normalizedBounds,
        width,
        height,
      );
      final int characterCount = math.max(1, paragraph.sentence.length);
      blocks.add(
        MokuroBlock(
          rectangle: blockRect,
          isVertical: paragraph.isVertical,
          fontSize: math.sqrt(
            blockRect.width * blockRect.height / characterCount,
          ),
          zIndex: index,
          lines: <String>[paragraph.sentence],
          regions: <MangaOcrTextRegion>[
            for (final GoogleLensTextRegion region in paragraph.regions)
              MangaOcrTextRegion(
                rectangle: _toPixels(region.normalizedBounds, width, height),
                utf16Start: region.utf16Start,
                utf16End: region.utf16End,
              ),
          ],
        ),
      );
    }
    return MokuroImage(
      url: relativeUrl,
      size: MokuroSize(width, height),
      blocks: blocks,
    );
  }

  static MokuroRect _toPixels(Rect normalized, double width, double height) =>
      MokuroRect.fromLTRB(
        normalized.left * width,
        normalized.top * height,
        normalized.right * width,
        normalized.bottom * height,
      );
}
