/// 各 HTTP 引擎共用的请求 / 落盘 / 错误归一。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:fushi_engine/tts/tts_types.dart';

/// 单次响应体上限（合成音频、声音列表 JSON 同一道）：句级音频与声音列表都不会
/// 接近它，超了说明端点不对。地址是用户自填的，不设上限一个错的端点就能把内存撑爆。
const int kTtsMaxResponseBytes = 64 * 1024 * 1024;

/// 读完一个 2xx 响应体并解析成 JSON。按**原始字节**计 [maxBytes]，超了立刻抛
/// `too large`（不先整块读进内存再判断）；[timeout] 是相邻两块数据之间的时限。
Future<Object?> _readJsonBody(
  HttpClientResponse response, {
  required Duration timeout,
  required int maxBytes,
}) async {
  final BytesBuilder bytes = BytesBuilder(copy: false);
  await for (final List<int> chunk in response.timeout(timeout)) {
    if (bytes.length + chunk.length > maxBytes) {
      throw const TtsFailure(TtsFailureCode.badResponse, 'too large');
    }
    bytes.add(chunk);
  }
  return jsonDecode(utf8.decode(bytes.takeBytes()));
}

/// 单次合成整体时限（自建 GPU 服务长句可能要几十秒）。
const Duration kTtsRequestTimeout = Duration(minutes: 3);

/// HTTP `Retry-After`：秒数或 HTTP 日期。解析不了返回 null（按默认退避）。
Duration? ttsParseRetryAfter(String? raw, {DateTime? now}) {
  if (raw == null) return null;
  final String value = raw.trim();
  if (value.isEmpty) return null;
  final int? seconds = int.tryParse(value);
  if (seconds != null) return seconds < 0 ? null : Duration(seconds: seconds);
  try {
    final Duration d = HttpDate.parse(
      value,
    ).difference((now ?? DateTime.now()).toUtc());
    return d.isNegative ? Duration.zero : d;
  } on HttpException {
    return null;
  } on FormatException {
    return null;
  }
}

/// 按错误响应的 JSON 正文细分失败（服务端用正文区分「额度用完」与「key 错」这类同一个
/// HTTP 状态的情况，如 ElevenLabs 额度用完回 401）。返回 null = 按状态码归一
/// （[ttsFailureForStatus]）。[body] 解析不了时为 null。正文只用来判类，不进日志。
typedef TtsErrorClassifier =
    TtsFailure? Function(int status, Object? body, Duration? retryAfter);

/// 非 2xx 错误正文摘要的读取上限（4 KB，只用来识别错误码，绝不留存正文）。
const int kTtsErrorBodyCapBytes = 4096;

final RegExp _kSafeParamName = RegExp(r'^[A-Za-z0-9_.-]{1,40}$');

final RegExp _kUnsupportedParamMessage = RegExp(
  r'\b(not supported|unsupported|unrecognized|unknown parameter|unknown field|extra inputs are not permitted|extra fields not permitted|unexpected keyword)\b',
);

String? _sanitizeTtsErrorParam(Object? raw) {
  if (raw is! String) return null;
  final String trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed == 'input') return null;
  return _kSafeParamName.hasMatch(trimmed) ? trimmed : null;
}

/// 解析 400 / 422 JSON 错误响应体，判断是否属于「请求参数不被支持」
/// （如 OpenAI / VPTTS 的 `unsupported_parameter` 或 FastAPI / Pydantic 的
/// `extra_forbidden`）。文本被拒（`unsupported_text` / `param == "input"`）
/// 与其它错误一律返回 `isUnsupported: false`。
({bool isUnsupported, String? param}) ttsParseUnsupportedParameterError(
  List<int> bodyBytes,
) {
  return _unsupportedParameter(_errorJson(bodyBytes));
}

Map<String, dynamic>? _errorJson(List<int>? bodyBytes) {
  if (bodyBytes == null ||
      bodyBytes.isEmpty ||
      bodyBytes.length > kTtsErrorBodyCapBytes) {
    return null;
  }
  try {
    final Object? decoded = jsonDecode(
      utf8.decode(bodyBytes, allowMalformed: true),
    );
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

/// 只有服务明确确认当前密钥失效才允许使用备用密钥。账号受限和一般 401 不在此列。
final class TtsInvalidApiKey extends TtsFailure {
  TtsInvalidApiKey(int status)
    : super(TtsFailureCode.unauthorized, 'HTTP $status');
}

({bool isUnsupported, String? param}) _unsupportedParameter(
  Map<String, dynamic>? decoded,
) {
  if (decoded == null) return (isUnsupported: false, param: null);

  final Object? err = decoded['error'];
  if (err is Map) {
    final Object? rawCode = err['code'];
    final String? code = rawCode is String
        ? rawCode.trim().toLowerCase()
        : null;
    final Object? rawParam = err['param'];
    final Object? rawMsg = err['message'];
    final String? message = rawMsg is String
        ? rawMsg.trim().toLowerCase()
        : null;
    if (code == 'unsupported_text' ||
        (rawParam is String && rawParam.trim() == 'input')) {
      return (isUnsupported: false, param: null);
    }
    final String? param = _sanitizeTtsErrorParam(rawParam);
    if (code == 'unsupported_parameter' ||
        code == 'unknown_parameter' ||
        code == 'extra_forbidden') {
      return (isUnsupported: true, param: param);
    }
    if (param != null &&
        message != null &&
        _kUnsupportedParamMessage.hasMatch(message)) {
      return (isUnsupported: true, param: param);
    }
  }

  final Object? detail = decoded['detail'];
  if (detail is List) {
    for (final Object? item in detail) {
      if (item is! Map) continue;
      final Object? rawType = item['type'];
      final String? type = rawType is String
          ? rawType.trim().toLowerCase()
          : null;
      if (type != 'extra_forbidden' && type != 'value_error.extra') continue;
      final Object? loc = item['loc'];
      if (loc is List && loc.isNotEmpty) {
        final String? param = _sanitizeTtsErrorParam(loc.last);
        if (param != null) return (isUnsupported: true, param: param);
      }
    }
  }

  return (isUnsupported: false, param: null);
}

Future<List<int>> _readErrorSnippet(HttpClientResponse response) async {
  final BytesBuilder bytes = BytesBuilder(copy: false);
  try {
    await for (final List<int> chunk in response.timeout(
      const Duration(seconds: 5),
    )) {
      final int remaining = kTtsErrorBodyCapBytes - bytes.length;
      if (remaining <= 0) break;
      if (chunk.length > remaining) {
        bytes.add(chunk.sublist(0, remaining));
        break;
      }
      bytes.add(chunk);
    }
  } catch (_) {
    // 读错误摘要失败不影响按 HTTP 状态码归类。
  }
  return bytes.takeBytes();
}

/// 非 2xx 响应 → [TtsFailure] 的唯一路径：有上限地读一次错误正文（[kTtsErrorBodyCapBytes]）
/// → provider 的 [classify]（如有）→ 通用「不支持的参数」识别 → 按状态码归一。
Future<TtsFailure> _failureForErrorResponse(
  HttpClientResponse response,
  TtsErrorClassifier? classify,
) async {
  final int status = response.statusCode;
  final Duration? retryAfter = ttsParseRetryAfter(
    response.headers.value(HttpHeaders.retryAfterHeader),
  );
  final List<int>? errorBody =
      (classify != null ||
          const <int>{400, 401, 403, 422, 429}.contains(status))
      ? await _readErrorSnippet(response)
      : null;
  if (errorBody == null) {
    await response.drain<void>().catchError((Object _) {});
  }
  if (classify != null && errorBody != null) {
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(errorBody, allowMalformed: true));
    } on FormatException {
      decoded = null;
    }
    final TtsFailure? classified = classify(status, decoded, retryAfter);
    if (classified != null) return classified;
  }
  return ttsFailureForStatus(
    status,
    retryAfter: retryAfter,
    errorBody: errorBody,
  );
}

/// 非 2xx 状态 → 稳定错误码。[retryAfter] 只对 429 / 5xx 有意义（重试层据此等待）。
/// 400 / 422 若给了 [errorBody]，会识别「不支持的请求参数」并映射为
/// [TtsFailureCode.unsupportedParameter]。
TtsFailure ttsFailureForStatus(
  int status, {
  Duration? retryAfter,
  List<int>? errorBody,
}) {
  final Map<String, dynamic>? decoded = _errorJson(errorBody);
  if (decoded != null && status >= 400 && status < 500) {
    // 只读结构化错误码，不保存 message / 正文。配额比鉴权优先，不能因 401 盲目换 Key。
    final Set<String> codes = <String>{
      for (final Object? node in <Object?>[
        decoded,
        decoded['detail'],
        decoded['error'],
      ])
        if (node is Map)
          for (final String key in const <String>[
            'code',
            'status',
            'reason',
            'type',
          ])
            if (node[key] case final String raw)
              raw.trim().toLowerCase().replaceAll(' ', '_'),
    };
    if (codes.contains('quota_exceeded') ||
        codes.contains('insufficient_quota') ||
        codes.contains('insufficient_balance') ||
        codes.contains('insufficient_credits')) {
      return TtsFailure(TtsFailureCode.quotaExceeded, 'HTTP $status');
    }
    if ((status == 400 || status == 401) &&
        (codes.contains('invalid_api_key') ||
            codes.contains('api_key_expired') ||
            codes.contains('expired_api_key'))) {
      return TtsInvalidApiKey(status);
    }
  }
  if (status == 400 || status == 422) {
    final ({bool isUnsupported, String? param}) parsed = _unsupportedParameter(
      decoded,
    );
    if (parsed.isUnsupported) {
      return TtsFailure.unsupportedParameter(
        param: parsed.param,
        detail: parsed.param == null
            ? 'HTTP $status'
            : 'HTTP $status (${parsed.param})',
      );
    }
  }
  return switch (status) {
    401 || 403 => TtsFailure(TtsFailureCode.unauthorized, 'HTTP $status'),
    402 => TtsFailure(TtsFailureCode.quotaExceeded, 'HTTP $status'),
    429 => TtsFailure.withRetry(
      TtsFailureCode.rateLimited,
      detail: 'HTTP $status',
      retryAfter: retryAfter,
    ),
    >= 500 => TtsFailure.withRetry(
      TtsFailureCode.serverError,
      detail: 'HTTP $status',
      retryAfter: retryAfter,
    ),
    409 => TtsFailure(TtsFailureCode.busy, 'HTTP $status'),
    400 || 404 || 422 => TtsFailure(TtsFailureCode.rejected, 'HTTP $status'),
    _ => TtsFailure(TtsFailureCode.badResponse, 'HTTP $status'),
  };
}

/// 发一个请求，把 2xx 响应体写进 [outputPath]；非 2xx 抛 [TtsFailure]（给了 [classifyError] 先按正文判类）。
/// 返回写入的字节数。
Future<int> ttsSendToFile({
  required HttpClient client,
  required String method,
  required Uri uri,
  required String outputPath,
  required TtsCancelToken cancel,
  Map<String, String> headers = const <String, String>{},
  List<int>? body,
  TtsErrorClassifier? classifyError,
}) async {
  cancel.throwIfCancelled();
  HttpClientRequest? request;
  final void Function() unregister = cancel.onCancel(() {
    request?.abort(const TtsFailure(TtsFailureCode.cancelled));
  });
  try {
    final HttpClientRequest req = await client.openUrl(method, uri);
    request = req;
    cancel.throwIfCancelled();
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) {
      req.contentLength = body.length;
      req.add(body);
    }
    final HttpClientResponse response = await req.close().timeout(
      kTtsRequestTimeout,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw await _failureForErrorResponse(response, classifyError);
    }
    final IOSink sink = File(outputPath).openWrite();
    int written = 0;
    try {
      await for (final List<int> chunk in response.timeout(
        kTtsRequestTimeout,
      )) {
        written += chunk.length;
        if (written > kTtsMaxResponseBytes) {
          throw const TtsFailure(TtsFailureCode.badResponse, 'too large');
        }
        sink.add(chunk);
      }
    } finally {
      await sink.close();
    }
    cancel.throwIfCancelled();
    if (written == 0) {
      // 200 却没有音频：在线服务偶发（限流前兆 / 后端抖动），按临时失败交给重试层。
      throw const TtsFailure.withRetry(
        TtsFailureCode.badResponse,
        detail: 'empty',
        transient: true,
      );
    }
    return written;
  } on TtsFailure {
    rethrow;
  } on TimeoutException {
    throw const TtsFailure(TtsFailureCode.timeout);
  } on SocketException {
    throw const TtsFailure(TtsFailureCode.network);
  } on HttpException {
    if (cancel.isCancelled) throw const TtsFailure(TtsFailureCode.cancelled);
    throw const TtsFailure(TtsFailureCode.network);
  } on HandshakeException {
    throw const TtsFailure(TtsFailureCode.network, 'tls');
  } finally {
    unregister();
  }
}

/// GET 一个 JSON（声音列表之类）。响应体与 [ttsPostJson] 同一道上限
/// （[maxResponseBytes]，默认 [kTtsMaxResponseBytes]）。
Future<Object?> ttsGetJson({
  required HttpClient client,
  required Uri uri,
  Map<String, String> headers = const <String, String>{},
  TtsCancelToken? cancel,
  int maxResponseBytes = kTtsMaxResponseBytes,
  TtsErrorClassifier? classifyError,
}) async {
  final TtsCancelToken token = cancel ?? TtsCancelToken();
  try {
    final HttpClientRequest req = await client.getUrl(uri);
    headers.forEach(req.headers.set);
    final HttpClientResponse response = await req.close().timeout(
      const Duration(seconds: 30),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw await _failureForErrorResponse(response, classifyError);
    }
    token.throwIfCancelled();
    return await _readJsonBody(
      response,
      timeout: const Duration(seconds: 30),
      maxBytes: maxResponseBytes,
    );
  } on TtsFailure {
    rethrow;
  } on FormatException {
    throw const TtsFailure(TtsFailureCode.badResponse, 'json');
  } on TimeoutException {
    throw const TtsFailure(TtsFailureCode.timeout);
  } on SocketException {
    throw const TtsFailure(TtsFailureCode.network);
  } on HttpException {
    throw const TtsFailure(TtsFailureCode.network);
  } on HandshakeException {
    throw const TtsFailure(TtsFailureCode.network, 'tls');
  }
}

/// POST 一个 JSON 并解析 JSON 响应（Google 这类把音频 base64 包在 JSON 里的引擎）。
/// [sendBody] 为 false 时发空请求体（参数全在 query 里的接口，如 VOICEVOX
/// `/audio_query`），[body] 被忽略。
Future<Object?> ttsPostJson({
  required HttpClient client,
  required Uri uri,
  required Object? body,
  required TtsCancelToken cancel,
  Map<String, String> headers = const <String, String>{},
  int maxResponseBytes = kTtsMaxResponseBytes,
  bool sendBody = true,
}) => ttsSendForJson(
  client: client,
  method: 'POST',
  uri: uri,
  cancel: cancel,
  headers: <String, String>{
    if (sendBody)
      HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
    ...headers,
  },
  body: sendBody ? utf8.encode(jsonEncode(body)) : const <int>[],
  maxResponseBytes: maxResponseBytes,
);

/// 发一个任意方法的请求并把 2xx 响应体解析成 JSON（合成接口返回 JSON 包装的音频时用）。
/// 与 [ttsSendToFile] 同一套取消 / 时限 / 错误归一；[body] 为 null 时不写请求体。
Future<Object?> ttsSendForJson({
  required HttpClient client,
  required String method,
  required Uri uri,
  required TtsCancelToken cancel,
  Map<String, String> headers = const <String, String>{},
  List<int>? body,
  int maxResponseBytes = kTtsMaxResponseBytes,
  TtsErrorClassifier? classifyError,
}) async {
  cancel.throwIfCancelled();
  HttpClientRequest? request;
  final void Function() unregister = cancel.onCancel(() {
    request?.abort(const TtsFailure(TtsFailureCode.cancelled));
  });
  try {
    final HttpClientRequest req = await client.openUrl(method, uri);
    request = req;
    cancel.throwIfCancelled();
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) {
      req.contentLength = body.length;
      if (body.isNotEmpty) req.add(body);
    }
    final HttpClientResponse response = await req.close().timeout(
      kTtsRequestTimeout,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw await _failureForErrorResponse(response, classifyError);
    }
    final Object? decoded = await _readJsonBody(
      response,
      timeout: kTtsRequestTimeout,
      maxBytes: maxResponseBytes,
    );
    cancel.throwIfCancelled();
    return decoded;
  } on TtsFailure {
    rethrow;
  } on FormatException {
    throw const TtsFailure(TtsFailureCode.badResponse, 'json');
  } on TimeoutException {
    throw const TtsFailure(TtsFailureCode.timeout);
  } on SocketException {
    throw const TtsFailure(TtsFailureCode.network);
  } on HttpException {
    if (cancel.isCancelled) throw const TtsFailure(TtsFailureCode.cancelled);
    throw const TtsFailure(TtsFailureCode.network);
  } on HandshakeException {
    throw const TtsFailure(TtsFailureCode.network, 'tls');
  } finally {
    unregister();
  }
}

/// 把 JSON 里的 base64 音频写进 [outputPath]。没有音频按临时失败交给重试层（与
/// [ttsSendToFile] 的空响应同一口径），编码坏了是 badResponse。
Future<void> ttsWriteBase64Audio(Object? content, String outputPath) async {
  if (content is! String || content.isEmpty) {
    throw const TtsFailure.withRetry(
      TtsFailureCode.badResponse,
      detail: 'empty',
      transient: true,
    );
  }
  try {
    await File(outputPath).writeAsBytes(base64Decode(content), flush: true);
  } on FormatException {
    throw const TtsFailure(TtsFailureCode.badResponse, 'base64');
  }
}

/// SSML 文本转义。
String ttsEscapeXml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
