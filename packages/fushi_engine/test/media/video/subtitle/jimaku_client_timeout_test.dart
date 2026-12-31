import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_net_trust/testing.dart';
import 'package:test/test.dart';

/// Jimaku 收下请求不再应答时，每个出口（搜索 / 列文件 / 下载 / 预热）都会超时收场。
/// 真 socket：假 `http.Client` 测不出「响应头到了、正文停在半路」。
void main() {
  late HttpServer server;
  late JimakuClient client;

  /// 先发出多少正文再停住；null = 连响应头都不回。
  late int? bodyBytes;

  /// 非空：每 100 毫秒发一个字节，发这么多个。
  int? trickle;

  setUp(() async {
    bodyBytes = null;
    trickle = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest request) async {
      if (trickle case final int count) {
        request.response
          ..contentLength = count
          ..bufferOutput = false;
        for (int i = 0; i < count; i++) {
          request.response.add(<int>[i]);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        await request.response.close();
        return;
      }
      final int? sent = bodyBytes;
      if (sent == null) return;
      request.response
        ..contentLength = sent + 1
        ..add(List<int>.filled(sent, 0x20));
      unawaited(request.response.flush());
    });
    client = JimakuClient(
      apiKey: 'k',
      requestTimeout: const Duration(milliseconds: 300),
      client: createAppHttpIoClient(
        configure: (HttpClient inner) => connectOnlyTo(
          inner,
          () => Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
        ),
      ),
    );
  });

  tearDown(() async {
    client.close();
    await server.close(force: true);
  });

  for (final int? sent in <int?>[null, 10]) {
    final String where = sent == null ? '不回响应头' : '正文停在半路';
    test('$where：搜索 / 列文件 / 下载都超时', () async {
      bodyBytes = sent;
      for (final Future<Object?> Function() call
          in <Future<Object?> Function()>[
            () => client.searchByAnilistId(1, throwOnError: true),
            () => client.listFiles(1, throwOnError: true),
            () => client.getEntry(1),
            () => client.downloadFile(
              'https://jimaku.cc/f/1',
              throwOnError: true,
            ),
          ]) {
        await expectLater(call(), throwsA(isA<TimeoutException>()));
      }
    });
  }

  test('正文一直有数据：总时长超过上限也收完整', () async {
    trickle = 8;
    final Uint8List? body = await client.downloadFile(
      'https://jimaku.cc/f/1',
      throwOnError: true,
    );
    expect(body, <int>[0, 1, 2, 3, 4, 5, 6, 7]);
  });

  test('预热没应答：预热自己收场，之后的正式请求不被它挡住', () async {
    final Future<void> warming = client.warmUpConnection();
    await expectLater(
      client.listFiles(1, throwOnError: true),
      throwsA(isA<TimeoutException>()),
    );
    await warming;
  });
}
