/// 图片搜索（以图搜图 / 认字）的外部服务与上传：把用户裁好并确认过的一张图交给搜索
/// 服务，拿回结果页地址，由调用方在浏览器里打开。
///
/// 只收「不需要密钥、浏览器自己也在用」的入口，表单字段与 Edge 策略文档公布的一致
/// （`DefaultSearchProviderImageURL` / `DefaultSearchProviderImageURLPostParams`）：
/// Google 收 `encoded_image` 文件字段，Bing 收 `imageBin`（base64）字段。两家都以重定向
/// 回结果页（2026-12-22 用合成图实测）。Yandex 同类入口当时返回错误页，不收。
///
/// 本文件不决定发不发：同意与预览在 `visual_search_dialog.dart`，那里是唯一调用
/// [VisualSearchClient.upload] 的地方。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show FfcImageFormat, FushiComputeImage;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/utils/net/app_http.dart' show createAppHttpClient;

/// 上传图的长边上限（像素）：认字够用，体积也在两家服务的接收范围内。
const int kVisualSearchMaxSide = 1200;

/// 上传图的 JPEG 质量。
const int kVisualSearchJpegQuality = 88;

/// 可选的图片搜索服务。显示名是专有名词，不进 i18n。
enum VisualSearchService {
  googleLens(label: 'Google Lens', resultMarker: 'vsrid'),
  bing(label: 'Bing', resultMarker: 'insightsToken');

  const VisualSearchService({required this.label, required this.resultMarker});

  final String label;

  /// 结果页地址里一定带的参数名：没有它，重定向去的就不是这张图的结果页。
  final String resultMarker;

  Uri get endpoint => switch (this) {
    VisualSearchService.googleLens => Uri.parse(
      'https://lens.google.com/v3/upload',
    ),
    VisualSearchService.bing => Uri.parse(
      'https://www.bing.com/images/detail/search?iss=sbiupload&FORM=ANCMS1',
    ),
  };

  /// 确认框里写给用户看的接收方域名。
  String get host => endpoint.host;

  /// [location] 是不是把同一次上传转到本服务的地区站（Bing 按地区在 `www.bing.com` 与
  /// `cn.bing.com` 之间互转上传入口，不带图）：是就要对着它重发一次。
  bool isRegionalUpload(Uri location) =>
      this == VisualSearchService.bing &&
      location.scheme == 'https' &&
      location.host.endsWith('.bing.com') &&
      location.path == endpoint.path;
}

/// 上传没拿到结果页的原因。
enum VisualSearchFailure {
  /// 连不上 / 超时 / 服务报错。
  unreachable,

  /// 服务收了请求，但没有给出结果页（入口改版、拒收这张图）。
  noResults,
}

class VisualSearchException implements Exception {
  const VisualSearchException(this.failure, [this.detail]);

  final VisualSearchFailure failure;
  final String? detail;

  @override
  String toString() => 'VisualSearchException(${failure.name}, $detail)';
}

/// 一次上传的请求体。
class VisualSearchForm {
  const VisualSearchForm({required this.contentType, required this.body});

  final String contentType;
  final Uint8List body;
}

/// 按 [service] 的字段约定把 [jpeg] 包成 multipart 表单。文件名固定为 `image.jpg`，
/// 不带用户的文件名 / 路径。
VisualSearchForm buildVisualSearchForm(
  VisualSearchService service,
  Uint8List jpeg, {
  required String boundary,
}) {
  final BytesBuilder out = BytesBuilder(copy: false);
  void text(String value) => out.add(ascii.encode(value));
  text('--$boundary\r\n');
  switch (service) {
    case VisualSearchService.googleLens:
      text(
        'Content-Disposition: form-data; name="encoded_image"; '
        'filename="image.jpg"\r\nContent-Type: image/jpeg\r\n\r\n',
      );
      out.add(jpeg);
    case VisualSearchService.bing:
      text('Content-Disposition: form-data; name="imageBin"\r\n\r\n');
      text(base64Encode(jpeg));
  }
  text('\r\n--$boundary--\r\n');
  return VisualSearchForm(
    contentType: 'multipart/form-data; boundary=$boundary',
    body: out.takeBytes(),
  );
}

/// 上传一张图、拿回结果页地址。
abstract interface class VisualSearchClient {
  Future<Uri> upload(VisualSearchService service, Uint8List jpeg);

  /// 中止在途上传并释放连接。
  void close();
}

class HttpVisualSearchClient implements VisualSearchClient {
  /// [endpointOf] 只给测试指到本机假服务。
  HttpVisualSearchClient({
    HttpClient? client,
    Uri Function(VisualSearchService service)? endpointOf,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? createAppHttpClient(),
       _endpointOf = endpointOf ?? _defaultEndpoint;

  static Uri _defaultEndpoint(VisualSearchService service) => service.endpoint;

  final HttpClient _client;
  final Uri Function(VisualSearchService service) _endpointOf;
  final Duration timeout;

  @override
  Future<Uri> upload(VisualSearchService service, Uint8List jpeg) async {
    final math.Random random = math.Random.secure();
    final VisualSearchForm form = buildVisualSearchForm(
      service,
      jpeg,
      boundary:
          'fushi${List<int>.generate(4, (_) => random.nextInt(1 << 32)).join()}',
    );
    try {
      Uri location = await _post(_endpointOf(service), form).timeout(timeout);
      if (service.isRegionalUpload(location)) {
        location = await _post(location, form).timeout(timeout);
      }
      // 结果页一律 https；EU 的同意页（consent.google.com）把结果页地址带在参数里。
      if (location.scheme != 'https' ||
          !location.toString().contains(service.resultMarker)) {
        throw VisualSearchException(
          VisualSearchFailure.noResults,
          'unexpected redirect to ${location.host}${location.path}',
        );
      }
      return location;
    } on TimeoutException {
      throw const VisualSearchException(
        VisualSearchFailure.unreachable,
        'timeout',
      );
    } on IOException catch (error) {
      throw VisualSearchException(VisualSearchFailure.unreachable, '$error');
    }
  }

  /// 发一次表单，返回它重定向去的地址（不跟随）。
  Future<Uri> _post(Uri endpoint, VisualSearchForm form) async {
    final HttpClientRequest request = await _client.postUrl(endpoint);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.contentTypeHeader, form.contentType);
    request.contentLength = form.body.length;
    request.add(form.body);
    final HttpClientResponse response = await request.close();
    final String? location = response.headers.value(HttpHeaders.locationHeader);
    final int status = response.statusCode;
    await response.drain<void>();
    if (status >= 400) {
      throw VisualSearchException(
        VisualSearchFailure.unreachable,
        'HTTP $status',
      );
    }
    final Uri? target = location == null ? null : Uri.tryParse(location);
    if (status < 300 || target == null) {
      throw VisualSearchException(
        VisualSearchFailure.noResults,
        'HTTP $status without a redirect',
      );
    }
    return endpoint.resolveUri(target);
  }

  @override
  void close() => _client.close(force: true);
}

/// 裁切结果 → 上传图：转正、长边不超过 [kVisualSearchMaxSide]、透明处垫白（外字图多是
/// 透明底黑字，直接丢掉 alpha 会变成黑底黑字）、重编码成不带元数据的 JPEG。解不出来
/// 返回 null。确认框预览的就是这份字节。
///
/// 经 Rust `compositeRgbaJpeg`（传全透明空覆盖层）：先垫白再按面积平均缩小，避免透明像素
/// 的隐藏颜色污染缩小后的边缘，且一次 FFI 调用完成解码、转正、缩放与编码。
Uint8List? encodeVisualSearchImage(Uint8List bytes) {
  final FushiComputeImage ops = FushiComputeImage.instance;
  final ({int width, int height, FfcImageFormat format})? info = ops.probe(
    bytes,
  );
  if (info == null || info.width <= 0 || info.height <= 0) return null;
  int width = info.width;
  int height = info.height;
  final int longEdge = math.max(width, height);
  if (longEdge > kVisualSearchMaxSide) {
    final double scale = kVisualSearchMaxSide / longEdge;
    width = math.max(1, (width * scale).round());
    height = math.max(1, (height * scale).round());
  }
  return ops.compositeRgbaJpeg(
    bytes,
    Uint8List(width * height * 4),
    width: width,
    height: height,
    quality: kVisualSearchJpegQuality,
  );
}

/// [encodeVisualSearchImage] 的后台 isolate 变体。
Future<Uint8List?> encodeVisualSearchImageAsync(Uint8List bytes) =>
    runIsolateWithRoots<Uint8List?>(() => encodeVisualSearchImage(bytes));
