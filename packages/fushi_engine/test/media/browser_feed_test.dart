import 'dart:convert';
import 'package:fushi_engine/media/browser_feed.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  final Uri url = browserFeedSource('https://example.org/news/feed');
  test(
    'RSS shows unique web headlines only and does not interpret HTML or embedded content',
    () {
      final BrowserFeed feed = parseBrowserFeed(
        '''<rss><channel><title>Channel</title>
    <item><title>A &amp; B</title><link>/story</link><description>secret</description></item>
    <item><title>Repeat</title><link>/story</link></item>
    <item><title>Blocked</title><link>javascript:alert(1)</link></item>
    <item><title>Bad</title><link>https://login@example.net/</link></item>
    </channel></rss>''',
        url,
      );
      expect(feed.title, 'Channel');
      expect(feed.headlines.single, (
        title: 'A & B',
        link: Uri.parse('https://example.org/story'),
      ));
    },
  );
  test('Atom reads alternate links and honors xml:base', () {
    final BrowserFeed feed = parseBrowserFeed(
      '''<feed xmlns="http://www.w3.org/2005/Atom" xml:base="https://news.test/">
    <entry><title>Story</title><link rel="self" href="atom.xml"/><link href="news"/></entry></feed>''',
      url,
    );
    expect(feed.headlines.single.link.toString(), 'https://news.test/news');
  });
  test('reject active or malformed source URLs and DTD', () {
    for (final String source in <String>[
      'file:///etc',
      'https://secret@example.org/feed',
      'http://example.org',
      '//example.org',
    ]) {
      expect(() => browserFeedSource(source), throwsFormatException);
    }
    expect(
      () => parseBrowserFeed('<!DOCTYPE rss><rss/>', url),
      throwsFormatException,
    );
    expect(() => parseBrowserFeed('<html/>', url), throwsFormatException);
  });
  test('requests are bounded and do not follow redirects', () async {
    final http.Client client = MockClient((http.Request req) async {
      expect(req.followRedirects, isFalse);
      return http.Response.bytes(utf8.encode('body'), 302);
    });
    await expectLater(
      fetchBrowserSource(url, transport: client),
      throwsFormatException,
    );
    client.close();
  });
}
