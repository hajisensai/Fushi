import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi_engine/dictionary/dictionary_media_types.dart';
import 'package:fushi_engine/epub/epub_book.dart' show fallbackMimeType;
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/reader/reader_settings.dart'
    show ReaderCustomFontCss, isValidFontData;
import 'package:path/path.dart' as p;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/webview/webview_resource_response.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

const List<String> dictionaryMediaCustomSchemes = <String>[
  'image',
  'dictmedia',
];

/// in-app 查词弹窗给导入词典字体用的虚拟 URL 前缀。
///
/// 为什么字体不能再走 `data:` 内联：内联把字体塞进了「每次渲染都要重新注入的那段
/// 脚本」。两个 CJK 字体（8.3 MB + 17 MB）base64 之后是三十多 MB，而 in-app 弹窗
/// **每嵌套一层就新建一个 WebView**（新 JS realm，window.* 全空，静态段必须重发）
/// ——于是「在弹窗里点词」每点一次就重新序列化、跨平台通道、重新解析这三十多 MB。
/// 这正是用户报的「查词弹窗慢的逆天，特别是嵌套查词开始」。
///
/// 换成 URL 之后，字节由下面的拦截器按需供：Android / Windows 上还能**跨 WebView
/// 共享 HTTP 缓存**（`data:` URL 每次都是一个全新资源，永远共享不了）；iOS / macOS
/// 的 `WKURLSchemeHandler` 响应不进缓存，每个新 WebView 仍会重新取一次字体，但走的
/// 是二进制字节而不是几十 MB 的 base64 字符串（BUG-2916）。
///
/// host 沿用阅读器那套 `fushi.local`（与阅读器 WebView 各自拦截，互不干扰），
/// 路径段是 URI 编码后的绝对路径。
const String kDictionaryFontUrlPrefix = 'https://fushi.local/dictfonts/';

/// iOS / macOS 上 in-app 弹窗文档自己的自定义 scheme（与阅读器的 `fushi-reader`
/// 同一套做法）。
const String kPopupDocumentScheme = 'fushi-popup';

/// [kPopupDocumentScheme] 下的弹窗文档 URL 前缀。
const String kPopupDocumentUrlPrefix =
    '$kPopupDocumentScheme://${ReaderCustomFontCss.kReaderResourceHost}/popup.html';

/// 与弹窗文档**同源**的字体 URL 前缀（iOS / macOS）。
const String kDictionaryFontSchemeUrlPrefix =
    '$kPopupDocumentScheme://${ReaderCustomFontCss.kReaderResourceHost}/dictfonts/';

/// 本平台的 in-app 弹窗文档是否从 [kPopupDocumentScheme] 加载。
///
/// iOS / macOS **没有** `shouldInterceptRequest`，只有 `WKURLSchemeHandler`，而它
/// 构造的 `URLResponse` 带不了任何 header（CORS 头也就无从谈起）。字体是强制 CORS
/// 的子资源，所以这两个平台只能让文档与字体**同源**：文档本身由自定义 scheme 供，
/// 字体走同一 scheme + host，同源请求不需要 CORS。
///
/// 此前这两个平台把导入字体整份 base64 内联进经 `evaluateJavascript` 下发的静态段
/// ——两个 CJK 字体就是三十多 MB 的方法通道字符串，嵌套弹窗每层重发（BUG-2916 的
/// 最强候选：iOS 解码超大方法调用字符串分配失败，`CFAutorelease(NULL)` 崩溃）。
bool get kPopupDocumentServedViaCustomScheme =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.macOS;

/// in-app 查词弹窗能不能用 URL 投递字体，取决于该平台的弹窗文档能否合法拿到字体：
///
///   - Android：`useShouldInterceptRequest: true` 让所有请求进 Dart，
///     `WebResourceResponse` 支持 headers，带 `Access-Control-Allow-Origin`。✅
///   - Windows：fork 的 `WebResourceRequested` 对 file/http/https 恒触发，并把
///     `shouldInterceptRequest` 的响应连同 headers 灌回去。✅
///   - iOS / macOS：文档与字体同源（[kPopupDocumentServedViaCustomScheme]）。✅
///   - Linux：都不具备，继续内联 `data:` URL。
bool get kInAppPopupFontUrlSupported =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.windows ||
    kPopupDocumentServedViaCustomScheme;

/// 本平台 in-app 弹窗应使用的字体 URL 构造器（前提 [kInAppPopupFontUrlSupported]）。
String inAppDictionaryFontUrl(String safePath) =>
    kPopupDocumentServedViaCustomScheme
    ? _versionedFontUrl(kDictionaryFontSchemeUrlPrefix, safePath)
    : dictionaryFontUrl(safePath);

/// 把通过白名单校验的绝对字体路径编成 [kDictionaryFontUrlPrefix] 下的 URL。
///
/// URL 末尾带 `?v=<mtimeUs>-<size>` 内容版本戳。**不是装饰**：内联路径的缓存键本来
/// 就是 `(path, mtime, size)`（见 DictionaryFontCss 的 _dataUrlCache，注释写明「文件
/// 被原地覆盖时 mtime/size 变化自动失效」）。换成 URL 之后，如果 URL 只含路径，用户
/// 用同名文件覆盖导入的字体后产出的 URL 一字不变，而响应带着 `max-age`——浏览器可能
/// 在缓存期内继续用旧字节。那是相对内联模式的**行为倒退**。版本戳让覆盖后的 URL 天然
/// 变成一条新资源。stat 失败时退化成不带版本（仍可用，只是失去自动失效）。
String dictionaryFontUrl(String safePath) =>
    _versionedFontUrl(kDictionaryFontUrlPrefix, safePath);

String _versionedFontUrl(String prefix, String safePath) {
  String version = '';
  try {
    final FileStat stat = FileStat.statSync(safePath);
    if (stat.type != FileSystemEntityType.notFound) {
      version = '?v=${stat.modified.microsecondsSinceEpoch}-${stat.size}';
    }
  } catch (_) {
    // 拿不到版本不影响可用性，只是少了自动失效。
  }
  return '$prefix${Uri.encodeComponent(safePath)}$version';
}

/// 这条 URL 后面跟着的字体路径段（去掉前缀）；不是字体 URL 时返回 null。
String? _fontUrlTail(Uri url) {
  final String full = url.toString();
  for (final String prefix in const <String>[
    kDictionaryFontUrlPrefix,
    kDictionaryFontSchemeUrlPrefix,
  ]) {
    if (full.startsWith(prefix)) return full.substring(prefix.length);
  }
  return null;
}

/// 这条 URL 是否是字体请求。
///
/// 拦截器闭包必须先用它做**廉价前缀判定**，再去构造白名单实参——`shouldInterceptRequest`
/// 接住的是 WebView 的每一条子资源请求，把白名单当实参写在调用处会让它们在前缀判定
/// 之前就被求值（其中一个要全量 decode 两串 JSON）。
bool isDictionaryFontUrl(Uri url) => _fontUrlTail(url) != null;

/// 服务 [kDictionaryFontUrlPrefix] 下的字体请求；不是字体 URL 时返回 null（交回
/// 其它拦截分支）。
///
/// 三道校验照抄阅读器 `/fonts/` 那条已在生产跑了很久的路径，一道都不少：
///   ① 路径必须落在 [allowedRoots]（`safeCustomFontPath` 做规范化 + 前缀比对，
///      挡 `..` 逃逸）；
///   ② 路径必须在**当前配置的字体白名单**里——光有目录白名单不够，
///      那样任何能影响注入 CSS 的人都能读走该目录下的任意文件；
///   ③ 字节必须通过字体魔数校验，避免把任意文件当字体吐出去。
/// 另外必须带 `Access-Control-Allow-Origin`：字体是强制 CORS 模式的子资源，而弹窗
/// 文档在 Android 是 `file://`、在 Windows 是 opaque origin，都与 `fushi.local`
/// 不同源，没有这个头字体会被静默拒绝（表现为「字体没生效」而不是报错）。
Future<WebResourceResponse?> dictionaryFontWebResourceResponse(
  Uri url, {
  required Iterable<String> allowedRoots,
  required Set<String> whitelistedPaths,
}) async {
  final _FontLookup? font = await _lookupDictionaryFont(
    url,
    allowedRoots: allowedRoots,
    whitelistedPaths: whitelistedPaths,
  );
  if (font == null) return null;
  final Uint8List? data = font.data;
  if (data == null) return _fontDenied();
  // CJK 字体十几 MB：经 [webViewResponse]，Android 上不走平台通道（BUG-5671）。
  return webViewResponse(
    contentType: font.contentType,
    statusCode: 200,
    reasonPhrase: 'OK',
    headers: const <String, String>{
      'Access-Control-Allow-Origin': '*',
      'Cache-Control': 'max-age=3600',
    },
    data: data,
  );
}

/// iOS / macOS 版的字体供给：经 `onLoadResourceWithCustomScheme` 服务
/// [kDictionaryFontSchemeUrlPrefix] 下的请求，三道校验与
/// [dictionaryFontWebResourceResponse] 是同一份实现。文档与字体同源，不需要 CORS 头
/// （`CustomSchemeResponse` 也带不了）。不是字体 URL 时返回 null。
///
/// 拒绝时回空体：`CustomSchemeResponse` 没有状态码，空字节解不出字体，WebView 立刻
/// 回退到字体链下一位，与 403 的效果一致。
Future<CustomSchemeResponse?> dictionaryFontCustomSchemeResponse(
  Uri url, {
  required Iterable<String> allowedRoots,
  required Set<String> whitelistedPaths,
}) async {
  final _FontLookup? font = await _lookupDictionaryFont(
    url,
    allowedRoots: allowedRoots,
    whitelistedPaths: whitelistedPaths,
  );
  if (font == null) return null;
  return CustomSchemeResponse(
    data: font.data ?? Uint8List(0),
    contentType: font.data == null ? 'text/plain' : font.contentType,
    contentEncoding: '',
  );
}

/// 字体查找结果：[data] 为 null 表示被拒绝（原因已记日志）。
class _FontLookup {
  const _FontLookup.ok(Uint8List this.data, this.contentType);
  const _FontLookup.denied() : data = null, contentType = 'text/plain';

  final Uint8List? data;
  final String contentType;
}

/// 两种宿主共用的三道校验；不是字体 URL 时返回 null。
Future<_FontLookup?> _lookupDictionaryFont(
  Uri url, {
  required Iterable<String> allowedRoots,
  required Set<String> whitelistedPaths,
}) async {
  String? raw = _fontUrlTail(url);
  if (raw == null) return null;
  // 剥掉 `?v=<mtime>-<size>` 内容版本戳：它只为让覆盖字体后的 URL 成为新资源，
  // 不参与路径解析。
  final int q = raw.indexOf('?');
  if (q >= 0) raw = raw.substring(0, q);
  if (raw.isEmpty) return null;

  String requested;
  try {
    requested = Uri.decodeComponent(raw);
  } catch (e) {
    _logFontDenial('font url undecodable: $raw ($e)');
    return const _FontLookup.denied();
  }

  final String? safePath = ReaderCustomFontCss.safeFontPath(
    requested,
    allowedRoots: allowedRoots,
  );
  if (safePath == null) {
    _logFontDenial('font outside allowed directory: $requested');
    return const _FontLookup.denied();
  }
  if (!whitelistedPaths.contains(p.canonicalize(safePath))) {
    _logFontDenial('font not in configured list: $requested');
    return const _FontLookup.denied();
  }

  try {
    final File file = File(safePath);
    if (!file.existsSync()) {
      _logFontDenial('font not found: $safePath');
      return const _FontLookup.denied();
    }
    final Uint8List data = await file.readAsBytes();
    if (!isValidFontData(data)) {
      _logFontDenial('font corrupted: $safePath (${data.length} B)');
      return const _FontLookup.denied();
    }
    return _FontLookup.ok(data, fallbackMimeType(safePath));
  } catch (e) {
    _logFontDenial('font read failed: $safePath ($e)');
    return const _FontLookup.denied();
  }
}

/// iOS / macOS 弹窗文档 URL：主题与底色放进查询串，handler 据此拼出与原
/// `initialData` 逐字节相同的内联 HTML（首帧底色不闪）。
String popupDocumentUrl({required String themeAttr, required String bgHex}) =>
    '$kPopupDocumentUrlPrefix?theme=${Uri.encodeQueryComponent(themeAttr)}'
    '&bg=${Uri.encodeQueryComponent(bgHex)}';

final RegExp _popupBgHex = RegExp(r'^#[0-9a-fA-F]{6}$');

/// 服务 [popupDocumentUrl]；不是弹窗文档 URL 时返回 null。
///
/// 查询参数会被拼进 HTML 属性，所以只认白名单形态（主题 light/dark、底色 #rrggbb），
/// 其它值退回默认，不把任意字符串写进文档。[buildHtml] 返回 null（内联资产读盘失败）
/// 时回一个空文档——文件 URL 回退在这里没有意义（同一批文件同样读不到）。空文档会
/// 「加载成功」、不触发 `onReceivedError`，所以宿主的 [buildHtml] 拿到 null 时必须
/// 自己报渲染失败（见 dictionary_popup_webview 的 onLoadResourceWithCustomScheme）。
CustomSchemeResponse? popupDocumentCustomSchemeResponse(
  Uri url, {
  required String? Function(String themeAttr, String bgHex) buildHtml,
}) {
  if (url.scheme != kPopupDocumentScheme ||
      url.host != ReaderCustomFontCss.kReaderResourceHost ||
      url.path != '/popup.html') {
    return null;
  }
  final String theme = url.queryParameters['theme'] == 'dark'
      ? 'dark'
      : 'light';
  final String rawBg = url.queryParameters['bg'] ?? '';
  final String bg = _popupBgHex.hasMatch(rawBg) ? rawBg : '#ffffff';
  final String? html = buildHtml(theme, bg);
  if (html == null) {
    ErrorLogService.instance.log(
      'PopupWebView.document',
      'popup assets unavailable; serving empty document',
    );
  }
  return CustomSchemeResponse(
    data: Uint8List.fromList(
      utf8.encode(html ?? '<!DOCTYPE html><html></html>'),
    ),
    contentType: 'text/html',
    contentEncoding: 'utf-8',
  );
}

/// 拒绝一条字体请求：回 403 空体而不是 null。
///
/// 返回 null 会让请求**穿透**到真实网络（`fushi.local` 不存在，最终是一次 DNS 失败
/// 的等待），而不是干脆地失败；给个明确的 403 让浏览器立刻回退到字体链的下一位。
/// 同一条路径的拒绝只记一次日志。
///
/// 字体静默失配正是本次改动最大的风险方向，而**每个新建的嵌套 WebView 都会重新请求
/// 一遍字体**：不去重的话，一次失配就会沿着刚优化过的那条落盘链刷出成串日志（还会
/// 顶掉 512 KB 窗口里真正有价值的记录）。集合有上限，防止被构造出来的路径撑爆。
final Set<String> _loggedFontDenials = <String>{};

void _logFontDenial(String reason) {
  if (_loggedFontDenials.length > 64) _loggedFontDenials.clear();
  if (!_loggedFontDenials.add(reason)) return;
  debugPrint('[DictionaryFont] $reason');
  // 用独立 tag：这不是词典媒体缓存的问题，混进 DictionaryMedia.cache 会把排查引向
  // 错误的子系统。
  ErrorLogService.instance.log('DictionaryFont.denied', reason);
}

/// 宿主在**进不了**校验链时（例如字体根目录还解析不出来）用的显式拒绝响应。
/// 语义与内部三道校验的拒绝完全一致：403 而不是 null，理由见 [_fontDenied]。
WebResourceResponse dictionaryFontDeniedResponse() => _fontDenied();

WebResourceResponse _fontDenied() => webViewEmptyResponse(
  contentType: 'text/plain',
  statusCode: 403,
  reasonPhrase: 'Forbidden',
);

/// 制卡前把 JS 负载里的词典媒体（gaiji 外字等）字节落盘到 Anki 媒体缓存目录，
/// 供 [BaseAnkiRepository] 的 storeMediaFile 读取嵌进卡片。
///
/// 背景：popup.js 在 `window.embedMedia` 为真时把外字渲染成
/// `<img src="fushi_dict_N.ext">` 并在负载 `dictionaryMedia`
/// （`[{dictionary, path, filename}]` 的 JSON 串）里登记。两个 Anki repo 从
/// [ankiDictionaryMediaCacheDirPath]/[ankiDictionaryMediaCacheFilename] 读字节再
/// storeMediaFile + 把字段里的 `fushi_dict_N.ext` 替换成真实媒体引用。**但此前没有
/// 任何地方写这个缓存**（`image://` 服务只把字节喂给页面显示、不落盘），故媒体永远
/// 读不到、外字退化成 alt 文本（明鏡义项序号显示成烂 alt「3分の2」）。本函数补上写缓存
/// 这一环：用 [FushiDicts.mediaFiles]（词典引擎 isolate 的媒体命令）取字节、按与 repo
/// 共用的命名写盘。
///
/// 幂等：已存在的缓存文件跳过。FushiDicts 未初始化 / 字节取不到 / 写盘失败均跳过
/// （该条媒体退回 alt 文本，不阻断制卡）。
///
/// BUG-1265：跳过**必须留痕**。这三条跳过路径以前只有一句不含原因的 debugPrint
/// （甚至直接 `return`），于是「缓存里没有这个文件」在日志里毫无前因；下游 repo 报
/// 「Dictionary media file is missing」时无从判断是词典取不到字节、还是根本没走到
/// 写入方。现在每条跳过都带原因进 [ErrorLogService]（用户上传的报错日志里能看到），
/// 一条媒体一行，只在真出问题时才产生。
Future<void> writeDictionaryMediaCache(String dictionaryMediaJson) async {
  if (dictionaryMediaJson.isEmpty || dictionaryMediaJson == '[]') return;
  final List<dynamic> entries;
  try {
    entries = jsonDecode(dictionaryMediaJson) as List<dynamic>;
  } catch (e, stack) {
    _logDictionaryMediaSkip('payload JSON 解析失败: $e', stack);
    return;
  }
  if (entries.isEmpty) return;

  final Directory dir = Directory(ankiDictionaryMediaCacheDirPath());
  try {
    if (!dir.existsSync()) dir.createSync(recursive: true);
  } catch (e, stack) {
    _logDictionaryMediaSkip('缓存目录 ${dir.path} 创建失败: $e', stack);
    return;
  }

  // 先定下要取的那几条，再用一条引擎命令取整批字节（不逐条过 isolate 边界）。
  final List<({String dictionary, String path})> wanted =
      <({String dictionary, String path})>[];
  final List<String> names = <String>[];
  for (final dynamic raw in entries) {
    if (raw is! Map) continue;
    final String dict = raw['dictionary']?.toString() ?? '';
    final String path = raw['path']?.toString() ?? '';
    if (dict.isEmpty || path.isEmpty) {
      _logDictionaryMediaSkip('媒体条目缺 dictionary/path，无法定位字节: $raw');
      continue;
    }
    final String name = ankiDictionaryMediaCacheFilename(dict, path);
    if (File('${dir.path}/$name').existsSync()) continue; // 幂等：已缓存。
    wanted.add((dictionary: dict, path: path));
    names.add(name);
  }
  if (wanted.isEmpty) return;
  // 引擎命令不包进逐条 try：装不了词典不是「写盘失败」。
  final List<Uint8List?> loaded = await FushiDicts.mediaFiles(wanted);
  for (int i = 0; i < wanted.length; i++) {
    final String dict = wanted[i].dictionary;
    final String path = wanted[i].path;
    try {
      final Uint8List? bytes = loaded[i];
      if (bytes == null || bytes.isEmpty) {
        // 最常见的一条：词典里取不到这个资源（分卷 MDD 未挂载、资源名对不上、
        // 词典已删除重导）。以前这里连 debugPrint 都没有。
        _logDictionaryMediaSkip('词典「$dict」取不到媒体字节: $path');
        continue;
      }
      await writeAnkiMediaStagingFile(names[i], bytes: bytes, dir: dir);
    } catch (e, stack) {
      _logDictionaryMediaSkip('写盘失败 $dict/$path: $e', stack);
    }
  }
}

/// 词典媒体落盘跳过的统一留痕口：debugPrint（开发期）+ [ErrorLogService]（随用户
/// 上传的报错日志一起回来）。跳过只降级这一条媒体，不抛、不阻断制卡。
void _logDictionaryMediaSkip(String reason, [StackTrace? stack]) {
  debugPrint('[DictionaryMedia] $reason');
  ErrorLogService.instance.log('DictionaryMedia.cache', reason, stack);
}

Future<WebResourceResponse?> dictionaryMediaWebResourceResponse(Uri url) async {
  final _DictionaryMediaResponse? response = await _dictionaryMediaResponse(
    url,
  );
  if (response == null) return null;

  return webViewResponse(
    contentType: response.contentType,
    contentEncoding: response.contentEncoding,
    statusCode: response.statusCode,
    reasonPhrase: response.reasonPhrase,
    data: response.data,
  );
}

Future<CustomSchemeResponse?> dictionaryMediaCustomSchemeResponse(
  Uri url,
) async {
  final _DictionaryMediaResponse? response = await _dictionaryMediaResponse(
    url,
  );
  if (response == null) return null;

  return CustomSchemeResponse(
    data: response.data,
    contentType: response.contentType,
    contentEncoding: response.contentEncoding ?? 'utf-8',
  );
}

Future<_DictionaryMediaResponse?> _dictionaryMediaResponse(Uri url) async {
  if (!isDictionaryMediaUrl(url)) return null;
  final DictionaryMediaRequest? request = parseDictionaryMediaUrl(url);
  if (request == null) return _DictionaryMediaResponse.notFound();
  // 引擎命令的失败（装不了词典）原样抛，不并进「这份媒体取不到」。
  final Uint8List? data = await FushiDicts.mediaFile(
    request.dictionary,
    request.path,
  );
  if (data == null) return _DictionaryMediaResponse.notFound();
  final String mime = request.contentType;
  return _DictionaryMediaResponse.ok(
    data: request.finish(data),
    contentType: mime,
    contentEncoding: mime.startsWith('text/') ? 'utf-8' : null,
  );
}

/// getDictAsset 桥单份媒体回包的硬上限（字节，原始大小）。页面按自己的预算传
/// `maxBytes`，这里再夹一次：桥上走的是 base64 字符串，不能让一份超大文件整份过桥。
const int kDictAssetMediaMaxBytes = 2 * 1024 * 1024;

/// popup.js / dict-media.js 的 `getDictAsset` 桥（app 内弹窗与三端应用外查词窗共用这
/// 一个出口，结果来自别的设备时传 [resources]）。两种请求：
///
///  - `{dictionary, path}`：词典自带脚本的源码（只放行 `.js`），回文本；沙箱 srcdoc 内联
///    外链 `<script src>` 用。
///  - `{url, maxBytes}`（BUG-6035）：一条词典媒体 URL（`image://` / `dictmedia://`），回
///    `{mime, data}`（data 为 base64）。字节与 WebView 拦截同一个出口
///    （[_dictionaryMediaResponse] / [_remoteDictionaryMediaResponse]，含 SVG `ink` 着色），
///    沙箱宿主据此把图片 / 样式表 / 样式表里的字体内联进 srcdoc——隔离进程里的沙箱
///    frame 启动期发出的自定义 scheme 请求在 Windows 上收不到。超过 `maxBytes`（再夹
///    [kDictAssetMediaMaxBytes]）回 `{tooLarge: true, size}`，页面保留原 URL。
///
/// 取不到、不是词典媒体 URL、参数不对一律回 null。
Future<Object?> dictAssetBridgeReply(
  Object? raw, {
  DictionaryPopupResourceSource? resources,
}) async {
  if (raw is! Map) return null;
  final Object? url = raw['url'];
  if (url is String) {
    return _dictMediaBridgeReply(url, raw['maxBytes'], resources);
  }
  final String dictionary = raw['dictionary'] as String? ?? '';
  final String path = raw['path'] as String? ?? '';
  if (dictionary.isEmpty || path.isEmpty) return null;
  // 只放行 .js：这一支的用途就是取脚本，媒体走上面的 url 请求（同一出口、带着色）。
  if (!path.toLowerCase().endsWith('.js')) return null;
  final Uint8List? bytes = resources != null
      ? (await resources.mediaFile(dictionary, path))?.bytes
      : await FushiDicts.mediaFile(dictionary, path);
  if (bytes == null || bytes.isEmpty) return null;
  return utf8.decode(bytes, allowMalformed: true);
}

Future<Map<String, Object?>?> _dictMediaBridgeReply(
  String url,
  Object? requestedMax,
  DictionaryPopupResourceSource? resources,
) async {
  final Uri? uri = Uri.tryParse(url);
  if (uri == null || !isDictionaryMediaUrl(uri)) return null;
  final _DictionaryMediaResponse? response = resources != null
      ? await _remoteDictionaryMediaResponse(uri, resources)
      : await _dictionaryMediaResponse(uri);
  if (response == null || response.statusCode != 200) return null;
  final int maxBytes = requestedMax is int
      ? requestedMax.clamp(0, kDictAssetMediaMaxBytes)
      : kDictAssetMediaMaxBytes;
  final int size = response.data.length;
  if (size > maxBytes) {
    return <String, Object?>{'tooLarge': true, 'size': size};
  }
  return <String, Object?>{
    'mime': response.contentType,
    'data': base64Encode(response.data),
  };
}

/// 结果来自别的设备时的词典媒体拦截（[DictionaryPopupResourceSource]）：URL 形状与
/// 本机路径完全一致（`image://?dictionary=&path=` / `dictmedia://<path>?dictionary=`），
/// 只是字节改问那台设备。不是词典媒体 URL 返回 null（交给 WebView 默认处理）。
Future<WebResourceResponse?> remoteDictionaryMediaWebResourceResponse(
  Uri url,
  DictionaryPopupResourceSource source,
) async {
  final _DictionaryMediaResponse? response =
      await _remoteDictionaryMediaResponse(url, source);
  if (response == null) return null;
  return webViewResponse(
    contentType: response.contentType,
    contentEncoding: response.contentEncoding,
    statusCode: response.statusCode,
    reasonPhrase: response.reasonPhrase,
    data: response.data,
  );
}

/// [remoteDictionaryMediaWebResourceResponse] 的 iOS / macOS 自定义 scheme 版。
Future<CustomSchemeResponse?> remoteDictionaryMediaCustomSchemeResponse(
  Uri url,
  DictionaryPopupResourceSource source,
) async {
  final _DictionaryMediaResponse? response =
      await _remoteDictionaryMediaResponse(url, source);
  if (response == null) return null;
  return CustomSchemeResponse(
    data: response.data,
    contentType: response.contentType,
    contentEncoding: response.contentEncoding ?? 'utf-8',
  );
}

Future<_DictionaryMediaResponse?> _remoteDictionaryMediaResponse(
  Uri url,
  DictionaryPopupResourceSource source,
) async {
  if (!isDictionaryMediaUrl(url)) return null;
  final DictionaryMediaRequest? request = parseDictionaryMediaUrl(url);
  if (request == null) return _DictionaryMediaResponse.notFound();
  try {
    final DictionaryPopupMedia? media = await source.mediaFile(
      request.dictionary,
      request.path,
    );
    if (media == null) return _DictionaryMediaResponse.notFound();
    // dictmedia:// 只承载词典样式表（与本机路径同口径强制 text/css）。
    final String mime = request.isStylesheet ? 'text/css' : media.contentType;
    // 着色在本机做：对端只给原始字节（POST /api/lookup/dictionary/media 不带 ink），
    // 由这里与本机路径走同一个 finish 出口，旧版对端也能着色。
    return _DictionaryMediaResponse.ok(
      data: request.finish(media.bytes),
      contentType: mime,
      contentEncoding: mime.startsWith('text/') ? 'utf-8' : null,
    );
  } catch (e, stack) {
    // 取不到只降级这一张图（alt 文本），但原因要留痕：对端掉线 / 证书不符都在这里。
    ErrorLogService.instance.log('DictionaryMedia.remote', e, stack);
    return _DictionaryMediaResponse.notFound();
  }
}

class _DictionaryMediaResponse {
  const _DictionaryMediaResponse({
    required this.data,
    required this.contentType,
    required this.statusCode,
    required this.reasonPhrase,
    this.contentEncoding,
  });

  factory _DictionaryMediaResponse.ok({
    required Uint8List data,
    required String contentType,
    String? contentEncoding,
  }) {
    return _DictionaryMediaResponse(
      data: data,
      contentType: contentType,
      contentEncoding: contentEncoding,
      statusCode: 200,
      reasonPhrase: 'OK',
    );
  }

  factory _DictionaryMediaResponse.notFound() {
    return _DictionaryMediaResponse(
      data: Uint8List(0),
      contentType: 'text/plain',
      statusCode: 404,
      reasonPhrase: 'Not Found',
    );
  }

  final Uint8List data;
  final String contentType;
  final String? contentEncoding;
  final int statusCode;
  final String reasonPhrase;
}
