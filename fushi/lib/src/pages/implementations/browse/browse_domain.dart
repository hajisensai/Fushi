/// 「浏览」页的导航状态：内容域、页签与各页签自己的二级分区，全在一个纯数据对象
/// 里（不碰 widget），页面外壳、Apple 外壳与测试读同一份。
///
/// 内容域是「发现」与「在线源」**共用**的一份选择（2026-12-25 重设计：域是页面
/// 大标题，在两个页签之间切换时保持不变）。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart'
    show DownloadTaskWorkFocus;
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart'
    show visibleOnlineSourceKinds;

/// 内容域。声明顺序就是页头二级按钮的顺序。
enum BrowseDomain {
  video(module: ModuleId.video, onlineKind: OnlineSourceKind.anime),
  manga(module: ModuleId.manga, onlineKind: OnlineSourceKind.manga),
  books(module: ModuleId.books, onlineKind: OnlineSourceKind.novel),

  /// 「找 galgame 资源下到本机」：没有在线源扩展体系，只在「发现」里出现。
  games(module: ModuleId.games, onlineKind: null);

  const BrowseDomain({required this.module, required this.onlineKind});

  /// 门控：各域复用对应库的生产页面，那个库的模块关了，这一域就不出。
  final ModuleId module;

  /// 对应的在线源域；null = 这一域没有在线源。
  final OnlineSourceKind? onlineKind;

  static BrowseDomain ofOnlineKind(OnlineSourceKind kind) =>
      values.firstWhere((BrowseDomain domain) => domain.onlineKind == kind);
}

/// 内容域的显示名（页头二级按钮）。
String browseDomainLabel(BrowseDomain domain) => switch (domain) {
  BrowseDomain.video => t.nav_video,
  BrowseDomain.manga => t.manga_library,
  BrowseDomain.books => t.browse_domain_books,
  BrowseDomain.games => t.nav_game,
};

/// 「发现」里此刻可见的内容域。
///
/// games 域只对本机游戏库形态成立；非 Windows 的 games 模块是串流接收端（游戏装在
/// Windows 主机上），不出这个域。
List<BrowseDomain> visibleDiscoveryDomains(
  ModuleVisibility visibility, {
  required GamesModuleForm? gamesForm,
}) => <BrowseDomain>[
  for (final BrowseDomain domain in BrowseDomain.values)
    if (visibility.isEnabled(domain.module) &&
        (domain != BrowseDomain.games ||
            gamesForm == GamesModuleForm.localLibrary))
      domain,
];

/// 「在线源」里此刻可见的内容域：判据仍是 [visibleOnlineSourceKinds]（模块开关 ×
/// 合规门 × 宿主平台门），这里只换成页面的域顺序。
List<BrowseDomain> visibleOnlineDomains(ModuleVisibility visibility) {
  final Set<OnlineSourceKind> kinds = visibleOnlineSourceKinds(
    visibility,
  ).toSet();
  return <BrowseDomain>[
    for (final BrowseDomain domain in BrowseDomain.values)
      if (kinds.contains(domain.onlineKind)) domain,
  ];
}

/// 浏览页此刻停在哪：页签 + 内容域 + 各页签的二级分区。
class BrowseSelection {
  /// 首次挂载：跳转请求优先于 [initialTab] / [initialDownloadsSection]。
  BrowseSelection({
    BrowseNavigationRequest? request,
    BrowseTab? initialTab,
    BrowseDownloadsSection initialDownloadsSection =
        BrowseDownloadsSection.tasks,
  }) : tab = _slotOf(request?.tab ?? initialTab),
       onlineSection = (request?.tab ?? initialTab) == BrowseTab.extensions
           ? OnlineSourcesSection.extensions
           : OnlineSourcesSection.sources,
       downloadsSection = request?.downloadsSection ?? initialDownloadsSection,
       downloadsWorkFocus = request?.downloadsWorkFocus;

  /// 当前页签（按 id 记，不记下标）；null = 还没定，落第一个可见页签。
  BrowseTab? tab;

  /// 用户选的内容域；null = 还没选过。某个页签没有这一域时**不改它**，那个页签
  /// 自己落到第一个可见域（见 [domainIn]）——在「发现 › 游戏」切到在线源再切回来，
  /// 仍停在游戏。
  BrowseDomain? domain;

  /// 「在线源」里显示已装来源 / 扩展目录 / 仓库（各域共用，切域不变）。
  OnlineSourcesSection onlineSection;

  BrowseDownloadsSection downloadsSection;

  /// 下载任务列表当前只看的作品；每次跳转请求覆盖，用户点「显示全部任务」清空。
  DownloadTaskWorkFocus? downloadsWorkFocus;

  /// [BrowseTab.extensions] 不单独占页签（与来源并在「在线源」那一槽）。
  static BrowseTab? _slotOf(BrowseTab? tab) =>
      tab == BrowseTab.extensions ? BrowseTab.sources : tab;

  /// 已挂载时的一次跳转请求。
  void applyRequest(BrowseNavigationRequest request) {
    tab = _slotOf(request.tab);
    downloadsSection = request.downloadsSection;
    downloadsWorkFocus = request.downloadsWorkFocus;
    if (request.tab == BrowseTab.sources) {
      onlineSection = OnlineSourcesSection.sources;
    } else if (request.tab == BrowseTab.extensions) {
      onlineSection = OnlineSourcesSection.extensions;
    }
  }

  /// 在只有 [visible] 这些域的页签里实际生效的域；一个都没有时为 null。
  BrowseDomain? domainIn(List<BrowseDomain> visible) =>
      visible.contains(domain) ? domain : visible.firstOrNull;

  /// 二级越界横滑接力到「下载」：往后落首段、往前落末段。发现 ↔ 在线源共用
  /// [domain]，接力不改它（见 [browseHandOffRealignsSections]）。
  void realignDownloads({required bool forward}) {
    downloadsSection = forward
        ? BrowseDownloadsSection.values.first
        : BrowseDownloadsSection.values.last;
  }
}

/// 顶层页签接力（二级越界横滑）时，目标页签的二级分区要不要按衔接方向重新落端。
///
/// 「发现」与「在线源」共用同一份内容域（2026-12-25 重设计：切页签保持内容域），
/// 改它就等于在拖动途中改被拖那一页的二级下标，标题与页面错位（PR #1735），所以
/// 两者之间不落端；进出「下载」照常落端——从下载接力**出来**时同样不改域，落的只是
/// 「下载」自己的任务 / 订阅。
bool browseHandOffRealignsSections(BrowseTab from, BrowseTab to) =>
    to == BrowseTab.downloads && from != BrowseTab.downloads;
