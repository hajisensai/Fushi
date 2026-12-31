import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/greader/greader_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/web_browser/pages/web_browser_feeds_page.dart';

import '../../helpers/memory_pref_store.dart';
import '../../helpers/pump_real_until.dart';

/// 一篇未读文章的服务器（协议细节由引擎的 `greader_service_test.dart` 管）。
class _Server {
  bool online = true;
  bool read = false;
  bool starred = false;

  late final http.Client client = MockClient((http.Request r) async {
    if (!online) throw http.ClientException('offline');
    http.Response json(Object? body) => http.Response(jsonEncode(body), 200);
    switch (r.url.path) {
      case '/accounts/ClientLogin':
        return r.bodyFields['Passwd'] == 'secret '
            ? http.Response('Auth=token\n', 200)
            : http.Response('', 401);
      case '/reader/api/0/token':
        return http.Response('T', 200);
      case '/reader/api/0/subscription/list':
        return json(<String, Object?>{
          'subscriptions': <Object?>[
            <String, Object?>{'id': 'feed/1', 'title': 'NHK'},
          ],
        });
      case '/reader/api/0/unread-count':
        return json(<String, Object?>{
          'unreadcounts': <Object?>[
            <String, Object?>{'id': 'feed/1', 'count': read ? 0 : 1},
          ],
        });
      case '/reader/api/0/stream/items/ids':
        return json(<String, Object?>{
          'itemRefs': <Object?>[
            <String, Object?>{'id': '5'},
          ],
        });
      case '/reader/api/0/stream/items/contents':
        return json(<String, Object?>{
          'items': <Object?>[
            <String, Object?>{
              'id': 'tag:google.com,2005:reader/item/0000000000000005',
              'title': 'Morning news',
              'published': 1700000000,
              'canonical': <Object?>[
                <String, Object?>{'href': 'https://news.test/5'},
              ],
              'origin': <String, Object?>{'streamId': 'feed/1'},
              'categories': <String>[
                if (read) GReaderStream.read,
                if (starred) GReaderStream.starred,
              ],
            },
          ],
        });
      case '/reader/api/0/edit-tag':
        final Map<String, String> form = r.bodyFields;
        if (form['a'] == GReaderStream.read) read = true;
        if (form['r'] == GReaderStream.read) read = false;
        if (form['a'] == GReaderStream.starred) starred = true;
        if (form['r'] == GReaderStream.starred) starred = false;
        return http.Response('OK', 200);
    }
    return http.Response('', 404);
  });
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  late _Server server;
  late MemoryPrefStore prefs;
  late GReaderService account;
  final List<Uri> opened = <Uri>[];

  /// 等 [done] 成立，再让收尾的动画走完。正文在后台 isolate 里解析：假时钟推不动它，要让真的
  /// 事件循环走。
  Future<void> until(
    WidgetTester tester,
    bool Function() done, {
    required String what,
  }) async {
    await pumpRealUntil(tester, done, what: what);
    await tester.pumpAndSettle();
  }

  bool shown(Finder finder) => finder.evaluate().isNotEmpty;

  bool subscriptionsShown() =>
      shown(find.text('NHK')) &&
      shown(find.text(t.web_browser_feeds_unread_count(count: 1)));

  Future<void> openArticles(WidgetTester tester) async {
    await tester.tap(find.text('NHK'));
    await until(
      tester,
      () => shown(find.text('Morning news')),
      what: '订阅的文章列表打开',
    );
  }

  Future<void> pump(WidgetTester tester, {bool signedIn = true}) async {
    server = _Server();
    prefs = MemoryPrefStore();
    account = GReaderService(prefs: prefs, client: server.client);
    addTearDown(account.dispose);
    opened.clear();
    if (signedIn) {
      await account.signIn(
        server: 'https://rss.test',
        username: 'alice',
        password: 'secret ',
      );
    }
    await tester.pumpWidget(
      ProviderScope(
        child: TranslationProvider(
          child: MaterialApp(
            home: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => WebBrowserFeedsPage.news(
                      prefs: prefs,
                      account: account,
                      onOpen: (Uri url, {bool newTab = false}) =>
                          opened.add(url),
                    ),
                  ),
                ),
                child: const Text('feeds'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('feeds'));
    await until(
      tester,
      () => signedIn
          ? subscriptionsShown()
          : shown(find.byTooltip(t.web_browser_feeds_account_sign_in)),
      what: signedIn ? '已登录账号的订阅列出来' : '登录入口出现',
    );
  }

  testWidgets('登录：密码打点显示、首尾空白不丢；错了如实说，对了列出订阅', (WidgetTester tester) async {
    await pump(tester, signedIn: false);
    Future<void> submit(
      String password,
      bool Function() done, {
      required String what,
    }) async {
      await tester.tap(find.byTooltip(t.web_browser_feeds_account_sign_in));
      await tester.pumpAndSettle();
      Finder field(int i) => find.descendant(
        of: find.byKey(ValueKey<String>('fushi_form_field_$i')),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(field(2)).obscureText, isTrue);
      await tester.enterText(field(0), 'rss.test');
      await tester.enterText(field(1), 'alice');
      await tester.enterText(field(2), password);
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('fushi_form_confirm')),
      );
      await until(tester, done, what: what);
    }

    await submit(
      'wrong',
      () => shown(find.text(t.web_browser_feeds_account_rejected)),
      what: '密码错的提示',
    );
    expect(find.text(t.web_browser_feeds_account_rejected), findsOneWidget);
    expect(account.account, isNull);
    await submit('secret ', subscriptionsShown, what: '登录后列出订阅');
    expect(account.account, isNotNull);
    expect(find.text('NHK'), findsOneWidget);
    expect(
      find.text(t.web_browser_feeds_unread_count(count: 1)),
      findsOneWidget,
    );
    expect(find.textContaining('secret'), findsNothing);
  });

  testWidgets('打开文章即标已读并送达；收藏按钮切换', (WidgetTester tester) async {
    await pump(tester);
    await openArticles(tester);
    await tester.tap(find.byTooltip(t.web_browser_feeds_star));
    await until(
      tester,
      () => server.starred && shown(find.byTooltip(t.web_browser_feeds_unstar)),
      what: '收藏送达服务器',
    );
    expect(server.starred, isTrue);
    expect(find.byTooltip(t.web_browser_feeds_unstar), findsOneWidget);
    await tester.tap(find.text('Morning news'));
    await until(
      tester,
      () => server.read && opened.isNotEmpty,
      what: '文章打开、已读送达服务器',
    );
    expect(opened, <Uri>[Uri.parse('https://news.test/5')]);
    expect(server.read, isTrue);
    expect(find.byType(WebBrowserFeedsPage), findsNothing);
  });

  testWidgets('断网：文章还在，标的改动显示成待发送，重试后送达', (WidgetTester tester) async {
    await pump(tester);
    await openArticles(tester);
    server.online = false;
    await tester.tap(find.byTooltip(t.manga_series_mark_read));
    await until(
      tester,
      () => shown(find.textContaining(t.web_browser_feeds_pending(count: 1))),
      what: '改动显示成待发送',
    );
    expect(
      find.textContaining(t.web_browser_feeds_pending(count: 1)),
      findsOneWidget,
    );
    expect(find.byTooltip(t.manga_series_mark_unread), findsOneWidget);
    expect(server.read, isFalse);
    server.online = true;
    await tester.tap(find.text(t.retry));
    await until(
      tester,
      () => server.read && !shown(find.text(t.retry)),
      what: '重试送达、提示收起',
    );
    expect(server.read, isTrue);
    expect(find.text(t.retry), findsNothing);
  });
}
