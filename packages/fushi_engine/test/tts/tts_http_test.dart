import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/tts/providers/tts_http.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:test/test.dart';

/// 本机回环上的假端点：每个请求都回 [body]（JSON 文本）。
Future<HttpServer> _serve(String body) async {
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  server.listen((HttpRequest request) async {
    try {
      await request.drain<void>();
      request.response.headers.contentType = ContentType.json;
      request.response.add(utf8.encode(body));
      await request.response.close();
    } catch (_) {
      // 客户端读到上限就断开：服务端写剩下的数据会失败，与被测行为无关。
    }
  });
  return server;
}

Matcher _tooLarge() => throwsA(
  isA<TtsFailure>()
      .having((TtsFailure f) => f.code, 'code', TtsFailureCode.badResponse)
      .having((TtsFailure f) => f.detail, 'detail', 'too large'),
);

void main() {
  late HttpClient client;
  final List<HttpServer> servers = <HttpServer>[];

  setUp(() => client = HttpClient());

  tearDown(() async {
    client.close(force: true);
    for (final HttpServer s in servers) {
      await s.close(force: true);
    }
    servers.clear();
  });

  Future<Uri> endpoint(String body) async {
    final HttpServer server = await _serve(body);
    servers.add(server);
    return Uri.parse('http://127.0.0.1:${server.port}/voices');
  }

  // 一个远超上限的合法 JSON 数组（约 8 KB）。
  final String big = jsonEncode(<String>[
    for (int i = 0; i < 400; i++) 'voice-$i-padding-padding',
  ]);

  test('ttsGetJson 解析上限内的声音列表', () async {
    final Uri uri = await endpoint('[{"name":"a"},{"name":"b"}]');
    final Object? json = await ttsGetJson(client: client, uri: uri);
    expect(json, isA<List<Object?>>());
    expect((json! as List<Object?>).length, 2);
  });

  test('ttsGetJson 响应体超过上限即失败，不整块读进内存', () async {
    final Uri uri = await endpoint(big);
    expect(utf8.encode(big).length, greaterThan(4096));
    await expectLater(
      ttsGetJson(client: client, uri: uri, maxResponseBytes: 1024),
      _tooLarge(),
    );
  });

  test('ttsGetJson 默认上限与合成同一道 kTtsMaxResponseBytes', () async {
    final Uri uri = await endpoint(big);
    // 远小于默认上限的正文照常解析（默认参数确实接上了常量而不是 0 / 无限）。
    final Object? json = await ttsGetJson(client: client, uri: uri);
    expect((json! as List<Object?>).length, 400);
    expect(kTtsMaxResponseBytes, 64 * 1024 * 1024);
  });

  test('ttsPostJson 按原始字节计上限（多字节字符不按字符数漏算）', () async {
    // 1000 个「声」= 3000 字节 UTF-8，但只有 1000 个字符。
    final String body = jsonEncode(<String>['声' * 1000]);
    final Uri uri = await endpoint(body);
    await expectLater(
      ttsPostJson(
        client: client,
        uri: uri,
        body: const <String, Object?>{},
        cancel: TtsCancelToken(),
        maxResponseBytes: 2048,
      ),
      _tooLarge(),
    );
  });

  group('unsupported parameter mapping', () {
    test(
      'parses OpenAI / VPTTS 400 unsupported_parameter without keeping body',
      () {
        const String body =
            '{"error":{"message":"instructions are not supported",'
            '"type":"invalid_request_error","param":"instructions",'
            '"code":"unsupported_parameter"}}';
        final List<int> bytes = utf8.encode(body);
        expect(ttsParseUnsupportedParameterError(bytes), (
          isUnsupported: true,
          param: 'instructions',
        ));

        final TtsFailure failure = ttsFailureForStatus(400, errorBody: bytes);
        expect(failure.code, TtsFailureCode.unsupportedParameter);
        expect(failure.param, 'instructions');
        expect(failure.detail, 'HTTP 400 (instructions)');
        expect(failure.detail, isNot(contains('not supported')));
      },
    );

    test('parses FastAPI 422 extra_forbidden location', () {
      const String body =
          '{"detail":[{"type":"extra_forbidden","loc":["body","instructions"],'
          '"msg":"Extra inputs are not permitted"}]}';
      final TtsFailure failure = ttsFailureForStatus(
        422,
        errorBody: utf8.encode(body),
      );
      expect(failure.code, TtsFailureCode.unsupportedParameter);
      expect(failure.param, 'instructions');
      expect(failure.detail, 'HTTP 422 (instructions)');
    });

    test('keeps unsupported_text and param=input as rejected', () {
      const String textRejected =
          '{"error":{"message":"text too long","code":"unsupported_text","param":"input"}}';
      expect(ttsParseUnsupportedParameterError(utf8.encode(textRejected)), (
        isUnsupported: false,
        param: null,
      ));
      expect(
        ttsFailureForStatus(400, errorBody: utf8.encode(textRejected)).code,
        TtsFailureCode.rejected,
      );
    });

    test(
      'sanitizes unsafe param names to null and never leaks response text',
      () {
        const String unsafe =
            '{"error":{"message":"secret leak Bearer sk-1234",'
            '"code":"unsupported_parameter","param":"bad param sk-1234!"}}';
        final TtsFailure failure = ttsFailureForStatus(
          400,
          errorBody: utf8.encode(unsafe),
        );
        expect(failure.code, TtsFailureCode.unsupportedParameter);
        expect(failure.param, isNull);
        expect(failure.detail, 'HTTP 400');
        expect(failure.detail, isNot(contains('sk-1234')));
      },
    );

    test(
      'ttsPostJson maps HTTP 400 unsupported_parameter from live response',
      () async {
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        servers.add(server);
        server.listen((HttpRequest request) async {
          await request.drain<void>();
          request.response.statusCode = 400;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            '{"error":{"message":"instructions are not supported","param":"instructions","code":"unsupported_parameter"}}',
          );
          await request.response.close();
        });

        await expectLater(
          ttsPostJson(
            client: client,
            uri: Uri.parse('http://127.0.0.1:${server.port}/v1/audio/speech'),
            body: const <String, Object?>{'instructions': 'sad'},
            cancel: TtsCancelToken(),
          ),
          throwsA(
            isA<TtsFailure>()
                .having(
                  (TtsFailure f) => f.code,
                  'code',
                  TtsFailureCode.unsupportedParameter,
                )
                .having((TtsFailure f) => f.param, 'param', 'instructions')
                .having(
                  (TtsFailure f) => f.detail,
                  'detail',
                  'HTTP 400 (instructions)',
                ),
          ),
        );
      },
    );

    Future<HttpServer> serveError(int status, String body) async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      servers.add(server);
      server.listen((HttpRequest request) async {
        await request.drain<void>();
        request.response.statusCode = status;
        request.response.headers.contentType = ContentType.json;
        request.response.write(body);
        await request.response.close();
      });
      return server;
    }

    Future<TtsFailure> failureOf(
      HttpServer server, {
      TtsErrorClassifier? classify,
    }) async {
      try {
        await ttsSendForJson(
          client: client,
          method: 'POST',
          uri: Uri.parse('http://127.0.0.1:${server.port}/x'),
          cancel: TtsCancelToken(),
          classifyError: classify,
        );
      } on TtsFailure catch (f) {
        return f;
      }
      throw StateError('expected a TtsFailure');
    }

    test('402 maps to quotaExceeded through the shared status table', () async {
      final TtsFailure f = await failureOf(await serveError(402, '{}'));
      expect(f.code, TtsFailureCode.quotaExceeded);
    });

    test('provider classifier sees the decoded body and wins', () async {
      final HttpServer server = await serveError(
        401,
        '{"detail":{"code":"quota_exceeded"}}',
      );
      final TtsFailure f = await failureOf(
        server,
        classify: (int status, Object? body, Duration? retryAfter) =>
            body is Map && (body['detail'] as Map)['code'] == 'quota_exceeded'
            ? const TtsFailure(TtsFailureCode.quotaExceeded)
            : null,
      );
      expect(f.code, TtsFailureCode.quotaExceeded);
    });

    test(
      'a classifier that declines falls through to unsupported-parameter detection',
      () async {
        final HttpServer server = await serveError(
          400,
          '{"error":{"message":"x","param":"instructions","code":"unsupported_parameter"}}',
        );
        final TtsFailure f = await failureOf(
          server,
          classify: (int status, Object? body, Duration? retryAfter) => null,
        );
        expect(f.code, TtsFailureCode.unsupportedParameter);
        expect(f.param, 'instructions');
      },
    );

    test('an unparsable error body falls back to the status code', () async {
      final HttpServer server = await serveError(401, 'not json');
      final TtsFailure f = await failureOf(
        server,
        classify: (int status, Object? body, Duration? retryAfter) =>
            body == null
            ? null
            : const TtsFailure(TtsFailureCode.quotaExceeded),
      );
      expect(f.code, TtsFailureCode.unauthorized);
    });
  });
}
