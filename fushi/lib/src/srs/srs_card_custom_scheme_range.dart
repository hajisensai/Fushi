/// 自定义 scheme（`fushi-srs://`）上的卡面应答（BUG-5628）。
///
/// Android / Windows 拦 `https://srs.local/`，回 `WebResourceResponse` 本来就带状态码与响应头，
/// 媒体的 `Range` 能答 `206` / `416`（[srsReadMediaRange]）。iOS / macOS / Linux 走自定义 scheme，
/// platform_interface 1.3.0 的 [CustomSchemeResponse] 只有字节、类型与编码。Linux 插件是本仓
/// vendored 的（`packages/flutter_inappwebview_linux`），打了补丁认 [LinuxCustomSchemeResponse]
/// 多出的 `statusCode` / `reasonPhrase` / `headers`，原生用
/// `webkit_uri_scheme_request_finish_with_response` 答，于是 Linux 上也能按范围答。iOS / macOS
/// 的插件（hosted）不认这些键，仍只回 `200` 整份。
library;

import 'package:fushi/src/platform/host_platform.dart';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show CustomSchemeResponse, WebResourceResponse;
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart'
    show LinuxCustomSchemeResponse;
import 'package:fushi/src/srs/srs_card_media_range.dart';

/// 这台机器的自定义 scheme 插件认不认状态码与响应头：只有 Linux（打过补丁的 vendored 插件）。
bool get srsCustomSchemeCarriesHttpStatus => hostPlatform.isLinux;

/// 二进制媒体不附 charset（插件约定 `binary` = 不是文本）。
const String _kBinaryEncoding = 'binary';

/// 把一次范围应答 [reply] 包成带状态码与响应头的自定义 scheme 应答（只有 Linux 认）。
///
/// [headers] 是附加响应头（CORS、缓存等），[reply] 自己的范围头（`Accept-Ranges`、
/// `Content-Range`、`Content-Length`）覆盖同名的附加头。
CustomSchemeResponse srsCustomSchemeResponseOfReply(
  SrsMediaRangeReply reply, {
  required String contentType,
  Map<String, String> headers = const <String, String>{},
}) => LinuxCustomSchemeResponse(
  data: reply.bytes,
  contentType: contentType,
  contentEncoding: _kBinaryEncoding,
  statusCode: reply.statusCode,
  reasonPhrase: reply.reasonPhrase,
  headers: <String, String>{...headers, ...reply.headers},
);

/// 把卡面拦截器的应答 [response]（与 Android / Windows 同一份，见
/// `srsCardMediaResponse` / `srsCardFontResponse`）转成自定义 scheme 应答。
///
/// - [carriesHttpStatus] 为真（Linux，[srsCustomSchemeCarriesHttpStatus]）：状态码、原因短语、
///   响应头原样带上，`206` / `416` / `404` 都照答；
/// - 为假（iOS / macOS）：插件只能答 `200`，非 `200` 返回 null（插件按「没有这个资源」结束请求），
///   `200` 只带字节与类型。
///
/// [response] 为 null（不是卡面资源）时返回 null。
CustomSchemeResponse? srsCardCustomSchemeResponse(
  WebResourceResponse? response, {
  required bool carriesHttpStatus,
}) {
  if (response == null) return null;
  final Uint8List data = response.data ?? Uint8List(0);
  final String contentType = response.contentType ?? 'application/octet-stream';
  final String encoding = response.contentEncoding ?? _kBinaryEncoding;
  if (!carriesHttpStatus) {
    if ((response.statusCode ?? 200) != 200) return null;
    return CustomSchemeResponse(
      data: data,
      contentType: contentType,
      contentEncoding: encoding,
    );
  }
  return LinuxCustomSchemeResponse(
    data: data,
    contentType: contentType,
    contentEncoding: encoding,
    statusCode: response.statusCode ?? 200,
    reasonPhrase: response.reasonPhrase,
    headers: response.headers == null
        ? null
        : Map<String, String>.of(response.headers!),
  );
}
