import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/manga/cookie/cloudflare_challenge_page.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';

/// BUG-1876 审查修复：过盾页「解完」的判据是出现一个**值不同于 jar 现存条目**
/// 的 `cf_clearance`——共享 cookie 存储里的陈旧 cookie 不能秒判成功；持久化
/// 成功后才置完成态；关闭按钮永远可退出。
///
/// 内存 jar 测试替身：widget 测试跑在 FakeAsync 里，真实文件 IO 永远等不到
/// 完成，用无 IO 的覆写把页面与磁盘解耦。
class _MemoryJar extends MangaCookieJar {
  _MemoryJar() : super(File('unused-by-memory-jar'));

  String? clearanceValue;
  String? clearanceUserAgent;
  bool failPersist = false;
  int replaceCalls = 0;
  List<MangaCookie>? merged;

  @override
  Future<void> ensureLoaded() async {}

  @override
  MangaCookie? clearanceFor(Uri url) {
    final String? value = clearanceValue;
    if (value == null) return null;
    return MangaCookie(
      name: kCloudflareClearanceCookie,
      value: value,
      domain: url.host,
      userAgent: clearanceUserAgent,
    );
  }

  @override
  Future<bool> mergeResponseCookies(List<MangaCookie> incoming) async {
    merged = incoming;
    return true;
  }

  @override
  Future<void> replaceForHost(String host, List<MangaCookie> fresh) async {
    replaceCalls++;
    if (failPersist) {
      throw const FileSystemException('disk full');
    }
    for (final MangaCookie cookie in fresh) {
      if (cookie.name == kCloudflareClearanceCookie) {
        clearanceValue = cookie.value;
        clearanceUserAgent = cookie.userAgent;
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final Uri challengeUrl = Uri.parse('https://mangafire.to/filter?keyword=x');

  Cookie clearance(String value) => Cookie(
    name: kCloudflareClearanceCookie,
    value: value,
    domain: '.mangafire.to',
    path: '/',
    isSecure: true,
  );

  Future<bool? Function()> openPage(
    WidgetTester tester, {
    required _MemoryJar jar,
    required Future<List<Cookie>> Function(WebUri url) cookieReader,
    Future<void> Function(WebUri url, MangaCookie stale)? cookieRemover,
    Future<String?> Function()? userAgentReader,
    Future<bool> Function()? passedReader,
    Widget Function(BuildContext context)? webViewBuilder,
  }) async {
    bool? popped;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Center(
            child: ElevatedButton(
              onPressed: () async {
                popped = await Navigator.of(context).push<bool>(
                  MaterialPageRoute<bool>(
                    builder: (_) => CloudflareChallengePage(
                      challengeUrl: challengeUrl,
                      jar: jar,
                      pollInterval: const Duration(milliseconds: 50),
                      cookieReader: cookieReader,
                      cookieRemover: cookieRemover ?? (_, __) async {},
                      userAgentReader: userAgentReader ?? () async => 'WebKit',
                      environmentFactory: () async => null,
                      passedReader: passedReader,
                      webViewBuilder:
                          webViewBuilder ?? (_) => const SizedBox.expand(),
                    ),
                    fullscreenDialog: true,
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return () => popped;
  }

  testWidgets(
    'a stale clearance equal to the jar entry never closes the page',
    (WidgetTester tester) async {
      final _MemoryJar jar = _MemoryJar()..clearanceValue = 'stale';
      final bool? Function() popped = await openPage(
        tester,
        jar: jar,
        cookieReader: (_) async => <Cookie>[clearance('stale')],
      );

      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(CloudflareChallengePage), findsOneWidget);
      expect(popped(), isNull);
      expect(jar.replaceCalls, 0);
    },
  );

  testWidgets('a fresh clearance updates the jar and pops true', (
    WidgetTester tester,
  ) async {
    final _MemoryJar jar = _MemoryJar()..clearanceValue = 'stale';
    final bool? Function() popped = await openPage(
      tester,
      jar: jar,
      cookieReader: (_) async => <Cookie>[clearance('freshly-solved')],
    );

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(popped(), isTrue);
    expect(find.byType(CloudflareChallengePage), findsNothing);
    expect(jar.clearanceValue, 'freshly-solved');
  });

  // BUG-6371：放行 cookie 只认解题浏览器自己的 UA，两者必须一起落 jar。
  testWidgets('放行 cookie 连同浏览器自己的 UA 一起存；读不到 UA 就等下一轮', (
    WidgetTester tester,
  ) async {
    final _MemoryJar jar = _MemoryJar();
    String? userAgent;
    final bool? Function() popped = await openPage(
      tester,
      jar: jar,
      cookieReader: (_) async => <Cookie>[clearance('freshly-solved')],
      userAgentReader: () async => userAgent,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(popped(), isNull);
    expect(jar.replaceCalls, 0, reason: '没有 UA 的放行 cookie 是废的，不能存');

    userAgent = 'WebKit/1';
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(popped(), isTrue);
    expect(jar.clearanceUserAgent, 'WebKit/1');
  });

  // 用户看到的就是这个：浏览器里那条放行仍有效，站点直接出 JSON、不发新 cookie。
  testWidgets('浏览器已被放行但 cookie 没换：照样收尾，并给它补上 UA', (WidgetTester tester) async {
    final _MemoryJar jar = _MemoryJar()..clearanceValue = 'same';
    bool passed = false;
    final bool? Function() popped = await openPage(
      tester,
      jar: jar,
      cookieReader: (_) async => <Cookie>[clearance('same')],
      userAgentReader: () async => 'WebKit/1',
      passedReader: () async => passed,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(popped(), isNull, reason: '挑战还没过');

    passed = true;
    await tester.pump(const Duration(milliseconds: 50));
    expect(popped(), isNull, reason: '只看到一轮不算，可能是跳转途中');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(popped(), isTrue);
    expect(jar.clearanceUserAgent, 'WebKit/1');
  });

  testWidgets('站点不给浏览器出挑战：收尾，只并 cookie 并删掉被拒的旧放行', (WidgetTester tester) async {
    final _MemoryJar jar = _MemoryJar()..clearanceValue = 'refused';
    final bool? Function() popped = await openPage(
      tester,
      jar: jar,
      cookieReader: (_) async => <Cookie>[Cookie(name: 'pref', value: '1')],
      passedReader: () async => true,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(popped(), isTrue);
    expect(jar.replaceCalls, 0, reason: '整站替换会抹掉 jar 里的登录会话');
    expect(
      jar.merged!.map((MangaCookie c) => '${c.name}:${c.isExpiredAt(1)}'),
      <String>['pref:false', '$kCloudflareClearanceCookie:true'],
    );
  });

  testWidgets('跳转途中闪过一次放行不收尾', (WidgetTester tester) async {
    int polls = 0;
    final bool? Function() popped = await openPage(
      tester,
      jar: _MemoryJar(),
      cookieReader: (_) async => const <Cookie>[],
      passedReader: () async => polls++ % 2 == 0,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(polls, greaterThan(3));
    expect(popped(), isNull);
  });

  // 旧放行对浏览器仍有效时站点直接出正文、不再发新 cookie，页面永远等不到完成
  // 信号（用户看到的是一页 JSON）。所以先删旧的，再建 WebView。
  testWidgets('已被拒的旧放行先从浏览器里删掉，之后才建 WebView', (WidgetTester tester) async {
    final _MemoryJar jar = _MemoryJar()..clearanceValue = 'stale';
    final List<String> order = <String>[];
    await openPage(
      tester,
      jar: jar,
      cookieReader: (_) async => const <Cookie>[],
      cookieRemover: (WebUri url, MangaCookie stale) async {
        order.add('remove ${stale.name}=${stale.value} @${url.host}');
      },
      webViewBuilder: (_) {
        if (!order.contains('webview')) order.add('webview');
        return const SizedBox.expand();
      },
    );
    expect(order, <String>[
      'remove $kCloudflareClearanceCookie=stale @mangafire.to',
      'webview',
    ]);
  });

  testWidgets('jar 里没有旧放行就不删任何 cookie；删除失败也照样开页', (WidgetTester tester) async {
    int removals = 0;
    await openPage(
      tester,
      jar: _MemoryJar(),
      cookieReader: (_) async => const <Cookie>[],
      cookieRemover: (_, __) async => removals++,
    );
    expect(removals, 0);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    final bool? Function() popped = await openPage(
      tester,
      jar: _MemoryJar()..clearanceValue = 'stale',
      cookieReader: (_) async => <Cookie>[clearance('new')],
      cookieRemover: (_, __) async => throw StateError('no cookie store'),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(popped(), isTrue);
  });

  test('验证页与登录页都不覆盖 WebView 的 UA', () {
    for (final String path in <String>[
      'lib/src/media/manga/cookie/cloudflare_challenge_page.dart',
      'lib/src/media/manga/mihon/mihon_web_login_page.dart',
    ]) {
      final String source = File(path).readAsStringSync();
      final Iterable<Match> settings = RegExp(
        r'InAppWebViewSettings\([^)]*\)',
      ).allMatches(source);
      expect(settings, isNotEmpty, reason: path);
      for (final Match match in settings) {
        expect(match[0], isNot(contains('userAgent:')), reason: path);
      }
    }
  });

  testWidgets('persist failure keeps the page open and retries next poll', (
    WidgetTester tester,
  ) async {
    final _MemoryJar jar = _MemoryJar()..failPersist = true;
    final bool? Function() popped = await openPage(
      tester,
      jar: jar,
      cookieReader: (_) async => <Cookie>[clearance('freshly-solved')],
    );

    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(CloudflareChallengePage), findsOneWidget);
    expect(popped(), isNull);
    expect(jar.replaceCalls, greaterThan(1)); // 每轮轮询都在重试持久化

    // 磁盘恢复后下一轮补写成功、正常收尾。
    jar.failPersist = false;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(popped(), isTrue);
    expect(jar.clearanceValue, 'freshly-solved');
  });

  testWidgets('the close button pops false and stops the page', (
    WidgetTester tester,
  ) async {
    final _MemoryJar jar = _MemoryJar();
    final bool? Function() popped = await openPage(
      tester,
      jar: jar,
      cookieReader: (_) async => const <Cookie>[],
    );

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(popped(), isFalse);
    expect(find.byType(CloudflareChallengePage), findsNothing);
  });
}
