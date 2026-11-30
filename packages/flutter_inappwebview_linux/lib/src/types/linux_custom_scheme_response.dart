import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';

/// Fushi：带 HTTP 状态码与响应头的自定义 scheme 应答（只有 Linux 认）。
///
/// platform_interface 1.3.0 的 [CustomSchemeResponse] 只有字节、类型与编码，答不了
/// `206 Partial Content` / `416`，也带不了 `Accept-Ranges` / `Content-Range`——卡片里的
/// `<audio>` / `<video>` 就没法按范围取（BUG-5628）。这里在 [toMap] 里多放三个可选键，
/// 原生侧（`linux/types/custom_scheme_response.cc`）读到 `statusCode` 或 `headers` 就改用
/// `webkit_uri_scheme_request_finish_with_response`（`WebKitURISchemeResponse` 设状态、
/// 原因短语与 `SoupMessageHeaders`）；都没有时仍走原来的 `webkit_uri_scheme_request_finish`。
///
/// 其它平台的插件只读 `data` / `contentType` / `contentEncoding`，多出的键被忽略，但它们
/// 也就答不了非 200——调用方只在 Linux 上返回本类。
class LinuxCustomSchemeResponse extends CustomSchemeResponse {
  LinuxCustomSchemeResponse({
    required super.data,
    required super.contentType,
    super.contentEncoding,
    this.statusCode,
    this.reasonPhrase,
    this.headers,
  });

  /// HTTP 状态码（100..599）；null = 原生按 200 答。
  final int? statusCode;

  /// 原因短语；null 时 WebKit 按已知状态码自动补。
  final String? reasonPhrase;

  /// 响应头；`Content-Type` 缺省时原生按 [contentType]（附 charset）补上。
  final Map<String, String>? headers;

  @override
  Map<String, dynamic> toMap() => <String, dynamic>{
    ...super.toMap(),
    'statusCode': ?statusCode,
    'reasonPhrase': ?reasonPhrase,
    'headers': ?headers,
  };

  @override
  String toString() =>
      'LinuxCustomSchemeResponse{statusCode: $statusCode, '
      'reasonPhrase: $reasonPhrase, headers: $headers, '
      'contentType: $contentType, length: ${data.length}}';
}
