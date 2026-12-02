import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/sync/interconnect_dictionary_lookup_section.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart' show RemoteDictionaryMetaRow;
import 'package:fushi_engine/sync/host_identity.dart' show HostIdentityBook;

/// 「配对与设备」里每台 host 的「用这台服务器查词典」（设计稿 3）：开关整组写
/// [FushiClientUrl.lookupEnabled]、摘要行、刷新；以及关掉的 host 在新增 / 改地址后
/// 不会悄悄重新参与查词。
const List<FushiClientUrl> _urls = <FushiClientUrl>[
  FushiClientUrl(
    url: 'https://192.168.1.10:38765',
    hostId: 'h1',
    deviceName: 'Box',
    token: 'tok',
    fingerprintSha256: 'aa:bb',
  ),
  FushiClientUrl(
    url: 'https://[fd00::10]:38765',
    hostId: 'h1',
    deviceName: 'Box',
    learned: true,
  ),
  FushiClientUrl(url: 'http://10.0.0.5:38765', hostId: 'h2', deviceName: 'NAS'),
];

/// 全局配对凭据（没带自己令牌的地址用它；[HostIdentity.of] 按它归 host）。
const String _g = 'g';

HostIdentityBook<FushiClientUrl> _book(List<FushiClientUrl> urls) =>
    HostIdentityBook<FushiClientUrl>(urls, fallbackToken: _g);

List<FushiClientUrl> _withLookup(
  List<FushiClientUrl> urls,
  String hostId,
  bool enabled,
) =>
    withInterconnectHostLookupEnabled(urls, hostId, enabled, fallbackToken: _g);

List<FushiClientUrl> _inherit(
  List<FushiClientUrl> before,
  List<FushiClientUrl> after,
) => inheritInterconnectLookupDisabled(before, after, fallbackToken: _g);

String _summary(List<FushiClientUrl> urls) =>
    remoteDictionaryServersSummary(_book(urls));

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  test(
    'withInterconnectHostLookupEnabled writes every address of the host',
    () {
      final List<FushiClientUrl> off = _withLookup(_urls, 'h1', false);
      expect(off.map((FushiClientUrl u) => u.lookupEnabled).toList(), <bool>[
        false,
        false,
        true,
      ]);
      // copyWith：指纹 / 令牌 / 学习标记原样保留。
      expect(off.first.fingerprintSha256, 'aa:bb');
      expect(off.first.token, 'tok');
      expect(off[1].learned, isTrue);
      expect(interconnectHostLookupEnabled(_book(off), 'h1'), isFalse);
      expect(interconnectHostLookupEnabled(_book(off), 'h2'), isTrue);
      // 没有变化时原样返回（调用方据此不落库）。
      expect(identical(_withLookup(off, 'h1', false), off), isTrue);
    },
  );

  test('new addresses of a host switched off inherit the off state', () {
    final List<FushiClientUrl> before = _withLookup(_urls, 'h1', false);
    // 学到一条新地址（同一台 h1）+ 手动加一条还没归组的地址。
    final List<FushiClientUrl> after = _inherit(before, <FushiClientUrl>[
      ...before,
      const FushiClientUrl(url: 'https://100.64.0.10:38765', hostId: 'h1'),
      const FushiClientUrl(url: 'http://192.168.1.99:38765'),
    ]);
    expect(after[3].lookupEnabled, isFalse);
    // 没有 hostId、与 h1 / h2 共用全局凭据（来源不可考）的新地址不归 h1，不跟着关。
    expect(after[4].lookupEnabled, isTrue);
    // h2 开着：照常。
    expect(after[2].lookupEnabled, isTrue);

    // 配对后那条未归组的地址拿到 h1 的身份：同样继承关掉。
    final List<FushiClientUrl> paired = _inherit(after, <FushiClientUrl>[
      for (final FushiClientUrl u in after)
        u.url == 'http://192.168.1.99:38765' ? u.copyWith(hostId: 'h1') : u,
    ]);
    expect(paired[4].lookupEnabled, isFalse);

    // 用户在设置页把整组打开：原有地址的值不被改回去。
    final List<FushiClientUrl> reopened = _withLookup(paired, 'h1', true);
    expect(identical(_inherit(paired, reopened), reopened), isTrue);

    // 只要 h1 还有一条开着，新地址保持默认开。
    final List<FushiClientUrl> mixed = <FushiClientUrl>[before.first, _urls[1]];
    expect(
      _inherit(mixed, <FushiClientUrl>[
        ...mixed,
        const FushiClientUrl(url: 'https://100.64.0.10:38765', hostId: 'h1'),
      ]).last.lookupEnabled,
      isTrue,
    );
  });

  test('summaries count hosted dictionaries and the last refresh', () {
    RemoteDictionaryMetaRow row(
      String host,
      String name,
      int seen, {
      int? gone,
    }) => RemoteDictionaryMetaRow(
      hostId: host,
      name: name,
      type: 'term',
      lastSeenAt: seen,
      missingSince: gone,
      order: 0,
      hidden: false,
    );
    final Map<String, InterconnectHostDictionarySummary> s =
        interconnectHostDictionarySummariesOf(<RemoteDictionaryMetaRow>[
          row('h1', 'A', 100),
          row('h1', 'B', 300),
          row('h1', 'Gone', 50, gone: 300),
          row('h2', 'C', 200),
        ]);
    expect(s['h1']!.hosted, 2);
    expect(s['h1']!.lastRefreshedAt, 300);
    expect(s['h2']!.hosted, 1);
    expect(s.containsKey('h3'), isFalse);
  });

  testWidgets(
    'switch row writes lookupEnabled for that host; refresh per host',
    (WidgetTester tester) async {
      List<FushiClientUrl> urls = _urls;
      final List<String> refreshed = <String>[];
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: buildFushiFallbackTheme(
              Brightness.light,
            ).copyWith(platform: TargetPlatform.windows),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) =>
                    SingleChildScrollView(
                      child: InterconnectDictionaryLookupSection(
                        book: _book(urls),
                        summaries:
                            const <String, InterconnectHostDictionarySummary>{
                              'h1': InterconnectHostDictionarySummary(
                                hosted: 3,
                                lastRefreshedAt: null,
                              ),
                            },
                        refreshingHosts: const <String>{},
                        onLookupChanged: (String hostId, bool enabled) =>
                            setState(
                              () => urls = _withLookup(urls, hostId, enabled),
                            ),
                        onRefresh: refreshed.add,
                      ),
                    ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 一台 host 一组（h1 的两条地址合并）。
      expect(
        find.byKey(const ValueKey<String>('interconnect-lookup-switch-h1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('interconnect-lookup-switch-h2')),
        findsOneWidget,
      );
      expect(
        find.text('Use this server for dictionary lookups'),
        findsNWidgets(2),
      );
      expect(
        find.text(
          'Only affects dictionary lookups. Sync, profile transfer and other '
          'features keep working.',
        ),
        findsNWidgets(2),
      );
      expect(
        find.text('Dictionaries available: 3 hosted · last refreshed Never'),
        findsOneWidget,
      );

      Future<void> focusInside(Finder target) async {
        final Element leaf = tester.element(
          find
              .descendant(
                of: target,
                matching: find.byWidgetPredicate((_) => true),
              )
              .last,
        );
        Focus.of(leaf).requestFocus();
        await tester.pump();
      }

      final Finder h1Switch = find.descendant(
        of: find.byKey(const ValueKey<String>('interconnect-lookup-switch-h1')),
        matching: find.byType(Switch),
      );
      await focusInside(h1Switch);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(urls.map((FushiClientUrl u) => u.lookupEnabled).toList(), <bool>[
        false,
        false,
        true,
      ]);

      await focusInside(
        find.byKey(const ValueKey<String>('interconnect-lookup-refresh-h2')),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(refreshed, <String>['h2']);
    },
  );

  // 用户拍板（2026-11-09）：每台 host 的开关是远端词典查词唯一的开关，写入口只写
  // 配对列表——不再顺手打开已删除的全局「远程查词」。
  group(
    'the host switch is the only control (applyInterconnectHostLookupIntent)',
    () {
      Future<List<FushiClientUrl>> run({
        required List<FushiClientUrl> start,
        required String hostId,
        required bool enabled,
      }) async {
        List<FushiClientUrl> urls = start;
        await applyInterconnectHostLookupIntent(
          hostId: hostId,
          enabled: enabled,
          fallbackToken: _g,
          mutateUrls:
              (
                List<FushiClientUrl> Function(List<FushiClientUrl>) transform,
              ) async {
                urls = transform(urls);
              },
        );
        return urls;
      }

      test('turning a host on writes only that host', () async {
        final List<FushiClientUrl> off = _withLookup(
          _withLookup(_urls, 'h1', false),
          'h2',
          false,
        );
        final List<FushiClientUrl> urls = await run(
          start: off,
          hostId: 'h1',
          enabled: true,
        );
        expect(interconnectHostLookupEnabled(_book(urls), 'h1'), isTrue);
        expect(interconnectHostLookupEnabled(_book(urls), 'h2'), isFalse);
        expect(remoteDictionaryLookupHostIdsOf(_book(urls)), <String>{'h1'});
      });

      test('switching the last host off leaves no lookup host', () async {
        final List<FushiClientUrl> start = _withLookup(_urls, 'h2', false);
        final List<FushiClientUrl> urls = await run(
          start: start,
          hostId: 'h1',
          enabled: false,
        );
        expect(remoteDictionaryLookupHostIdsOf(_book(urls)), isEmpty);
      });
    },
  );

  group('remoteDictionaryServersSummary (Lookup › Dictionary servers)', () {
    test('one host in use: its device name', () {
      expect(_summary(_withLookup(_urls, 'h2', false)), 'Box in use');
    });

    test('several hosts in use: a count, addresses of one host count once', () {
      expect(_summary(_urls), '2 servers in use');
    });

    test('paired but none in use', () {
      final List<FushiClientUrl> off = _withLookup(
        _withLookup(_urls, 'h1', false),
        'h2',
        false,
      );
      expect(_summary(off), 'None in use');
    });

    test('a disabled address does not count as in use', () {
      expect(
        _summary(const <FushiClientUrl>[
          FushiClientUrl(
            url: 'http://10.0.0.5:38765',
            hostId: 'h2',
            enabled: false,
          ),
        ]),
        'None in use',
      );
    });

    test('nothing paired: points at pairing', () {
      expect(
        _summary(const <FushiClientUrl>[]),
        'None in use · pair a Fushi server',
      );
    });
  });

  test('added peers: device name is the title, the URL the subtitle', () {
    expect(interconnectPeerRowLabels(_urls.first), (
      title: 'Box',
      url: 'https://192.168.1.10:38765',
    ));
    expect(
      interconnectPeerRowLabels(
        const FushiClientUrl(url: 'http://10.0.0.9:38765', deviceName: '  '),
      ),
      (title: 'http://10.0.0.9:38765', url: null),
    );
  });

  testWidgets('switch subtitle no longer mentions a global remote lookup', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: buildFushiFallbackTheme(
            Brightness.light,
          ).copyWith(platform: TargetPlatform.windows),
          home: Scaffold(
            body: SingleChildScrollView(
              child: InterconnectDictionaryLookupSection(
                book: _book(_urls.take(1).toList()),
                summaries: const <String, InterconnectHostDictionarySummary>{},
                refreshingHosts: const <String>{},
                onLookupChanged: (String hostId, bool enabled) {},
                onRefresh: null,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(t.interconnect_lookup_use_server_desc), findsOneWidget);
    expect(find.textContaining('remote dictionary lookup'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
