import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/media/manga/mihon/manga_cover_failure.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_action.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_solver.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cover_cache.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/media/video/anime_source_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/online/host/online_source_attention.dart';
import 'package:fushi/src/media/online/online_source_browse_page.dart';
import 'package:fushi/src/media/online/online_source_filters.dart';
import 'package:fushi/src/media/manga/library/online_manga_unavailable.dart'
    show isMihonCloudflareError;
import 'package:fushi/src/media/manga/mihon/mihon_preferences_dialog.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_group.dart'
    show mihonSourceKey;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/media/video/online/anime_source_detail_page.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/media/manga/mihon/mihon_library_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_login.dart';

/// 浏览页要浏览的那「一个源」从哪来。
///
/// 两个变体的差别只在**上下文怎么拿到**和**能不能落库**，网格、搜索、分页、
/// 封面代理全部同一套代码——所以这里用 sealed 穷尽，而不是给页面塞一堆可空参数
/// 再靠「恰有一个非空」的隐式约定分流。
sealed class MihonBrowseTarget {
  const MihonBrowseTarget();
}

/// 已安装并登记入库的源：上下文和用户偏好都从库里读，可以进详情、可以入库。
class MihonInstalledTarget extends MihonBrowseTarget {
  const MihonInstalledTarget(this.row);

  final MangaOnlineSourceRow row;
}

/// 试用预览里的源：上下文来自 staged 会话，库里根本没有这个扩展。
///
/// 因此**只读**——不能进详情页。详情页会走 `MihonLibraryService.add()` 把书写进
/// 书架，而那要求扩展和源都已在库里登记；对一个随时可能被放弃的预览来说，那会
/// 留下指向不存在扩展的孤儿行。预览的目的是「看看这个源有没有我要的漫画」，
/// 网格 + 搜索 + 封面已经够判断，真要读就先装。
class MihonPreviewTarget extends MihonBrowseTarget {
  const MihonPreviewTarget({required this.session, required this.source});

  final MihonPreviewSession session;
  final MihonSource source;
}

/// [rows] 各自的目录，给搜全部来源用：所有来源共用一个封面并发闸门。
List<MihonSourceCatalog> mihonSearchCatalogs(
  MihonManager manager,
  List<MangaOnlineSourceRow> rows,
) {
  final MihonSourceImageLoadQueue queue = MihonSourceImageLoadQueue(
    maxConcurrent: 4,
  );
  return <MihonSourceCatalog>[
    for (final MangaOnlineSourceRow row in rows)
      MihonSourceCatalog(
        manager: manager,
        target: MihonInstalledTarget(row),
        imageLoadQueue: queue,
      ),
  ];
}

class MihonSourceBrowsePage extends StatefulWidget {
  const MihonSourceBrowsePage({
    required this.manager,
    required this.target,
    super.key,
    this.footer,
  });

  final MihonManager manager;
  final MihonBrowseTarget target;

  /// 钉在正文底部的操作条。预览用它放「放弃 / 信任并安装」。
  ///
  /// BUG-2440：scaffold 的 body 不再扣底部安全区，所以这条动作条贴的是屏幕真正的
  /// 最底边。**底部安全区由 footer 自己套 SafeArea 补**（`_PreviewFooter` 就是这么
  /// 做的：`ColoredBox` 包在 `SafeArea` 外，让手势条那一段也上底色）——这里不代劳，
  /// 在外面补会把那一段留成页面底色的空条。
  final Widget? footer;

  @override
  State<MihonSourceBrowsePage> createState() => _MihonSourceBrowsePageState();
}

class _MihonSourceBrowsePageState extends State<MihonSourceBrowsePage> {
  late final MihonSourceCatalog _catalog = MihonSourceCatalog(
    manager: widget.manager,
    target: widget.target,
  );

  @override
  Widget build(BuildContext context) =>
      OnlineSourceBrowsePage<MihonCatalogueEntry>(
        catalog: _catalog,
        footer: widget.footer,
      );
}

/// Mihon（漫画 + 视频扩展）在共用源浏览页里的差异：热门 / 最新两个列表、筛选只作用在
/// 搜索上、封面经扩展 imageProxy 取（共享 4 并发闸门）、按条目类型进漫画 / 视频作品页。
class MihonSourceCatalog extends OnlineSourceCatalog<MihonCatalogueEntry> {
  MihonSourceCatalog({
    required this.manager,
    required this.target,
    MihonSourceImageLoadQueue? imageLoadQueue,
  }) : _imageLoadQueue =
           imageLoadQueue ?? MihonSourceImageLoadQueue(maxConcurrent: 4),
       session = MihonSourceSession(
         manager: manager,
         resolveContext: () async => switch (target) {
           MihonInstalledTarget(:final MangaOnlineSourceRow row) =>
             await manager.contextForSource(row),
           MihonPreviewTarget(
             :final MihonPreviewSession session,
             :final MihonSource source,
           ) =>
             session.contextFor(source),
         },
       );

  final MihonManager manager;
  final MihonBrowseTarget target;

  @override
  final MihonSourceSession session;

  /// 封面并发闸门；搜全部来源时所有来源共用一个。
  final MihonSourceImageLoadQueue _imageLoadQueue;

  @override
  String get title => switch (target) {
    MihonInstalledTarget(:final MangaOnlineSourceRow row) => row.name,
    MihonPreviewTarget(:final MihonSource source) => source.name,
  };

  /// 源站地址：取自浏览目标本身，[prepare] 失败（拿不到上下文）时也有。
  String get _baseUrl => switch (target) {
    MihonInstalledTarget(:final MangaOnlineSourceRow row) => row.baseUrl,
    MihonPreviewTarget(:final MihonSource source) => source.baseUrl,
  };

  @override
  String get searchHint => t.online_source_search_in(name: title);

  @override
  String get keyPrefix => 'mihon_browse';

  /// 源给的默认筛选（「重置」回到它）；[prepare] 之后有效。
  List<MihonFilter> _defaultFilters = const <MihonFilter>[];

  @override
  Future<void> prepare() async {
    await super.prepare();
    _defaultFilters = session.filters;
  }

  @override
  OnlineFilterDraft createFilterDraft() =>
      MihonFilterDraft(session: session, defaults: _defaultFilters);

  @override
  String get language => switch (target) {
    MihonInstalledTarget(:final MangaOnlineSourceRow row) => row.language,
    MihonPreviewTarget(:final MihonSource source) => source.language,
  };

  @override
  String get sourceKey => switch (target) {
    MihonInstalledTarget(:final MangaOnlineSourceRow row) => mihonSourceKey(
      row,
    ),
    MihonPreviewTarget() => '',
  };

  @override
  OnlineSourceAttentionBoard? get attentionBoard => switch (target) {
    MihonInstalledTarget() => manager.attention,
    MihonPreviewTarget() => null,
  };

  @override
  OnlineSourceAttention? attentionOf(Object? error) {
    if (error == null) return null;
    if (canSolveMihonCloudflare(runtime: manager.runtime, error: error)) {
      return OnlineSourceAttention(
        OnlineSourceAttentionKind.verify,
        error: error,
      );
    }
    if (isOnlineSourceLoginError(error) && login != null) {
      return OnlineSourceAttention(
        OnlineSourceAttentionKind.login,
        error: error,
      );
    }
    return null;
  }

  @override
  Future<bool> resolveAttention(
    BuildContext context,
    OnlineSourceAttention attention,
  ) => switch (attention.kind) {
    OnlineSourceAttentionKind.verify => solveMihonCloudflare(
      runtime: manager.runtime,
      error: attention.error,
    ),
    OnlineSourceAttentionKind.login =>
      login?.call(context) ?? Future<bool>.value(false),
  };

  /// 挑战被包在运行时异常里、本机又解不了时，也要说清是被站点保护拦下的。
  @override
  String describeError(Object error) => isMihonCloudflareError(error)
      ? t.manga_source_cloudflare_blocked
      : super.describeError(error);

  @override
  Uri? get website {
    final Uri? url = Uri.tryParse(_baseUrl.trim());
    return url != null &&
            url.host.isNotEmpty &&
            (url.scheme == 'http' || url.scheme == 'https')
        ? url
        : null;
  }

  @override
  Future<bool> Function(BuildContext context)? get login =>
      mihonLoginTarget(runtime: manager.runtime, baseUrl: _baseUrl) == null
      ? null
      : _login;

  Future<bool> _login(BuildContext context) async {
    final bool saved = await openMihonWebLogin(
      context,
      runtime: manager.runtime,
      sourceName: title,
      baseUrl: _baseUrl,
    );
    if (saved) FushiToast.show(msg: t.mihon_source_login_saved);
    return saved;
  }

  @override
  void Function(BuildContext context)? get openSettings => switch (target) {
    MihonInstalledTarget(:final MangaOnlineSourceRow row) =>
      (BuildContext context) =>
          showMihonSourcePreferences(context, manager: manager, source: row),
    MihonPreviewTarget() => null,
  };

  /// 漫画源 = 光面书皮（与漫画书架同材质）；Aniyomi 视频源 = 光面海报（与视频库
  /// 同材质）。
  @override
  ShelfCoverMaterial get coverMaterial => switch (manager.kind) {
    MihonMediaKind.manga => ShelfCoverMaterial.glossyBook,
    MihonMediaKind.anime => ShelfCoverMaterial.glossyPoster,
  };

  @override
  Widget buildCover(BuildContext context, MihonCatalogueEntry item) =>
      MihonSourceImage(
        runtime: manager.runtime,
        cache: manager.coverCache,
        context: session.context,
        url: item.coverUrl,
        loadQueue: _imageLoadQueue,
      );

  /// 预览态只读：封面不可点，也没有详情页可去。
  @override
  void Function(BuildContext, MihonCatalogueEntry)? get openDetail =>
      target is MihonPreviewTarget ? null : _openDetails;

  void _openDetails(BuildContext context, MihonCatalogueEntry entry) {
    final MihonSourceContext sourceContext = session.context;
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (BuildContext context) => switch (entry) {
          MihonManga() => MihonMangaDetailPage(
            manager: manager,
            sourceContext: sourceContext,
            manga: entry,
          ),
          MihonAnime() => AnimeSourceDetailPage(
            manager: manager,
            sourceContext: sourceContext,
            anime: entry,
          ),
          _ => throw StateError('Unknown catalogue entry ${entry.runtimeType}'),
        },
      ),
    );
  }

  @override
  Widget buildVerifyAction(
    BuildContext context, {
    required Object? error,
    required Future<void> Function() onVerified,
  }) => Wrap(
    spacing: 8,
    runSpacing: 8,
    // 只放真要显示的按钮：零尺寸子项照样占 spacing，会把登录按钮挤偏。
    children: <Widget>[
      if (MihonCloudflareAction.shows(runtime: manager.runtime, error: error))
        MihonCloudflareAction(
          runtime: manager.runtime,
          error: error,
          onVerified: onVerified,
        ),
      // 真出错了才给登录（本页 verifyOnEmpty 为 false，空结果不走这里）；漫画与
      // 视频源共用这一页。
      if (error != null &&
          mihonLoginTarget(runtime: manager.runtime, baseUrl: _baseUrl) != null)
        MihonLoginAction(
          runtime: manager.runtime,
          sourceName: title,
          baseUrl: _baseUrl,
          onLoggedIn: onVerified,
        ),
    ],
  );
}

/// 源浏览里的作品页入口。
///
/// v88 前这里是一整个独立详情页：自己拉详情、拉章节、写书架、渲染章节列表、
/// 选章开读——和作品页逐条重复，而且**只**服务源浏览这一条路径。书架够不着它，
/// 正是「加入书架后只能看第一章」的成因之一。
///
/// 现在它只负责把 Mihon 的源上下文翻译成运行时无关的 seed，页面本体交给
/// [MangaSeriesPage]：两条入口从此共用同一套章节列表、已读标记和进度。
class MihonMangaDetailPage extends StatelessWidget {
  const MihonMangaDetailPage({
    required this.manager,
    required this.sourceContext,
    required this.manga,
    super.key,
    this.openExternal,
  });

  final MihonManager manager;
  final MihonSourceContext sourceContext;
  final MihonManga manga;

  /// 测试缝：透传给作品页的「在网站打开」。
  final Future<void> Function(Uri url)? openExternal;

  @override
  Widget build(BuildContext context) => MangaSeriesPage(
    openExternal: openExternal,
    target: SourceMangaSeriesTarget(
      // 上下文已经解析好（网格就是用它拉出来的）：直接交给适配器，别让作品页
      // 再从 manager 现解析一次——预览态（试用未安装的扩展）根本没有库行，
      // 现解析必然失败。
      adapter: MihonLibraryAdapter(manager, presetContext: sourceContext),
      service: mihonOnlineLibraryService(manager),
      seed: OnlineMangaLibraryEntry(
        runtime: OnlineMangaRuntimeKind.mihon,
        extensionPackage: sourceContext.extension.packageName,
        sourceId: sourceContext.source.id,
        series: MihonLibraryAdapter.seriesOf(manga),
        // 网格上只有标题和封面；章节由作品页进页后自己拉。
        chapters: const <OnlineMangaChapter>[],
      ),
      sourceLabel: sourceContext.source.name,
      // 未入库时封面必须经扩展的 imageProxy 取（带鉴权头），不能裸 https。
      remoteCoverBuilder: (BuildContext context) => MihonSourceImage(
        runtime: manager.runtime,
        cache: manager.coverCache,
        context: sourceContext,
        url: manga.coverUrl,
      ),
    ),
  );
}

class MihonSourceImage extends StatefulWidget {
  const MihonSourceImage({
    required this.runtime,
    required this.cache,
    required this.context,
    required this.url,
    super.key,
    this.loadQueue,
  });

  final MihonHostRuntime runtime;
  final MihonCoverCache cache;
  final MihonSourceContext context;
  final String? url;

  /// 浏览网格共享同一队列，避免预览一次把所有可见/预取封面同时打到漫画源。
  /// 详情页只有单张封面，可以不传。
  final MihonSourceImageLoadQueue? loadQueue;

  @override
  State<MihonSourceImage> createState() => _MihonSourceImageState();
}

class _MihonSourceImageState extends State<MihonSourceImage> {
  Future<Uint8List>? _future;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(MihonSourceImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.context.source.id != widget.context.source.id) {
      _reload();
    }
  }

  void _reload() {
    final String? url = widget.url;
    final int generation = ++_generation;
    if (url == null || url.isEmpty) {
      _future = null;
      return;
    }
    final Future<Uint8List> future = _future = widget.cache.load(
      extensionPackage: widget.context.extension.packageName,
      sourceId: widget.context.source.id,
      url: url,
      // 只声明「本 widget 还要不要这张图」。是否真的取消由缓存层汇总所有订阅者
      // 决定：同一 key 的 in-flight 请求是共享的，不能被某一个 widget 的退场
      // 打成失败，否则同屏其它格子会一起显示破图。
      isActive: () => mounted && generation == _generation,
      fetch: (bool Function() stillWanted) {
        Future<Uint8List> fetchSource() {
          // 拿到并发名额后再复查：排队期间整批封面都滚走了就不必打漫画源。
          if (!stillWanted()) {
            return Future<Uint8List>.error(
              const MihonRuntimeException(
                'IMAGE_LOAD_CANCELLED',
                'The source image left the preview queue before it started',
              ),
            );
          }
          return widget.runtime.fetchSourceImage(
            widget.context.extension,
            widget.context.source,
            url,
            preferences: widget.context.preferences,
          );
        }

        return widget.loadQueue?.run<Uint8List>(fetchSource) ?? fetchSource();
      },
    );
    unawaited(_announce(future, generation));
  }

  /// 图到手后告诉作品详情页（取色、按原图比例摆封面）；失败由 [build] 显示。
  Future<void> _announce(Future<Uint8List> future, int generation) async {
    final Uint8List bytes;
    try {
      bytes = await future;
    } on Object {
      return;
    }
    if (mounted && generation == _generation) {
      WorkCoverLoaded(MemoryImage(bytes)).dispatch(context);
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Future<Uint8List>? future = _future;
    // 占位底走设计令牌（MD3 surfaceContainer / Apple 分组卡底），不再是浅色
    // 主题下也恒为深灰的硬编码 #303030。
    final Color placeholder = FushiDesignTokens.of(context).surfaces.group;
    if (future == null) return ColoredBox(color: placeholder);
    return FutureBuilder<Uint8List>(
      future: future,
      builder: (BuildContext context, AsyncSnapshot<Uint8List> snapshot) {
        if (snapshot.hasData) {
          return Image.memory(
            snapshot.data!,
            fit: BoxFit.cover,
            gaplessPlayback: true,
          );
        }
        if (snapshot.hasError) {
          // 缓存层的自动退避已经用尽（或错误本就不该自动重试）：这里给手动入口。
          return MangaCoverFailure(
            runtime: widget.runtime,
            error: snapshot.error,
            onRetry: () {
              if (mounted) setState(_reload);
            },
          );
        }
        return ColoredBox(
          color: placeholder,
          child: const Center(child: FushiLoadingView(compact: true)),
        );
      },
    );
  }
}

/// 封面在并发闸门里最多排多久（BUG-2450）。
///
/// 桌面封面单张首响应 / 空闲超时各 90s，4 并发 × 90s 串行排队时整页封面会一起
/// 转圈几分钟；排到 30s 还没轮上就直接落失败态（可点重试），把慢源的代价限制在
/// 它自己那几格上。
const Duration kMihonSourceImageQueueWaitTimeout = Duration(seconds: 30);

/// 排队超时的错误码；[isTransientMihonImageError] 明确不对它自动退避——队列
/// 本身已经等满了一档，再排一次只会把失败态往后推。
const String kMihonImageQueueTimeoutCode = 'IMAGE_QUEUE_TIMEOUT';

/// 漫画源封面的轻量共享并发闸门。
///
/// `GridView.builder` 虽然懒建，但仍会为当前视口和 cacheExtent 同时创建多张封面；
/// 没有这个闸门时，每个 [MihonSourceImage] 都会立刻发请求。队列只限制正在执行的
/// 缓存未命中网络任务；命中磁盘的封面不占用网络并发名额，图片仍由各自 widget
/// 独立解码与渲染。
class MihonSourceImageLoadQueue {
  MihonSourceImageLoadQueue({
    required this.maxConcurrent,
    this.waitTimeout = kMihonSourceImageQueueWaitTimeout,
  }) : assert(maxConcurrent > 0);

  final int maxConcurrent;

  /// 等待名额的上限；超时的等待者以 [kMihonImageQueueTimeoutCode] 失败。
  final Duration waitTimeout;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _active = 0;

  int get active => _active;
  int get pending => _waiters.length;

  Future<T> run<T>(Future<T> Function() operation) async {
    await _acquire();
    try {
      return await operation();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() async {
    if (_active < maxConcurrent) {
      _active++;
      return;
    }
    final Completer<void> waiter = Completer<void>();
    _waiters.addLast(waiter);
    // 超时判据是「还在等待队列里」：_release 一旦把名额交给它就从队列移走，
    // 定时器再响也只会空转，不会既拿了名额又报失败（那会把名额永久漏掉）。
    final Timer timer = Timer(waitTimeout, () {
      if (_waiters.remove(waiter)) {
        waiter.completeError(
          const MihonRuntimeException(
            kMihonImageQueueTimeoutCode,
            'The source image waited too long for a load slot',
          ),
        );
      }
    });
    try {
      await waiter.future;
    } finally {
      timer.cancel();
    }
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
      return;
    }
    _active--;
  }
}

/// Mihon 筛选定义（[MihonFilter] 树）的草稿：映射成通用字段，改动按下标写回同形的树。
///
/// 状态的形状由扩展桥约定，不能换：select = 下标，checkBox = bool，triState = 0 / 1 / 2
/// （忽略 / 包含 / 排除），sort = `{index, ascending}`。
class MihonFilterDraft extends OnlineFilterDraft {
  MihonFilterDraft({required this.session, required this.defaults})
    : _filters = List<MihonFilter>.of(session.filters);

  final MihonSourceSession session;
  final List<MihonFilter> defaults;
  List<MihonFilter> _filters;

  static MihonFilter _withState(MihonFilter filter, Object? state) =>
      MihonFilter(
        name: filter.name,
        kind: filter.kind,
        state: state,
        values: filter.values,
        children: filter.children,
      );

  static MihonFilter _withChildren(
    MihonFilter filter,
    List<MihonFilter> children,
  ) => MihonFilter(
    name: filter.name,
    kind: filter.kind,
    state: filter.state,
    values: filter.values,
    children: children,
  );

  @override
  void reset() {
    _filters = List<MihonFilter>.of(defaults);
    notifyListeners();
  }

  @override
  OnlineBrowseFilterTarget apply() {
    session.filters = List<MihonFilter>.unmodifiable(_filters);
    return session.filterTarget;
  }

  @override
  List<OnlineFilterField> get fields =>
      _map(_filters, 'f', (int index, MihonFilter next) {
        _filters = List<MihonFilter>.of(_filters)..[index] = next;
        notifyListeners();
      });

  static bool _isToggle(MihonFilter filter) =>
      filter.kind == MihonFilterKind.checkBox ||
      filter.kind == MihonFilterKind.triState;

  static OnlineFilterToggle _toggle(
    MihonFilter filter,
    String id,
    ValueChanged<MihonFilter> replace,
  ) {
    if (filter.kind == MihonFilterKind.checkBox) {
      final bool on = filter.state == true;
      return OnlineFilterToggle(
        id: id,
        label: filter.name,
        mark: on ? OnlineFilterMark.include : OnlineFilterMark.off,
        onTap: () => replace(_withState(filter, !on)),
      );
    }
    final int state = (filter.state as int? ?? 0).clamp(0, 2);
    return OnlineFilterToggle(
      id: id,
      label: filter.name,
      mark: OnlineFilterMark.values[state],
      onTap: () => replace(_withState(filter, (state + 1) % 3)),
    );
  }

  static List<OnlineFilterField> _map(
    List<MihonFilter> filters,
    String prefix,
    void Function(int index, MihonFilter next) replace,
  ) {
    final List<OnlineFilterField> out = <OnlineFilterField>[];
    for (int i = 0; i < filters.length; i++) {
      final MihonFilter filter = filters[i];
      final String id = '${prefix}_$i';
      void put(Object? state) => replace(i, _withState(filter, state));
      switch (filter.kind) {
        case MihonFilterKind.header:
          out.add(OnlineFilterHeading(filter.name));
        case MihonFilterKind.separator:
          out.add(const OnlineFilterDivider());
        case MihonFilterKind.checkBox:
          out.add(
            OnlineFilterSwitch(
              filter.name,
              id: id,
              value: filter.state == true,
              onChanged: put,
            ),
          );
        case MihonFilterKind.triState:
          out.add(
            OnlineFilterToggles(
              '',
              items: <OnlineFilterToggle>[
                _toggle(filter, id, (MihonFilter next) => replace(i, next)),
              ],
            ),
          );
        case MihonFilterKind.text:
          out.add(
            OnlineFilterText(
              filter.name,
              id: id,
              value: filter.state?.toString() ?? '',
              onChanged: put,
            ),
          );
        case MihonFilterKind.select when filter.values.isNotEmpty:
          out.add(
            OnlineFilterChoice(
              filter.name,
              id: id,
              options: filter.values,
              selected: (filter.state as int? ?? 0).clamp(
                0,
                filter.values.length - 1,
              ),
              onSelected: put,
            ),
          );
        case MihonFilterKind.sort when filter.values.isNotEmpty:
          final Map<Object?, Object?> state =
              filter.state is Map<Object?, Object?>
              ? filter.state! as Map<Object?, Object?>
              : const <Object?, Object?>{};
          out.add(
            OnlineFilterSort(
              filter.name,
              id: id,
              options: filter.values,
              index: ((state['index'] as num?)?.toInt() ?? 0).clamp(
                0,
                filter.values.length - 1,
              ),
              ascending: state['ascending'] != false,
              onChanged: (int index, bool ascending) => put(<String, Object?>{
                'index': index,
                'ascending': ascending,
              }),
            ),
          );
        case MihonFilterKind.group:
          void putChild(int index, MihonFilter next) => replace(
            i,
            _withChildren(
              filter,
              List<MihonFilter>.of(filter.children)..[index] = next,
            ),
          );
          out.add(
            filter.children.isNotEmpty && filter.children.every(_isToggle)
                ? OnlineFilterToggles(
                    filter.name,
                    items: <OnlineFilterToggle>[
                      for (int c = 0; c < filter.children.length; c++)
                        _toggle(
                          filter.children[c],
                          '${id}_$c',
                          (MihonFilter next) => putChild(c, next),
                        ),
                    ],
                  )
                : OnlineFilterGroup(
                    filter.name,
                    children: _map(filter.children, id, putChild),
                  ),
          );
        case MihonFilterKind.select ||
            MihonFilterKind.sort ||
            MihonFilterKind.unsupported:
          out.add(OnlineFilterUnsupported(filter.name));
      }
    }
    return out;
  }
}
