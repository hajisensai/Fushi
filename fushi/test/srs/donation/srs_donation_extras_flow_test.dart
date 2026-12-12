// 复习历史捐赠的附加文件（srs_donation_flow.dart）：和 .revlog 同一次上传、失败不算捐赠失败而留待补传、
// 下次查状态时补传、对不上 / 撤回时作废。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_flow.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _donorId = '0123456789abcdef0123456789abcdef';
final String _donorKey = 'a' * 64;
const int _revlogAt = 1764000000000;

Map<String, Object?> _status({bool extras = false, int at = _revlogAt}) =>
    <String, Object?>{
      'donated': true,
      'reviews': 10,
      'cards': 3,
      'updatedAt': at,
      'format': 'revlog',
      if (extras) 'extrasBytes': 4,
      if (extras) 'extrasUpdatedAt': at + 5,
    };

void main() {
  late Directory tmp;
  late Directory pending;
  late File revlog;
  late File extras;
  final List<int> extrasBytes = <int>[0x1f, 0x8b, 1, 2];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('srs_donation_extras_');
    pending = Directory('${tmp.path}/pending');
    revlog = File('${tmp.path}/d.revlog')..writeAsBytesSync(<int>[0x0a, 0]);
    extras = File('${tmp.path}/d.extras.json.gz')
      ..writeAsBytesSync(extrasBytes);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<Directory> pendingRoot() async => pending;
  List<String> pendingNames() => pending.existsSync()
      ? <String>[
          for (final FileSystemEntity e in pending.listSync())
            e.uri.pathSegments.last,
        ]
      : <String>[];

  /// PUT .revlog 回 [mainStatus]，PUT extras 回 [extrasCode]（200 时带 extras 的状态）。
  (SrsDonationClient, List<http.BaseRequest>) clientWith({
    int extrasCode = 200,
    int mainCode = 200,
  }) {
    final List<http.BaseRequest> seen = <http.BaseRequest>[];
    final MockClient mock = MockClient.streaming((
      http.BaseRequest req,
      http.ByteStream body,
    ) async {
      seen.add(req);
      final List<int> bytes = await body.toBytes();
      final bool isExtras = req.url.path.endsWith('/extras');
      if (isExtras) expect(bytes, extrasBytes);
      final int code = isExtras ? extrasCode : mainCode;
      final String text = code == 200
          ? jsonEncode(_status(extras: isExtras))
          : '{"error":"x"}';
      return http.StreamedResponse(
        Stream<List<int>>.value(utf8.encode(text)),
        code,
      );
    });
    return (
      SrsDonationClient(
        clientFactory: () => mock,
        baseUrl: Uri.parse('https://rank.example.test'),
      ),
      seen,
    );
  }

  Future<SrsDonationStatus> upload(SrsDonationClient client) =>
      uploadSrsDonationFiles(
        client: client,
        donorId: _donorId,
        donorKey: _donorKey,
        file: revlog,
        extras: extras,
        counts: const SrsDonationCounts(
          reviewCount: 10,
          cardCount: 3,
          firstReviewAt: null,
        ),
        appVersion: '1.0.0',
        pendingRoot: pendingRoot,
      );

  test('同一次捐赠：先 .revlog 再附加文件（同鉴权、带对齐的 updatedAt）', () async {
    final (SrsDonationClient client, List<http.BaseRequest> seen) =
        clientWith();
    final SrsDonationStatus s = await upload(client);
    expect(seen.map((http.BaseRequest r) => r.url.path), <String>[
      '/v1/srs-donations/$_donorId',
      '/v1/srs-donations/$_donorId/extras',
    ]);
    final http.BaseRequest x = seen[1];
    expect(x.method, 'PUT');
    expect(x.headers['Authorization'], 'Bearer $_donorKey');
    expect(x.headers['Content-Type'], 'application/gzip');
    expect(x.headers['x-donation-revlog-updated-at'], '$_revlogAt');
    expect(s.hasExtras, isTrue);
    expect(s.needsExtras, isFalse);
    expect(pendingNames(), isEmpty);
  });

  test('附加文件上传失败：捐赠照算成功，附加文件留待补传', () async {
    final (SrsDonationClient client, _) = clientWith(extrasCode: 503);
    final SrsDonationStatus s = await upload(client);
    expect(s.donated, isTrue);
    expect(s.needsExtras, isTrue);
    expect(pendingNames(), <String>['$_donorId-$_revlogAt.extras.json.gz']);
  });

  test('附加文件 409 / 413 / 415（对齐的 .revlog 已变或文件被拒）：不留待补传', () async {
    for (final int code in <int>[409, 413, 415]) {
      final (SrsDonationClient client, _) = clientWith(extrasCode: code);
      expect((await upload(client)).donated, isTrue);
      expect(pendingNames(), isEmpty, reason: '$code');
    }
  });

  test('.revlog 上传失败：整次捐赠失败，不传附加文件', () async {
    final (SrsDonationClient client, List<http.BaseRequest> seen) = clientWith(
      mainCode: 500,
    );
    await expectLater(upload(client), throwsA(isA<SrsDonationHttpException>()));
    expect(seen, hasLength(1));
    expect(pendingNames(), isEmpty);
  });

  test('新一次捐赠作废旧的待补传', () async {
    pending.createSync(recursive: true);
    File(
      '${pending.path}/$_donorId-1.extras.json.gz',
    ).writeAsBytesSync(<int>[1]);
    final (SrsDonationClient client, _) = clientWith();
    await upload(client);
    expect(pendingNames(), isEmpty);
  });

  group('补传', () {
    void keep(int at) {
      pending.createSync(recursive: true);
      File(
        '${pending.path}/$_donorId-$at.extras.json.gz',
      ).writeAsBytesSync(extrasBytes);
    }

    Future<SrsDonationStatus> retry(
      SrsDonationClient client,
      SrsDonationStatus status,
    ) => retrySrsDonationPendingExtras(
      client: client,
      donorId: _donorId,
      donorKey: _donorKey,
      status: status,
      pendingRoot: pendingRoot,
    );

    final SrsDonationStatus missing = SrsDonationStatus.fromJson(_status());

    test('服务端缺附加文件、待补传对得上：补传成功后删掉', () async {
      keep(_revlogAt);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      final SrsDonationStatus s = await retry(client, missing);
      expect(seen.single.url.path, '/v1/srs-donations/$_donorId/extras');
      expect(seen.single.headers['x-donation-revlog-updated-at'], '$_revlogAt');
      expect(s.hasExtras, isTrue);
      expect(pendingNames(), isEmpty);
    });

    test('补传网络失败：留着下次再试，状态不变', () async {
      keep(_revlogAt);
      final (SrsDonationClient client, _) = clientWith(extrasCode: 503);
      final SrsDonationStatus s = await retry(client, missing);
      expect(s, same(missing));
      expect(pendingNames(), hasLength(1));
    });

    test('补传 409：作废', () async {
      keep(_revlogAt);
      final (SrsDonationClient client, _) = clientWith(extrasCode: 409);
      await retry(client, missing);
      expect(pendingNames(), isEmpty);
    });

    test('对不上服务端那份 .revlog / 服务端已有 / 已撤回：不传、删掉', () async {
      for (final SrsDonationStatus status in <SrsDonationStatus>[
        SrsDonationStatus.fromJson(_status(at: _revlogAt + 1)),
        SrsDonationStatus.fromJson(_status(extras: true)),
        const SrsDonationStatus.none(),
      ]) {
        keep(_revlogAt);
        final (SrsDonationClient client, List<http.BaseRequest> seen) =
            clientWith();
        expect(await retry(client, status), same(status));
        expect(seen, isEmpty);
        expect(pendingNames(), isEmpty);
      }
    });

    test('没有待补传：不发请求', () async {
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      expect(await retry(client, missing), same(missing));
      expect(seen, isEmpty);
    });

    test('撤回：删掉待补传', () async {
      keep(_revlogAt);
      await discardSrsDonationPendingExtras(_donorId, pendingRoot: pendingRoot);
      expect(pendingNames(), isEmpty);
    });
  });
}
