/// dictionary media (gaiji, pitch-accent SVG/PNG, etc.) path + MIME helpers.
///
/// One logic consumed in two places (single source of truth, no drift):
///  - the in-app WebView custom scheme handler (dictionary_webview_media.dart's
///    image:// / dictmedia:// parsing);
///  - the sync server's GET /api/media/dictionary endpoint for the browser
///    extension (a real browser has no image:// handler, so the extension
///    rewrites <img src> to that http endpoint).
library;

import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show mimeTypeForFilePath;

import 'package:fushi_engine/dictionary/dictionary_svg_ink.dart';

export 'package:fushi_engine/dictionary/dictionary_svg_ink.dart'
    show
        kDictionaryMediaInkParam,
        parseDictionaryMediaInk,
        inkDictionaryMedia,
        recolorMonochromeSvg;

/// Normalizes a dictionary media relative path: backslashes -> slashes, and
/// strips leading ./ and /. Matches what FushiDicts.mediaFile(s) expects.
String normalizeDictionaryMediaPath(String path) {
  return path.trim().replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
}

/// Content-Type by file extension. Unknown extensions fall back to
/// application/octet-stream. Includes image/svg+xml (the main gaiji/accent
/// format).
///
/// 命名统一轮 G8：查 fushi_core 单一 MIME 映射表 [mimeTypeForFilePath]（旧本地
/// switch 副本之一）。保留旧名薄 shim 供两处消费端（app 内 scheme handler 与
/// sync server 的 /api/media/dictionary 端点）。
String dictionaryMediaMimeType(String path) => mimeTypeForFilePath(path);

/// 远端词典媒体（`POST /api/lookup/dictionary/media`）单个文件的大小上限。外字 /
/// 音调图 / 词典自带脚本都在几十 KB 以内；上限挡住的是把整卷 MDD 当一个「文件」
/// 拖过来的请求。
const int kRemoteDictionaryMediaMaxBytes = 8 * 1024 * 1024;

/// 把客户端给的词典媒体相对路径收成**一定落在该词典资源根之内**的规范形式；落不进
/// 去（`..` 越级、绝对路径 / 盘符、NUL、空串）一律返回 null。
///
/// 词典媒体按「词典名 + 相对路径」在引擎的媒体索引里取，本来就不碰文件系统；但这条
/// 端点对配对设备开放，判据必须是**结构上**挡死越级，而不是指望下游恰好取不到。
/// 规范化后与 [normalizeDictionaryMediaPath] 同形（正斜杠、无前导 `/`），可直接交给
/// 引擎查询。
String? safeDictionaryMediaPath(String raw) {
  if (raw.contains('\u0000')) return null;
  final String normalized = normalizeDictionaryMediaPath(raw);
  if (normalized.isEmpty) return null;
  // `C:/…`、`//host/…` 之类：规范化只剥前导斜杠，盘符留着，必须单独拒。
  if (RegExp(r'^[A-Za-z]:').hasMatch(normalized)) return null;
  final List<String> kept = <String>[];
  for (final String segment in normalized.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') return null;
    kept.add(segment);
  }
  if (kept.isEmpty) return null;
  return kept.join('/');
}

/// 弹窗页面引用词典媒体的两种自定义 scheme。
const String kDictionaryImageScheme = 'image';
const String kDictionaryStylesheetScheme = 'dictmedia';

/// [url] 是不是词典媒体 URL（`image://` / `dictmedia://`）。
bool isDictionaryMediaUrl(Uri url) =>
    url.scheme == kDictionaryImageScheme ||
    url.scheme == kDictionaryStylesheetScheme;

/// 一次词典媒体请求：哪本词典的哪个文件、是不是样式表、要不要着色。
///
/// **所有取图面只经这一个解析口**（app 内 WebView 本机 / 远端结果、Windows / Linux /
/// macOS 查词浮窗），取到字节后都经 [finish] 出口——以前三处各自解析 `image://`，
/// 新加一个参数就得三处同改，漏一处就是一个面不生效。
class DictionaryMediaRequest {
  const DictionaryMediaRequest({
    required this.dictionary,
    required this.path,
    required this.isStylesheet,
    this.ink,
  });

  final String dictionary;

  /// 规范化后的相对路径（[normalizeDictionaryMediaPath]）。
  final String path;

  /// `dictmedia://`：词典 `<link>` 样式表（及其相对引用），一律按 `text/css` 下发。
  final bool isStylesheet;

  /// 单色 SVG 着色色值（小写 `rrggbb`），null = 不着色。见 `dictionary_svg_ink.dart`。
  final String? ink;

  /// 下发的 Content-Type：样式表固定 `text/css`，其余按扩展名。
  String get contentType =>
      isStylesheet ? 'text/css' : dictionaryMediaMimeType(path);

  /// 取到的原始字节 → 交给页面的字节（单色 SVG 按 [ink] 重涂，其余原样）。
  Uint8List finish(Uint8List bytes) =>
      isStylesheet ? bytes : inkDictionaryMedia(bytes, path, ink);
}

/// 词典资源根的 host：`image://dict/<编码后的词典名>/<相对路径>`（BUG-6052）。
///
/// 与 `?dictionary=&path=` 扁平形不同，这是**层级化**的 URL：词典名与路径都在 path
/// 里，相对引用（`new URL('sub/x.js', 本脚本 src)`、`../style.css`、沙箱文档的
/// `<base href>`）按 URL 规则解析后仍落在同一本词典的资源根内——与 GoldenDict 的
/// `bres://<词典>/` 同一个模型。MDX 词典脚本常以自己的 `src` 为基址再加载同包资源
/// （moopoint 物書堂转换版的检索占位壳），扁平形做不到。
const String kDictionaryResourceHost = 'dict';

/// 解析弹窗里的词典媒体 URL：
///  - `image://?dictionary=<名>&path=<相对路径>[&ink=<rrggbb>]`（外字 / `<img>`）；
///  - `image://dict/<编码后的词典名>/<相对路径>`（层级化资源根，见
///    [kDictionaryResourceHost]；路径各段分别编码，`..` 越级一律拒）；
///  - `dictmedia://<编码后的路径>?dictionary=<名>`（词典 `<link>` 样式表，路径在 host）。
/// 不是这几种形状、或词典名 / 路径为空时返回 null。
DictionaryMediaRequest? parseDictionaryMediaUrl(Uri url) {
  final String dictionary = url.queryParameters['dictionary'] ?? '';
  if (url.scheme == kDictionaryImageScheme &&
      url.host == kDictionaryResourceHost &&
      !url.queryParameters.containsKey('dictionary')) {
    final List<String> segments = url.pathSegments;
    if (segments.length < 2 || segments.first.isEmpty) return null;
    // pathSegments 已逐段解码；词典名里的 `/` 在 URL 里是 %2F，仍是第一段。
    final String? path = safeDictionaryMediaPath(segments.skip(1).join('/'));
    if (path == null) return null;
    return DictionaryMediaRequest(
      dictionary: segments.first,
      path: path,
      isStylesheet: false,
      ink: parseDictionaryMediaInk(
        url.queryParameters[kDictionaryMediaInkParam],
      ),
    );
  }
  if (url.scheme == kDictionaryImageScheme) {
    final String path = normalizeDictionaryMediaPath(
      url.queryParameters['path'] ?? '',
    );
    if (dictionary.isEmpty || path.isEmpty) return null;
    return DictionaryMediaRequest(
      dictionary: dictionary,
      path: path,
      isStylesheet: false,
      ink: parseDictionaryMediaInk(
        url.queryParameters[kDictionaryMediaInkParam],
      ),
    );
  }
  if (url.scheme == kDictionaryStylesheetScheme) {
    final String path = normalizeDictionaryMediaPath(
      Uri.decodeComponent(url.host),
    );
    if (dictionary.isEmpty || path.isEmpty) return null;
    return DictionaryMediaRequest(
      dictionary: dictionary,
      path: path,
      isStylesheet: true,
    );
  }
  return null;
}
