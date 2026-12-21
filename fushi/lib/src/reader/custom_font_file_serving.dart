import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:path/path.dart' as p;

/// 一次导入字体文件请求的结论：[CustomFontFileServed] 或 [CustomFontFileRefused]。
sealed class CustomFontFileReply {
  const CustomFontFileReply();
}

/// 放行：[bytes] 是磁盘上的原样字节（已过 [FontFileHealth] 判定），[mimeType] 按容器
/// 格式（不按扩展名）给。
final class CustomFontFileServed extends CustomFontFileReply {
  const CustomFontFileServed({
    required this.bytes,
    required this.mimeType,
    required this.health,
  });

  final Uint8List bytes;
  final String mimeType;
  final FontFileHealth health;
}

/// 拒绝：403（越出字体目录 / 不在该用途启用的字体里）或 404（文件不在 / 不能用）。
/// [reason] 只进日志。
final class CustomFontFileRefused extends CustomFontFileReply {
  const CustomFontFileRefused(this.statusCode, this.reason);

  final int statusCode;
  final String reason;
}

/// 字体响应统一带的头。
///
/// - `Access-Control-Allow-Origin`：字体是强制 CORS 的子资源，弹窗 / 卡面文档与字体
///   URL 不同源时没有它字体会被静默拒绝。
/// - `Cache-Control`：字体 URL 由 CSS 生成器统一带上内容版本
///   （[ReaderCustomFontCss.versionedFontUrl]，`v=<mtimeUs>-<size>`），文件一变 URL 就
///   变，所以可以长缓存；三个拦截器以前各写各的 `max-age`，阅读器和卡面的 URL 又不带
///   版本，原地覆盖字体后会在缓存期内继续用旧字节。
const Map<String, String> kCustomFontResponseHeaders = <String, String>{
  'Access-Control-Allow-Origin': '*',
  'Cache-Control': 'private, max-age=31536000, immutable',
};

/// URL 里**没有**内容版本时的字体响应头：同一个 URL 背后的文件可能被换掉（浏览器扩展
/// 按目录 id 取字节，id 不随文件变），只能每次回源校验，不能长缓存。
const Map<String, String> kUnversionedCustomFontResponseHeaders =
    <String, String>{
      'Access-Control-Allow-Origin': '*',
      'Cache-Control': 'private, no-cache',
    };

/// 字体响应头的唯一判据：请求带的内容版本 [requestedVersion]（URL 的 `v=`）与这次供给
/// 的文件版本一致才长缓存（[kCustomFontResponseHeaders]），否则
/// [kUnversionedCustomFontResponseHeaders]。
Map<String, String> customFontResponseHeaders(
  CustomFontFileServed served, {
  required String? requestedVersion,
}) => requestedVersion == served.health.version
    ? kCustomFontResponseHeaders
    : kUnversionedCustomFontResponseHeaders;

/// 某个用途的字体列表里**启用中**的导入文件的规范路径——拦截器的条目白名单。
///
/// 白名单与 CSS 生成器必须用同一个「启用」谓词（BUG-1868）：缺 `enabled` 视为启用。
Set<String> enabledFontFilePaths(Iterable<Map<String, dynamic>> fonts) =>
    <String>{
      for (final Map<String, dynamic> e in fonts)
        if (isFontEntryEnabled(e))
          if (e['path'] case final String path) p.canonicalize(path),
    };

/// 字体列表条目是否启用（缺 `enabled` 视为启用，兼容旧数据）。
bool isFontEntryEnabled(Map<String, dynamic> e) => switch (e['enabled']) {
  final bool v => v,
  _ => true,
};

/// 按容器格式给 MIME（`.ttf` 里装的其实是 WOFF2 时给 `font/woff2`）。
String customFontMimeType(FontFileHealth health) => switch (health.container) {
  FontContainer.collection => 'font/collection',
  FontContainer.woff => 'font/woff',
  FontContainer.woff2 => 'font/woff2',
  FontContainer.sfnt || null =>
    p.extension(health.path).toLowerCase() == '.otf' ? 'font/otf' : 'font/ttf',
};

/// 三个 WebView 字体拦截器（阅读器 `/fonts/`、查词弹窗 `/dictfonts/`、复习卡面
/// `/fonts/`）共用的供给判定——以前三处各写一遍「目录白名单 → 条目白名单 → 存在 →
/// 4 字节魔数 → 供给」，判据和缓存头各不相同。
///
/// [requestedPath] 是从 URL 解码出的本机路径；[allowedRoots] 是字体库目录；[whitelist]
/// 是该用途启用的文件（[enabledFontFilePaths]，各拦截器按自己的用途给）。
Future<CustomFontFileReply> serveCustomFontFile(
  String requestedPath, {
  required Iterable<String> allowedRoots,
  required Set<String> whitelist,
}) async {
  final String? safePath = ReaderCustomFontCss.safeFontPath(
    requestedPath,
    allowedRoots: allowedRoots,
  );
  if (safePath == null) {
    return CustomFontFileRefused(
      403,
      'font outside allowed directory: $requestedPath',
    );
  }
  if (!whitelist.contains(p.canonicalize(safePath))) {
    return CustomFontFileRefused(403, 'font not in whitelist: $requestedPath');
  }
  return readCustomFontFile(safePath);
}

/// [serveCustomFontFile] 过了目录 / 条目白名单之后的供给核心：[FontFileHealth] 判定 →
/// 读字节 → 读到的字节与判定时不一致就重判 → 按容器格式给 MIME。
///
/// 只给**自己已经按白名单解析出路径**的调用方直接用：浏览器扩展的字体端点按目录 id /
/// 词典字体白名单（`ExtensionFontApi`）解析，白名单在那一层，不在 URL 路径上。
Future<CustomFontFileReply> readCustomFontFile(String path) async {
  final FontFileHealth health = FontFileHealth.of(path);
  if (!health.isOk) {
    return CustomFontFileRefused(
      404,
      'font unusable (${health.problem!.name}: ${health.reason}): $path',
    );
  }
  final String safePath = health.path;
  final Uint8List bytes;
  try {
    bytes = await File(health.path).readAsBytes();
  } on FileSystemException catch (e) {
    return CustomFontFileRefused(404, 'font read failed: $safePath ($e)');
  }
  // 判定之后、读之前文件被换掉：按读到的字节重判（只读表头与小表，不解码）。
  final String? changed = bytes.length == health.size
      ? null
      : checkFontBytes(bytes);
  if (changed != null) {
    return CustomFontFileRefused(404, 'font changed on disk: $changed');
  }
  return CustomFontFileServed(
    bytes: bytes,
    mimeType: customFontMimeType(health),
    health: health,
  );
}
