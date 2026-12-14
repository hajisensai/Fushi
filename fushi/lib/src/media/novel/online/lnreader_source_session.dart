// LNReader 插件（小说源）的取数会话（架构重构 M3，审计 ops-reimplements-catalog）。
//
// 浏览页（`LnReaderSourceBrowsePage`）与 AI 操作目录（`online.source.search`）从这里
// 取数：先装载插件（拿筛选定义 / 图片请求头），再按列表 / 搜索取页。筛选作用在
// `popularNovels` 上（搜索只收关键词）；插件不报「还有下一页」。
//
// 是 `lnreader_manager.dart` 的 part：取目录只在完整的 [LnReaderRuntime] 上，
// `LnReaderManager.runtime` 对外只给 [LnReaderHostRuntime]，完整类型经库私有的
// `_runtime` 只给本会话。
part of 'lnreader_manager.dart';

final class LnReaderSourceSession
    implements OnlineSourceSession<LnReaderNovelItem> {
  LnReaderSourceSession({required this.manager, required this.plugin});

  static const String popularListing = 'popular';
  static const String latestListing = 'latest';

  final LnReaderManager manager;
  final LnReaderInstalledPlugin plugin;
  LnReaderPluginInfo? _info;

  /// 当前筛选（[prepare] 取插件的默认值；筛选弹框改它）。只在查询标了
  /// `filtered`（用户动过筛选）时带给插件。
  List<LnReaderFilter> filters = const <LnReaderFilter>[];

  /// 插件信息（筛选默认值、图片请求头），[prepare] 之后有效。
  LnReaderPluginInfo? get info => _info;

  @override
  Future<void> prepare() async {
    final LnReaderPluginInfo info = await manager.load(plugin);
    _info = info;
    filters = info.filters;
  }

  @override
  List<OnlineBrowseListing> get listings => <OnlineBrowseListing>[
    OnlineBrowseListing(id: popularListing, label: t.mihon_source_popular),
    OnlineBrowseListing(id: latestListing, label: t.mihon_source_latest),
  ];

  @override
  bool get hasFilters => filters.isNotEmpty;

  @override
  OnlineBrowseFilterTarget get filterTarget =>
      OnlineBrowseFilterTarget.firstListing;

  @override
  bool get reportsHasNextPage => false;

  @override
  Future<OnlineBrowsePageResult<LnReaderNovelItem>> fetch(
    OnlineBrowseQuery query,
    int page,
  ) => bindQuery(query)(page);

  @override
  OnlinePageLoader<LnReaderNovelItem> bindQuery(OnlineBrowseQuery query) {
    final Map<String, Object?>? values = query.filtered
        ? lnReaderFilterValues(filters)
        : null;
    return (int page) async {
      final List<LnReaderNovelItem> response = query.isSearch
          ? await manager._runtime.search(
              plugin.id,
              query: query.text,
              page: page,
            )
          : await manager._runtime.popular(
              plugin.id,
              page: page,
              latest: query.listingId == latestListing,
              // 只在用户动过筛选后才带：没动过时让插件用它自己的默认值。
              filters: values,
            );
      return (items: response, hasNextPage: true);
    };
  }

  @override
  String keyOf(LnReaderNovelItem item) => item.path;

  @override
  String titleOf(LnReaderNovelItem item) => item.name;

  @override
  String? coverOf(LnReaderNovelItem item) => item.cover;
}
