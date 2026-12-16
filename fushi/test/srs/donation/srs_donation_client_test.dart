import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const String donorId = '0123456789abcdef0123456789abcdef';
  final String donorKey = 'a' * 64;
  final Uri base = Uri.parse('https://rank.example.test');
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('srs_donation_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  SrsDonationClient clientWith(MockClient mock) =>
      SrsDonationClient(clientFactory: () => mock, baseUrl: base);

  test('PUT 流式上传原始字节、带鉴权与统计头、报进度，解析返回', () async {
    final List<int> bytes = <int>[
      0x50, 0x4b, 0x03, 0x04, // PK\x03\x04
      for (int i = 0; i < 200000; i++) i % 251,
    ];
    final File file = File('${tmp.path}/x.apkg')..writeAsBytesSync(bytes);
    late http.BaseRequest seen;
    late List<int> body;
    final MockClient mock = MockClient.streaming((
      http.BaseRequest request,
      http.ByteStream stream,
    ) async {
      seen = request;
      body = await stream.toBytes();
      return http.StreamedResponse(
        Stream<List<int>>.value(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'donated': true,
              'reviews': 1234,
              'cards': 56,
              'updatedAt': 1764000000000,
              'format': 'revlog',
            }),
          ),
        ),
        200,
      );
    });
    final List<(int, int)> progress = <(int, int)>[];
    final SrsDonationStatus status = await clientWith(mock).upload(
      donorId: donorId,
      donorKey: donorKey,
      file: file,
      reviews: 1234,
      cards: 56,
      appVersion: '1.2.3',
      onProgress: (int sent, int total) => progress.add((sent, total)),
    );
    expect(seen.method, 'PUT');
    expect(
      seen.url.toString(),
      'https://rank.example.test/v1/srs-donations/$donorId',
    );
    expect(seen.headers['Authorization'], 'Bearer $donorKey');
    expect(seen.headers['Content-Type'], 'application/octet-stream');
    expect(seen.headers['x-donation-format'], 'revlog');
    expect(seen.headers['x-donation-reviews'], '1234');
    expect(seen.headers['x-donation-cards'], '56');
    expect(seen.headers['x-donation-app-version'], '1.2.3');
    expect(seen.contentLength, bytes.length);
    expect(body, bytes);
    expect(progress.first, (0, bytes.length));
    expect(progress.last, (bytes.length, bytes.length));
    expect(status.donated, isTrue);
    expect(status.donation?.reviews, 1234);
    expect(status.donation?.cards, 56);
    expect(status.donation?.legacyFormat, isFalse);
    expect(
      status.donation?.updatedAt,
      DateTime.fromMillisecondsSinceEpoch(1764000000000),
    );
  });

  test('GET 解析状态与格式；无记录 donated=false', () async {
    int calls = 0;
    final MockClient mock = MockClient((http.Request request) async {
      calls++;
      expect(request.method, 'GET');
      expect(request.headers['Authorization'], 'Bearer $donorKey');
      return switch (calls) {
        1 => http.Response(
          jsonEncode(<String, Object?>{
            'donated': true,
            'reviews': 5000,
            'cards': 300,
            'updatedAt': '2026-11-20T10:00:00Z',
            'format': 'apkg',
          }),
          200,
        ),
        // 服务端还没升级（不回 format）：不当旧格式。
        2 => http.Response(
          jsonEncode(<String, Object?>{
            'donated': true,
            'reviews': 1,
            'cards': 1,
            'updatedAt': 1,
          }),
          200,
        ),
        _ => http.Response('{"donated":false}', 200),
      };
    });
    final SrsDonationClient client = clientWith(mock);
    final SrsDonationStatus a = await client.status(
      donorId: donorId,
      donorKey: donorKey,
    );
    expect(a.donated, isTrue);
    expect(a.donation?.reviews, 5000);
    expect(a.donation?.cards, 300);
    expect(a.donation?.updatedAt, DateTime.utc(2026, 11, 20, 10));
    expect(a.donation?.legacyFormat, isTrue, reason: '旧格式 .apkg');
    final SrsDonationStatus unknown = await client.status(
      donorId: donorId,
      donorKey: donorKey,
    );
    expect(unknown.donation?.legacyFormat, isFalse);
    final SrsDonationStatus b = await client.status(
      donorId: donorId,
      donorKey: donorKey,
    );
    expect(b.donated, isFalse);
    expect(b.donation, isNull);
  });

  test('状态带附加文件字段：hasExtras / needsExtras', () async {
    final SrsDonationStatus with_ =
        SrsDonationStatus.fromJson(<String, Object?>{
          'donated': true,
          'reviews': 1,
          'cards': 1,
          'updatedAt': 5,
          'format': 'revlog',
          'extrasBytes': 9,
          'extrasUpdatedAt': 6,
        });
    expect(with_.hasExtras, isTrue);
    expect(with_.needsExtras, isFalse);
    final SrsDonationStatus without = SrsDonationStatus.fromJson(
      <String, Object?>{
        'donated': true,
        'reviews': 1,
        'cards': 1,
        'updatedAt': 5,
        'format': 'revlog',
      },
    );
    expect(without.needsExtras, isTrue);
    // 旧格式 .apkg 不带附加文件，也不该补传。
    final SrsDonationStatus legacy = SrsDonationStatus.fromJson(
      <String, Object?>{
        'donated': true,
        'reviews': 1,
        'cards': 1,
        'updatedAt': 5,
        'format': 'apkg',
      },
    );
    expect(legacy.needsExtras, isFalse);
    expect(const SrsDonationStatus.none().needsExtras, isFalse);
  });

  test('PUT extras：附加文件原始字节、gzip 类型、对齐的 updatedAt；409 带状态码', () async {
    final File file = File('${tmp.path}/x.extras.json.gz')
      ..writeAsBytesSync(<int>[0x1f, 0x8b, 3]);
    late http.Request seen;
    int code = 200;
    final MockClient mock = MockClient((http.Request request) async {
      seen = request;
      return code == 200
          ? http.Response(
              jsonEncode(<String, Object?>{
                'donated': true,
                'reviews': 1,
                'cards': 1,
                'updatedAt': 1764000000000,
                'format': 'revlog',
                'extrasBytes': 3,
                'extrasUpdatedAt': 1764000000009,
              }),
              200,
            )
          : http.Response('{"error":"revlog_changed"}', code);
    });
    final SrsDonationClient client = clientWith(mock);
    final SrsDonationStatus s = await client.uploadExtras(
      donorId: donorId,
      donorKey: donorKey,
      file: file,
      revlogUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1764000000000),
    );
    expect(seen.method, 'PUT');
    expect(
      seen.url.toString(),
      'https://rank.example.test/v1/srs-donations/$donorId/extras',
    );
    expect(seen.headers['Authorization'], 'Bearer $donorKey');
    expect(seen.headers['Content-Type'], 'application/gzip');
    expect(seen.headers['x-donation-revlog-updated-at'], '1764000000000');
    expect(seen.bodyBytes, <int>[0x1f, 0x8b, 3]);
    expect(s.hasExtras, isTrue);
    code = 409;
    await expectLater(
      client.uploadExtras(
        donorId: donorId,
        donorKey: donorKey,
        file: file,
        revlogUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
      ),
      throwsA(
        isA<SrsDonationHttpException>().having(
          (SrsDonationHttpException e) => e.statusCode,
          'statusCode',
          kSrsDonationExtrasStaleStatus,
        ),
      ),
    );
  });

  // BUG：PUT 曾只回 {donated, updatedAt}，页面拿 `reviews ?? 0` 显示「捐出 0 次」。捐过却缺计数 = 坏响应，
  // 不许静默补 0。
  test('donated=true 缺 reviews / cards / updatedAt 按坏响应报错', () async {
    for (final Map<String, Object?> body in <Map<String, Object?>>[
      <String, Object?>{'donated': true, 'updatedAt': 1764000000000},
      <String, Object?>{'donated': true, 'reviews': 1, 'updatedAt': 1},
      <String, Object?>{'donated': true, 'reviews': 1, 'cards': 1},
    ]) {
      final MockClient mock = MockClient(
        (http.Request request) async => http.Response(jsonEncode(body), 200),
      );
      await expectLater(
        clientWith(mock).status(donorId: donorId, donorKey: donorKey),
        throwsA(isA<SrsDonationHttpException>()),
        reason: '$body',
      );
    }
  });

  test('DELETE 撤回', () async {
    late http.Request seen;
    final MockClient mock = MockClient((http.Request request) async {
      seen = request;
      return http.Response('{"donated":false}', 200);
    });
    await clientWith(mock).withdraw(donorId: donorId, donorKey: donorKey);
    expect(seen.method, 'DELETE');
    expect(seen.url.path, '/v1/srs-donations/$donorId');
    expect(seen.headers['Authorization'], 'Bearer $donorKey');
  });

  test('DELETE …/content 只删内容文件：回删除后的状态；失败抛带状态码的异常', () async {
    late http.Request seen;
    final MockClient mock = MockClient((http.Request request) async {
      seen = request;
      return http.Response(
        '{"donated":true,"reviews":5,"cards":2,"updatedAt":1000,'
        '"format":"revlog","extrasBytes":4,"extrasUpdatedAt":1001}',
        200,
      );
    });
    final SrsDonationStatus s = await clientWith(
      mock,
    ).deleteContent(donorId: donorId, donorKey: donorKey);
    expect(seen.method, 'DELETE');
    expect(seen.url.path, '/v1/srs-donations/$donorId/content');
    expect(seen.headers['Authorization'], 'Bearer $donorKey');
    expect(s.donated, isTrue);
    expect(s.hasContent, isFalse);
    expect(s.hasExtras, isTrue);
    await expectLater(
      clientWith(
        MockClient((http.Request r) async => http.Response('nope', 503)),
      ).deleteContent(donorId: donorId, donorKey: donorKey),
      throwsA(
        isA<SrsDonationHttpException>().having(
          (SrsDonationHttpException e) => e.statusCode,
          'statusCode',
          503,
        ),
      ),
    );
  });

  test('非 2xx 抛带状态码的异常（不重试）', () async {
    int calls = 0;
    final MockClient mock = MockClient((http.Request request) async {
      calls++;
      return http.Response('{"error":"forbidden"}', 403);
    });
    await expectLater(
      clientWith(mock).status(donorId: donorId, donorKey: donorKey),
      throwsA(
        isA<SrsDonationHttpException>().having(
          (SrsDonationHttpException e) => e.statusCode,
          'statusCode',
          403,
        ),
      ),
    );
    expect(calls, 1);
  });

  test('网络失败 / 坏 JSON 抛无状态码异常', () async {
    final SrsDonationClient broken = clientWith(
      MockClient(
        (http.Request request) async => throw const SocketException('x'),
      ),
    );
    await expectLater(
      broken.withdraw(donorId: donorId, donorKey: donorKey),
      throwsA(
        isA<SrsDonationHttpException>().having(
          (SrsDonationHttpException e) => e.statusCode,
          'statusCode',
          isNull,
        ),
      ),
    );
    final SrsDonationClient garbage = clientWith(
      MockClient((http.Request request) async => http.Response('<html>', 200)),
    );
    await expectLater(
      garbage.status(donorId: donorId, donorKey: donorKey),
      throwsA(isA<SrsDonationHttpException>()),
    );
  });

  test('默认指向 rank.fushi.moe', () async {
    late Uri seen;
    final SrsDonationClient client = SrsDonationClient(
      clientFactory: () => MockClient((http.Request request) async {
        seen = request.url;
        return http.Response('{"donated":false}', 200);
      }),
    );
    await client.status(donorId: donorId, donorKey: donorKey);
    expect(seen.toString(), 'https://rank.fushi.moe/v1/srs-donations/$donorId');
  });
}
