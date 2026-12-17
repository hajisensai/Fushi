/// 在线源的**纯数据**取数层（架构重构 M3，审计 ops-reimplements-catalog）。
///
/// 以前源的取数契约只存在于浏览页的 UI 适配器（`OnlineSourceCatalog`，混着
/// BuildContext / 封面 widget / 详情跳转）里，AI 操作目录、找片渠道各自绕过它直接摸
/// runtime，手工维持「先取默认筛选再搜」之类的调用顺序。现在每个宿主只写一个
/// [OnlineSourceSession] 实现（Mihon：`MihonSourceSession`；LNReader：
/// `LnReaderSourceSession`），浏览页、ops、找片渠道都从同一个 Session 取数；
/// UI 层（`OnlineSourceCatalog`）只管封面、筛选弹框、跳详情和验证入口。
///
/// 本文件不碰 BuildContext / widget。
library;

import 'package:meta/meta.dart';

/// 一个浏览列表（「热门」「最新」或源声明的 listing）。
@immutable
class OnlineBrowseListing {
  const OnlineBrowseListing({required this.id, required this.label});

  final String id;
  final String label;
}

/// 一次取页的查询：[listingId] 为 null = 搜索（用 [text]）。
@immutable
class OnlineBrowseQuery {
  const OnlineBrowseQuery.listing(String this.listingId)
    : text = '',
      filtered = false;
  const OnlineBrowseQuery.search(this.text)
    : listingId = null,
      filtered = false;
  const OnlineBrowseQuery._({
    required this.listingId,
    required this.text,
    required this.filtered,
  });

  final String? listingId;
  final String text;

  /// 用户是否动过筛选（LNReader 只在动过后才把筛选值带给插件）。
  final bool filtered;

  bool get isSearch => listingId == null;

  OnlineBrowseQuery withFiltered() =>
      OnlineBrowseQuery._(listingId: listingId, text: text, filtered: true);
}

/// 一页结果。
typedef OnlineBrowsePageResult<T> = ({List<T> items, bool hasNextPage});

/// 固定一次提交的查询与筛选值，只允许改变页码。
typedef OnlinePageLoader<T> =
    Future<OnlineBrowsePageResult<T>> Function(int page);

/// 应用筛选后浏览落到哪儿。
enum OnlineBrowseFilterTarget {
  /// 切到搜索（Mihon：筛选只作用在 search 上）。
  search,

  /// 回到第一个列表并清空搜索词（LNReader：筛选作用在热门上）。
  firstListing,
}

/// 一个在线源的取数会话：先 [prepare]（解析源上下文、拉筛选定义），再按查询取页。
///
/// 筛选值的类型随宿主不同（Mihon 是 `MihonFilter` 列表，LNReader 是插件筛选表），
/// 由具体实现以类型化字段持有；UI 的筛选弹框改的就是那份字段，[fetch] 用它。
abstract class OnlineSourceSession<T> {
  /// 进页 / 首次取数前的准备。失败直接抛宿主原生异常；归一成宿主无关的
  /// `OnlineSourceError` 还没做（BUG-5679），不是设计上留给调用方。
  Future<void> prepare();

  /// 浏览列表，[prepare] 之后有效。空 = 只能搜索。
  List<OnlineBrowseListing> get listings;

  /// 有没有筛选可调（[prepare] 之后有效）。
  bool get hasFilters;

  /// 筛选作用在哪：应用筛选后浏览落到搜索还是第一个列表。
  OnlineBrowseFilterTarget get filterTarget;

  /// 源会不会如实报「还有下一页」。不报（LNReader 插件）时 [fetch] 的
  /// `hasNextPage` 恒为 true，调用方按「这一页有新条目」推断。
  bool get reportsHasNextPage;

  /// 绑定这次提交，有可变筛选字段的会话在这里取快照。
  OnlinePageLoader<T> bindQuery(OnlineBrowseQuery query) =>
      (int page) => fetch(query, page);

  /// 取一页（[page] 从 1 开始）。[prepare] 之后有效。
  Future<OnlineBrowsePageResult<T>> fetch(OnlineBrowseQuery query, int page);

  /// 条目的稳定身份（去重、控件 key、ops 的 `url` 字段）。
  String keyOf(T item);

  String titleOf(T item);

  /// 封面地址（源给的原值，可能是相对地址）；没有返回 null。
  String? coverOf(T item);
}
