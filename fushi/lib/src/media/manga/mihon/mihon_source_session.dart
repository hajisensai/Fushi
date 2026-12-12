// Mihon / Aniyomi 源的取数会话（架构重构 M3，审计 ops-reimplements-catalog）。
//
// 浏览页（`MihonSourceBrowsePage`）、AI 操作目录（`online.source.search`）、找片渠道
// （`MihonVideoAcquisitionBackend`）都从这里取数：同一个「解析上下文 → 取源的默认
// 筛选 → 按列表 / 搜索取页」顺序，漫画 / 视频两个调用面的分派也只写这一次。
//
// 是 `mihon_manager.dart` 的 part：取目录的那几个方法只在完整运行时类型
// （[MihonRuntime] / [AnimeMihonRuntime]）上，`MihonManager` 对外只给窄类型
// （[MihonHostRuntime] / [AnimeMihonHostRuntime]），完整类型经库私有的
// `_catalogueRuntime` / `_animeCatalogueRuntime` 只给本会话。
part of 'mihon_manager.dart';

/// 按扩展包名 + sourceId 找**已启用**的来源行（口径同 [enabledMangaOnlineSources]：
/// 来源与提供它的扩展都启用）。没有 = 卸载 / 停用。
MangaOnlineSourceRow? findEnabledMihonSource(
  MihonManager manager, {
  required String extensionPackage,
  required String sourceId,
}) {
  for (final MangaOnlineSourceRow row in enabledMangaOnlineSources(manager)) {
    if (row.extensionPackage == extensionPackage && row.sourceId == sourceId) {
      return row;
    }
  }
  return null;
}

final class MihonSourceSession
    implements OnlineSourceSession<MihonCatalogueEntry> {
  /// [resolveContext] 决定上下文从哪来：已装源从库里读（[MihonSourceSession.forRow]），
  /// 试用预览从 staged 会话取。
  MihonSourceSession({
    required this.manager,
    required Future<MihonSourceContext> Function() resolveContext,
  }) : _resolveContext = resolveContext;

  /// 已安装并登记入库的来源。
  MihonSourceSession.forRow(MihonManager manager, MangaOnlineSourceRow row)
    : this(
        manager: manager,
        resolveContext: () => manager.contextForSource(row),
      );

  static const String popularListing = 'popular';
  static const String latestListing = 'latest';

  final MihonManager manager;
  final Future<MihonSourceContext> Function() _resolveContext;
  MihonSourceContext? _context;

  /// 当前筛选（[prepare] 取源的默认值；筛选弹框改它）。只作用在搜索上。
  List<MihonFilter> filters = const <MihonFilter>[];

  /// 源上下文，[prepare] 之后有效。
  MihonSourceContext get context {
    final MihonSourceContext? context = _context;
    if (context == null) {
      throw StateError('MihonSourceSession.prepare() 还没完成');
    }
    return context;
  }

  @override
  Future<void> prepare() async {
    final MihonSourceContext context = await _resolveContext();
    filters = switch (manager.kind) {
      MihonMediaKind.manga => await manager._catalogueRuntime.getFilters(
        context.extension,
        context.source,
        preferences: context.preferences,
      ),
      MihonMediaKind.anime =>
        await manager._animeCatalogueRuntime.getAnimeFilters(
          context.extension,
          context.source,
          preferences: context.preferences,
        ),
    };
    _context = context;
  }

  @override
  List<OnlineBrowseListing> get listings => <OnlineBrowseListing>[
    OnlineBrowseListing(id: popularListing, label: t.mihon_source_popular),
    OnlineBrowseListing(id: latestListing, label: t.mihon_source_latest),
  ];

  @override
  bool get hasFilters => filters.isNotEmpty;

  @override
  OnlineBrowseFilterTarget get filterTarget => OnlineBrowseFilterTarget.search;

  @override
  bool get reportsHasNextPage => true;

  /// 按 manager 的生态分派到漫画 / 视频调用面，结果统一成 [MihonCatalogueEntry]。
  @override
  Future<OnlineBrowsePageResult<MihonCatalogueEntry>> fetch(
    OnlineBrowseQuery query,
    int page,
  ) => bindQuery(query)(page);

  @override
  OnlinePageLoader<MihonCatalogueEntry> bindQuery(OnlineBrowseQuery query) {
    final MihonSourceContext context = this.context;
    final List<MihonFilter> filters = List<MihonFilter>.unmodifiable(
      this.filters,
    );
    return (int page) async {
      switch (manager.kind) {
        case MihonMediaKind.manga:
          final MihonRuntime runtime = manager._catalogueRuntime;
          final MihonMangaPage response = switch (query.listingId) {
            null => await runtime.search(
              context.extension,
              context.source,
              page: page,
              query: query.text,
              filters: filters,
              preferences: context.preferences,
            ),
            latestListing => await runtime.getLatest(
              context.extension,
              context.source,
              page: page,
              preferences: context.preferences,
            ),
            _ => await runtime.getPopular(
              context.extension,
              context.source,
              page: page,
              preferences: context.preferences,
            ),
          };
          return (items: response.items, hasNextPage: response.hasNextPage);
        case MihonMediaKind.anime:
          final AnimeMihonRuntime runtime = manager._animeCatalogueRuntime;
          final MihonAnimePage response = switch (query.listingId) {
            null => await runtime.searchAnime(
              context.extension,
              context.source,
              page: page,
              query: query.text,
              filters: filters,
              preferences: context.preferences,
            ),
            latestListing => await runtime.getLatestAnime(
              context.extension,
              context.source,
              page: page,
              preferences: context.preferences,
            ),
            _ => await runtime.getPopularAnime(
              context.extension,
              context.source,
              page: page,
              preferences: context.preferences,
            ),
          };
          return (items: response.items, hasNextPage: response.hasNextPage);
      }
    };
  }

  @override
  String keyOf(MihonCatalogueEntry item) => item.url;

  @override
  String titleOf(MihonCatalogueEntry item) => item.title;

  @override
  String? coverOf(MihonCatalogueEntry item) => item.coverUrl;
}
