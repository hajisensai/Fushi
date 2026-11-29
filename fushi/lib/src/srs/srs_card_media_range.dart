/// 卡面媒体的 HTTP 字节范围（`Range` / `206 Partial Content`，BUG-5628）。
///
/// 卡片里的 `<audio>` / `<video>` 拖进度条时，浏览器的媒体栈发 `Range: bytes=N-`；拦截器
/// 以前一律整份回 `200`，Chromium（Android WebView、WebView2）拿到不带 `Accept-Ranges` 的
/// 整份应答就当这个资源不能跳播，进度条拖了回到原处，长视频还要整份读进内存再过平台通道。
///
/// 这里按 RFC 9110 §14 答：
/// - 没有 `Range`（或是多段 `bytes=a-b,c-d`、不是 `bytes=` 单位——服务器可以忽略，按整份答）
///   → `200` 整份，带 `Accept-Ranges: bytes` 告诉媒体栈可以按范围取；
/// - 单段范围 → `206` + `Content-Range: bytes start-end/total`，只读那一段；开口范围
///   （`bytes=N-`）一次最多给 [kSrsMediaRangeChunkBytes]，媒体栈按 `Content-Range` 接着要；
/// - 起点越过文件末尾 → `416` + `Content-Range: bytes */total`。
///
/// 解析复用互联服务器的 [parseByteRange]（同一份 RFC 7233 判据）。只在拿得到请求头、也能回
/// 状态码与响应头的平台上用：Android / Windows 拦 `https://srs.local/`，Linux 的自定义 scheme 经
/// vendored 插件的 `LinuxCustomSchemeResponse`（srs_card_custom_scheme_range.dart）。iOS / macOS 的
/// 自定义 scheme 走插件的 `CustomSchemeResponse`（只有字节与类型，没有状态码 / 响应头），
/// 照旧整份答，见 srs_card_face.dart 的 `_interceptCustomScheme`。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/sync/fushi_sync_server.dart'
    show ByteRange, parseByteRange;

/// 开口范围（`bytes=N-`）单次应答的字节上限：媒体栈按 `Content-Range` 续取，不必为一次
/// 跳播把几百 MB 的视频整份读进内存、过平台通道。
const int kSrsMediaRangeChunkBytes = 4 * 1024 * 1024;

/// 一次媒体应答：状态码（200 / 206 / 416）、字节与范围相关的响应头。
class SrsMediaRangeReply {
  const SrsMediaRangeReply({
    required this.statusCode,
    required this.reasonPhrase,
    required this.bytes,
    required this.headers,
  });

  final int statusCode;
  final String reasonPhrase;
  final Uint8List bytes;

  /// `Accept-Ranges`，以及 206 / 416 的 `Content-Range`、`Content-Length`。
  final Map<String, String> headers;
}

/// 请求头里的 `Range`（键不分大小写；平台给的大小写不一）。
String? srsRangeHeaderOf(Map<String, String>? headers) {
  if (headers == null) return null;
  for (final MapEntry<String, String> e in headers.entries) {
    if (e.key.toLowerCase() == 'range') return e.value;
  }
  return null;
}

/// 按 [range]（请求的 `Range` 头，null = 没有）读 [file]，返回该回的应答。
Future<SrsMediaRangeReply> srsReadMediaRange(
  File file, {
  String? range,
  int chunkBytes = kSrsMediaRangeChunkBytes,
}) async {
  final String? spec = range?.trim();
  if (spec == null ||
      spec.isEmpty ||
      spec.contains(',') ||
      !spec.toLowerCase().startsWith('bytes=')) {
    return SrsMediaRangeReply(
      statusCode: 200,
      reasonPhrase: 'OK',
      bytes: await file.readAsBytes(),
      headers: const <String, String>{'Accept-Ranges': 'bytes'},
    );
  }
  final RandomAccessFile raf = await file.open();
  try {
    final int total = await raf.length();
    final ByteRange? parsed = parseByteRange(
      'bytes=${spec.substring('bytes='.length).trim()}',
      total,
    );
    if (parsed == null || parsed.isUnsatisfiable) {
      return SrsMediaRangeReply(
        statusCode: 416,
        reasonPhrase: 'Range Not Satisfiable',
        bytes: Uint8List(0),
        headers: <String, String>{
          'Accept-Ranges': 'bytes',
          'Content-Range': 'bytes */$total',
        },
      );
    }
    final int start = parsed.start;
    int end = parsed.end;
    if (spec.endsWith('-') && end - start + 1 > chunkBytes) {
      end = start + chunkBytes - 1;
    }
    await raf.setPosition(start);
    final Uint8List bytes = await raf.read(end - start + 1);
    return SrsMediaRangeReply(
      statusCode: 206,
      reasonPhrase: 'Partial Content',
      bytes: bytes,
      headers: <String, String>{
        'Accept-Ranges': 'bytes',
        'Content-Range': 'bytes $start-${start + bytes.length - 1}/$total',
        'Content-Length': '${bytes.length}',
      },
    );
  } finally {
    await raf.close();
  }
}
