import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// [kind] 域此刻的扩展宿主；没有宿主的平台（漫画域只剩 Mokuro 目录）为 null。与
/// [BrowseOnlineSourcesView] 正文同一个 getter，左栏不会多拉起一个宿主。
OnlineSourceHost<Object?, Object?>? browseOnlineHostOf(
  OnlineSourcesHost hosts,
  OnlineSourceKind kind,
) {
  if (!kind.isAvailable) return null;
  return switch (kind) {
    OnlineSourceKind.novel => hosts.novelSourceHost,
    OnlineSourceKind.manga => hosts.mihonManager,
    OnlineSourceKind.anime => hosts.animeMihonManager,
  };
}

/// 「在线源」左栏的条目：已装来源 / 扩展目录 / 仓库。计数只读宿主已经在内存里的
/// 数据；本地状态还没读完时不给计数，不写假的 0。[builtin] 是不靠宿主的来源
/// （漫画：用户填了地址的 Mokuro 目录），一并数进「已装来源」。
List<BrowseRailSection> browseOnlineRailSections({
  required OnlineSourceHost<Object?, Object?>? host,
  required OnlineSourcesSection selected,
  required ValueChanged<OnlineSourcesSection> onSelect,
  OnlineSourceTally builtin = (total: 0, enabled: 0),
}) {
  final OnlineSourceHost<Object?, Object?>? ready =
      host != null && host.isLocalReady ? host : null;
  final int updates = ready?.extensionUpdates.length ?? 0;
  final OnlineSourceTally? hosted = ready?.sourceTally;
  final int total = (hosted?.total ?? 0) + builtin.total;
  final int enabled = (hosted?.enabled ?? 0) + builtin.enabled;
  // 有宿主但还没读完：只有不靠宿主的来源的数是对的，凑不出总数。
  final bool counted = host == null ? builtin.total > 0 : ready != null;
  final int? stores = ready?.extensionStores.length;
  BrowseRailItem item(
    OnlineSourcesSection section, {
    required String title,
    required IconData icon,
    int? compactCount,
    String? subtitle,
  }) => BrowseRailItem(
    id: section.name,
    title: title,
    icon: icon,
    compactCount: compactCount,
    subtitle: subtitle,
    selected: section == selected,
    onSelect: () => onSelect(section),
  );
  return <BrowseRailSection>[
    BrowseRailSection(
      id: 'section',
      items: <BrowseRailItem>[
        item(
          OnlineSourcesSection.sources,
          title: t.browse_rail_installed,
          icon: FushiIcons.checklist,
          compactCount: counted ? total : null,
          subtitle: counted
              ? t.online_sources_tally(total: total, enabled: enabled)
              : null,
        ),
        item(
          OnlineSourcesSection.extensions,
          title: t.browse_rail_catalog,
          icon: FushiIcons.browserExtension,
          compactCount: updates > 0 ? updates : null,
          subtitle: updates > 0 ? t.browse_rail_updates(n: updates) : null,
        ),
        item(
          OnlineSourcesSection.stores,
          title: t.media_import_segment_stores,
          icon: FushiIcons.storage,
          compactCount: stores,
          subtitle: stores == null ? null : t.online_stores_tally(n: stores),
        ),
      ],
    ),
  ];
}

/// 「在线源」一个内容域的左栏 + 正文：左栏切节，正文里「去扩展 / 去仓库」的动作也切
/// 同一份（[OnlineSourcesSectionScope]）。
///
/// 与设计系统无关：画法全在 [BrowseRailScaffold]。
class BrowseOnlineRail extends StatelessWidget {
  const BrowseOnlineRail({
    required this.host,
    required this.selected,
    required this.onSelect,
    required this.child,
    required this.focusIdPrefix,
    this.builtin = (total: 0, enabled: 0),
    super.key,
  });

  final OnlineSourceHost<Object?, Object?>? host;
  final OnlineSourcesSection selected;
  final ValueChanged<OnlineSourcesSection> onSelect;
  final Widget child;

  /// 不靠宿主的来源，数进「已装来源」。
  final OnlineSourceTally builtin;

  /// 各内容域的页面同时保活，前缀要按域区分。
  final String focusIdPrefix;

  @override
  Widget build(BuildContext context) {
    final Widget body = OnlineSourcesSectionScope(
      onSelect: onSelect,
      child: child,
    );
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable?>[host]),
      child: body,
      builder: (BuildContext context, Widget? child) => BrowseRailScaffold(
        focusIdPrefix: focusIdPrefix,
        sections: browseOnlineRailSections(
          host: host,
          builtin: builtin,
          selected: selected,
          onSelect: onSelect,
        ),
        child: child!,
      ),
    );
  }
}
