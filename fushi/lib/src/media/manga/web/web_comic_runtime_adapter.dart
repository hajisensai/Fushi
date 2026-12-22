import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/web/web_comic_chapter.dart';
import 'package:fushi/src/media/manga/web/web_comic_scan.dart';
import 'package:fushi/src/media/manga/web/web_comic_scanner.dart';
import 'package:fushi/src/media/manga/web/web_comic_site_names.dart';
import 'package:fushi/src/media/manga/web/web_comic_site_rule.dart';
import 'package:fushi/src/media/novel/online/lnreader_fetch_bridge.dart'
    show guardLnReaderConnections, isLnReaderBlockedHost;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/utils/misc/bounded_concurrency.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_web_core/fushi_web_core.dart';

/// 取一页字节（测试缝；生产 = [webComicHttpGet]）。
typedef WebComicHttpGet =
    Future<Uint8List> Function(Uri url, Map<String, String> headers);

/// 网页漫画的运行时适配器（[OnlineMangaRuntimeKind.web]）。
///
/// - 页表：章节 raw 里扫到的图还新鲜就直接用；没有图（相邻章占位）或过期了，
///   用 [scanner] 打开章节页重扫一次（失败时退回旧图，总比读不了强）。
/// - 每页是 [HttpMangaPageRef]：Referer 按站点规则，[HttpMangaPageRef.headers]
///   带同站 Cookie（从浏览器 CookieManager 按站点过滤）+ 扫图时的 UA + 规则头。
/// - 取图走 [createAppHttpClient]（全局代理装配），不走 WebView 网络。
/// - 章末广告页剔除（[adFilterEnabled]）：判哪几张、怎么判都在 Rust（`fushi_web_core`
///   的 `comic_ad`：只看最后 10 张、前 3 张不动、彩色 + 二维码定位图形）；这里只按 Rust 给的
///   页序取字节、整批交过去一次判完。判定时取到的字节缓存住，阅读器随后取同一页不再走网络。
class WebComicLibraryAdapter
    implements OnlineMangaRuntimeAdapter, OnlineMangaWebUrlCapable {
  WebComicLibraryAdapter({
    required this.adFilterEnabled,
    WebComicChapterScanner? scanner,
    Future<WebComicRuleSet> Function()? rules,
    Future<List<WebComicCookie>> Function(Uri pageUrl)? cookies,
    WebComicHttpGet? httpGet,
    ComicAdDetector? adDetector,
    int Function()? now,
  }) : _scanner = scanner ?? const HeadlessWebComicChapterScanner(),
       _rules = rules ?? WebComicAssets.rules,
       _cookies = cookies ?? readWebComicCookies,
       _httpGet = httpGet ?? webComicHttpGet,
       _adDetector = adDetector,
       _now = now ?? _wallClock;

  /// 读偏好的函数：每次解析页表时现读，用户在浏览器页里改了开关立即生效。
  final bool Function() adFilterEnabled;
  final WebComicChapterScanner _scanner;
  final Future<WebComicRuleSet> Function() _rules;
  final Future<List<WebComicCookie>> Function(Uri pageUrl) _cookies;
  final WebComicHttpGet _httpGet;

  /// null = 生产判定（[ComicAdDetector]：原生库内置规则，后台 isolate 整批判）。
  final ComicAdDetector? _adDetector;
  late final ComicAdDetector _detector = _adDetector ?? ComicAdDetector();
  final int Function() _now;

  /// 广告判定时已经取到的页字节：章节页地址 → (图片 URL → 字节)，被取走一次即删。
  ///
  /// 适配器是进程级单例，没有「关章」回调：用户开章后没读到末尾就离开，这些整图
  /// 就没人来取。所以按章分桶、只留最近解析的 [kWebComicPrefetchedChapterLimit]
  /// 章（阅读器当前章 + 一条并行的下载 / 互联取页），更早的整桶丢掉；被丢的页
  /// 之后再要就走正常取图，只是多一次请求。
  final LinkedHashMap<String, Map<String, Uint8List>> _prefetched =
      LinkedHashMap<String, Map<String, Uint8List>>();

  /// 测试观察口：当前留着的预取字节张数。
  @visibleForTesting
  int get prefetchedPageCount => _prefetched.values.fold<int>(
    0,
    (int sum, Map<String, Uint8List> bucket) => sum + bucket.length,
  );

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;

  @override
  OnlineMangaRuntimeKind get kind => OnlineMangaRuntimeKind.web;

  /// 与在线漫画源同一道 App Store 合规门（iOS 上整个不存在）。
  @override
  bool get isSupportedOnThisPlatform =>
      StoreRestrictedCapability.onlineMangaSource.isAvailable;

  /// 合规门落在适配器自己的联网入口上（取页 / 取页字节 / 取封面）：网页漫画书可能随
  /// 备份恢复或同步落到 iOS，阅读器与下载服务直接调这些方法，不经作品页的
  /// [isSupportedOnThisPlatform] 判断。与 Mihon 在 iOS 上的表现一致：条目照常列出、
  /// 已下载的章照常读，任何联网抓取都如实报「本平台不可用」。
  void _ensureSupported() {
    if (isSupportedOnThisPlatform) return;
    throw const OnlineMangaUnavailable(
      OnlineMangaUnavailableReason.platformUnsupported,
      'Web comics are not available on this platform',
    );
  }

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async {
    final Uri? url = Uri.tryParse(entry.series.raw['url']?.toString() ?? '');
    // 规则表不随 iOS 包走（见 web_comic_site_names.dart），存量条目的来源名改查名称表。
    if (!isSupportedOnThisPlatform) {
      return (url == null ? null : webComicSiteNameOf(url.host)) ??
          entry.sourceId;
    }
    final WebComicRuleSet rules = await _rules();
    final WebComicSiteRule? rule = url == null ? null : rules.matchChapter(url);
    return rule?.name ?? entry.sourceId;
  }

  @override
  Future<Uri?> webUrl(OnlineMangaLibraryEntry entry) async {
    final OnlineMangaChapter? chapter = entry.currentChapter;
    final Uri? fromChapter = chapter == null
        ? null
        : WebComicChapterData.fromRaw(chapter.raw)?.url;
    return fromChapter ??
        Uri.tryParse(entry.series.raw['url']?.toString() ?? '');
  }

  /// 网页漫画没有「源站作品详情」可拉：刷新 = 原样返回已知的作品与章节。
  @override
  Future<OnlineMangaRefreshResult> refresh(
    OnlineMangaLibraryEntry entry,
  ) async =>
      OnlineMangaRefreshResult(series: entry.series, chapters: entry.chapters);

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) async {
    _ensureSupported();
    final WebComicChapterData? data = WebComicChapterData.fromRaw(chapter.raw);
    if (data == null) {
      throw OnlineMangaUnavailable(
        OnlineMangaUnavailableReason.runtimeFailure,
        'The chapter has no page URL',
        stage: 'pages',
        sourceLabel: entry.sourceId,
      );
    }
    Uri pageUrl = data.url;
    List<WebComicScannedImage> images = data.images;
    String? userAgent = data.userAgent;
    final bool fresh =
        images.isNotEmpty &&
        data.capturedAt != null &&
        _now() - data.capturedAt! <
            kWebComicCapturedImagesFreshFor.inMilliseconds;
    if (!fresh) {
      try {
        final WebComicScanResult scan = await _scanner.scanChapter(data.url);
        if (scan.images.isNotEmpty) {
          pageUrl = scan.pageUrl;
          images = scan.images;
          userAgent = scan.userAgent ?? userAgent;
        }
      } on Object catch (error, stack) {
        // 重扫失败：有旧图就用旧图（签名可能还没过期），没有才是真失败。
        ErrorLogService.instance.log(
          'WebComicLibraryAdapter.rescan',
          error,
          stack,
        );
        if (images.isEmpty) {
          throw OnlineMangaUnavailable(
            OnlineMangaUnavailableReason.runtimeFailure,
            '$error',
            cause: error,
            stage: 'pages',
            sourceLabel: entry.sourceId,
          );
        }
      }
    }
    if (images.isEmpty) {
      throw OnlineMangaUnavailable(
        OnlineMangaUnavailableReason.runtimeFailure,
        'No manga pages were found on ${data.url}',
        stage: 'pages',
        sourceLabel: entry.sourceId,
      );
    }
    final WebComicRuleSet rules = await _rules();
    final WebComicSiteRule? rule =
        rules.byId(data.ruleId) ?? rules.matchChapter(pageUrl);
    List<WebComicCookie> cookies = const <WebComicCookie>[];
    try {
      cookies = await _cookies(pageUrl);
    } on Object catch (error, stack) {
      // 读不到 cookie 不挡取图：公开站不需要，需要的站会在取图时如实失败。
      ErrorLogService.instance.log(
        'WebComicLibraryAdapter.cookies',
        error,
        stack,
      );
    }
    final List<HttpMangaPageRef> pages = buildWebComicPageRefs(
      images: images,
      pageUrl: pageUrl,
      rule: rule,
      userAgent: userAgent,
      cookies: cookies,
    );
    if (!adFilterEnabled()) return pages;
    return _dropAdPages(pages, chapterKey: data.url.toString());
  }

  Future<List<OnlineMangaPageRef>> _dropAdPages(
    List<HttpMangaPageRef> pages, {
    required String chapterKey,
  }) async {
    final List<int> candidates = _detector.candidateIndices(pages.length);
    // 候选页有界并发取：串行时开章要等最多 10 张整图一张张下完（单页超时以分钟
    // 计）。结果按候选下标落位，判定输入与 verdict 的对应关系不随完成顺序变。
    final List<Uint8List?> bytesByCandidate = List<Uint8List?>.filled(
      candidates.length,
      null,
    );
    await runBoundedTasks<int>(
      List<int>.generate(candidates.length, (int i) => i),
      maxConcurrent: kWebComicAdProbeConcurrency,
      task: (int slot) async {
        try {
          bytesByCandidate[slot] = await _fetch(pages[candidates[slot]]);
        } on Object {
          // 取不到的页按正文保留：判广告只许漏判，不许误删。
        }
      },
    );
    final List<HttpMangaPageRef> fetched = <HttpMangaPageRef>[];
    final List<Uint8List> images = <Uint8List>[];
    final Map<String, Uint8List> bucket = <String, Uint8List>{};
    for (int slot = 0; slot < candidates.length; slot++) {
      final Uint8List? bytes = bytesByCandidate[slot];
      if (bytes == null) continue;
      final HttpMangaPageRef page = pages[candidates[slot]];
      fetched.add(page);
      images.add(bytes);
      bucket[page.url] = bytes;
    }
    final Set<int> ads = <int>{};
    if (images.isNotEmpty) {
      final List<ComicAdVerdict> verdicts = await _detector.detect(images);
      for (int i = 0; i < fetched.length; i++) {
        if (verdicts[i] != ComicAdVerdict.ad) continue;
        ads.add(fetched[i].index);
        bucket.remove(fetched[i].url);
      }
    }
    _rememberPrefetched(chapterKey, bucket);
    if (ads.isEmpty) return pages;
    final List<OnlineMangaPageRef> kept = <OnlineMangaPageRef>[];
    for (final HttpMangaPageRef page in pages) {
      if (ads.contains(page.index)) continue;
      kept.add(
        HttpMangaPageRef(
          index: kept.length,
          url: page.url,
          referer: page.referer,
          headers: page.headers,
        ),
      );
    }
    return kept;
  }

  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) async {
    _ensureSupported();
    if (page is! HttpMangaPageRef) {
      throw ArgumentError.value(page, 'page', 'not a web comic page reference');
    }
    final Uint8List? cached = _takePrefetched(page.url);
    if (cached != null) return cached;
    return _fetch(page);
  }

  /// 同一章重新解析时整桶换新（旧字节可能对应已过期的签名地址）；超出
  /// [kWebComicPrefetchedChapterLimit] 的最早一章整桶丢掉。
  void _rememberPrefetched(String chapterKey, Map<String, Uint8List> bucket) {
    _prefetched.remove(chapterKey);
    if (bucket.isEmpty) return;
    _prefetched[chapterKey] = bucket;
    while (_prefetched.length > kWebComicPrefetchedChapterLimit) {
      _prefetched.remove(_prefetched.keys.first);
    }
  }

  Uint8List? _takePrefetched(String url) {
    for (final MapEntry<String, Map<String, Uint8List>> entry
        in _prefetched.entries) {
      final Uint8List? bytes = entry.value.remove(url);
      if (bytes == null) continue;
      if (entry.value.isEmpty) _prefetched.remove(entry.key);
      return bytes;
    }
    return null;
  }

  Future<Uint8List> _fetch(HttpMangaPageRef page) =>
      _httpGet(Uri.parse(page.url), <String, String>{
        ...page.headers,
        if (page.referer.isNotEmpty) 'Referer': page.referer,
      });

  @override
  Future<List<int>> fetchCover(
    OnlineMangaLibraryEntry entry,
    String url,
  ) async {
    _ensureSupported();
    final Uri? pageUrl = Uri.tryParse(
      entry.series.raw['url']?.toString() ?? '',
    );
    final WebComicRuleSet rules = await _rules();
    final WebComicSiteRule? rule = pageUrl == null
        ? null
        : rules.matchChapter(pageUrl);
    final String referer = pageUrl == null
        ? ''
        : webComicRefererFor(rule, pageUrl);
    return _httpGet(Uri.parse(url), <String, String>{
      ...?rule?.headers,
      if (referer.isNotEmpty) 'Referer': referer,
    });
  }
}

/// 扫到的图 → 页引用（Referer + 同站 Cookie + UA + 规则头）。
List<HttpMangaPageRef> buildWebComicPageRefs({
  required List<WebComicScannedImage> images,
  required Uri pageUrl,
  required WebComicSiteRule? rule,
  required String? userAgent,
  required List<WebComicCookie> cookies,
}) {
  final String referer = webComicRefererFor(rule, pageUrl);
  return <HttpMangaPageRef>[
    for (int index = 0; index < images.length; index++)
      HttpMangaPageRef(
        index: index,
        url: images[index].url,
        referer: referer,
        headers: webComicImageHeaders(
          rule: rule,
          userAgent: userAgent,
          cookieHeader: webComicCookieHeader(
            imageUrl: Uri.parse(images[index].url),
            pageUrl: pageUrl,
            cookies: cookies,
          ),
        ),
      ),
  ];
}

/// 广告判定取候选页的并发数：与在线阅读直读并发（`kOnlineMangaPageConcurrency`）
/// 同档，不对同一图床多开连接。
const int kWebComicAdProbeConcurrency = 3;

/// 预取字节最多留几章，见 [WebComicLibraryAdapter] 的 `_prefetched`。
const int kWebComicPrefetchedChapterLimit = 2;

/// 单张漫画页 / 封面的体积上限：远超任何真实漫画页，挡住恶意站点的无限流把内存撑爆。
const int kWebComicImageMaxBytes = 40 * 1024 * 1024;

/// 生产取图。图片 URL、Referer 都来自网页扫描结果（不可信数据），所以：重定向手动跟、
/// 每一跳只许 http(s) 且过本机判据（与网页小说取图同一把 [isLnReaderBlockedHost]）；
/// Cookie 只随第一跳发往扫描时的站点，不跟着跳转带去别处；响应体按
/// [kWebComicImageMaxBytes] 截断报错，整段读取有超时。
Future<Uint8List> webComicHttpGet(Uri url, Map<String, String> headers) async {
  final HttpClient client = createAppHttpClient();
  // 名字层判据挡不住解析到本机的外部域名（*.nip.io / DNS rebinding）：建连接时按解析后的
  // 地址再判一次。
  guardLnReaderConnections(client);
  try {
    Uri uri = url;
    late HttpClientResponse response;
    for (int hop = 0; ; hop++) {
      if ((uri.scheme != 'http' && uri.scheme != 'https') ||
          isLnReaderBlockedHost(uri.host)) {
        throw HttpException('Refusing to fetch this address', uri: uri);
      }
      final HttpClientRequest request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 30));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'image/*,*/*;q=0.8');
      headers.forEach((String name, String value) {
        if (hop > 0 && name.toLowerCase() == 'cookie') return;
        request.headers.set(name, value);
      });
      response = await request.close().timeout(const Duration(seconds: 60));
      final String? location = response.headers.value(
        HttpHeaders.locationHeader,
      );
      if (!response.isRedirect || location == null) break;
      await response.drain<void>();
      if (hop >= 5) throw HttpException('Too many redirects', uri: uri);
      uri = uri.resolve(location);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>();
      throw HttpException('HTTP ${response.statusCode}', uri: uri);
    }
    final BytesBuilder builder = BytesBuilder(copy: false);
    await for (final List<int> chunk in response.timeout(
      const Duration(seconds: 60),
    )) {
      builder.add(chunk);
      if (builder.length > kWebComicImageMaxBytes) {
        throw HttpException('Image is too large', uri: uri);
      }
    }
    final Uint8List bytes = builder.takeBytes();
    if (!looksLikeWebComicImage(bytes)) {
      // 防盗链 / 验证页返回的是 HTML，交给阅读器只会是一张坏图。
      throw HttpException('Response is not an image', uri: uri);
    }
    return bytes;
  } finally {
    client.close(force: true);
  }
}

/// 按魔数认 JPEG / PNG / GIF / WebP / AVIF / BMP。
bool looksLikeWebComicImage(Uint8List bytes) {
  if (bytes.length < 12) return false;
  bool starts(List<int> magic, [int offset = 0]) {
    for (int i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  return starts(<int>[0xFF, 0xD8, 0xFF]) ||
      starts(<int>[0x89, 0x50, 0x4E, 0x47]) ||
      starts(<int>[0x47, 0x49, 0x46, 0x38]) ||
      (starts(<int>[0x52, 0x49, 0x46, 0x46]) &&
          starts(<int>[0x57, 0x45, 0x42, 0x50], 8)) ||
      starts(<int>[0x66, 0x74, 0x79, 0x70], 4) ||
      starts(<int>[0x42, 0x4D]);
}
