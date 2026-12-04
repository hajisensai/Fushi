import 'dart:convert' show utf8;

import 'package:fushi/src/media/manga/mihon/manga_page_provider.dart'
    show MangaReaderSession;
import 'package:fushi/src/media/manga/mihon/online_manga_reader_session.dart'
    show OnlineMangaReaderSession;
import 'package:fushi/src/media/manga/reader/manga_upscale_controller.dart'
    show kMangaUpscaleQueryParam;
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:path/path.dart' as p;

// 漫画页图的 URL <-> 盘上路径：拦截器虚拟域、逐段编解码与穿越守卫。
// 阅读页（拼 WebView 页图 URL）与页图服务（`MangaPageResourceServer`，按 URL
// 回文件）两侧都只经这里换算，不各写一份；本文件不依赖阅读页库，单测页图服务
// 不必拉进整个阅读页。

/// 漫画拦截器专属虚拟域。必须与阅读器的 `fushi.local` 互异。
const String kMangaHost = 'manga.local';

/// WKWebView 不支持用 `shouldInterceptRequest` 接管 http(s) 子资源；Apple
/// 平台必须通过 WKURLSchemeHandler 注册一个非标准 scheme。
const String kMangaResourceScheme = 'fushi-manga';

/// 纯路径解析 + 穿越守卫。[relative] 在 [imagesRoot] 内解析到存在的文件时返回
/// 规范绝对路径（**保留磁盘上的真实大小写**），否则 null（越界/缺文件都不 serve）。
/// 从 WebView 路径抽出，安全边界无需 WebView 后端即可单测。
///
/// BUG-1221：**越界校验**与**真实读写路径**必须用同一条路径的两种不同形式——
/// - 校验用 `p.canonicalize`（在 Windows 上整体小写化，见 `path` 包
///   `style/windows.dart:181`，正好让 `../` 逃逸判定不被大小写差异绕过）；
/// - 返回值用 `p.absolute` + `p.normalize`（同样绝对化并折叠 `.`/`..` 段，但
///   **保留大小写**）。
///
/// 此前返回的是 canonicalize 的结果：漫画包里 `Vol1/P001.JPG` 这类混合大小写的
/// 条目被记成 `vol1/p001.jpg`。Windows 文件系统不区分大小写所以侥幸能读，但这个
/// 返回值会流出本次读取——`_updateCurrentPageImagePath` 把它存进
/// `_currentPageImagePath`，制卡时经 `ensureMangaCoverPng` 直接当作 Anki 封面
/// 源路径，媒体名因此被小写化；在大小写敏感平台上更是 `existsSync` 直接为 false
/// （页图 404、制卡无封面）。与 `EpubParser._resolveWithinExtract`（BUG-1218）
/// 及 `_safeArchivePath`（TODO-739）同款做法。
///
/// 注意比 EPUB 侧多一个 `p.absolute`：本函数的契约是返回**绝对**路径，而
/// `p.normalize` 与 `canonicalize` 不同、**不会**绝对化。
String? resolveMangaResource(String imagesRoot, String relative) =>
    MangaStorage.resolvePageFilePath(imagesRoot, relative);

/// `manga.local/img/` 之后的 percent-encoded 段 → 裸相对路径；非法编码 → null。
///
/// 解码只在这里（URL 边界）做一次，与 [mangaImageUrl] 的逐段 `encodeComponent`
/// 对称；[resolveMangaResource] 只吃裸路径（BUG-2500）。外来 URL 编码非法是输入
/// 校验失败，按「解析不到」处理，不让异常掀翻拦截器。
///
/// **两类异常都要接**（实测）：`100%.jpg` / `%.jpg` / `%2` / `%GG` 这类 percent
/// 语法本身非法的抛 `ArgumentError`；`%FF` / `%C3%28` 这类语法合法、解出来却不是
/// 合法 UTF-8 的抛 `FormatException`。WebView 可以请求任意 `manga.local` URL，
/// 后者同样可达。不能合并写成 `on Exception`——`ArgumentError` 继承 `Error`
/// 而不是 `Exception`，那样反而会把前一半漏掉。
String? decodeMangaImagePath(String encodedRelative) {
  try {
    return Uri.decodeComponent(encodedRelative);
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
}

/// 纯函数：`manga.local` 图片 URL → 树内文件路径；host 不对/越界/缺文件 → null。
String? resolveImageUrlToFile(String imagesRoot, String imgUrl) {
  final Uri? uri = Uri.tryParse(imgUrl);
  if (uri == null || uri.host != kMangaHost) return null;
  if (!uri.path.startsWith('/img/')) return null;
  final String? relative = decodeMangaImagePath(
    uri.path.substring('/img/'.length),
  );
  if (relative == null) return null;
  return resolveMangaResource(imagesRoot, relative);
}

/// 将 manga.json 中相对漫画根目录的 `images/foo.jpg` 转为相对
/// 阅读页的页图根目录（其本身已经是 `<book>/images`）的 `foo.jpg`。旧版
/// `.mokuro` 直接保存 `foo.jpg`，因此两种格式都要兼容。
String mangaImageRelativePath(String storedUrl) =>
    MangaStorage.pageRelativePath(storedUrl);

/// Resolve the exact image for a 0-based manga [pageIndex].
///
/// Keeping this separate from spread navigation prevents mining a selection
/// on the second page of a two-page spread with the spread's first image.
String? resolveMangaPageImage(
  MokuroPayload payload,
  String imagesRoot,
  int pageIndex,
) {
  if (pageIndex < 0 || pageIndex >= payload.images.length) return null;
  return resolveMangaResource(
    imagesRoot,
    mangaImageRelativePath(payload.images[pageIndex].url),
  );
}

/// 在线直读章第 [index] 页（0-based）在 payload 里的占位 url。带章目录名一段：
/// 各章页名同形，URL 不能在章与章之间撞（WebView 缓存）。不带扩展名、也不对应
/// 盘上文件——页字节由会话按页序给（见 [cachedMangaPageImage]）。
String streamingPageUrl(String chapterDirName, int index) =>
    '${MangaStorage.kImagesDirName}/$chapterDirName/'
    'page-${(index + 1).toString().padLeft(6, '0')}';

/// 第 [pageIndex] 页此刻已在盘上的页图路径（同步，不发请求）。
///
/// 在线直读章（[session] 是 [OnlineMangaReaderSession]）的 payload url 只是
/// 不带扩展名的占位名（`images/<章目录>/page-000001`），真文件是会话缓存目录里
/// 带扩展名的 `page-000001.jpg`，按 url 拼路径永远落空——只认会话已落盘的那份，
/// 没取到 → null。其余（本地卷 / 已下载章）按 manga.json 解析。
String? cachedMangaPageImage(
  MokuroPayload payload,
  String imagesRoot,
  MangaReaderSession? session,
  int pageIndex,
) {
  if (pageIndex < 0 || pageIndex >= payload.images.length) return null;
  if (session is OnlineMangaReaderSession) {
    return session.cachedFilePath(pageIndex);
  }
  return resolveMangaPageImage(payload, imagesRoot, pageIndex);
}

/// 纯函数：manga.json 的相对 url → WebView 可加载的拦截器 URL。逐段
/// percent-encode（保留 `/` 结构），与拦截器侧 `Uri.decodeComponent` 对称
/// （镜像 epubUrl 的 HBK-AUDIT-127 编解码对称纪律）。
///
/// [version]：页会话代次，作查询串挂在 URL 上（拦截器只认 path，不受影响）。
/// 已下载章的页名各章同形（`images/page-000001.*`），不带代次时换章后的新文档
/// 与旧章同名页 URL 完全相同，响应又带 `max-age`，WebView 会直接复用旧章页图。
///
/// [scope]：页图所属卷的身份（[mangaPageScope]），同样只进查询串。不同卷的页名
/// 也常同形（`page_000000.jpg`、`001.jpg`），没有它时先开卷 2 再开卷 1，卷 1 的
/// 首页 URL 与卷 2 一字不差，WebView 把卷 2 的缓存页图端给卷 1。
String mangaImageUrl(
  String relativeUrl, {
  bool useCustomScheme = false,
  int? version,
  String? scope,
  String? upscaleTag,
}) {
  final String normalized = mangaImageRelativePath(relativeUrl);
  final String encoded = normalized
      .split('/')
      .map(Uri.encodeComponent)
      .join('/');
  final String scheme = useCustomScheme ? kMangaResourceScheme : 'https';
  final List<String> params = <String>[
    if (scope != null) 's=${Uri.encodeQueryComponent(scope)}',
    if (version != null) 'v=$version',
    // 低清页 AI 超分结果的标签（manga_upscale_controller.dart 的 mangaUpscaleTag）：拦截器按它
    // 从超分缓存取图；气泡放大层读 `data-src`，跟着拿到同一张。
    if (upscaleTag != null)
      '$kMangaUpscaleQueryParam=${Uri.encodeQueryComponent(upscaleTag)}',
  ];
  final String query = params.isEmpty ? '' : '?${params.join('&')}';
  return '$scheme://$kMangaHost/img/$encoded$query';
}

/// 纯函数：页图目录 → 稳定的短作用域串（FNV-1a 32 位，十六进制）。同一目录恒
/// 得同一个值（保住同卷内的缓存复用），不同目录的同名页 URL 因此不同。
String mangaPageScope(String imagesDir) {
  final String normalized = p.normalize(imagesDir).replaceAll(r'\', '/');
  int hash = 0x811c9dc5;
  for (final int byte in utf8.encode(normalized)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}
