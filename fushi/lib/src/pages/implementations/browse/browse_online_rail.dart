import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// [kind] 域此刻的扩展宿主；没有宿主的平台（漫画域只剩内置来源）为 null。与
/// [BrowseOnlineSourcesView] 正文同一个 getter，左栏不会多拉起一个宿主。
OnlineSourceHost<Object?, Object?>? browseOnlineHostOf(
  AppModel appModel,
  OnlineSourceKind kind,
) {
  if (!kind.isAvailable) return null;
  return switch (kind) {
    OnlineSourceKind.novel => appModel.onlineSourcesHost.novelSourceHost,
    OnlineSourceKind.manga => appModel.onlineSourcesHost.mihonManager,
    OnlineSourceKind.anime => appModel.onlineSourcesHost.animeMihonManager,
  };
}

/// 「在线源」左栏的条目：已装来源 / 扩展目录 / 仓库。计数只读宿主已经在内存里的
/// 数据；[host] 为 null 或本地状态还没读完时不给计数，不写假的 0。
List<BrowseRailSection> browseOnlineRailSections({
  required OnlineSourceHost<Object?, Object?>? host,
  required OnlineSourcesSection selected,
  required ValueChanged<OnlineSourcesSection> onSelect,
}) {
  final OnlineSourceHost<Object?, Object?>? ready =
      host != null && host.isLocalReady ? host : null;
  final int updates = ready?.extensionUpdates.length ?? 0;
  BrowseRailItem item(
    OnlineSourcesSection section, {
    required String title,
    required IconData icon,
    int? count,
    String? subtitle,
  }) => BrowseRailItem(
    id: section.name,
    title: title,
    icon: icon,
    count: count,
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
          icon: FushiIcons.globe,
          count: ready?.installedExtensions.length,
        ),
        item(
          OnlineSourcesSection.extensions,
          title: t.browse_rail_catalog,
          icon: FushiIcons.browserExtension,
          subtitle: updates > 0 ? t.browse_rail_updates(n: updates) : null,
        ),
        item(
          OnlineSourcesSection.stores,
          title: t.media_import_segment_stores,
          icon: FushiIcons.storage,
          count: ready?.extensionStores.length,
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
    super.key,
  });

  final OnlineSourceHost<Object?, Object?>? host;
  final OnlineSourcesSection selected;
  final ValueChanged<OnlineSourcesSection> onSelect;
  final Widget child;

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
          selected: selected,
          onSelect: onSelect,
        ),
        child: child!,
      ),
    );
  }
}
