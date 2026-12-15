import 'dart:io';

import 'package:test/test.dart';
import 'package:xml/xml.dart';

import 'package:fushi/src/anki/ankimobile_repository.dart'
    show fushiAnkiFetchCallback, fushiAnkiSuccessCallback;
import 'package:fushi/src/media/video/subtitle/subtitle_generate_link.dart';
import 'package:fushi/src/platform/app_shortcuts.dart';
import 'package:fushi/src/platform/incoming_fushi_link.dart';
import 'package:fushi/src/platform/source_url_channel.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';

/// 每类外部链接一条真实样例（由各自的生成端 / 解析器的格式造出）。switch 穷尽
/// [FushiIncomingLinkKind]：新增一类链接不补样例就编不过，host 也就逃不出下面的对齐。
String _sampleLink(FushiIncomingLinkKind kind) => switch (kind) {
  FushiIncomingLinkKind.cardSource => 'fushi://source?v=1',
  FushiIncomingLinkKind.pair => const FushiPairLink(
    hostId: 'H',
    addresses: <InterconnectHostAddress>[
      InterconnectHostAddress(
        url: 'http://192.168.1.5:38765',
        kind: InterconnectAddressKind.lan,
      ),
    ],
  ).toUri(),
  FushiIncomingLinkKind.shortcut => AppShortcut.values.first.url,
  FushiIncomingLinkKind.widget => 'fushi://widget/srs',
  FushiIncomingLinkKind.leaderboard => 'fushi://leaderboard/user/abc',
  FushiIncomingLinkKind.wrapped =>
    'fushi://wrapped?year=2025&return=https%3A%2F%2Ffushi.moe%2Fwrapped%2F',
  FushiIncomingLinkKind.subtitleGenerate => const SubtitleGenerateLink(
    pageUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
    subtitleLanguage: 'ja',
  ).toUrl(),
  FushiIncomingLinkKind.lookup => 'fushi://lookup?word=%E7%8C%AB',
  FushiIncomingLinkKind.oauthRedirect => 'fushi://auth/callback?code=x',
  FushiIncomingLinkKind.ankiFetch => fushiAnkiFetchCallback,
  FushiIncomingLinkKind.ankiSuccess => fushiAnkiSuccessCallback,
};

void main() {
  test(
    'Android routes source links to the existing singleTask main activity',
    () {
      final XmlDocument manifest = XmlDocument.parse(
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      );
      final XmlElement main = manifest
          .findAllElements('activity')
          .singleWhere(
            (XmlElement node) =>
                node.getAttribute('android:name') == '.MainActivity',
          );
      expect(main.getAttribute('android:launchMode'), 'singleTask');
      expect(
        main
            .findElements('meta-data')
            .singleWhere(
              (XmlElement node) =>
                  node.getAttribute('android:name') ==
                  'flutter_deeplinking_enabled',
            )
            .getAttribute('android:value'),
        'false',
      );
      final XmlElement sourceFilter = main
          .findElements('intent-filter')
          .singleWhere(
            (XmlElement filter) => filter
                .findElements('data')
                .any(
                  (XmlElement data) =>
                      data.getAttribute('android:scheme') == 'fushi' &&
                      data.getAttribute('android:host') == 'source',
                ),
          );
      expect(
        sourceFilter.findElements('action').single.getAttribute('android:name'),
        'android.intent.action.VIEW',
      );
      expect(
        sourceFilter
            .findElements('category')
            .map((XmlElement node) => node.getAttribute('android:name')),
        containsAll(<String>[
          'android.intent.category.DEFAULT',
          'android.intent.category.BROWSABLE',
        ]),
      );
    },
  );

  test(
    'macOS registers the scheme and queues links until one listener is ready',
    () {
      final String plist = File('macos/Runner/Info.plist').readAsStringSync();
      XmlDocument.parse(plist);
      expect(plist, contains('<key>CFBundleURLSchemes</key>'));
      expect(plist, contains('<string>fushi</string>'));
      final String delegate = File(
        'macos/Runner/AppDelegate.swift',
      ).readAsStringSync();
      expect(delegate, contains('open urls: [URL]'));
      expect(delegate, contains('FushiChannelName.sourceUrls'));
      expect(delegate, contains('sourceUrlChannel.setStreamHandler(self)'));
      // open urls 把认得的 host 交给 deliverUrl；deliverUrl 在 Dart 订阅前排队。
      expect(delegate, contains('deliverUrl(url.absoluteString)'));
      expect(delegate, contains('func deliverUrl(_ url: String)'));
      expect(delegate, contains('pendingSourceUrls.append(url)'));
      expect(delegate, contains('let pending = pendingSourceUrls'));
      expect(delegate, contains('pendingSourceUrls.removeAll()'));
      expect(
        delegate,
        contains('super.application(application, open: remainingUrls)'),
      );
      expect(delegate, contains('sourceUrlEventSink = nil'));
    },
  );

  test('macOS routes exactly the hosts Dart listens for (no silent drift)', () {
    final String delegate = File(
      'macos/Runner/AppDelegate.swift',
    ).readAsStringSync();
    final RegExpMatch? match = RegExp(
      r'static let fushiRoutedUrlHosts: Set<String> = \[([^\]]*)\]',
    ).firstMatch(delegate);
    expect(match, isNotNull, reason: 'fushiRoutedUrlHosts literal not found');
    final Set<String> native = RegExp(
      r'"([a-z_]+)"',
    ).allMatches(match!.group(1)!).map((RegExpMatch m) => m.group(1)!).toSet();
    expect(native, SourceUrlChannel.routedHosts);
    // 每个 host 都真有 Dart 落地：卡片出处 / 小组件 / 快捷方式 / 查词。
    expect(SourceUrlChannel.isRoutedUrl('fushi://widget/srs'), isTrue);
    expect(SourceUrlChannel.isRoutedUrl('fushi://source/x'), isTrue);
    expect(SourceUrlChannel.isRoutedUrl('fushi://auth/callback'), isFalse);
  });

  test('every link kind handleIncomingUrl dispatches is pinned to its parser, '
      'and macOS forwards exactly the app-owned kinds', () {
    for (final FushiIncomingLinkKind kind in FushiIncomingLinkKind.values) {
      final String link = _sampleLink(kind);
      expect(FushiIncomingLink.classify(link)?.kind, kind, reason: link);
      expect(Uri.parse(link).host.toLowerCase(), kind.host, reason: link);
      expect(
        SourceUrlChannel.isRoutedUrl(link),
        kind.routedByNativeShell,
        reason: link,
      );
    }
    // 回归：配对链接（扫码 / NFC / 系统相机唤起）在 macOS 必须进 Dart 事件流。
    expect(SourceUrlChannel.routedHosts, contains(FushiPairLink.host));
    expect(
      SourceUrlChannel.isRoutedUrl(_sampleLink(FushiIncomingLinkKind.pair)),
      isTrue,
    );
  });

  test('Android manifest has a BROWSABLE VIEW filter for exactly the link '
      'kinds FushiIncomingLinkKind.android routes, on that activity', () {
    final XmlDocument manifest = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    // activity 名 → 它用 BROWSABLE 的 VIEW intent-filter 收的 fushi host。
    final Map<String, Set<String>> manifestHosts = <String, Set<String>>{};
    for (final XmlElement activity in manifest.findAllElements('activity')) {
      final String name = activity.getAttribute('android:name') ?? '';
      for (final XmlElement filter in activity.findElements('intent-filter')) {
        final bool view = filter
            .findElements('action')
            .any(
              (XmlElement a) =>
                  a.getAttribute('android:name') ==
                  'android.intent.action.VIEW',
            );
        final bool browsable = filter
            .findElements('category')
            .any(
              (XmlElement c) =>
                  c.getAttribute('android:name') ==
                  'android.intent.category.BROWSABLE',
            );
        if (!view || !browsable) continue;
        for (final XmlElement data in filter.findElements('data')) {
          if (data.getAttribute('android:scheme') != 'fushi') continue;
          manifestHosts
              .putIfAbsent(name, () => <String>{})
              .add(data.getAttribute('android:host') ?? '');
        }
      }
    }
    final Map<String, Set<String>> expected = <String, Set<String>>{};
    for (final FushiIncomingLinkKind kind in FushiIncomingLinkKind.values) {
      final String? activity = kind.android.activityName;
      if (activity == null) continue;
      expected.putIfAbsent(activity, () => <String>{}).add(kind.host);
    }
    expect(manifestHosts, expected);
  });

  test(
    'iOS keeps its shared callback channel for cold and warm source links',
    () {
      final String plist = File('ios/Runner/Info.plist').readAsStringSync();
      XmlDocument.parse(plist);
      // 只有一处声明（BUG-2456 那条）；同名 key 出现两次 plist 会取哪条由 CFPropertyList
      // 决定，守卫不能靠缩进猜位置。
      expect(
        RegExp(
          r'<key>FlutterDeepLinkingEnabled</key>\s*<false\s*/>',
        ).allMatches(plist).length,
        1,
      );
      final String delegate = File(
        'ios/Runner/AppDelegate.swift',
      ).readAsStringSync();
      final String scene = File(
        'ios/Runner/SceneDelegate.swift',
      ).readAsStringSync();
      expect(delegate, contains('FushiChannelName.urlEventsStream'));
      expect(delegate, contains('func deliverUrl(_ url: String)'));
      expect(scene, contains('connectionOptions.urlContexts'));
      expect(
        scene,
        contains('openURLContexts URLContexts: Set<UIOpenURLContext>'),
      );
      expect(scene, contains('?.deliverUrl(url.absoluteString)'));
      expect(
        delegate,
        isNot(contains('source_urls/stream')),
        reason: 'A second iOS consumer could steal AnkiMobile callbacks.',
      );
    },
  );

  test(
    'Android source lookup validates the UUID and fails closed (BUG-2527)',
    () {
      final String handler = File(
        'android/app/src/main/java/app/fushi/reader/AnkiChannelHandler.java',
      ).readAsStringSync();
      expect(handler, contains('case "findNotesBySourceId":'));
      expect(handler, contains('sourceId.matches(SOURCE_ID_PATTERN)'));
      expect(
        handler,
        contains(
          r'"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"',
        ),
      );
      // The redundant marker tag is gone: no tag query, no tag emission.
      expect(handler, isNot(contains('fushi_source_')));
      expect(handler, isNot(contains('findNotesBySourceMarker')));
      final int start = handler.indexOf(
        'private List<Long> findNotesBySourceId(',
      );
      expect(start, greaterThan(-1));
      final String body = handler.substring(
        start,
        handler.indexOf('private boolean openNote(', start),
      );
      final String uris = File(
        'android/app/src/main/java/app/fushi/reader/AnkiUris.java',
      ).readAsStringSync();
      expect(body, contains('AnkiUris.notes(target)'));
      expect(uris, contains('.rebase(FlashCardsContract.Note.CONTENT_URI)'));
      // Same query literal as CardSourceLink.searchQueryForSourceId.
      expect(body, contains('"*:*sourceId=" + sourceId + "*"'));
      expect(body, contains('getColumnIndexOrThrow'));
      expect(body, contains('if (cursor == null)'));
      expect(body, contains('throw new IllegalStateException'));
    },
  );
}
