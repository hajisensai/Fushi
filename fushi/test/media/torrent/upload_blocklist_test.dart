import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/upload_blocklist.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const QbConnectionConfig _uploading = QbConnectionConfig(uploadEnabled: true);

void main() {
  group('parseIpBlocklist', () {
    test('takes IPs and CIDRs, skips comments, blanks and junk', () {
      expect(
        parseIpBlocklist(
          '# header\r\n// note\r\n\r\n1.2.3.4\r\n5.6.7.0/24 # why\r\n'
          '5.6.7.0/24\n2408:8000::/20\n<html>\n1.2.3.4/33\n9.9.9.9/x\n',
        ),
        <String>['1.2.3.4/32', '5.6.7.0/24', '2408:8000::/20'],
      );
    });

    test('refuses ranges that would cut off everyone, and local addresses', () {
      expect(
        parseIpBlocklist(
          '0.0.0.0/0\n64.0.0.0/2\n::/0\n2000::/3\n127.0.0.1\n10.0.0.0/8\n'
          '172.16.0.0/12\n192.168.1.5\nfe80::1\nfd00::/8\n8.0.0.0/8\n',
        ),
        <String>['8.0.0.0/8'],
      );
    });
  });

  test('the list is only used while uploading with anti-leech on', () {
    expect(uploadBlocklistSource(_uploading), kDefaultUploadBlocklistUrl);
    for (final QbConnectionConfig off in <QbConnectionConfig>[
      const QbConnectionConfig(),
      _uploading.copyWith(antiLeechEnabled: false),
      _uploading.copyWith(uploadBlocklistEnabled: false),
      _uploading.copyWith(uploadBlocklistUrl: 'https://'),
      _uploading.copyWith(uploadBlocklistUrl: 'ftp://example.test/x'),
    ]) {
      expect(uploadBlocklistSource(off), isNull);
    }
  });

  group('UploadBlocklistFeed', () {
    late Directory dir;
    late File cache;
    late List<List<String>> pushed;
    late List<String> requests;
    late Future<http.Response> Function() respond;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('upload_blocklist_');
      cache = File('${dir.path}/list.txt');
      pushed = <List<String>>[];
      requests = <String>[];
      respond = () async => http.Response('1.2.3.4\n', 200);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    UploadBlocklistFeed feed({
      Duration refresh = const Duration(hours: 4),
      Duration retry = const Duration(hours: 1),
      Duration settle = const Duration(milliseconds: 20),
    }) {
      final UploadBlocklistFeed f = UploadBlocklistFeed(
        push: pushed.add,
        httpClientFactory: () async => MockClient((http.Request r) {
          requests.add('${r.url}');
          return respond();
        }),
        cacheFile: cache,
        refreshInterval: refresh,
        retryInterval: retry,
        settleDelay: settle,
      );
      addTearDown(f.dispose);
      return f;
    }

    Future<void> until(bool Function() done) async {
      final Stopwatch sw = Stopwatch()..start();
      while (!done()) {
        if (sw.elapsed > const Duration(seconds: 10)) fail('timed out');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test(
      'downloads, pushes and caches; the next start needs no network',
      () async {
        feed().update(_uploading);
        await until(() => cache.existsSync());
        expect(pushed, <List<String>>[
          <String>['1.2.3.4/32'],
        ]);

        pushed.clear();
        requests.clear();
        feed().update(_uploading);
        await until(() => pushed.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(pushed.single, <String>['1.2.3.4/32']);
        expect(requests, isEmpty);
      },
    );

    test(
      'a failed or bogus refresh keeps the cached list, then retries',
      () async {
        cache.writeAsStringSync(
          '# fushi-source: $kDefaultUploadBlocklistUrl\n5.6.7.8\n',
        );
        cache.setLastModifiedSync(
          DateTime.now().subtract(const Duration(days: 3)),
        );
        respond = () async => http.Response('<html>login</html>', 200);
        feed(retry: const Duration(milliseconds: 20)).update(_uploading);
        await until(() => requests.length >= 2);
        expect(pushed, <List<String>>[
          <String>['5.6.7.8/32'],
        ]);
        respond = () async => http.Response('1.2.3.4', 200);
        await until(() => pushed.length == 2);
        expect(pushed.last, <String>['1.2.3.4/32']);
      },
    );

    test('refreshes periodically', () async {
      feed(refresh: const Duration(milliseconds: 40)).update(_uploading);
      await until(() => requests.length >= 3);
    });

    test(
      'turning it off clears the list and drops a download in flight',
      () async {
        final UploadBlocklistFeed f = feed();
        f.update(_uploading);
        await until(() => pushed.length == 1);
        f.update(const QbConnectionConfig());
        expect(pushed.last, isEmpty);

        final Completer<http.Response> slow = Completer<http.Response>();
        respond = () => slow.future;
        requests.clear();
        f.update(
          _uploading.copyWith(uploadBlocklistUrl: 'https://example.test/ips'),
        );
        await until(() => requests.isNotEmpty);
        f.update(const QbConnectionConfig());
        final int before = pushed.length;
        slow.complete(http.Response('9.9.9.9', 200));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(pushed.length, before);
      },
    );

    test('typing an address does not request every partial one', () async {
      final UploadBlocklistFeed f = feed(
        settle: const Duration(milliseconds: 200),
      );
      for (final String url in <String>[
        'https://e',
        'https://example.te',
        'https://example.test/ips',
      ]) {
        f.update(_uploading.copyWith(uploadBlocklistUrl: url));
      }
      await until(() => pushed.isNotEmpty);
      expect(requests, <String>['https://example.test/ips']);
    });

    test('a cache from another address is not used', () async {
      cache.writeAsStringSync('# fushi-source: https://other.test/\n5.6.7.8\n');
      feed().update(_uploading);
      await until(() => pushed.isNotEmpty);
      expect(pushed.single, <String>['1.2.3.4/32']);
    });
  });
}
