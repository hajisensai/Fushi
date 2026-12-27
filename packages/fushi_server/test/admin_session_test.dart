import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_server.dart';
import 'package:fushi_server/src/admin/admin_sessions.dart';
import 'package:fushi_server/src/admin/web_ui.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';
import 'support/poll_until.dart';
import 'support/web_ui_browser.dart';

/// 在「盘写满了」的条件下跑 [body]：[full] 为真时临时文件一个都写不出来，读和删照常。
R _onDisk<R>(bool Function() full, R Function() body) => IOOverrides.runZoned(
  body,
  createFile: (String path) => Zone.root.run(
    () => File(
      path.endsWith('.tmp') && full() ? p.join(path, 'no', 'space') : path,
    ),
  ),
);

/// 管理端的登录会话与请求来源（BUG-6855）：真起 [AdminServer]，按浏览器 / 反代会发的头打。
void main() {
  // 与 `FushiSyncServer.generateToken` 同形（含 `=`）。
  const String kToken = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
  late Directory tmp;
  late FushiDatabase db;
  late AdminContext ctx;
  late AdminServer server;
  late HttpClient http;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_session_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ServerConfig config =
        ServerConfig.defaults(dataDir: p.join(tmp.path, 'data')).copyWith(
          adminToken: kToken,
          adminBind: '127.0.0.1',
          adminPort: 0,
          tls: false,
        );
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    ctx = AdminContext(
      config: config,
      configFile: File(p.join(tmp.path, 'fushi_server.yaml')),
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
      db: db,
      identity: identity,
      host: HeadlessHost(
        srsRwkvHttpClient: noNetworkHttpClient,
        config: config,
        paths: paths,
        db: db,
        prefs: prefs,
        identity: identity,
      ),
      startedAt: DateTime.now(),
      environment: const <String, String>{},
    );
    server = AdminServer(ctx: ctx, token: kToken);
    await server.start();
    http = HttpClient();
  });

  tearDown(() async {
    http.close(force: true);
    await server.stop();
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<({int status, String? setCookie, String body})> send(
    String method,
    String path, {
    Map<String, String> headers = const <String, String>{},
    String? body,
  }) async {
    final HttpClientRequest req = await http.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) req.write(body);
    final HttpClientResponse res = await req.close();
    return (
      status: res.statusCode,
      setCookie: res.headers.value(HttpHeaders.setCookieHeader),
      body: await utf8.decodeStream(res),
    );
  }

  /// 登录，返回浏览器之后会带的 `Cookie` 头。
  Future<String> login() async {
    final ({int status, String? setCookie, String body}) r = await send(
      'POST',
      '/login',
      body: 'token=${Uri.encodeQueryComponent(kToken)}',
    );
    expect(r.status, 302);
    return r.setCookie!.split(';').first;
  }

  Future<void> restart({String token = kToken}) async {
    await server.stop();
    server = AdminServer(ctx: ctx, token: token);
    await server.start();
  }

  Future<int> status(String cookie) async => (await send(
    'GET',
    '/api/admin/libraries',
    headers: <String, String>{'cookie': cookie},
  )).status;

  /// 跨源「简单请求」能发的那种写：表单 / text/plain 的 POST，加一个扫描根。返回加没加进去。
  int seq = 0;
  Future<({int status, bool written})> write(
    Map<String, String> headers,
  ) async {
    final Directory dir = await Directory(
      p.join(tmp.path, 'w${seq++}'),
    ).create();
    final ({int status, String? setCookie, String body}) r = await send(
      'POST',
      '/api/admin/libraries',
      headers: <String, String>{'content-type': 'text/plain', ...headers},
      body: jsonEncode(<String, Object?>{'path': dir.path, 'kind': 'video'}),
    );
    return (
      status: r.status,
      written: ctx.config.libraries.any(
        (LibraryRootConfig l) => l.path == dir.path,
      ),
    );
  }

  group('请求来源', () {
    test('别的端口 / 子域 / 站点的页面：403，不执行', () async {
      final String cookie = await login();
      final int port = server.port!;
      for (final Map<String, String> h in <Map<String, String>>[
        // 明文 HTTP：没有 Sec-Fetch-Site，只有 Origin。
        <String, String>{'origin': 'http://127.0.0.1:${port + 1}'},
        <String, String>{'origin': 'http://127.0.0.1'},
        <String, String>{'origin': 'http://evil.example.com'},
        <String, String>{'origin': 'null'},
        <String, String>{'origin': 'https://127.0.0.1:${port + 1}'},
        <String, String>{
          'origin': 'http://wiki.nas.lan',
          'host': 'fushi.nas.lan',
        },
        // HTTPS / localhost：浏览器标了来源，Origin 对不对得上都不改变结论。
        <String, String>{'sec-fetch-site': 'same-site'},
        <String, String>{'sec-fetch-site': 'cross-site'},
        <String, String>{
          'sec-fetch-site': 'same-site',
          'origin': 'http://127.0.0.1:$port',
        },
      ]) {
        final ({int status, bool written}) r = await write(<String, String>{
          'cookie': cookie,
          ...h,
        });
        expect(r, (status: 403, written: false), reason: '$h');
      }
      // GET 同样：`/api/admin/host/*` 会转进互联接口。
      expect(
        (await send(
          'GET',
          '/api/admin/libraries',
          headers: <String, String>{
            'cookie': cookie,
            'sec-fetch-site': 'same-site',
          },
        )).status,
        403,
      );
    });

    test('WebUI 自己、反代、老浏览器、脚本：照常', () async {
      final String cookie = await login();
      final int port = server.port!;
      for (final Map<String, String> h in <Map<String, String>>[
        // 直连，非标准端口。
        <String, String>{'origin': 'http://127.0.0.1:$port'},
        <String, String>{
          'origin': 'http://127.0.0.1:$port',
          'sec-fetch-site': 'same-origin',
        },
        // 反代保留 Host（80 / 443 不写端口；非标准端口写）。
        <String, String>{'origin': 'http://nas.lan', 'host': 'nas.lan'},
        <String, String>{'origin': 'https://NAS.lan', 'host': 'nas.lan'},
        <String, String>{
          'origin': 'https://nas.lan:8443',
          'host': 'nas.lan:8443',
        },
        <String, String>{'origin': 'http://[::1]:8080', 'host': '[::1]:8080'},
        // 反代把 Host 改成上游地址：HTTPS 有 Sec-Fetch-Site；明文 HTTP 靠 WebUI 自己的头。
        <String, String>{
          'origin': 'https://nas.example.com',
          'sec-fetch-site': 'same-origin',
        },
        <String, String>{
          'origin': 'http://nas.lan:8080',
          'host': 'nas.lan',
          kAdminWebUiHeader: '1',
        },
        // 不发来源头的老浏览器 / 带 cookie 的脚本。
        <String, String>{},
        <String, String>{'sec-fetch-site': 'none'},
      ]) {
        final ({int status, bool written}) r = await write(<String, String>{
          'cookie': cookie,
          ...h,
        });
        expect(r, (status: 200, written: true), reason: '$h');
      }
    });

    test('Bearer 不看来源', () async {
      final ({int status, bool written}) r = await write(<String, String>{
        'authorization': 'Bearer $kToken',
        'origin': 'https://dashboard.example.com',
        'sec-fetch-site': 'cross-site',
      });
      expect(r, (status: 200, written: true));
    });

    test('登出也认来源；没登录的写请求仍是 401', () async {
      final String cookie = await login();
      final Map<String, String> foreign = <String, String>{
        'cookie': cookie,
        'origin': 'http://127.0.0.1:1',
      };
      expect((await send('POST', '/logout', headers: foreign)).status, 403);
      expect(await status(cookie), 200);
      expect((await write(const <String, String>{})).status, 401);
    });
  });

  group('会话', () {
    test('cookie 不是 admin_token，盘上也没有能用的值', () async {
      final String cookie = await login();
      final String value = adminCookieValues(cookie).single;
      expect(value, isNot(kToken));
      expect(await login(), isNot(cookie), reason: '每次登录一个新值');
      final String stored = await File(
        ctx.paths.area(ServerStorageArea.adminSessions).path,
      ).readAsString();
      expect(stored, isNot(contains(value)));
      expect(stored, isNot(contains(kToken)));
    });

    test('重启后仍有效；换 admin_token 后旧会话全部失效', () async {
      final String cookie = await login();
      await restart();
      expect(await status(cookie), 200);
      await restart(token: 'rotated');
      expect(await status(cookie), 401);
    });

    test('登出在服务端作废：留着旧 cookie、重启都不能再用，别的会话不受影响', () async {
      final String a = await login();
      final String b = await login();
      final ({int status, String? setCookie, String body}) r = await send(
        'POST',
        '/logout',
        headers: <String, String>{'cookie': a},
      );
      expect(r.status, 302);
      expect(r.setCookie, contains('Max-Age=0'));
      expect(await status(a), 401);
      expect(await status(b), 200);
      await restart();
      expect(await status(a), 401);
      expect(await status(b), 200);
    });

    test('升级前的 cookie（值 = admin_token）：不认，打开页面时清掉，重新登录一次即可', () async {
      final String old = 'fushi_admin=${Uri.encodeComponent(kToken)}';
      expect(await status(old), 401);
      final ({int status, String? setCookie, String body}) page = await send(
        'GET',
        '/',
        headers: <String, String>{'cookie': old},
      );
      expect(page.body, contains('action="/login"'));
      expect(page.setCookie, contains('Max-Age=0'));
      expect(await status(await login()), 200);
      // 认不出的值可能是同一台主机上另一个 fushi_server 的会话，不动它。
      expect(
        (await send(
          'GET',
          '/',
          headers: <String, String>{'cookie': 'fushi_admin=other'},
        )).setCookie,
        isNull,
      );
    });

    test('会话文件坏了：当没登录过，重新登录照常', () async {
      final String cookie = await login();
      await server.stop();
      await File(
        ctx.paths.area(ServerStorageArea.adminSessions).path,
      ).writeAsString('{"x":');
      await restart();
      expect(await status(cookie), 401);
      expect(await status(await login()), 200);
    });

    test('盘写满：登录照样进得去，登出照样立即作废、重启也回不来', () async {
      final String before = await login();
      final String other = await login();
      bool full = true;
      await _onDisk(() => full, restart);
      expect(await status(before), 200);
      final String during = await login();
      expect(await status(during), 200);

      final ({int status, String? setCookie, String body}) r = await send(
        'POST',
        '/logout',
        headers: <String, String>{'cookie': before},
      );
      expect(r.status, 302);
      expect(r.setCookie, contains('Max-Age=0'));
      expect(await status(before), 401);
      expect(await status(during), 200);

      // 停机时盘还是满的：没存下来的登录要重来，登出过的绝不能复活。
      await _onDisk(() => full, restart);
      expect(await status(before), 401);

      // 腾出空间之后关机：补写了，别的会话都在。
      final String again = await login();
      await send('POST', '/logout', headers: <String, String>{'cookie': other});
      full = false;
      await _onDisk(() => full, restart);
      expect(await status(again), 200);
      expect(await status(other), 401);
      expect(await status(before), 401);
    });

    test('写不下去之后自己重试，写成了就停', () async {
      final File file = File(p.join(tmp.path, 'sessions.json'));
      bool full = true;
      final List<Object> errors = <Object>[];
      await _onDisk(() => full, () async {
        final AdminSessions sessions = AdminSessions(
          file: file,
          token: 't',
          retryInterval: const Duration(milliseconds: 20),
          onSaveError: errors.add,
        );
        final String kept = await sessions.open();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(file.existsSync(), isFalse);
        expect(errors, hasLength(1), reason: '一直写不下去只报一次');
        full = false;
        await pollUntil(file.existsSync, reason: '会话表补写成功');
        final AdminSessions next = AdminSessions(file: file, token: 't');
        await next.load();
        expect(next.accepts(kept), isTrue);
        await sessions.dispose();
      });
    });

    for (int seed = 0; seed < 20; seed++) {
      test('打乱顺序，盘时满时空：登出过的会话在哪种重启之后都回不来（seed $seed）', () async {
        final Random random = Random(seed);
        final File file = File(p.join(tmp.path, 'sessions.json'));
        bool full = false;
        await _onDisk(() => full, () async {
          Future<AdminSessions> boot() async {
            final AdminSessions s = AdminSessions(file: file, token: 't');
            await s.load();
            return s;
          }

          AdminSessions sessions = await boot();
          final Set<String> live = <String>{};
          final Set<String> closed = <String>{};
          // 上次写成之后有没有写失败过：没有的话重启一个都不该丢。
          bool failed = false;
          for (int step = 0; step < 60; step++) {
            switch (random.nextInt(5)) {
              case 0 || 1:
                live.add(await sessions.open());
                failed = full;
              case 2 when live.isNotEmpty:
                final String v = live.elementAt(random.nextInt(live.length));
                await sessions.close(v);
                live.remove(v);
                closed.add(v);
                failed = full;
              case 3:
                full = random.nextBool();
              case 4:
                // 正常关机会补写；被杀掉就没有。
                if (random.nextBool()) {
                  await sessions.dispose();
                  failed = failed && full;
                }
                sessions = await boot();
                if (failed) {
                  live.removeWhere((String v) => !sessions.accepts(v));
                }
                failed = false;
            }
            expect(live.every(sessions.accepts), isTrue, reason: 'step $step');
            expect(closed.any(sessions.accepts), isFalse, reason: 'step $step');
          }
        });
      });
    }

    for (int seed = 0; seed < 20; seed++) {
      test('打乱顺序：登录 / 登出 / 到期 / 重启 / 换 token（seed $seed）', () async {
        final Random random = Random(seed);
        final File file = File(p.join(tmp.path, 'sessions.json'));
        DateTime now = DateTime.utc(2026);
        String token = 't0';
        Future<AdminSessions> boot() async {
          final AdminSessions s = AdminSessions(
            file: file,
            token: token,
            now: () => now,
          );
          await s.load();
          return s;
        }

        AdminSessions sessions = await boot();
        // 模型：会话值 → 到期时刻；作废的记 null。
        final Map<String, DateTime?> model = <String, DateTime?>{};
        for (int step = 0; step < 60; step++) {
          switch (random.nextInt(6)) {
            case 0 || 1:
              // 几个人同时登录。
              for (final String v in await Future.wait(<Future<String>>[
                for (int i = 0; i <= random.nextInt(3); i++) sessions.open(),
              ])) {
                model[v] = now.add(AdminSessions.lifetime);
              }
            case 2:
              if (model.isEmpty) break;
              final String v = model.keys.elementAt(
                random.nextInt(model.length),
              );
              await sessions.close(v);
              model[v] = null;
            case 3:
              now = now.add(Duration(days: random.nextInt(20)));
            case 4:
              sessions = await boot();
            case 5:
              if (random.nextInt(3) > 0) break;
              token = 't$step';
              sessions = await boot();
              model.updateAll((String _, DateTime? _) => null);
          }
          model.forEach((String v, DateTime? expires) {
            expect(
              sessions.accepts(v),
              expires != null && now.isBefore(expires),
              reason: 'step $step',
            );
          });
        }
      });
    }
  });

  test(
    '真浏览器：同主机另一端口的页面写不进来，WebUI 自己写得进、登出得了',
    () async {
      final Directory evil = await Directory(p.join(tmp.path, 'evil')).create();
      final Directory good = await Directory(p.join(tmp.path, 'good')).create();
      final ({int exitCode, String stdout, String stderr}) r =
          await runWebUiHarness(
            'test/support/web_ui_origin_harness.mjs',
            <String, Object?>{
              'url': 'http://127.0.0.1:${server.port}/',
              'token': kToken,
              'evil': evil.path,
              'good': good.path,
            },
          );
      final String reason = '${r.stdout}\n${r.stderr}';
      expect(r.exitCode, 0, reason: reason);
      expect(jsonDecode(r.stdout.trim().split('\n').last), <String, Object?>{
        'signedIn': true,
        'libraries': <String>[good.path],
        'signedOut': true,
      }, reason: reason);
    },
    skip: webUiBrowserSkipReason(),
    timeout: const Timeout(Duration(minutes: 2)),
  );

  group('WebUI 自己的请求都带 X-Fushi-Admin', () {
    test('页面脚本只有 ownFetch / ownXhr 直接发请求', () {
      final String page = renderAdminWebUi('zh');
      for (final (String call, int times) in <(String, int)>[
        ('fetch(', 1),
        ('new XMLHttpRequest(', 1),
        ('sendBeacon', 0),
        ('new EventSource', 0),
      ]) {
        expect(
          RegExp('\\b${RegExp.escape(call)}').allMatches(page),
          hasLength(times),
          reason: '$call：请走 ownFetch / ownXhr，否则改写 Host 的明文反代后面会被 403',
        );
      }
    });

    test(
      '真浏览器经改写 Host 的明文 HTTP 反代：各页与每种写操作都带着头，都放行',
      () async {
        final Directory library = await Directory(
          p.join(tmp.path, 'lib'),
        ).create();
        final List<({String what, bool own, int status})> seen =
            <({String what, bool own, int status})>[];
        final HttpServer proxy = await HttpServer.bind('127.0.0.1', 0);
        addTearDown(() => proxy.close(force: true));
        final HttpClient upstream = HttpClient()..autoUncompress = false;
        addTearDown(() => upstream.close(force: true));
        proxy.listen((HttpRequest req) async {
          final HttpClientRequest out = await upstream.openUrl(
            req.method,
            Uri.parse('http://127.0.0.1:${server.port}${req.uri}'),
          );
          out.followRedirects = false;
          req.headers.forEach((String name, List<String> values) {
            // 明文 HTTP 下浏览器不发 Sec-Fetch-*（127.0.0.1 例外，这里替它去掉）；Host 换成上游的。
            if (name == 'host' || name.startsWith('sec-fetch-')) return;
            out.headers.set(name, values);
          });
          await out.addStream(req);
          final HttpClientResponse res = await out.close();
          if (req.uri.path.startsWith('/api/') || req.uri.path == '/logout') {
            seen.add((
              what: '${req.method} ${req.uri.path}',
              own: req.headers.value(kAdminWebUiHeader) != null,
              status: res.statusCode,
            ));
          }
          req.response.statusCode = res.statusCode;
          res.headers.forEach((String name, List<String> values) {
            if (name != 'transfer-encoding') {
              req.response.headers.set(name, values);
            }
          });
          await req.response.addStream(res);
          await req.response.close();
        });
        final ({int exitCode, String stdout, String stderr}) r =
            await runWebUiHarness(
              'test/support/web_ui_own_requests_harness.mjs',
              <String, Object?>{
                'url': 'http://127.0.0.1:${proxy.port}/',
                'token': kToken,
                'library': library.path,
              },
            );
        final String reason = '${r.stdout}\n${r.stderr}\n${seen.join('\n')}';
        expect(r.exitCode, 0, reason: reason);
        expect(
          seen.where((({String what, bool own, int status}) x) => !x.own),
          isEmpty,
        );
        expect(
          seen.where(
            (({String what, bool own, int status}) x) => x.status == 403,
          ),
          isEmpty,
        );
        expect(
          seen.map((({String what, bool own, int status}) x) => x.what),
          containsAll(<String>[
            'POST /api/admin/libraries',
            'PUT /api/admin/upload',
            'PUT /api/admin/dictionaries',
            'POST /logout',
          ]),
        );
        expect(File(p.join(library.path, 'a.mkv')).readAsStringSync(), 'hello');
        expect(File(p.join(library.path, 'empty.mkv')).existsSync(), isTrue);
      },
      skip: webUiBrowserSkipReason(),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
