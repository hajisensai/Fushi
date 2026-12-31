import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_extension_tokens.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:fushi_engine/sync/remote_existing_card.dart';
import 'package:test/test.dart';
import '../support/host_test_assembly.dart';

/// 签给浏览器扩展的凭据：真 HTTP、真库、真 [InterconnectHostRuntime]。作用域打遍整张端点表的那一条在
/// `interconnect_host_surface_test.dart`；这里管签发 / 吊销的生命周期、派生凭据，以及与设备互不相干。
const String _shared = 'shared-token';

class _NoP2p implements InterconnectP2pHostPort {
  @override
  Future<bool> ensure() async => false;

  @override
  void hostListen(int port) {}

  @override
  void hostStop() {}

  @override
  String? hostPeer(int remotePort) => null;

  @override
  List<InterconnectHostAddress> hostAddresses({required bool tls}) =>
      const <InterconnectHostAddress>[];

  @override
  Future<void> restart() async {}

  @override
  Future<void> release() async {}
}

class _Audio implements FushiRemoteLookupService {
  @override
  Future<RemoteAudioLookup?> lookupAudio(Object request) async =>
      RemoteAudioLookup(
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
        contentType: 'audio/mpeg',
      );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _Prefs implements PrefStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

typedef _Reply = ({int status, String body});

void main() {
  late FushiDatabase db;
  late InterconnectHostRuntime runtime;
  late FushiSyncServer server;
  late Directory tmp;

  FushiSyncServer newServer({ExtensionPopupAppearance? appearance}) =>
      partialSyncServer(
        syncDataDir: tmp.path,
        port: 0,
        token: _shared,
        allowLan: false,
        pairedPeerCredentialsProvider: runtime.loadPairedPeerCredentials,
        onPeerPaired: runtime.persistPairedPeer,
        remoteLookupService: _Audio(),
        extensionPopupAppearance: appearance,
        dictionaryMediaProvider: (String dict, String path) =>
            Uint8List.fromList(utf8.encode('<svg/>')),
      );

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('extension_tokens');
    runtime = InterconnectHostRuntime(
      database: () => db,
      p2p: _NoP2p(),
      p2pEnabled: () async => false,
      p2pEndpointFailureText: () => 'failed',
      onP2pChanged: () {},
      onPairedPeersChanged: () {},
    );
    server = newServer();
    await runtime.start(server);
  });

  tearDown(() async {
    await runtime.stop();
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<_Reply> send(
    String method,
    String path, {
    String? password,
    Object? json,
  }) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest req = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${server.port}$path'),
      );
      if (password != null) {
        req.headers.set(
          'Authorization',
          'Basic ${base64Encode(utf8.encode('fushi:$password'))}',
        );
      }
      if (json != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(json));
      }
      final HttpClientResponse res = await req.close();
      return (
        status: res.statusCode,
        body: await utf8.decoder.bind(res).join(),
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<_Reply> status(String password) =>
      send('POST', '/api/extension/status', password: password, json: const {});

  Future<void> pairDevice(String id, String token) => runtime.persistPairedPeer(
    FushiPairedPeerRegistration(
      peerId: id,
      token: token,
      deviceName: id,
      remoteAddress: null,
      deviceKeyFingerprint: null,
    ),
  );

  test('签发即认、逐枚吊销即失效；别的扩展、设备与共享口令不受影响', () async {
    await pairDevice('phone', 'phone-token');
    final ({BrowserExtensionToken entry, String token}) a = await runtime
        .issueExtensionToken(name: 'Chrome');
    // 先打一次，让 server 的凭据快照建起来：之后签发 / 吊销必须让它立刻重读。
    expect((await status(a.token)).status, 200);
    final ({BrowserExtensionToken entry, String token}) b = await runtime
        .issueExtensionToken(name: 'Edge');
    expect((await status(b.token)).status, 200);
    expect(a.token, isNot(b.token));
    expect(a.entry.id, isNot(contains(a.token)));

    expect(
      (await listBrowserExtensionTokens(
        db,
      )).map((BrowserExtensionToken t) => t.name),
      <String?>['Chrome', 'Edge'],
    );
    expect(await runtime.revokeExtensionToken(a.entry.id), isTrue);
    final _Reply gone = await status(a.token);
    expect(gone.status, 401);
    expect(jsonDecode(gone.body), containsPair('error', 'unauthorized'));
    for (final String still in <String>[b.token, 'phone-token', _shared]) {
      expect((await status(still)).status, 200, reason: still);
    }
    expect(await runtime.revokeExtensionToken(a.entry.id), isFalse);
  });

  test('只到扩展的端点：库、WebDAV 读写都 403 credential_scope，设备与共享口令照旧', () async {
    await pairDevice('phone', 'phone-token');
    final String token = (await runtime.issueExtensionToken(
      name: 'Chrome',
    )).token;
    for (final (String method, String path) in <(String, String)>[
      ('GET', '/api/library/books'),
      ('GET', '/api/srs/changes'),
      ('POST', '/api/mine/forward'),
      ('PROPFIND', '/'),
      ('PUT', '/stolen.txt'),
      ('GET', '/stolen.txt'),
      ('MKCOL', '/api'),
    ]) {
      final _Reply r = await send(method, path, password: token);
      expect(r.status, 403, reason: '$method $path');
      expect(
        jsonDecode(r.body),
        containsPair('error', 'credential_scope'),
        reason: '$method $path',
      );
    }
    for (final String full in <String>['phone-token', _shared]) {
      expect(
        (await send('PUT', '/ok-$full.txt', password: full)).status,
        lessThan(300),
        reason: full,
      );
    }
  });

  test('已有卡片的查看 / 覆写 / 撤销：扩展凭据问得到，本 host 没有这项能力回 404（扩展据此退回新增 / 取消）', () async {
    final String token = (await runtime.issueExtensionToken(
      name: 'Chrome',
    )).token;
    for (final String path in kRemoteExistingCardPaths) {
      const Map<String, Object?> body = <String, Object?>{
        'noteId': 7,
        'noteCollection': 'c',
        'expression': '猫',
      };
      expect(
        (await send('POST', path, password: token, json: body)).status,
        404,
        reason: path,
      );
      expect((await send('POST', path, json: body)).status, 401, reason: path);
    }
  });

  test('降级到不认识扩展凭据的旧版是关着的：旧版拿 token 列当全权限口令比，浏览器那枚对不上', () async {
    final ({BrowserExtensionToken entry, String token}) issued = await runtime
        .issueExtensionToken(name: 'Chrome');
    final FushiPairedPeerRow row = (await db.getPairedPeers()).single;
    expect(row.token, isNot(issued.token));
    // 库里存的那一段自己不是凭据，也不是由浏览器手里那枚算得出来的东西。
    expect((await status(row.token)).status, 401);
    expect(browserExtensionTokenFor(issued.token), isNot(row.token));
    expect(presentedPeerCredential(row), issued.token);

    // 旧版的归类：每一行都按 `legacy-` 前缀进全权限集合，口令就是 token 列。
    await runtime.stop();
    server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: _shared,
      allowLan: false,
      pairedPeerCredentialsProvider: () async => <String, String>{
        for (final FushiPairedPeerRow r in await db.getPairedPeers())
          '${kFushiLegacyPeerIdPrefix}old-build': r.token,
      },
    );
    await runtime.start(server);
    expect(
      (await send('PROPFIND', '/', password: row.token)).status,
      207,
      reason: '旧版确实会放行 token 列，下一条才有意义',
    );
    for (final (String method, String path) in <(String, String)>[
      ('PROPFIND', '/'),
      ('PUT', '/stolen.txt'),
      ('POST', '/api/extension/status'),
    ]) {
      expect(
        (await send(method, path, password: issued.token)).status,
        401,
        reason: '$method $path',
      );
    }
  });

  test('在跑的主机按出示的 token 认得出是哪枚扩展的名字', () async {
    final ({BrowserExtensionToken entry, String token}) issued = await runtime
        .issueExtensionToken(name: 'Chrome');
    expect(await runtime.peerDeviceNameForToken(issued.token), 'Chrome');
    expect(await runtime.revokeExtensionToken(issued.entry.id), isTrue);
    expect(await runtime.peerDeviceNameForToken(issued.token), isNull);
  });

  test('派生凭据跟着死：词典媒体 key 与音频票在吊销后都不认', () async {
    final ({BrowserExtensionToken entry, String token}) issued = await runtime
        .issueExtensionToken(name: 'Chrome');
    final String media =
        '/api/media/dictionary?dictionary=d&path=a.svg&token='
        '${dictionaryMediaKeyFor(issued.token)}';
    expect((await send('GET', media)).status, 200);
    final _Reply audio = await send(
      'POST',
      '/api/lookup/audio',
      password: issued.token,
      json: <String, Object?>{'expression': '猫', 'reading': 'ねこ'},
    );
    expect(audio.status, 200, reason: audio.body);
    final RegExpMatch? file = RegExp(
      r'/api/lookup/audio/file\?id=[^"\\]+',
    ).firstMatch(audio.body);
    expect(file, isNotNull, reason: audio.body);
    expect((await send('GET', file!.group(0)!)).status, 200);

    expect(await runtime.revokeExtensionToken(issued.entry.id), isTrue);
    expect((await send('GET', media)).status, isNot(200));
    expect((await send('GET', file.group(0)!)).status, isNot(200));
  });

  test('两种吊销互不越界：设备的 id 删不掉扩展，扩展的 id 删不掉设备', () async {
    await pairDevice('phone', 'phone-token');
    await pairDevice('${kFushiLegacyPeerIdPrefix}old', 'old-token');
    final ({BrowserExtensionToken entry, String token}) issued = await runtime
        .issueExtensionToken(name: 'Chrome');
    expect(await runtime.revokeExtensionToken('phone'), isFalse);
    expect(
      await runtime.revokeExtensionToken('${kFushiLegacyPeerIdPrefix}old'),
      isFalse,
    );
    expect(await runtime.revokePeer(issued.entry.id), isFalse);
    expect((await status(issued.token)).status, 200);
    expect(
      (await pairedInterconnectDevices(
        db,
      )).map((FushiPairedPeerRow p) => p.peerId),
      unorderedEquals(<String>['phone', '${kFushiLegacyPeerIdPrefix}old']),
    );
    expect(await runtime.revokePeer('phone'), isTrue);
    expect(await runtime.revokePeer('${kFushiLegacyPeerIdPrefix}old'), isTrue);
    expect((await status(issued.token)).status, 200);
  });

  test('名字：去首尾空白、看不见的算没起名；太长、带控制 / 双向控制符的拒绝且不落行', () async {
    // emoji 序列里的零宽连接符照收。
    for (final String good in <String>['家のPC 🦊', '👩‍💻 Chrome', '한국어']) {
      expect(normalizeBrowserExtensionTokenName('  $good '), good);
    }
    for (final String? empty in <String?>[
      null,
      '',
      '   ',
      '\u200b',
      '\u2060\u2060',
      '\u3164',
      ' \u200d \ufe0f',
      '\u2800',
    ]) {
      expect(
        normalizeBrowserExtensionTokenName(empty),
        isNull,
        reason: '${empty?.runes.toList()}',
      );
    }
    final String longest = '🦊' * kBrowserExtensionTokenNameMaxLength;
    expect(normalizeBrowserExtensionTokenName(longest), longest);
    for (final String bad in <String>[
      'a\nb',
      'a\u001b[2J',
      'a\u202eb',
      'a\u061cb',
      '\u061c',
      '$longest!',
    ]) {
      await expectLater(
        runtime.issueExtensionToken(name: bad),
        throwsFormatException,
      );
    }
    expect(await listBrowserExtensionTokens(db), isEmpty);
  });

  test('归类：只有本仓签发的前缀是扩展，其余 legacy- 行仍是旧 client', () {
    expect(interconnectPeerKindOf('phone'), InterconnectPeerKind.device);
    expect(
      interconnectPeerKindOf('legacy-abc'),
      InterconnectPeerKind.legacyDevice,
    );
    expect(
      interconnectPeerKindOf('legacy-extension-abc'),
      InterconnectPeerKind.browserExtension,
    );
  });

  test('没起名字：落库与列出都是 null，怎么称呼交给界面', () async {
    final ({BrowserExtensionToken entry, String token}) issued = await runtime
        .issueExtensionToken(name: null);
    expect(issued.entry.name, isNull);
    expect((await db.getPairedPeers()).single.deviceName, isNull);
    expect((await listBrowserExtensionTokens(db)).single.name, isNull);
    expect((await status(issued.token)).status, 200);
  });

  test('status 的 hostKind：只有服务端的外观槽位报 server，没接槽位（app）的省略', () async {
    expect(
      jsonDecode((await status(_shared)).body),
      isNot(contains('hostKind')),
    );
    await runtime.stop();
    server = newServer(
      appearance: PrefExtensionPopupAppearance(_Prefs(), locale: () => 'en'),
    );
    await runtime.start(server);
    expect(
      jsonDecode((await status(_shared)).body),
      containsPair('hostKind', 'server'),
    );
  });
}
