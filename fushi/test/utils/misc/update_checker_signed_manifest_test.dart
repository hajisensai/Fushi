import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/updates/update_manifest_signature.dart';

// BUG-6456：清单可能来自第三方镜像。内置公钥后，镜像给的任何内容都不能决定装什么：
// 清单要验签、不能重放旧的，GitHub API 只认直连，没有哈希的包不用。

final String _digest = 'ab' * 32;

Uint8List _privateKey(int seed) => Uint8List(32)..[31] = seed;
final List<String> _trusted = <String>[
  base64Encode(FushiComputeCrypto.instance.p256PublicKey(_privateKey(7))),
];

Map<String, dynamic> _asset(String version, {String? sha256}) =>
    <String, dynamic>{
      'name': 'fushi-$version-windows-setup.exe',
      'browser_download_url':
          'https://github.com/hajisensai/fushi/releases/download/v$version/'
          'fushi-$version-windows-setup.exe',
      if (sha256 != null) 'sha256': sha256,
    };

String _manifest(
  String version, {
  bool prerelease = false,
  bool withDigest = true,
}) => jsonEncode(<String, dynamic>{
  'schemaVersion': kUpdateManifestSchemaVersion,
  'version': version,
  'tag': 'v$version',
  'prerelease': prerelease,
  'notes': '',
  'assets': <Map<String, dynamic>>[
    _asset(version, sha256: withDigest ? _digest : null),
  ],
});

String _signed(String manifest, {int at = 1000, int seed = 7}) {
  final List<int> bytes = utf8.encode(manifest);
  return jsonEncode(<String, Object?>{
    'payload': base64Encode(bytes),
    'signedAt': at,
    'signature': base64Encode(
      FushiComputeCrypto.instance.p256SignSha256(
        _privateKey(seed),
        updateManifestSigningInput(at, bytes),
      ),
    ),
  });
}

String _apiRelease(String version) => jsonEncode(<String, dynamic>{
  'tag_name': 'v$version',
  'prerelease': false,
  'draft': false,
  'body': '',
  'assets': <Map<String, dynamic>>[_asset(version, sha256: _digest)],
});

void main() {
  final String signedUrl = signedManifestUrl(kStableManifestUrl);
  const String apiUrl =
      'https://api.github.com/repos/$kGitHubRepo/releases/latest';
  late String stored;

  setUp(() {
    stored = '';
    updateManifestFloorReader = () => stored;
    updateManifestFloorWriter = (String value) async => stored = value;
  });
  tearDown(() {
    updateManifestFloorReader = () => '';
    updateManifestFloorWriter = (String value) async {};
  });

  /// 所有镜像前缀都按 [mirror] 应答，直连按 [direct]；返回选到的 tag 与请求过的 URL。
  Future<({List<Map<String, dynamic>> releases, List<String> asked})> fetch({
    Map<String, String> direct = const <String, String>{},
    Map<String, String> mirror = const <String, String>{},
    List<String>? publicKeys,
    UpdateChannel channel = UpdateChannel.stable,
  }) async {
    final List<String> asked = <String>[];
    final List<Map<String, dynamic>> releases =
        await UpdateChecker.fetchReleasesForChannelForTest(
          _FakeHttpClient((String url) {
            asked.add(url);
            for (final String prefix in updateCheckProxyPrefixes) {
              if (url.startsWith(prefix)) {
                return mirror[url.substring(prefix.length)];
              }
            }
            return direct[url];
          }),
          channel,
          publicKeys: publicKeys ?? _trusted,
        );
    return (releases: releases, asked: asked);
  }

  List<Object?> tags(List<Map<String, dynamic>> releases) => <Object?>[
    for (final Map<String, dynamic> r in releases) r['tag_name'],
  ];

  test('直连不通时，镜像给的签名清单可用，并记下签名时刻', () async {
    final result = await fetch(
      mirror: <String, String>{signedUrl: _signed(_manifest('9.0.0'))},
    );
    expect(tags(result.releases), <String>['v9.0.0']);
    expect(signedManifestFloor(stored, UpdateChannel.stable), 1000);
  });

  test('镜像伪造的一切都不采用：清单、API 响应、302 跳转', () async {
    final result = await fetch(
      mirror: <String, String>{
        signedUrl: _signed(_manifest('9.9.9'), seed: 9),
        kStableManifestUrl: _manifest('9.9.9'),
        apiUrl: _apiRelease('9.9.9'),
      },
    );
    expect(result.releases, isEmpty);
    expect(stored, isEmpty);
    expect(result.asked, isNot(contains(kStableManifestUrl)));
    expect(result.asked, isNot(contains(kStableReleasesLatestUrl)));
    expect(
      result.asked.where((String u) => u.contains('api.github.com')),
      everyElement(startsWith('https://api.github.com/')),
    );
  });

  test('镜像抢先返回伪造清单，不影响直连给的真清单', () async {
    final result = await fetch(
      direct: <String, String>{signedUrl: _signed(_manifest('9.0.0'))},
      mirror: <String, String>{signedUrl: _signed(_manifest('9.9.9'), seed: 9)},
    );
    expect(tags(result.releases), <String>['v9.0.0']);
  });

  test('接受过新清单后，重放旧的签名清单不采用；重签的旧版本可以', () async {
    await fetch(
      direct: <String, String>{
        signedUrl: _signed(_manifest('9.1.0'), at: 2000),
      },
    );
    final replay = await fetch(
      mirror: <String, String>{
        signedUrl: _signed(_manifest('9.0.0'), at: 1000),
      },
    );
    expect(replay.releases, isEmpty);

    // 维护者撤回 9.1.0：清单改回 9.0.0 重签，签名时刻更新。
    final withdrawn = await fetch(
      mirror: <String, String>{
        signedUrl: _signed(_manifest('9.0.0'), at: 3000),
      },
    );
    expect(tags(withdrawn.releases), <String>['v9.0.0']);
    expect(signedManifestFloor(stored, UpdateChannel.stable), 3000);
  });

  test('别的通道的签名清单冒充正式版不采用，也不抬高正式版下限', () async {
    final result = await fetch(
      mirror: <String, String>{
        signedUrl: _signed(
          _manifest('9.0.0-beta.5', prerelease: true),
          at: 9000,
        ),
      },
    );
    expect(result.releases, isEmpty);
    expect(signedManifestFloor(stored, UpdateChannel.stable), 0);
  });

  test('没有签名清单时回退直连 API；没有哈希的包去掉', () async {
    final api = await fetch(
      direct: <String, String>{apiUrl: _apiRelease('9.0.0')},
    );
    expect(tags(api.releases), <String>['v9.0.0']);
    expect(api.releases.single['assets'], hasLength(1));

    final noDigest = await fetch(
      direct: <String, String>{
        signedUrl: _signed(_manifest('9.0.0', withDigest: false)),
      },
    );
    expect(noDigest.releases.single['assets'], isEmpty);
  });

  test('没有内置公钥时照旧读未签名的清单', () async {
    final result = await fetch(
      mirror: <String, String>{
        kStableManifestUrl: _manifest('9.0.0', withDigest: false),
      },
      publicKeys: const <String>[],
    );
    expect(tags(result.releases), <String>['v9.0.0']);
    expect(result.releases.single['assets'], hasLength(1));
    expect(result.asked, isNot(contains(signedUrl)));
    expect(stored, isEmpty);
  });
}

/// 只实现 GET：[answer] 给出 200 响应体，null = 404。
class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.answer);

  final String? Function(String url) answer;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeRequest(answer(url.toString()));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.body);

  final String? body;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => _FakeResponse(body);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  String? value(String name) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  _FakeResponse(String? body)
    : statusCode = body == null ? HttpStatus.notFound : HttpStatus.ok,
      super(Stream<List<int>>.value(utf8.encode(body ?? '')));

  @override
  final int statusCode;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
