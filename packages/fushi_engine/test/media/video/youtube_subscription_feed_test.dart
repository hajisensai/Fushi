import 'dart:convert';

import 'package:fushi_engine/media/video/youtube_subscription_feed.dart';
import 'package:fushi_engine/utils/net/bounded_read.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _channel = 'UCabcdefghijklmnopqrstuv';
const String _canonical =
    'https://www.youtube.com/feeds/videos.xml?channel_id=$_channel';

String _entry(int day) =>
    '<entry><x:videoId>v${day.toString().padLeft(10, '0')}</x:videoId>'
    '<title>Test &amp; $day</title><author><name>動画</name></author>'
    '<published>2025-01-${day.toString().padLeft(2, '0')}T12:00:00+09:00</published></entry>';

String _feed(String entries) =>
    '<feed xmlns="http://www.w3.org/2005/Atom" xmlns:x="http://www.youtube.com/xml/schemas/2015">'
    '<title>日本語</title><x:channelId>$_channel</x:channelId>$entries</feed>';

void main() {
  test('channel feeds may omit UC only in the root owner ID', () async {
    final YoutubeSubscriptionFeed result = await YoutubeSubscriptionFeed.load(
      _canonical,
      transport: MockClient(
        (http.Request request) async => http.Response.bytes(
          utf8.encode(
            _feed(_entry(1)).replaceFirst(_channel, _channel.substring(2)),
          ),
          200,
        ),
      ),
    );
    expect(result.url, _canonical);
    expect(result.videos.single.id, 'v0000000001');
  });

  test(
    'handle resolves once; canonical URL refresh and cache preserve video identity',
    () async {
      final List<Uri> requests = <Uri>[];
      final MockClient client = MockClient((http.Request request) async {
        requests.add(request.url);
        expect(request.followRedirects, isFalse);
        final String body = request.url.path == '/@sample'
            ? '<link rel="alternate" type="application/rss+xml" href="$_canonical">'
            : _feed([_entry(1), _entry(2), _entry(2)].join());
        return http.Response.bytes(utf8.encode(body), 200);
      });
      final YoutubeSubscriptionFeed feed = await YoutubeSubscriptionFeed.load(
        'https://m.youtube.com/@sample/videos?si=xyz',
        transport: client,
      );
      expect(feed.url, _canonical);
      expect(feed.title, '日本語');
      expect(feed.videos.map((YoutubeSubscriptionVideo v) => v.id), [
        'v0000000002',
        'v0000000001',
      ]);
      expect(feed.videos.first.title, 'Test & 2');
      expect(feed.videos.first.author, '動画');
      expect(feed.videos.first.published, DateTime.utc(2025, 1, 2, 3));
      final YoutubeSubscriptionFeed copy = YoutubeSubscriptionFeed.fromJson(
        jsonDecode(jsonEncode(feed)) as Map<String, Object?>,
      );
      expect(copy.toJson(), feed.toJson());
      await YoutubeSubscriptionFeed.load(copy.url, transport: client);
      expect(requests.map((Uri uri) => uri.toString()), [
        'https://www.youtube.com/@sample',
        _canonical,
        _canonical,
      ]);
    },
  );
  test(
    'playlist watch links keep the 15 most recently published entries',
    () async {
      final YoutubeSubscriptionFeed feed = await YoutubeSubscriptionFeed.load(
        'https://youtube.com/watch?v=abcdef12345&list=PL123456&index=1',
        transport: MockClient((http.Request request) async {
          expect(
            request.url.toString(),
            'https://www.youtube.com/feeds/videos.xml?playlist_id=PL123456',
          );
          return http.Response.bytes(
            utf8.encode(
              _feed([for (int i = 1; i <= 17; i++) _entry(i)].join()),
            ),
            200,
          );
        }),
      );
      expect(feed.videos, hasLength(15));
      expect(feed.videos.first.published.day, 17);
      expect(feed.videos.last.published.day, 3);
    },
  );
  test('rejects unrelated hosts and malformed IDs before requesting', () async {
    for (final String url in [
      'https://youtube.com.example/@test',
      'https://youtube.com@localhost/playlist?list=PLabc',
      'youtube.com/channel/invalid',
      'https://youtu.be/12345678901',
      'youtube.com/playlist?list=a%26b',
    ]) {
      await expectLater(
        YoutubeSubscriptionFeed.load(
          url,
          transport: MockClient(
            (http.Request _) async => fail('must not fetch'),
          ),
        ),
        throwsFormatException,
      );
    }
  });
  test(
    'a valid channel may be empty, a malformed response cannot replace cached videos',
    () async {
      Future<YoutubeSubscriptionFeed> fetch(String text) =>
          YoutubeSubscriptionFeed.load(
            'youtube.com/channel/$_channel',
            transport: MockClient(
              (http.Request _) async =>
                  http.Response.bytes(utf8.encode(text), 200),
            ),
          );
      expect((await fetch(_feed(''))).videos, isEmpty);
      await expectLater(fetch('<html/>'), throwsA(isA<http.ClientException>()));
      await expectLater(
        fetch(_feed('<entry/>')),
        throwsA(isA<http.ClientException>()),
      );
      await expectLater(
        fetch(_feed('').replaceAll(_channel, 'other')),
        throwsA(isA<http.ClientException>()),
      );
      await expectLater(
        fetch('x' * (1024 * 1024 + 1)),
        throwsA(isA<BodyTooLargeException>()),
      );
    },
  );
  test('refuses redirects and third-party advertised feeds', () async {
    await expectLater(
      YoutubeSubscriptionFeed.load(
        _channel,
        transport: MockClient(
          (http.Request _) async => http.Response(
            '',
            302,
            headers: {'location': 'https://example.org/'},
          ),
        ),
      ),
      throwsA(isA<http.ClientException>()),
    );
    await expectLater(
      YoutubeSubscriptionFeed.load(
        '@sample',
        transport: MockClient(
          (http.Request _) async => http.Response(
            '<link type="application/rss+xml" href="https://example.org/feeds/videos.xml?channel_id=$_channel">',
            200,
          ),
        ),
      ),
      throwsA(isA<http.ClientException>()),
    );
  });
}
