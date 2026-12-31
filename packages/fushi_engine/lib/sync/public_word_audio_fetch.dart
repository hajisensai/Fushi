/// 替对端下载它给的单词音频地址（`/api/mine` 系的 `fields.audio`）。
///
/// 地址由对端说了算，所以只连公网：每次建连（重定向的每一跳也是一次建连）都由
/// `public_net_guard.dart` 解析并核对目标地址，本机 / 局域网一律连不上；另有大小与时间上限。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart' show ankiAudioExtensionFor;
import 'package:fushi_core/fushi_core.dart' show kMimeTypeByExtension;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show RemoteAudioLookup;
import 'package:fushi_engine/utils/net/app_http.dart' show createAppHttpClient;
import 'package:fushi_engine/utils/net/bounded_read.dart';
import 'package:fushi_engine/utils/net/public_net_guard.dart';

/// 单词音频的字节上限（一个词的发音几十 KB）。
const int kPublicWordAudioMaxBytes = 16 * 1024 * 1024;

const Duration _timeout = Duration(seconds: 20);

/// 一次公网取回的原始结果（状态码不是 200 也照样给，由调用方判）。
typedef PublicWordAudioResponse = ({
  int statusCode,
  Uint8List bytes,
  ContentType? contentType,
});

/// 向公网地址 [url] 发 GET。不许连的地址、超限、超时、连不上都抛 [Exception]；非 200 不抛
/// （字节为空）。无头服务端的在线发音源列表与音频、替对端下载的 `fields.audio` 都走这一处。
Future<PublicWordAudioResponse> fetchPublicWordAudioResponse(
  Uri url, {
  PublicNetProxyDirective proxyDirective = appPublicNetProxyDirective,
}) async {
  if (!isPublicNetUrl(url)) {
    throw const SocketException('public net: refused non-public word audio');
  }
  final HttpClient client = createAppHttpClient();
  pinPublicNetConnections(
    client,
    resolveHost: systemPublicNetLookup,
    proxyDirective: proxyDirective,
  );
  Future<PublicWordAudioResponse> run() async {
    final HttpClientResponse response = await (await client.getUrl(
      url,
    )).close();
    return (
      statusCode: response.statusCode,
      bytes: response.statusCode == HttpStatus.ok
          ? await readBoundedBytes(response, kPublicWordAudioMaxBytes)
          : Uint8List(0),
      contentType: response.headers.contentType,
    );
  }

  try {
    return await run().timeout(_timeout);
  } finally {
    client.close(force: true);
  }
}

/// 取 [url] 的音频。不许连的地址、非 200、超限、超时都抛 [Exception]。
Future<RemoteAudioLookup> fetchPublicWordAudio(
  Uri url, {
  PublicNetProxyDirective proxyDirective = appPublicNetProxyDirective,
}) async {
  final PublicWordAudioResponse response = await fetchPublicWordAudioResponse(
    url,
    proxyDirective: proxyDirective,
  );
  if (response.statusCode != HttpStatus.ok) {
    throw HttpException('HTTP ${response.statusCode}', uri: url);
  }
  final String extension = ankiAudioExtensionFor(
    response.contentType,
    url.toString(),
  );
  return RemoteAudioLookup(
    bytes: response.bytes,
    contentType: kMimeTypeByExtension[extension] ?? 'audio/mpeg',
  );
}
