import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/media/manga/mihon/desktop_mihon_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cookie_jar.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';

/// BUG-2425：桌面 Mihon 的登录态由宿主持有，sidecar 的 jar 只是易失缓存。
void main() {
  late Directory directory;
  int now = DateTime.utc(2026, 9, 10).millisecondsSinceEpoch;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mihon-cookies-');
    now = DateTime.utc(2026, 9, 10).millisecondsSinceEpoch;
  });

  tearDown(() async {
    if (directory.existsSync()) await directory.delete(recursive: true);
  });

  File file() => File('${directory.path}/cookies.json');
  MihonCookieJar jar() => MihonCookieJar(file(), clock: () => now);

  MangaCookie cookie(
    String name, {
    String value = 'v',
    String domain = 'bookwalker.jp',
    int? expiresAt,
    String? userAgent,
  }) => MangaCookie(
    name: name,
    value: value,
    domain: domain,
    expiresAt: expiresAt,
    userAgent: userAgent,
  );

  // BUG-6386：cookie 与拿到它的浏览器的 UA 是同一份身份。
  group('cookie 携带浏览器的 UA', () {
    final Uri site = Uri.parse('https://bookwalker.jp/');

    test('落盘后另一个实例读得回来', () async {
      await jar().replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie(kCloudflareClearanceCookie, userAgent: 'WebKit/1'),
      ]);
      final MihonCookieJar reopened = jar();
      await reopened.ensureLoaded();
      expect(reopened.clearanceFor(site)?.userAgent, 'WebKit/1');
    });

    test('放行 cookie 的 UA 压过请求方自选的；会话 cookie 的只补缺省', () async {
      final MihonCookieJar store = jar();
      expect(store.userAgentFor(site), isNull);
      expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'Plugin/1');

      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', userAgent: 'Login/1'),
      ]);
      expect(store.userAgentFor(site), 'Login/1');
      expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'Plugin/1');

      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', userAgent: 'Login/1'),
        cookie(kCloudflareClearanceCookie, userAgent: 'WebKit/1'),
      ]);
      expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'WebKit/1');
      expect(
        store.userAgentFor(Uri.parse('https://elsewhere.example/')),
        isNull,
      );
    });

    test('放行过期后不再指定 UA', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie(
          kCloudflareClearanceCookie,
          expiresAt: now + 1000,
          userAgent: 'WebKit/1',
        ),
      ]);
      expect(store.userAgentFor(site), 'WebKit/1');
      now += 2000;
      expect(store.userAgentFor(site), isNull);
    });

    test('运行时回传的同名 cookie 不带 UA：沿用原来的，不清掉', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', userAgent: 'WebKit/1'),
      ]);
      expect(
        await store.mergeFromRuntime(<MangaCookie>[cookie('session')]),
        isFalse,
        reason: '同值回传不算变化，不该每个请求都写盘',
      );
      await store.mergeFromRuntime(<MangaCookie>[
        cookie('session', value: 'renewed'),
      ]);
      expect(store.cookiesFor(site).single.value, 'renewed');
      expect(store.cookiesFor(site).single.userAgent, 'WebKit/1');
    });
  });

  // BUG-6386：放行身份 = 浏览器 UA + 可选的 cf_clearance。
  group('recordBrowserVerification', () {
    final Uri site = Uri.parse('https://bookwalker.jp/');

    test('没发放行 cookie 的站：UA 就是凭据，压过请求方自选的，重启仍在', () async {
      await jar().recordBrowserVerification(
        site,
        userAgent: 'WebKit/1',
        cookies: const <MangaCookie>[],
      );
      final MihonCookieJar store = jar();
      await store.ensureLoaded();
      expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'WebKit/1');
      expect(
        store.userAgentFor(site, chosen: 'Plugin/1', sendsJarCookies: false),
        'WebKit/1',
        reason: '不依赖 cookie 的放行，请求方自带 Cookie 时照样要用',
      );
      // 只验证过这一个 host。
      expect(
        store.userAgentFor(Uri.parse('https://api.bookwalker.jp/')),
        isNull,
      );
      // 旧版本把没有 name 的条目当无效 cookie 跳过，文件仍是它认识的数组。
      expect(store.cookies, isEmpty);
      expect(jsonDecode(file().readAsStringSync()), isA<List<Object?>>());
    });

    test('验证页不是登录快照：已登录的会话不被浏览器里的匿名会话盖掉', () async {
      final MihonCookieJar store = jar();
      // 旧版本登录的会话（没有 UA）也一样。
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'signed-in'),
        cookie(kCloudflareClearanceCookie, value: 'refused'),
      ]);
      for (final List<MangaCookie> earned in <List<MangaCookie>>[
        <MangaCookie>[],
        <MangaCookie>[cookie(kCloudflareClearanceCookie, value: 'fresh')],
      ]) {
        await store.recordBrowserVerification(
          site,
          userAgent: 'WebKit/1',
          cookies: <MangaCookie>[
            cookie('session', value: 'anonymous'),
            cookie('pref'),
            ...earned,
          ],
        );
        expect(store.cookieHeaderFor(site), contains('session=signed-in'));
        expect(store.cookieHeaderFor(site), contains('pref=v'));
        expect(
          store.clearanceFor(site)?.value,
          earned.isEmpty ? isNull : 'fresh',
          reason: '走到验证页说明旧放行已被拒',
        );
        expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'WebKit/1');
      }
    });

    test('拿到放行 cookie 后 UA 跟着它走，过期就放开，不留只凭 UA 的记录', () async {
      final MihonCookieJar store = jar();
      await store.recordBrowserVerification(
        site,
        userAgent: 'WebKit/1',
        cookies: const <MangaCookie>[],
      );
      expect(store.passesForSite('bookwalker.jp'), hasLength(1));
      await store.recordBrowserVerification(
        site,
        userAgent: 'WebKit/2',
        cookies: <MangaCookie>[
          cookie(kCloudflareClearanceCookie, expiresAt: now + 1000),
        ],
      );
      expect(store.passesForSite('bookwalker.jp'), isEmpty);
      expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'WebKit/2');
      now += 2000;
      expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'Plugin/1');
    });

    test('运行时回传的旧放行不会复活', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie(kCloudflareClearanceCookie, value: 'refused'),
      ]);
      await store.recordBrowserVerification(
        site,
        userAgent: 'WebKit/1',
        cookies: const <MangaCookie>[],
      );
      expect(
        await store.mergeFromRuntime(<MangaCookie>[
          cookie(kCloudflareClearanceCookie, value: 'refused'),
        ]),
        isFalse,
      );
      expect(store.clearanceFor(site), isNull);
    });

    test('换一个浏览器登录后放行跟着换；登出一并清掉', () async {
      final MihonCookieJar store = jar();
      await store.recordBrowserVerification(
        site,
        userAgent: 'WebKit/1',
        cookies: const <MangaCookie>[],
      );
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', userAgent: 'Chrome/1'),
      ]);
      expect(store.userAgentFor(site, chosen: 'Plugin/1'), 'Chrome/1');
      await store.clearForHost('bookwalker.jp');
      final MihonCookieJar reopened = jar();
      await reopened.ensureLoaded();
      expect(reopened.userAgentFor(site, chosen: 'Plugin/1'), 'Plugin/1');
    });

    test('登出把同站子域上的直接放行一并清掉，别的站不动', () async {
      final MihonCookieJar store = jar();
      for (final String host in <String>[
        'viewer.bookwalker.jp',
        'other.example',
      ]) {
        await store.recordBrowserVerification(
          Uri.parse('https://$host/'),
          userAgent: 'WebKit/1',
          cookies: const <MangaCookie>[],
        );
      }
      expect(store.passesForSite('bookwalker.jp'), hasLength(1));
      expect(await store.clearForHost('bookwalker.jp'), isTrue);
      expect(store.passesForSite('bookwalker.jp'), isEmpty);
      expect(store.passesForSite('other.example'), hasLength(1));
    });
  });

  group('持久化与域匹配', () {
    test('写入后另一个实例读得回来（进程重启不掉登录）', () async {
      await jar().replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'abc'),
      ]);

      final MihonCookieJar reopened = jar();
      await reopened.ensureLoaded();
      expect(
        reopened.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        'session=abc',
      );
    });

    test('Secure 的 cookie 只发给 https，明文请求不带', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        const MangaCookie(
          name: 'session',
          value: 'abc',
          domain: 'bookwalker.jp',
          secure: true,
        ),
        cookie('theme', value: 'dark'),
      ]);

      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/a.png')),
        'session=abc; theme=dark',
      );
      expect(
        store.cookieHeaderFor(Uri.parse('http://bookwalker.jp/a.png')),
        'theme=dark',
        reason: '标了 Secure 的登录会话不能随明文请求发出去。',
      );
      expect(
        store
            .cookiesFor(Uri.parse('http://img.bookwalker.jp/a.png'))
            .map((MangaCookie c) => c.name),
        <String>['theme'],
      );
    });

    test('父域 cookie 对子域生效，无关站点不串味', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'abc'),
      ]);
      await store.replaceForSite('cmoa.jp', <MangaCookie>[
        cookie('other', value: 'zzz', domain: 'cmoa.jp'),
      ]);

      expect(
        store.cookieHeaderFor(Uri.parse('https://member.bookwalker.jp/api')),
        'session=abc',
      );
      expect(store.cookieHeaderFor(Uri.parse('https://cmoa.jp/')), 'other=zzz');
    });

    test('过期条目不再发出', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'abc', expiresAt: now + 1000),
      ]);

      now += 5000;
      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        isNull,
      );
    });

    test('坏文件当作没有 cookie，而不是把整次源调用炸掉', () async {
      file().writeAsStringSync('{not json');
      final MihonCookieJar store = jar();
      await store.ensureLoadedBestEffort();
      expect(store.cookies, isEmpty);
    });

    test('清除落盘失败后再次明确清除，重启也不能恢复旧登录态', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session'),
      ]);
      final Directory blocked = await Directory('${file().path}.tmp').create();
      await expectLater(
        store.clearForHost('bookwalker.jp'),
        throwsA(isA<FileSystemException>()),
      );
      await blocked.delete();
      await store.clearForHost('bookwalker.jp');
      final MihonCookieJar reopened = jar();
      await reopened.ensureLoaded();
      expect(reopened.cookies, isEmpty);
    });

    test('clearForHost 只清该站，其它站保留', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session'),
      ]);
      await store.replaceForSite('cmoa.jp', <MangaCookie>[
        cookie('other', domain: 'cmoa.jp'),
      ]);

      expect(await store.clearForHost('bookwalker.jp'), isTrue);
      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        isNull,
      );
      expect(store.cookieHeaderFor(Uri.parse('https://cmoa.jp/')), 'other=v');
    });
  });

  group('站点级选取与替换（登录导出用的那套）', () {
    test('cookiesForSite 双向都收：父域条目与子域条目一起交出去', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('parent', domain: 'bookwalker.jp'),
        cookie('child', domain: 'member.bookwalker.jp'),
      ]);
      await store.replaceForSite('cmoa.jp', <MangaCookie>[
        cookie('other', domain: 'cmoa.jp'),
      ]);

      expect(
        store
            .cookiesForSite('bookwalker.jp')
            .map((MangaCookie c) => c.name)
            .toSet(),
        <String>{'parent', 'child'},
      );
      // 无关站点不串味。
      expect(store.cookiesForSite('cmoa.jp').single.name, 'other');
    });

    test('host-only 条目只发给那一个 host，不发给子域', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        const MangaCookie(
          name: 'session',
          value: 'abc',
          domain: 'bookwalker.jp',
          hostOnly: true,
        ),
      ]);

      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        'session=abc',
      );
      expect(
        store.cookieHeaderFor(Uri.parse('https://member.bookwalker.jp/')),
        isNull,
      );
    });

    test('replaceForSite 整站替换，不动别的站', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('old', domain: 'member.bookwalker.jp'),
      ]);
      await store.replaceForSite('cmoa.jp', <MangaCookie>[
        cookie('keep', domain: 'cmoa.jp'),
      ]);

      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('fresh', domain: 'bookwalker.jp'),
      ]);

      expect(
        store.cookiesForSite('bookwalker.jp').map((MangaCookie c) => c.name),
        <String>['fresh'],
      );
      expect(store.cookiesForSite('cmoa.jp').single.name, 'keep');
    });
  });

  group('mergeFromRuntime 的语义与 replaceForSite 刻意不同', () {
    test('逐条覆盖同名条目，不动同站其它条目', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'old'),
        cookie('remember', value: 'keep'),
      ]);

      final bool changed = await store.mergeFromRuntime(<MangaCookie>[
        cookie('session', value: 'rotated'),
      ]);

      expect(changed, isTrue);
      final String header = store.cookieHeaderFor(
        Uri.parse('https://bookwalker.jp/'),
      )!;
      // 关键回归：整站替换会把 remember 一起抹掉，等于每发一次请求就登出一半。
      expect(header, contains('session=rotated'));
      expect(header, contains('remember=keep'));
    });

    test('值没变就不落盘（每个请求都写一次文件是不可接受的）', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'same'),
      ]);
      final DateTime before = file().lastModifiedSync();

      final bool changed = await store.mergeFromRuntime(<MangaCookie>[
        cookie('session', value: 'same'),
      ]);

      expect(changed, isFalse);
      expect(file().lastModifiedSync(), before);
    });

    test('空回传是 no-op', () async {
      final MihonCookieJar store = jar();
      expect(await store.mergeFromRuntime(const <MangaCookie>[]), isFalse);
    });
  });

  group('mergeResponseCookies（LNReader 出站桥的 Set-Cookie）', () {
    test('过期条目表示删除同名同域条目；mergeFromRuntime 仍只忽略它', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'old'),
        cookie('remember', value: 'keep'),
      ]);
      final MangaCookie expired = cookie('session', value: '', expiresAt: 0);

      expect(await store.mergeFromRuntime(<MangaCookie>[expired]), isFalse);
      expect(store.cookiesForSite('bookwalker.jp'), hasLength(2));

      expect(await store.mergeResponseCookies(<MangaCookie>[expired]), isTrue);
      expect(
        store.cookiesForSite('bookwalker.jp').map((MangaCookie c) => c.name),
        <String>['remember'],
      );
      // 落盘的也是删除后的结果。
      final MihonCookieJar reloaded = jar();
      await reloaded.ensureLoaded();
      expect(
        reloaded.cookiesForSite('bookwalker.jp').map((MangaCookie c) => c.name),
        <String>['remember'],
      );
    });

    test('并发写入串行落盘：不抛错、最后的文件包含全部条目', () async {
      final MihonCookieJar store = jar();
      await store.ensureLoaded();
      await Future.wait(<Future<bool>>[
        for (int i = 0; i < 24; i++)
          store.mergeResponseCookies(<MangaCookie>[cookie('c$i')]),
      ]);
      final MihonCookieJar reloaded = jar();
      await reloaded.ensureLoaded();
      expect(reloaded.cookiesForSite('bookwalker.jp'), hasLength(24));
    });

    // 审查（PR #2986）：合并只比较值，同值续期（只推后 Expires / Max-Age）被当成
    // 「无变化」丢掉，内存与磁盘都留着旧过期时刻，到点后会话 cookie 不再发出。
    test('同值续期刷新过期时刻（内存与磁盘），旧时刻过后照样发出', () async {
      final MihonCookieJar store = jar();
      final int firstExpiry = now + 3600 * 1000;
      await store.mergeResponseCookies(<MangaCookie>[
        cookie('session', value: 'same', expiresAt: firstExpiry),
      ]);
      now += 3000 * 1000;
      final bool changed = await store.mergeResponseCookies(<MangaCookie>[
        cookie('session', value: 'same', expiresAt: now + 3600 * 1000),
      ]);
      expect(changed, isTrue, reason: '过期时刻变了就是变化');

      now = firstExpiry + 1000;
      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        'session=same',
      );
      final MihonCookieJar reloaded = jar();
      await reloaded.ensureLoaded();
      expect(
        reloaded.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        'session=same',
        reason: '续期也要落盘，否则重启后照样掉线',
      );
    });

    test('全字段都没变就不写盘（连文件都不碰）', () async {
      final MihonCookieJar store = jar();
      final MangaCookie session = cookie(
        'session',
        value: 'same',
        expiresAt: now + 3600 * 1000,
      );
      await store.mergeResponseCookies(<MangaCookie>[session]);
      // 删掉文件：之后任何一次写入都会把它重新建出来。
      file().deleteSync();

      expect(await store.mergeResponseCookies(<MangaCookie>[session]), isFalse);
      expect(await store.mergeFromRuntime(<MangaCookie>[session]), isFalse);
      expect(file().existsSync(), isFalse);
    });

    // 审查（PR #2986）：加载时 IO 失败曾被当成「加载成功、空 jar」，紧接着第一次
    // 合并就拿空快照覆盖掉磁盘上的登录 / cf_clearance。
    test('加载遇 IO 失败不当成空 jar：写入失败、磁盘不被覆盖，下次重试加载后再合并', () async {
      await jar().replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'signed-in'),
        cookie(kCloudflareClearanceCookie, value: 'cf'),
      ]);
      final _FlakyReadFile flaky = _FlakyReadFile(file(), failures: 1);
      final MangaCookieJar store = MangaCookieJar.lazy(
        () async => flaky,
        clock: () => now,
      );

      await expectLater(
        store.mergeResponseCookies(<MangaCookie>[cookie('fresh')]),
        throwsA(isA<FileSystemException>()),
      );
      final MihonCookieJar onDisk = jar();
      await onDisk.ensureLoaded();
      expect(
        onDisk.cookiesForSite('bookwalker.jp').map((MangaCookie c) => c.name),
        unorderedEquals(<String>['session', kCloudflareClearanceCookie]),
        reason: '加载失败后的写入不能覆盖磁盘上的登录态',
      );

      // 抖动过去：下一次调用重新加载，再在真实快照上合并。
      expect(
        await store.mergeResponseCookies(<MangaCookie>[cookie('fresh')]),
        isTrue,
      );
      final MihonCookieJar reloaded = jar();
      await reloaded.ensureLoaded();
      expect(
        reloaded.cookiesForSite('bookwalker.jp').map((MangaCookie c) => c.name),
        unorderedEquals(<String>[
          'session',
          kCloudflareClearanceCookie,
          'fresh',
        ]),
      );
    });

    test('加载 IO 失败时读路径照样按无 cookie 继续，不拦调用', () async {
      await jar().replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'signed-in'),
      ]);
      final MangaCookieJar store = MangaCookieJar.lazy(
        () async => _FlakyReadFile(file(), failures: 1),
        clock: () => now,
      );
      await store.ensureLoadedBestEffort();
      expect(store.cookies, isEmpty);
      await store.ensureLoadedBestEffort();
      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        'session=signed-in',
      );
    });

    test('内容坏掉（非 UTF-8）的文件仍当作空 jar，能被下一次写入覆盖', () async {
      file().writeAsBytesSync(<int>[0xff, 0xfe, 0x00, 0x5b]);
      final MihonCookieJar store = jar();
      expect(
        await store.mergeResponseCookies(<MangaCookie>[cookie('fresh')]),
        isTrue,
      );
      final MihonCookieJar reloaded = jar();
      await reloaded.ensureLoaded();
      expect(
        reloaded.cookiesForSite('bookwalker.jp').map((MangaCookie c) => c.name),
        <String>['fresh'],
      );
    });
  });

  group('X-Fushi-Set-Cookie 线格式', () {
    test('往返保真，含非 ASCII 与分号（裸放 JSON 头会静默损坏的那些）', () {
      final List<MangaCookie> original = <MangaCookie>[
        cookie('session', value: 'あ;b,c=d'),
        cookie('remember', value: 'x', expiresAt: now + 1000),
      ];

      final List<MangaCookie> roundTripped = decodeMihonCookieWire(
        encodeMihonCookieWire(original),
      );

      expect(roundTripped.map((MangaCookie c) => c.value), <String>[
        'あ;b,c=d',
        'x',
      ]);
      expect(roundTripped[1].expiresAt, now + 1000);
    });

    test('解得开 Kotlin 侧编码器产出的那一份（跨语言契约）', () {
      // 这个字面量与 sidecar 的
      // `overlay/.../controller/SourceCookieInjectionTest.kt` 逐字节相同。
      // 两侧各有自己的编解码实现，只改一边而保持该边自洽的改动，在各自的
      // 测试里照样全绿——只有把同一份载荷钉在两边，漂移才会红。
      const String fromKotlin =
          'W3sibmFtZSI6InNlc3Npb24iLCJ2YWx1ZSI6ImFiYyIsImRvbWFpbiI6Im1lbWJlci5ib29rd2Fsa2VyLmpwIiwicGF0aCI6'
          'Ii8iLCJzZWN1cmUiOnRydWUsImhvc3RPbmx5Ijp0cnVlLCJleHBpcmVzQXQiOjE3ODkwMDAwMDAwMDB9LHsibmFtZSI6ImNz'
          'cmYiLCJ2YWx1ZSI6Ing7eSx6IiwiZG9tYWluIjoiYm9va3dhbGtlci5qcCIsInBhdGgiOiIvIiwic2VjdXJlIjpmYWxzZX1d';

      final List<MangaCookie> decoded = decodeMihonCookieWire(fromKotlin);

      expect(decoded.map((MangaCookie c) => c.name), <String>[
        'session',
        'csrf',
      ]);
      expect(decoded[0].value, 'abc');
      // 域原样保留（不再重标到源站 host），且 secure/hostOnly 都过得来——
      // 这三样正是扁平 `Cookie:` 头会丢掉、进而让注入条目与站点自己那条并存的。
      expect(decoded[0].domain, 'member.bookwalker.jp');
      expect(decoded[0].secure, isTrue);
      expect(decoded[0].hostOnly, isTrue);
      expect(decoded[0].expiresAt, 1789000000000);
      // 分号/逗号原样穿过——正是套 base64 要防的那类损坏。
      expect(decoded[1].value, 'x;y,z');
      expect(decoded[1].hostOnly, isFalse);
      // 会话 cookie 不带过期时刻。
      expect(decoded[1].expiresAt, isNull);
    });

    test('UA 随 cookie 发给 sidecar 的那一份（跨语言契约，BUG-6386）', () {
      // 与 `SourceCookieInjectionTest.kt` 的 `hostWire` 逐字节相同，同上理由。
      const String toKotlin =
          'W3sibmFtZSI6ImNmX2NsZWFyYW5jZSIsInZhbHVlIjoidG9rIiwiZG9tYWluIjoic29yYXJhdy5leGFtcGxlIiwicGF0aCI6'
          'Ii8iLCJzZWN1cmUiOnRydWUsImV4cGlyZXNBdCI6NDEwMjQ0NDgwMDAwMCwidXNlckFnZW50IjoiTW96aWxsYS81LjAgKFgx'
          'MTsgTGludXggeDg2XzY0KSBBcHBsZVdlYktpdC82MDUuMS4xNSAoS0hUTUwsIGxpa2UgR2Vja28pIFZlcnNpb24vMjYuMCBT'
          'YWZhcmkvNjA1LjEuMTUifV0=';
      expect(
        encodeMihonCookieWire(const <MangaCookie>[
          MangaCookie(
            name: kCloudflareClearanceCookie,
            value: 'tok',
            domain: 'soraraw.example',
            secure: true,
            expiresAt: 4102444800000,
            userAgent:
                'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 '
                '(KHTML, like Gecko) Version/26.0 Safari/605.1.15',
          ),
        ]),
        toKotlin,
      );
    });

    test('没有放行 cookie 的放行发给 sidecar 的那一份（跨语言契约）', () {
      // 与 `SourceCookieInjectionTest.kt` 的 `passWire` 逐字节相同，同上理由。
      expect(
        encodeMihonBrowserPassWire(const <MangaBrowserPass>[
          MangaBrowserPass(host: 'raw.test', userAgent: 'Mozilla/5.0 WebKit/1'),
        ]),
        'W3siaG9zdCI6InJhdy50ZXN0IiwidXNlckFnZW50IjoiTW96aWxsYS81LjAgV2ViS2l0LzEifV0=',
      );
    });

    test('坏载荷降级成空表，不抛', () {
      expect(decodeMihonCookieWire('not-base64!!'), isEmpty);
      expect(decodeMihonCookieWire(base64Encode(utf8.encode('{}'))), isEmpty);
    });

    test('无名条目被丢掉', () {
      final String payload = base64Encode(
        utf8.encode(
          jsonEncode(<Object>[
            <String, Object?>{'name': '', 'value': 'x', 'domain': 'a.test'},
          ]),
        ),
      );
      expect(decodeMihonCookieWire(payload), isEmpty);
    });
  });

  group('DesktopMihonRuntime 的注入与吸收', () {
    const MihonSource source = MihonSource(
      extensionPackage: 'ja.bookwalkerjp',
      id: '1',
      name: 'BookWalker Japan',
      language: 'ja',
      baseUrl: 'https://bookwalker.jp',
    );

    DesktopMihonRuntime runtimeWith(MihonCookieJar store) =>
        DesktopMihonRuntime(
          runtimeDirectory: directory,
          resourceDirectory: directory,
          cookieJar: store,
        );

    /// 生产请求体里的登录态字段；没带时是空表。
    Future<Map<String, Object?>> hostSession(
      MihonCookieJar store,
      MihonSource source,
    ) async {
      final Map<String, Object?> body =
          jsonDecode(await runtimeWith(store).debugRequestBody(source))
              as Map<String, Object?>;
      return (body[kMihonHostSessionField] as Map<String, Object?>?) ??
          <String, Object?>{};
    }

    test('把整站 cookie 随请求体交出去（含子域，域原样保留）', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'abc', domain: 'member.bookwalker.jp'),
        cookie('pref', value: 'p'),
      ]);

      final Map<String, Object?> session = await hostSession(store, source);

      // 回归：曾经按「对 baseUrl 生效」筛选，只作用在登录子域上的会话 cookie
      // 一条都发不出去——表现正是「登录了但还是锁着」。
      final List<MangaCookie> sent = decodeMihonCookieWire(
        session['cookies']! as String,
      );
      expect(
        sent.map((MangaCookie c) => '${c.name}@${c.domain}').toSet(),
        <String>{'session@member.bookwalker.jp', 'pref@bookwalker.jp'},
      );
    });

    test('登录后 cookie 再多也整份送到：装在请求体里，不受请求头 8 KB 上限（BUG-7057）', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        for (int i = 0; i < 40; i++) cookie('c$i', value: 'v' * 300),
      ]);

      final Map<String, Object?> session = await hostSession(store, source);

      final String cookies = session['cookies']! as String;
      expect(cookies.length, greaterThan(8192));
      expect(decodeMihonCookieWire(cookies), hasLength(40));
    });

    test('没有该站 cookie 时不带 cookie', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('cmoa.jp', <MangaCookie>[
        cookie('other', domain: 'cmoa.jp'),
      ]);

      final Map<String, Object?> session = await hostSession(store, source);

      expect(session.containsKey('cookies'), isFalse);
    });

    test('浏览器被直接放行：没有任何 cookie 也把放行身份交给 sidecar', () async {
      final MihonCookieJar store = jar();
      await store.recordBrowserVerification(
        Uri.parse('https://api.bookwalker.jp/v1'),
        userAgent: 'WebKit/1',
        cookies: const <MangaCookie>[],
      );

      final Map<String, Object?> session = await hostSession(store, source);

      expect(session.containsKey('cookies'), isFalse);
      expect(
        jsonDecode(
          utf8.decode(base64Decode(session['browserPasses']! as String)),
        ),
        <Object>[
          <String, Object?>{
            'host': 'api.bookwalker.jp',
            'userAgent': 'WebKit/1',
          },
        ],
      );
    });

    test('不设源 UA：既不发专用头，也不借用传输层的 User-Agent', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session'),
      ]);

      final Map<String, Object?> session = await hostSession(store, source);

      // 先钉住「这条路真的跑起来了」，否则下面的否定断言在功能整个缺失时
      // 也照样为真，是个空壳。
      expect(session.containsKey('cookies'), isTrue);
      // 回归：sidecar 曾经把**收到的任何 UA** 当成「设这个源的 UA」，而
      // `dart:io` 的 HttpClient 无条件带 `User-Agent: Dart/x.y (dart:io)`
      // （宿主这里根本控制不到），于是每次调用都把源的 UA 改写成 Dart。
      // 登录态里因此也不带源 UA。
      expect(session.keys, <String>['cookies']);
    });

    test('baseUrl 解析不出 host 的源不注入，也不炸', () async {
      const MihonSource hostless = MihonSource(
        extensionPackage: 'x',
        id: '2',
        name: 'no base url',
        language: 'ja',
        baseUrl: '',
      );
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session'),
      ]);

      final Map<String, Object?> session = await hostSession(store, hostless);

      expect(session.containsKey('cookies'), isFalse);
    });

    test('响应回传的 cookie 被并回宿主 jar（会话轮转不掉登录）', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'old'),
      ]);

      await runtimeWith(store).debugAbsorbResponseCookies(
        source,
        <String, String>{
          kMihonSetCookieHeader: encodeMihonCookieWire(<MangaCookie>[
            cookie('session', value: 'rotated'),
          ]),
        },
      );

      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        'session=rotated',
      );
      // 真值必须落盘，否则下次启动又回到旧值。
      expect(file().readAsStringSync(), contains('rotated'));
    });

    test('没有回传头时不动 jar', () async {
      final MihonCookieJar store = jar();
      await store.replaceForSite('bookwalker.jp', <MangaCookie>[
        cookie('session', value: 'old'),
      ]);

      await runtimeWith(
        store,
      ).debugAbsorbResponseCookies(source, const <String, String>{});

      expect(
        store.cookieHeaderFor(Uri.parse('https://bookwalker.jp/')),
        'session=old',
      );
    });
  });
}

/// 前 [failures] 次读取抛 [FileSystemException]（权限抖动 / 文件被占用），之后
/// 透传真实文件。读文件的两种入口都按同一份失败计数，读法换了用例照样成立。
class _FlakyReadFile implements File {
  _FlakyReadFile(this._real, {required int failures}) : _failures = failures;

  final File _real;
  int _failures;

  void _maybeFail() {
    if (_failures > 0) {
      _failures--;
      throw FileSystemException('locked by another process', path);
    }
  }

  @override
  String get path => _real.path;

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<Uint8List> readAsBytes() async {
    _maybeFail();
    return _real.readAsBytes();
  }

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    _maybeFail();
    return _real.readAsString(encoding: encoding);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
