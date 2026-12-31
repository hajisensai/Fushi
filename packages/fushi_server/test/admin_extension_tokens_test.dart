import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_extension_tokens.dart';
import 'package:fushi_server/src/admin/admin_server.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';
import 'support/web_ui_browser.dart';

typedef _Reply = ({int status, String text, Map<String, dynamic> json});

/// 管理员给浏览器扩展签发 / 吊销 token：真 [AdminServer] + 真在跑的 [HeadlessHost]，扩展那一侧经真 HTTP
/// 打互联端口。凭据本身的作用域与派生凭据在 engine 的测试里。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late HeadlessHost host;
  late AdminServer admin;
  late File logFile;

  Future<void> boot({
    bool tls = false,
    List<String> publicUrls = const <String>[],
    bool startHost = true,
  }) async {
    final File configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    final ServerConfig config =
        ServerConfig.defaults(dataDir: p.join(tmp.path, 'data')).copyWith(
          adminToken: 'tok',
          adminBind: '127.0.0.1',
          adminPort: 0,
          bind: '127.0.0.1',
          port: 0,
          tls: tls,
          publicUrls: publicUrls,
        );
    await config.save(configFile);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final ServerLog log = ServerLog(file: logFile);
    await log.open();
    addTearDown(log.close);
    // 引擎装配一个 isolate 只许装一次，换装配先复位。日志也接上：下面核对里面没有 token。
    resetEngineBindings();
    installServerHostBindings(config: config, paths: paths, log: log);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
    );
    if (startHost) await host.start();
    admin = AdminServer(
      ctx: AdminContext(
        config: config,
        configFile: configFile,
        paths: paths,
        log: log,
        db: db,
        identity: identity,
        host: host,
        startedAt: DateTime.now(),
        environment: const <String, String>{},
      ),
      token: 'tok',
    );
    await admin.start();
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_extension_tokens_');
    logFile = File(p.join(tmp.path, 'server.log'));
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await admin.stop();
    await host.stop();
    await db.close();
    engineLog = const StderrEngineLogSink();
    enginePaths = const UninstalledEnginePaths();
    AudiobookStorage.documentsRootResolver = null;
    await tmp.delete(recursive: true);
  });

  Future<_Reply> send(
    String method,
    Uri uri, {
    required String authorization,
    Object? json,
  }) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest req = await client.openUrl(method, uri);
      req.headers.set('Authorization', authorization);
      if (json != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(json));
      }
      final HttpClientResponse res = await req.close();
      final String text = await utf8.decoder.bind(res).join();
      final Object? body = text.startsWith('{') ? jsonDecode(text) : null;
      return (
        status: res.statusCode,
        text: text,
        json: body is Map<String, dynamic> ? body : <String, dynamic>{},
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<_Reply> manage(String method, String path, {Object? json}) => send(
    method,
    Uri.parse('http://127.0.0.1:${admin.port}/api/admin/$path'),
    authorization: 'Bearer tok',
    json: json,
  );

  /// 扩展拿 [token] 问一次 status。
  Future<_Reply> asExtension(String token) => send(
    'POST',
    Uri.parse('http://127.0.0.1:${host.port}/api/extension/status'),
    authorization: 'Basic ${base64Encode(utf8.encode('fushi:$token'))}',
    json: const <String, Object?>{},
  );

  test('签发 → 立即能用；列表 / 状态 / 配对页都不含 token；吊销 → 立即 401', () async {
    await boot();
    final _Reply issued = await manage(
      'POST',
      'pairing/extensions',
      json: <String, Object?>{'name': '  Chrome 🦊 '},
    );
    expect(issued.status, 200, reason: issued.text);
    expect(
      issued.json.keys,
      unorderedEquals(<String>['id', 'name', 'createdAtMs', 'token']),
    );
    expect(issued.json['name'], 'Chrome 🦊');
    final String token = issued.json['token'] as String;
    final String id = issued.json['id'] as String;
    expect(token.length, greaterThan(20));

    final _Reply status = await asExtension(token);
    expect(status.status, 200, reason: status.text);
    expect(status.json['hostKind'], 'server');

    final _Reply unnamed = await manage('POST', 'pairing/extensions');
    expect(unnamed.json['name'], isNull);
    expect(unnamed.json['token'], isNot(token));

    final _Reply list = await manage('GET', 'pairing/extensions');
    expect(
      <Object?>[
        for (final Object? t in list.json['tokens'] as List<Object?>)
          (t! as Map<String, dynamic>)['name'],
      ],
      <String?>['Chrome 🦊', null],
    );
    // 扩展凭据不是设备：配对页与状态页的计数都不算它，也标不成「我的设备」。
    final _Reply pairing = await manage('GET', 'pairing');
    expect(pairing.json['peers'], isEmpty);
    final _Reply overview = await manage('GET', 'status');
    expect(overview.json['peers'], 0, reason: overview.text);
    final _Reply owner = await manage(
      'PUT',
      'pairing/peers/$id/owner',
      json: <String, Object?>{'owner': true},
    );
    expect(owner.json['ok'], isNot(true), reason: owner.text);
    for (final _Reply r in <_Reply>[list, pairing, overview, owner]) {
      expect(r.text, isNot(contains(token)));
    }
    final String log = logFile.readAsStringSync();
    expect(log, contains('extension token issued'), reason: '日志没接上，下一条就白查了');
    expect(log, isNot(contains(token)));

    // 吊销设备的那条端点删不掉扩展凭据。
    expect((await manage('DELETE', 'pairing/peers/$id')).json['ok'], false);
    expect((await asExtension(token)).status, 200);

    final _Reply revoked = await manage('DELETE', 'pairing/extensions/$id');
    expect(revoked.json, <String, Object?>{'ok': true});
    expect((await asExtension(token)).status, 401);
    expect((await asExtension(unnamed.json['token'] as String)).status, 200);
    expect((await manage('DELETE', 'pairing/extensions/$id')).status, 404);
  });

  test('没有管理员凭据的人签不了；拿扩展 token 也进不了 admin', () async {
    await boot();
    final Uri uri = Uri.parse(
      'http://127.0.0.1:${admin.port}/api/admin/pairing/extensions',
    );
    final String token =
        (await manage('POST', 'pairing/extensions')).json['token'] as String;
    for (final String auth in <String>['Bearer nope', 'Bearer $token']) {
      expect(
        (await send('POST', uri, authorization: auth, json: const {})).status,
        401,
        reason: auth,
      );
    }
  });

  test('连接事实：没在跑 / 明文只听本机 / 自签 TLS 与公网地址', () async {
    await boot(startHost: false);
    final _Reply down = await manage('GET', 'pairing/extensions');
    expect(down.json['connection'], containsPair('running', false));
    expect(down.json['mining'], isNull);
    await admin.stop();

    await boot(
      publicUrls: <String>[
        'http://nas.local:38765/',
        'https://example.com/fushi',
      ],
    );
    final _Reply plain = await manage('GET', 'pairing/extensions');
    expect(plain.json['connection'], <String, Object?>{
      'running': true,
      'tls': false,
      'loopbackOnly': true,
      'port': host.port,
      'inContainer': false,
      'publicUrls': <String>['http://nas.local:38765'],
      'ignoredUrls': <Object?>[
        <String, Object?>{'url': 'https://example.com/fushi', 'reason': 'path'},
      ],
    });
    // 新装的服务端：没登录 Anki、没勾选复习配置文件，扩展制的卡没处放。
    expect(plain.json['mining'], containsPair('ready', false));
    await admin.stop();
    await host.stop();

    await boot(
      tls: true,
      publicUrls: <String>[
        'https://192.168.1.5:38765',
        'https://nas.example.com',
      ],
    );
    final _Reply secure = await manage('GET', 'pairing/extensions');
    expect(secure.json['connection'], containsPair('tls', true));
    expect(
      secure.json['connection'],
      containsPair('publicUrls', <String>['https://nas.example.com']),
    );
    expect(
      secure.json['connection'],
      containsPair('ignoredUrls', <Object?>[
        <String, Object?>{
          'url': 'https://192.168.1.5:38765',
          'reason': 'ip_certificate',
        },
      ]),
    );
  });

  test('扩展能用的公网地址：只留根地址，https 在前；自签 TLS 下去掉 http 与 IP；去掉的都带原因', () {
    const List<String> urls = <String>[
      'http://nas.local:38765',
      'https://nas.example.com/',
      'https://nas.example.com',
      'https://proxy.example.com/fushi',
      'https://203.0.113.5:38765',
      'https://[2001:db8::1]:38765',
      'ftp://x',
      'not a url',
      '',
    ];
    Map<String, String> ignored({required bool tls}) => <String, String>{
      for (final ({String url, ExtensionUrlProblem problem}) u
          in browserExtensionPublicUrls(urls, tls: tls).ignored)
        u.url: u.problem.code,
    };
    expect(browserExtensionPublicUrls(urls, tls: true).usable, <String>[
      'https://nas.example.com',
    ]);
    expect(ignored(tls: true), <String, String>{
      'http://nas.local:38765': 'plain_http',
      'https://proxy.example.com/fushi': 'path',
      'https://203.0.113.5:38765': 'ip_certificate',
      'https://[2001:db8::1]:38765': 'ip_certificate',
      'ftp://x': 'invalid',
      'not a url': 'invalid',
      '': 'invalid',
    });
    expect(browserExtensionPublicUrls(urls, tls: false).usable, <String>[
      'https://nas.example.com',
      'https://203.0.113.5:38765',
      'https://[2001:db8::1]:38765',
      'http://nas.local:38765',
    ]);
    expect(ignored(tls: false).keys, <String>[
      'https://proxy.example.com/fushi',
      'ftp://x',
      'not a url',
      '',
    ]);
  });

  test(
    'WebUI「连接浏览器扩展」：签发、复制、只显示一次、吊销，以及连不上时怎么说',
    () async {
      await boot();
      final ({int exitCode, String stdout, String stderr}) r =
          await runWebUiHarness(
            'test/support/web_ui_extension_harness.mjs',
            <String, Object?>{
              'url': 'http://127.0.0.1:${admin.port}/',
              'token': 'tok',
              'status': 'http://127.0.0.1:${host.port}/api/extension/status',
              'shots': Platform.environment['FUSHI_WEB_UI_SHOTS'],
            },
          );
      final String reason = '${r.stdout}\n${r.stderr}';
      expect(r.exitCode, 0, reason: reason);
      final Map<String, dynamic> out =
          jsonDecode(r.stdout.trim().split('\n').last) as Map<String, dynamic>;
      expect(out['address'], 'http://127.0.0.1:${host.port}', reason: reason);
      expect(out['copiedAddress'], out['address'], reason: reason);
      expect(out['issuedStatus'], 200, reason: reason);
      expect(out['copiedToken'], out['token'], reason: reason);
      expect(out['nameKept'], 'typing…', reason: reason);
      expect(out['tokenKept'], isTrue, reason: '轮询重画冲掉了 token：$reason');
      expect(out['focusKept'], isTrue, reason: '轮询抢走了焦点：$reason');
      expect(out['lateListApplied'], isEmpty, reason: reason);
      expect(
        out['tokenKeptAfterLateList'],
        isTrue,
        reason: '迟到的列表收掉了刚签的 token：$reason',
      );
      expect(out['tokenAfterDone'], isFalse, reason: reason);
      expect(out['tokenAfterReload'], isFalse, reason: reason);
      expect(out['listed'], <String>['<b>Chrome</b>'], reason: '名字没转义：$reason');
      expect(out['revokeAsked'], contains('<b>Chrome</b>'), reason: reason);
      // 同名的（或都没起名字的）只有签发时间分得开：确认框与按钮的读屏名都带上。
      expect(out['issuedAt'], isNotEmpty, reason: reason);
      expect(out['revokeAsked'], contains(out['issuedAt']), reason: reason);
      expect(out['revokeLabel'], contains(out['issuedAt']), reason: reason);
      expect(out['unnamed'], <String>['Unnamed browser'], reason: reason);
      // 第一次就读不到：换成原因，不永远转骨架；配对那一块不受牵连；恢复后自己好。
      expect(out['failedText'], contains('Could not load'), reason: reason);
      expect(out['failedSkeletons'], 0, reason: reason);
      expect(out['peersLoadedAnyway'], isTrue, reason: reason);
      expect(out['recoveredAddress'], out['address'], reason: reason);
      expect(out['cancelledStatus'], 200, reason: reason);
      expect(out['revokedStatus'], 401, reason: reason);
      expect(out['listedAfterRevoke'], isEmpty, reason: reason);
      expect(out['issuedClosedByRevoke'], isTrue, reason: reason);
      expect(out['overflow'], isEmpty, reason: '窄屏横向溢出：$reason');

      // 每种连接状态给出的地址与说明。
      final Map<String, dynamic> cases = out['cases'] as Map<String, dynamic>;
      List<Object?> urls(String key) =>
          (cases[key] as Map<String, dynamic>)['urls'] as List<Object?>;
      String text(String key) =>
          (cases[key] as Map<String, dynamic>)['text'] as String;
      expect(urls('down'), isEmpty);
      expect(text('down'), contains('not running'));
      expect(urls('selfSigned'), isEmpty);
      expect(text('selfSigned'), contains('self-signed'));
      expect(text('selfSigned'), contains('Accepting the warning in a tab'));
      expect(text('selfSigned'), contains('reverse proxy'));
      expect(text('selfSigned'), contains('turn TLS off'));
      expect(text('selfSigned'), contains('open the new address'));
      expect(text('selfSigned'), isNot(contains('only listens on')));
      expect(urls('tlsPublic'), <String>['https://nas.example.com']);
      expect(text('tlsPublic'), contains('certificate warning'));
      // 点过一次警告的浏览器不会再弹：只说「没警告就行」会把自签证书放过去。
      expect(text('tlsPublic'), contains('private window'));
      expect(text('tlsPublic'), contains('Not secure'));
      expect(text('tlsPublic'), isNot(contains('not encrypted')));
      expect(urls('plainLan'), hasLength(1));
      expect(text('plainLan'), contains('LAN IP or host name'));
      expect(urls('plainPublic'), hasLength(2));
      expect(text('plainPublic'), contains('not encrypted'));
      expect(text('container'), contains('FUSHI_SYNC_PORT'));
      // 只听本机：用 localhost 打开时地址照给，但必须说别的电脑连不上；有公网地址（反代在本机）就不说。
      expect(urls('loopbackOnly'), hasLength(1));
      expect(text('loopbackOnly'), contains('only listens on this machine'));
      expect(text('loopbackTls'), contains('only listens on this machine'));
      expect(urls('loopbackPublic'), <String>['https://nas.example.com']);
      expect(
        text('loopbackPublic'),
        isNot(contains('only listens on this machine')),
      );
      expect(urls('ignored'), isEmpty);
      expect(
        text('ignored'),
        allOf(
          contains('https://example.com/fushi: it needs an address without'),
          contains('http://nas.local: TLS is on'),
          contains('https://192.168.1.20:38765: an https address with an IP'),
        ),
      );

      final Map<String, dynamic> mining = out['mining'] as Map<String, dynamic>;
      expect(mining['none'], contains('nowhere to go'));
      expect(mining['anki'], contains('reach your desktop Anki'));
      expect(mining['ankiSignedOut'], contains('not signed in'));
      expect(mining['ankiSignedOut'], isNot(contains('reach your desktop')));
      expect(mining['review'], contains('Fushi review on this server'));
      expect(mining['upgrading'], contains('being upgraded'));

      // AnkiConnect 是「往这台服务端的 Fushi 复习加卡」，不是「往桌面 Anki 发卡」。
      expect(
        out['ankiConnectText'],
        allOf(
          contains('add cards to Fushi review on this server'),
          contains('does not send cards to the desktop Anki'),
        ),
        reason: reason,
      );
      expect(out['wentTo'], 'anki', reason: reason);
    },
    skip: webUiBrowserSkipReason(),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
