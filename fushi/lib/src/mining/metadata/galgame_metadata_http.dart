/// 带凭据的资料源共用的请求纪律：网络异常、超时、坏 JSON 一律收成
/// [GalgameMetadataException]，消息里**只有异常类型**——底层异常的文本会带上请求地址或
/// 头部，那里面有凭据和游戏名。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi/src/mining/metadata/galgame_metadata_adapter.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:http/http.dart' as http;

/// 与 NextMoe 源同一个标识。
const String kGalgameMetadataUserAgent =
    'Fushi (https://github.com/hajisensai/Fushi)';

/// 发一次请求（15 秒超时）。状态码由调用方判。
Future<http.Response> sendGalgameMetadataRequest(
  GalgameMetadataSource source,
  Future<http.Response> Function() send,
) async {
  try {
    return await send().timeout(const Duration(seconds: 15));
  } on Exception catch (e) {
    throw GalgameMetadataException(
      '${source.label} request failed (${e.runtimeType})',
      source: source,
    );
  }
}

/// 解出 200 响应的 JSON；别的状态码、坏 JSON 抛 [GalgameMetadataException]。
/// 401 / 403 说明是凭据被拒（用户要去设置里改），与一般失败分开说。
Object? decodeGalgameMetadataResponse(
  GalgameMetadataSource source,
  http.Response response,
) {
  final int status = response.statusCode;
  if (status != 200) {
    throw GalgameMetadataException(
      status == 401 || status == 403
          ? '${source.label} rejected the credentials (HTTP $status)'
          : '${source.label} request failed (HTTP $status)',
      source: source,
      statusCode: status,
    );
  }
  try {
    return jsonDecode(utf8.decode(response.bodyBytes));
  } on FormatException {
    throw GalgameMetadataException(
      '${source.label} returned invalid JSON',
      source: source,
    );
  }
}
