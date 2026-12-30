import 'dart:typed_data';

import 'package:flutter/widgets.dart' show BuildContext;

import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_unavailable.dart';

// 不可用错误与 Cloudflare 判型定义在无 UI 依赖的文件里（全源搜索 runner 等非 widget
// 层直接 import 那份）；这里转出，存量调用方不用改 import。
export 'package:fushi/src/media/manga/library/online_manga_unavailable.dart';

/// 页引用已随运行时进程失效（桌面 sidecar 重启，BUG-4917）。
///
/// 不是「这一页取失败」：同一章重新 [OnlineMangaRuntimeAdapter.resolveChapterPages]
/// 换一份引用就能取。只由 [OnlineMangaRuntimeAdapter.fetchChapterPage] 抛，
/// [OnlineMangaChapterPageRefs] 接住它重解析页表。
class OnlineMangaPageRefExpired implements Exception {
  const OnlineMangaPageRefExpired(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'OnlineMangaPageRefExpired: $message';
}

/// 一章的页表，运行时重启后就地换新引用（BUG-4917）。
///
/// 在线直读会话（`OnlineMangaReaderSession`）按页序取页，页数与每页的身份串
/// （面板 / OCR 缓存键）在开会话时就定了；这里只持有可以换的那部分——取页引用。
/// 取页撞上 [OnlineMangaPageRefExpired] 时重解析一次页表：新表与旧表**逐页**是
/// 同一份（[sameSourcePages]：页数相同、每页源端身份 [OnlineMangaPageRef.pageKey]
/// 都在且相等）才整份换新、用新引用再取这一页；否则源端章节已不是开会话时那一份
/// （页数变了，或同页数换了 / 重排了页，audit-035），按失败处理
/// （[OnlineMangaUnavailable]，之后的取页都直接报这个错，不再反复重解析）——
/// 接着取只会把两版页图混进同一章。并发撞上失效的取页共用同一次重解析。
class OnlineMangaChapterPageRefs {
  OnlineMangaChapterPageRefs({
    required this.adapter,
    required this.entry,
    required this.chapter,
    required List<OnlineMangaPageRef> pages,
  }) : _pages = List<OnlineMangaPageRef>.unmodifiable(pages);

  final OnlineMangaRuntimeAdapter adapter;
  final OnlineMangaLibraryEntry entry;
  final OnlineMangaChapter chapter;

  List<OnlineMangaPageRef> _pages;
  Future<List<OnlineMangaPageRef>>? _reresolving;
  OnlineMangaUnavailable? _mismatch;

  /// 页数（开会话时定，之后不变）。
  int get length => _pages.length;

  /// 重解析后发现源端页表已变（页数或某页身份）：这份页表再也取不到页，持有者
  /// （缓存页表的互联 host、下载服务）要丢掉它，按新页表重开。
  bool get pageTableChanged => _mismatch != null;

  /// 当前有效的第 [index] 页引用（取消在飞请求要对得上当前引用）。
  OnlineMangaPageRef operator [](int index) => _pages[index];

  /// 取第 [index] 页字节；引用随运行时失效时重解析页表后再取一次。
  Future<Uint8List> fetch(int index) async {
    final List<OnlineMangaPageRef> used = _pages;
    try {
      return await adapter.fetchChapterPage(used[index]);
    } on OnlineMangaPageRefExpired {
      final List<OnlineMangaPageRef> fresh = await _refreshAfterExpiry(used);
      return adapter.fetchChapterPage(fresh[index]);
    }
  }

  Future<List<OnlineMangaPageRef>> _refreshAfterExpiry(
    List<OnlineMangaPageRef> expired,
  ) {
    final OnlineMangaUnavailable? mismatch = _mismatch;
    if (mismatch != null) {
      return Future<List<OnlineMangaPageRef>>.error(mismatch);
    }
    // 别的取页已经换过新表：直接用新表，不再解析一次。
    if (!identical(expired, _pages)) {
      return Future<List<OnlineMangaPageRef>>.value(_pages);
    }
    return _reresolving ??= _reresolve().whenComplete(() {
      _reresolving = null;
    });
  }

  Future<List<OnlineMangaPageRef>> _reresolve() async {
    final List<OnlineMangaPageRef> fresh = await adapter.resolveChapterPages(
      entry: entry,
      chapter: chapter,
    );
    if (!sameSourcePages(_pages, fresh)) {
      final OnlineMangaUnavailable mismatch = OnlineMangaUnavailable(
        OnlineMangaUnavailableReason.runtimeFailure,
        fresh.length != _pages.length
            ? 'The chapter now has ${fresh.length} pages instead of '
                  '${_pages.length} after the runtime restarted'
            : 'The chapter pages changed at the source after the runtime '
                  'restarted',
        stage: 'pages',
      );
      _mismatch = mismatch;
      throw mismatch;
    }
    _pages = List<OnlineMangaPageRef>.unmodifiable(fresh);
    return _pages;
  }

  /// [a] 与 [b] 是否源端同一份页表：页数相同，且逐页 [OnlineMangaPageRef.pageKey]
  /// 都非 null 且相等。认不出身份（null）的页一律当作「可能变了」——宁可让持有者
  /// 重开，也不把两版页图拼成一章。
  static bool sameSourcePages(
    List<OnlineMangaPageRef> a,
    List<OnlineMangaPageRef> b,
  ) {
    if (a.length != b.length) return false;
    for (int index = 0; index < a.length; index++) {
      final String? key = a[index].pageKey;
      if (key == null || key != b[index].pageKey) return false;
    }
    return true;
  }
}

/// 一次刷新拉回来的作品 + 章节。
class OnlineMangaRefreshResult {
  const OnlineMangaRefreshResult({
    required this.series,
    required this.chapters,
  });

  final OnlineMangaSeries series;
  final List<OnlineMangaChapter> chapters;
}

/// 一章页表里的一页：各运行时自己的取图引用 + 页序。
///
/// 每个适配器只认自己在 [OnlineMangaRuntimeAdapter.resolveChapterPages] 里造的子类；
/// 下载服务只按 [index] 命名落盘文件，不看里面是什么。
abstract class OnlineMangaPageRef {
  const OnlineMangaPageRef({required this.index});

  /// 0-based 页序（落盘名 `page-000001` 由它 +1 得出）。
  final int index;

  /// Original provider URL, used only to match optional OCR sidecars.
  String? get sourceUrl => null;

  /// 源端稳定页身份（audit-035）：同一个值 = 源端同一页图，**不随**运行时进程、
  /// 取图令牌、代理端口变。下载续跑按它认磁盘上已落地的页还算不算数、页表重排后
  /// 落到了哪一页；重解析页表时按它判源端章节有没有换页。
  ///
  /// null = 这个运行时给不出（旧宿主 / 对端没报）：续跑不复用这页、重解析一律
  /// 当作已变。不要拿取图地址凑——桌面 sidecar 的代理地址每次重启都变、带令牌的
  /// CDN 地址会轮换，凑出来的身份要么天天误判重下，要么认错页。
  String? get pageKey;
}

/// 裸 http(s) 页：源补丁（quirk）产出的签名 URL（BUG-2514），以及网页漫画
/// （[OnlineMangaRuntimeKind.web]）扫出来的图。
///
/// 与扩展页引用的区别是**不经**扩展的 OkHttp——这些页根本不是扩展
/// 解析出来的，扩展对它们一无所知。
class HttpMangaPageRef extends OnlineMangaPageRef {
  const HttpMangaPageRef({
    required super.index,
    required this.url,
    required this.referer,
    this.headers = const <String, String>{},
  });

  final String url;

  /// 源站 baseUrl（不带尾斜杠），作为 Referer。空串 = 不带 Referer。
  final String referer;

  /// 额外请求头（网页漫画：同站 Cookie、扫图 WebView 的 User-Agent、站点规则
  /// 要求的头）。quirk 页不用，恒为空。
  final Map<String, String> headers;

  @override
  String? get sourceUrl => url;

  /// 页图地址本身（网页漫画扫出来的图、quirk 产出的签名地址）。签名会轮换的源
  /// 续跑时按变了处理、重取，宁慢不错。
  @override
  String? get pageKey => url;
}

/// 互联对端：`bookKey` + 页序即是端点路径段。
class InterconnectMangaPageRef extends OnlineMangaPageRef {
  const InterconnectMangaPageRef({
    required super.index,
    required this.bookKey,
    required this.remoteIndex,
    this.chapterDigest,
    this.remotePageKey,
  });

  final String bookKey;

  /// 对端页表报的这一页身份（`RemoteMangaPageInfo.key`，原样）；旧对端不报 = null。
  /// 取页时把它的摘要带给对端核对（HBK-AUDIT-205）。
  final String? remotePageKey;

  /// [remotePageKey] 前缀上 host 侧 bookKey + 章摘要：同一个源端身份在不同的书 /
  /// 章里不是同一页。
  @override
  String? get pageKey => switch (remotePageKey) {
    final String key => '$bookKey\u0000${chapterDigest ?? ''}\u0000$key',
    null => null,
  };

  /// 对端页表里的 `index`（通常与 [index] 相同，但以对端报的为准）。
  final int remoteIndex;

  /// 章节式在线漫画的章目录摘要（BUG-2474）；null = 单卷本地漫画，页走
  /// `/pages/<i>`，非 null 走 `/chapters/<digest>/pages/<i>`。
  final String? chapterDigest;
}

/// Kavita 服务器：服务器配置 id + Kavita chapterId + 页序（0 起）。
///
/// **不带**图片 URL：Kavita 的 `/api/Reader/image` 认 `apiKey` 查询参数，URL 本身
/// 就是长期凭据，所以 [sourceUrl] 恒 null（它会被写进下载 sidecar），取图时再经
/// 服务器配置现拼。
class KavitaMangaPageRef extends OnlineMangaPageRef {
  const KavitaMangaPageRef({
    required super.index,
    required this.serverConfigId,
    required this.chapterId,
    required this.page,
  });

  final String serverConfigId;
  final int chapterId;

  /// Kavita 侧页序（0 起，通常与 [index] 相同）。
  final int page;

  /// Kavita 的章 id 是服务器侧稳定身份，章内页序由服务器按文件定。
  @override
  String get pageKey =>
      'kavita\u0000$serverConfigId\u0000$chapterId\u0000$page';

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'serverConfigId': serverConfigId,
    'chapterId': chapterId,
    'page': page,
  };

  static KavitaMangaPageRef? fromJson(Map<String, Object?> json) {
    final int? index = (json['index'] as num?)?.toInt();
    final int? chapterId = (json['chapterId'] as num?)?.toInt();
    final int? page = (json['page'] as num?)?.toInt();
    final String serverConfigId = json['serverConfigId']?.toString() ?? '';
    if (index == null ||
        chapterId == null ||
        page == null ||
        serverConfigId.isEmpty) {
      return null;
    }
    return KavitaMangaPageRef(
      index: index,
      serverConfigId: serverConfigId,
      chapterId: chapterId,
      page: page,
    );
  }
}

/// 把「某个在线漫画运行时」收成书架侧需要的几件事。
///
/// 书架、作品页、下载服务和阅读器只跟这个契约打交道，因此加第三个运行时不需要
/// 再动它们任何一行——这正是 v88 前 Aidoku 进不了书架的原因：那时的
/// `MihonLibraryService` 直接把 `MihonManager` 焊死在签名里。
///
/// 取页是**两段式**（设计稿 2026-09-12 §3）：先 [resolveChapterPages] 拿页表，再逐页
/// [fetchChapterPage] 取字节。两个消费者共用这一对方法：下载服务（落章目录）与
/// 阅读器的在线直读会话 `OnlineMangaReaderSession`（2026-09-26 起，临时缓存）。
abstract interface class OnlineMangaRuntimeAdapter {
  OnlineMangaRuntimeKind get kind;

  /// 本平台是否可能有这个运行时。返回 false 时上层不再尝试任何网络调用。
  bool get isSupportedOnThisPlatform;

  /// 源的展示名（作品页副标题）。解析不到返回 null，让 UI 回退到包名。
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry);

  /// 重新拉作品详情 + 章节列表。
  Future<OnlineMangaRefreshResult> refresh(OnlineMangaLibraryEntry entry);

  /// 解析一章的页表（按页序）。空章节视为失败，由实现抛 [OnlineMangaUnavailable]。
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  });

  /// 取一页字节。只接受本运行时自己在 [resolveChapterPages] 里造的引用。
  ///
  /// 引用随运行时进程失效（桌面 sidecar 重启）时抛 [OnlineMangaPageRefExpired]：
  /// 长期持有页表的调用方经 [OnlineMangaChapterPageRefs] 取页，由它重解析换新引用。
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page);

  /// 取封面字节（入库时落盘一份，之后书架离线可见）。
  Future<List<int>> fetchCover(OnlineMangaLibraryEntry entry, String url);
}

/// Optional OCR sidecar capability. Sources that do not implement this are
/// never queried for sidecars.
abstract interface class MangaOcrSidecarProvider {
  Future<String?> fetchChapterOcrSidecar({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  });
}

/// 能取消在飞取页请求的适配器（在线直读换章 / 关阅读器时释放运行时取图通道）。
///
/// 独立于 [OnlineMangaRuntimeAdapter]：只有经可取消运行时取页的实现才有意义，
/// 调用方用 `is OnlineMangaPageCancellable` 判能力。
abstract interface class OnlineMangaPageCancellable {
  /// 尽力取消 [pages] 仍在飞的 [OnlineMangaRuntimeAdapter.fetchChapterPage]。
  Future<void> cancelChapterPages(Iterable<OnlineMangaPageRef> pages);
}

/// 能解 Cloudflare 挑战的适配器：作品页、封面失败位与下载中心的失败任务行都经它判
/// 「给不给验证按钮」、弹验证页。
///
/// 任务行只留下了失败的异常，没有作品页手上那个宿主，所以这是适配器的能力而不是某个
/// 运行时类型。
abstract interface class OnlineMangaChallengeSolver {
  /// 解题用的运行时身份：同站的多条失败任务按它判是不是同一个（一次验证对它们同样有效）。
  Object get challengeRuntime;

  /// [error] 里有没有本适配器能解的挑战。
  bool canSolveChallenge(Object? error);

  /// 弹验证页解 [error] 里的挑战（总是由用户点按钮触发）。true = 解完；false = 没有可解的
  /// 挑战，或用户关掉了验证页；其余失败照抛给调用方展示。
  Future<bool> solveChallenge(Object? error);
}

/// 在 app 内登录源站所需的一切（[runtime] 由给出目标的适配器自己认）。
typedef OnlineMangaLoginTarget = ({
  Object runtime,
  String sourceName,
  String baseUrl,
});

/// 有「在 app 内登录源站」流程的适配器（BUG-2479）。
///
/// 独立于 [OnlineMangaRuntimeAdapter]：Aidoku / 互联对端没有这条流程，作品页
/// 用 `is OnlineMangaLoginCapable` 判有没有，与运行时那边的 cookie 能力接口同一
/// 套写法。
abstract interface class OnlineMangaLoginCapable {
  /// 该条目所属源的登录目标；源没登记 / 运行时不接受浏览器登录 / baseUrl 解析
  /// 不出 host 时返回 null。
  OnlineMangaLoginTarget? loginTarget(OnlineMangaLibraryEntry entry);

  /// 「登录能不能解开这一章」：能就返回登录目标，否则 null。锁章弹窗按它决定
  /// 给不给「登录」按钮——源整体能登录不等于每一章登录后都能读（BUG-2514：
  /// quirk 章匿名请求，登录了也拿不到付费正文，给按钮就是假承诺）。
  OnlineMangaLoginTarget? loginTargetForChapter(
    OnlineMangaLibraryEntry entry,
    OnlineMangaChapter chapter,
  );

  /// 打开 [target] 的登录页；true = 登录态已保存。
  Future<bool> logIn(BuildContext context, OnlineMangaLoginTarget target);
}

/// 有「作品在源站的网页」的适配器：作品页 AppBar 的「在网站打开」入口用
/// `is OnlineMangaWebUrlCapable` 判有没有（本地卷 / 互联对端没有）。
abstract interface class OnlineMangaWebUrlCapable {
  /// 该条目在源站的网页地址；源没登记、扩展没给出地址且 baseUrl 也拼不出时
  /// 返回 null（按钮照常显示，点了给「该源没有网页」提示，不做静态判定——
  /// 地址要真问扩展才知道）。
  Future<Uri?> webUrl(OnlineMangaLibraryEntry entry);
}

/// 可选能力：拿同一部作品去别的已启用源里搜（作品页「换个来源」）。
abstract interface class OnlineMangaSourceSearchCapable {
  /// 除了当前源还有没有别的源可搜；没有就不出入口。
  bool hasOtherSources(OnlineMangaLibraryEntry entry);

  /// 打开全部来源的搜索页，词预填成 [title]。
  Future<void> searchOtherSources(BuildContext context, String title);
}

/// 同一扩展下另一种语言的已启用源（BUG-2510）。
class OnlineMangaSiblingSource {
  const OnlineMangaSiblingSource({
    required this.sourceId,
    required this.name,
    required this.language,
  });

  final String sourceId;
  final String name;
  final String language;
}

/// 「这个源按语言取章」的说明：当前源的语言 + 同扩展下其它语言的源。
class OnlineMangaSourceLanguageScope {
  const OnlineMangaSourceLanguageScope({
    required this.language,
    required this.siblings,
  });

  final String language;
  final List<OnlineMangaSiblingSource> siblings;
}

/// 章节列表按源语言过滤的适配器（BUG-2510）。
///
/// Mihon 的多语言扩展（MangaDex 之类）一语言一个源，日文源在一部只有译版的作品
/// 上合法地返回 0 话。作品页空态要能说清「不是加载失败、是这个源只取这一种
/// 语言」并给出同扩展其它语言源的出路。Aidoku 的语言是源内设置、app 侧不掌握，
/// 互联对端没有语言概念，两者不实现——作品页用 `is` 判，没有就沿用旧空态文案。
abstract interface class OnlineMangaLanguageScoped {
  /// 该条目所属源的语言范围；源没登记 / 语言为空或 `all`（不按语言取章）时
  /// 返回 null。
  OnlineMangaSourceLanguageScope? languageScope(OnlineMangaLibraryEntry entry);

  /// 同一部作品换到 [sibling] 源：返回能拉它的 adapter 与对应的 seed。
  /// 章节留空，由作品页进页后自己拉。前提是同扩展的各语言源共用同一套作品
  /// URL（MangaDex / MangaPlus / Webtoons 都如此）；一个扩展打包多个不同站点
  /// 的情况不成立，那类扩展的源语言通常也是 `all`，不会走到这里。
  /// 源缺失 / 扩展被禁用抛 [OnlineMangaUnavailable]。
  Future<({OnlineMangaRuntimeAdapter adapter, OnlineMangaLibraryEntry seed})>
  siblingOf(OnlineMangaLibraryEntry entry, OnlineMangaSiblingSource sibling);
}

// ── Aidoku（已移除，只剩旧书架条目） ─────────────────────────────────────

/// 旧版本留下的 Aidoku 书架条目的适配器。
///
/// Aidoku 宿主已整体移除，本仓不再有任何能执行 Aidoku 源的代码；但用户库里可能
/// 还留着 `runtime: aidoku` 的书架条目（描述符 wire 值冻结，见
/// [OnlineMangaRuntimeKind.aidoku]）。这些条目必须能照常列出、打开作品页、读已
/// 下载到本地的章节、被删除，所以分派仍要有一个适配器——它对一切网络操作都如实
/// 回报「本平台不可用」，作品页据此显示不可用提示，而不是崩在找不到运行时上。
class LegacyAidokuLibraryAdapter implements OnlineMangaRuntimeAdapter {
  const LegacyAidokuLibraryAdapter();

  static const OnlineMangaUnavailable _removed = OnlineMangaUnavailable(
    OnlineMangaUnavailableReason.platformUnsupported,
    'The Aidoku runtime has been removed from Fushi',
  );

  @override
  OnlineMangaRuntimeKind get kind => OnlineMangaRuntimeKind.aidoku;

  @override
  bool get isSupportedOnThisPlatform => false;

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async => null;

  @override
  Future<OnlineMangaRefreshResult> refresh(OnlineMangaLibraryEntry entry) =>
      Future<OnlineMangaRefreshResult>.error(_removed);

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) => Future<List<OnlineMangaPageRef>>.error(_removed);

  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) =>
      Future<Uint8List>.error(_removed);

  @override
  Future<List<int>> fetchCover(OnlineMangaLibraryEntry entry, String url) =>
      Future<List<int>>.error(_removed);
}
