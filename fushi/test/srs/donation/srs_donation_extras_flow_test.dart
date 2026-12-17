// 复习历史捐赠的附加文件与内容文件（srs_donation_flow.dart）：和 .revlog 同一次上传（.revlog → 附加文件 → 内容文件）、
// 失败不算捐赠失败而留待补传、下次查状态时补传、对不上 / 撤回 / 用户关掉词与查词数据时作废。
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

/// 服务端的内容撤回代号（状态响应的 contentGen）。
const int _gen = 3;

Map<String, Object?> _status({
  bool extras = false,
  bool content = false,
  int at = _revlogAt,
  int gen = _gen,
}) => <String, Object?>{
  'donated': true,
  'reviews': 10,
  'cards': 3,
  'updatedAt': at,
  'format': 'revlog',
  'contentGen': gen,
  if (extras) 'extrasBytes': 4,
  if (extras) 'extrasUpdatedAt': at + 5,
  if (content) 'contentBytes': 30,
  if (content) 'contentUpdatedAt': at + 6,
};

void main() {
  late Directory tmp;
  late Directory pending;
  late File revlog;
  late File extras;
  late File content;
  final List<int> extrasBytes = <int>[0x1f, 0x8b, 1, 2];
  final List<int> contentBytes = <int>[
    ...'age-encryption.org/v1\n'.codeUnits,
    9,
  ];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('srs_donation_extras_');
    pending = Directory('${tmp.path}/pending');
    revlog = File('${tmp.path}/d.revlog')..writeAsBytesSync(<int>[0x0a, 0]);
    extras = File('${tmp.path}/d.extras.json.gz')
      ..writeAsBytesSync(extrasBytes);
    content = File('${tmp.path}/d.content.age')..writeAsBytesSync(contentBytes);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<Directory> pendingRoot() async => pending;
  List<String> pendingNames() => pending.existsSync()
      ? <String>[
          for (final FileSystemEntity e in pending.listSync())
            e.uri.pathSegments.last,
        ]
      : <String>[];

  /// PUT .revlog 回 [mainCode]，PUT extras 回 [extrasCode]（200 时带 extras 的状态），PUT content 回 [contentCode]
  /// （200 时带 extras 与 content 的状态）。
  (SrsDonationClient, List<http.BaseRequest>) clientWith({
    int extrasCode = 200,
    int mainCode = 200,
    int contentCode = 200,
  }) {
    final List<http.BaseRequest> seen = <http.BaseRequest>[];
    final MockClient mock = MockClient.streaming((
      http.BaseRequest req,
      http.ByteStream body,
    ) async {
      seen.add(req);
      final List<int> bytes = await body.toBytes();
      final bool isExtras = req.url.path.endsWith('/extras');
      final bool isContent = req.url.path.endsWith('/content');
      if (isExtras) expect(bytes, extrasBytes);
      if (isContent) expect(bytes, contentBytes);
      final int code = isExtras
          ? extrasCode
          : isContent
          ? contentCode
          : mainCode;
      final String text = code == 200
          ? jsonEncode(
              _status(extras: isExtras || isContent, content: isContent),
            )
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

  Future<SrsDonationStatus> upload(
    SrsDonationClient client, {
    bool withContent = false,
    String digest = '',
  }) => uploadSrsDonationFiles(
    client: client,
    donorId: _donorId,
    donorKey: _donorKey,
    file: revlog,
    extras: extras,
    content: withContent ? content : null,
    currentExclusions: () async => digest,
    counts: SrsDonationCounts(
      exclusionsDigest: digest,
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

  test('带内容文件：.revlog → 附加文件 → 内容文件（八位字节流、带对齐的 updatedAt）', () async {
    final (SrsDonationClient client, List<http.BaseRequest> seen) =
        clientWith();
    final SrsDonationStatus s = await upload(client, withContent: true);
    expect(seen.map((http.BaseRequest r) => r.url.path), <String>[
      '/v1/srs-donations/$_donorId',
      '/v1/srs-donations/$_donorId/extras',
      '/v1/srs-donations/$_donorId/content',
    ]);
    final http.BaseRequest c = seen[2];
    expect(c.method, 'PUT');
    expect(c.headers['Authorization'], 'Bearer $_donorKey');
    expect(c.headers['Content-Type'], 'application/octet-stream');
    expect(c.headers['x-donation-revlog-updated-at'], '$_revlogAt');
    expect(
      c.headers['x-donation-content-gen'],
      '$_gen',
      reason: '带上 .revlog 回包里的撤回代号',
    );
    expect(s.hasContent, isTrue);
    expect(s.needsContent, isFalse);
    expect(pendingNames(), isEmpty);
  });

  test('不带内容文件：不发 /content', () async {
    final (SrsDonationClient client, List<http.BaseRequest> seen) =
        clientWith();
    final SrsDonationStatus s = await upload(client);
    expect(seen, hasLength(2));
    expect(s.needsContent, isTrue);
  });

  test('内容文件上传失败：捐赠照算成功，只留内容文件待补传；附加文件失败不挡内容文件', () async {
    final (SrsDonationClient client, List<http.BaseRequest> seen) = clientWith(
      contentCode: 503,
    );
    final SrsDonationStatus s = await upload(client, withContent: true);
    expect(s.donated, isTrue);
    expect(s.hasExtras, isTrue);
    expect(pendingNames(), <String>['$_donorId-$_revlogAt-$_gen.content.age']);

    pending.deleteSync(recursive: true);
    final (SrsDonationClient c2, List<http.BaseRequest> seen2) = clientWith(
      extrasCode: 503,
    );
    final SrsDonationStatus s2 = await upload(c2, withContent: true);
    expect(seen2, hasLength(3));
    expect(s2.hasContent, isTrue);
    expect(pendingNames(), <String>[
      '$_donorId-$_revlogAt-$_gen.extras.json.gz',
    ]);
    expect(seen, hasLength(3));
  });

  test('附加文件上传失败：捐赠照算成功，附加文件留待补传', () async {
    final (SrsDonationClient client, _) = clientWith(extrasCode: 503);
    final SrsDonationStatus s = await upload(client);
    expect(s.donated, isTrue);
    expect(s.needsExtras, isTrue);
    expect(pendingNames(), <String>[
      '$_donorId-$_revlogAt-$_gen.extras.json.gz',
    ]);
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
    void keep(int at, {int gen = _gen}) {
      pending.createSync(recursive: true);
      File(
        '${pending.path}/$_donorId-$at-$gen.extras.json.gz',
      ).writeAsBytesSync(extrasBytes);
    }

    Future<SrsDonationStatus> retry(
      SrsDonationClient client,
      SrsDonationStatus status, {
      bool contentAllowed = true,
      String currentDigest = '',
    }) => retrySrsDonationPendingUploads(
      client: client,
      donorId: _donorId,
      donorKey: _donorKey,
      status: status,
      contentAllowed: contentAllowed,
      currentExclusions: () async => currentDigest,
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

    void keepContent(int at, {int gen = _gen}) {
      pending.createSync(recursive: true);
      File(
        '${pending.path}/$_donorId-$at-$gen.content.age',
      ).writeAsBytesSync(contentBytes);
    }

    test('服务端缺内容文件、用户仍选包含：补传后删掉', () async {
      keepContent(_revlogAt);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      final SrsDonationStatus s = await retry(
        client,
        SrsDonationStatus.fromJson(_status(extras: true)),
      );
      expect(seen.single.url.path, '/v1/srs-donations/$_donorId/content');
      expect(seen.single.headers['x-donation-content-gen'], '$_gen');
      expect(s.hasContent, isTrue);
      expect(pendingNames(), isEmpty);
    });

    test('排除名单没变：加过密的文件仍可补传，文件名只带摘要', () async {
      final String digest = 'b' * 64;
      final (SrsDonationClient offline, _) = clientWith(contentCode: 503);
      final SrsDonationStatus status = await upload(
        offline,
        withContent: true,
        digest: digest,
      );
      expect(pendingNames(), <String>[
        '$_donorId-$_revlogAt-$_gen.$digest.content.age',
      ]);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      await retry(client, status, currentDigest: digest);
      expect(seen.single.url.path, '/v1/srs-donations/$_donorId/content');
      expect(pendingNames(), isEmpty);
    });

    test('导出后又排除了卡：不再补传旧密文，附加文件仍补传', () async {
      keep(_revlogAt);
      keepContent(_revlogAt);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      await retry(client, missing, currentDigest: 'a' * 64);
      expect(seen.single.url.path, '/v1/srs-donations/$_donorId/extras');
      expect(pendingNames(), isEmpty);
    });

    test('留下内容文件之后关掉过词与查词数据（撤回代号变了）：不传、删掉', () async {
      keepContent(_revlogAt, gen: _gen - 1);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      await retry(client, SrsDonationStatus.fromJson(_status(extras: true)));
      expect(seen, isEmpty);
      expect(pendingNames(), isEmpty);
    });

    test('不带撤回代号的旧名待补传：说不清取自哪一版，不传', () async {
      pending.createSync(recursive: true);
      File(
        '${pending.path}/$_donorId-$_revlogAt.content.age',
      ).writeAsBytesSync(contentBytes);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      await retry(client, SrsDonationStatus.fromJson(_status(extras: true)));
      expect(seen, isEmpty);
    });

    test('附加文件与内容文件都待补传：两个都补', () async {
      keep(_revlogAt);
      keepContent(_revlogAt);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      final SrsDonationStatus s = await retry(client, missing);
      expect(seen.map((http.BaseRequest r) => r.url.path), <String>[
        '/v1/srs-donations/$_donorId/extras',
        '/v1/srs-donations/$_donorId/content',
      ]);
      expect(s.hasExtras && s.hasContent, isTrue);
      expect(pendingNames(), isEmpty);
    });

    test('用户已关掉词与查词数据：待补传的内容文件不传、删掉', () async {
      keepContent(_revlogAt);
      final (SrsDonationClient client, List<http.BaseRequest> seen) =
          clientWith();
      await retry(
        client,
        SrsDonationStatus.fromJson(_status(extras: true)),
        contentAllowed: false,
      );
      expect(seen, isEmpty);
      expect(pendingNames(), isEmpty);
    });

    test('撤回：两种待补传都删掉', () async {
      keep(_revlogAt);
      keepContent(_revlogAt);
      await discardSrsDonationPendingUploads(
        _donorId,
        pendingRoot: pendingRoot,
      );
      expect(pendingNames(), isEmpty);
    });
  });
}
