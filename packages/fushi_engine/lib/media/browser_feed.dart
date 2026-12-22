import 'dart:convert';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/utils/net/app_http.dart'
    show createAppHttpIoClient;
import 'package:fushi_engine/utils/net/bounded_read.dart' show readBoundedBytes;
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

/// Never inherit page credentials or silently change the source shown for confirmation.
Uri browserFeedSource(String input) {
  final Uri uri = Uri.parse(input.trim());
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.toString().length > 2048) {
    throw const FormatException('Expected an HTTPS subscription URL');
  }
  return uri;
}

Future<String> fetchBrowserSource(Uri source, {http.Client? transport}) async {
  final Uri url = browserFeedSource(source.toString());
  final http.Client client =
      transport ??
      createAppHttpIoClient(connectionTimeout: const Duration(seconds: 10));
  Future<String> read() async {
    final http.StreamedResponse response = await client.send(
      http.Request('GET', url)..followRedirects = false,
    );
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw const FormatException('Subscription request rejected');
    }
    return utf8.decode(
      await readBoundedBytes(response.stream, 4 * 1024 * 1024),
    );
  }

  try {
    return await read().timeout(const Duration(seconds: 25));
  } finally {
    if (transport == null) client.close();
  }
}

typedef BrowserHeadline = ({String title, Uri link});
typedef BrowserFeed = ({String title, List<BrowserHeadline> headlines});

Future<BrowserFeed> loadBrowserFeed(Uri source) async {
  final String xml = await fetchBrowserSource(source);
  return runIsolateWithRoots(() => parseBrowserFeed(xml, source));
}

/// Parse only channel, direct entry title and link. No HTML, enclosures, tracking
/// images or full text are retained, fetched or rendered.
BrowserFeed parseBrowserFeed(String xml, Uri source) {
  if (xml.contains('<!DOCTYPE') || xml.contains('<!ENTITY')) {
    throw const FormatException('DTD not supported');
  }
  final XmlElement root = XmlDocument.parse(xml).rootElement;
  final bool atom = root.name.local == 'feed';
  if (!atom && root.name.local != 'rss' && root.name.local != 'RDF') {
    throw const FormatException('Expected RSS or Atom');
  }
  final XmlElement? channel = atom
      ? root
      : root.childElements
            .where((XmlElement e) => e.name.local == 'channel')
            .firstOrNull;
  if (channel == null) throw const FormatException('No channel');
  String title(XmlElement node) {
    final String value =
        node.childElements
            .where((XmlElement e) => e.name.local == 'title')
            .firstOrNull
            ?.innerText
            .trim() ??
        '';
    return value.length > 1024 ? value.substring(0, 1024) : value;
  }

  final List<BrowserHeadline> items = <BrowserHeadline>[];
  final Set<Uri> seen = <Uri>{};
  final XmlElement container = root.name.local == 'RDF' ? root : channel;
  for (final XmlElement entry in container.childElements) {
    if (entry.name.local != (atom ? 'entry' : 'item')) continue;
    final String label = title(entry);
    if (label.isEmpty) continue;
    for (final XmlElement link in entry.childElements.where(
      (XmlElement e) => e.name.local == 'link',
    )) {
      if (atom && (link.getAttribute('rel') ?? 'alternate') != 'alternate') {
        continue;
      }
      final String href =
          (atom ? link.getAttribute('href') ?? '' : link.innerText).trim();
      if (href.isEmpty || href.length > 4096) continue;
      final Uri? ref = Uri.tryParse(href);
      if (ref == null) continue;
      Uri base = source;
      for (final XmlElement parent in <XmlElement>[
        root,
        if (channel != root) channel,
        entry,
        link,
      ]) {
        final String? path = parent.getAttribute('xml:base');
        if (path != null) base = base.resolve(path);
      }
      final Uri url = base.resolveUri(ref);
      if ((url.scheme != 'http' && url.scheme != 'https') ||
          url.host.isEmpty ||
          url.userInfo.isNotEmpty) {
        continue;
      }
      if (seen.add(url)) items.add((title: label, link: url));
      break;
    }
    if (items.length >= 100) break;
  }
  return (
    title: title(channel).isEmpty ? source.host : title(channel),
    headlines: items,
  );
}
