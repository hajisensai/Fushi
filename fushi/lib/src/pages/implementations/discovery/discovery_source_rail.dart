/// 「发现」各域的来源 → 共用左栏条目。连不上的来源在它自己那一行重试。
///
/// 与设计系统无关：只产出条目数据，画法在 [BrowseRailScaffold]。
library;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/discovery/discovery_labels.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';

/// 「全部来源」的 id。真实来源的 id 都不为空，不会撞。
const String kDiscoveryAllSourcesId = '';

/// 「全部来源」这一条在左栏里的条目 id（key / 焦点 = `<前缀>-all`）。
const String kDiscoveryRailAllId = 'all';

/// 「添加来源」这一条在左栏里的条目 id。
const String kDiscoveryRailAddId = 'add';

/// 来源名首字（作行首标记）。
String discoverySourceGlyph(String name) =>
    name.trim().characters.firstOrNull?.toUpperCase() ?? '?';

BrowseRailItem discoveryAllSourcesRailItem({
  required bool selected,
  required VoidCallback onSelect,
  String? subtitle,
}) => BrowseRailItem(
  id: kDiscoveryRailAllId,
  title: t.discovery_all_sources,
  icon: FushiIcons.gridView,
  subtitle: subtitle,
  selected: selected,
  onSelect: onSelect,
);

/// 「添加来源」；[onAdd] 为 null = 宿主没有去处，不出这一条。
List<BrowseRailSection> discoveryAddSourceRailSection(VoidCallback? onAdd) =>
    <BrowseRailSection>[
      if (onAdd != null)
        BrowseRailSection(
          id: 'add',
          items: <BrowseRailItem>[
            BrowseRailItem(
              id: kDiscoveryRailAddId,
              title: t.discovery_source_add_title,
              icon: FushiIcons.add,
              emphasized: true,
              onSelect: onAdd,
            ),
          ],
        ),
    ];

/// 书 / 游戏 / 自配服务器目录的来源左栏：全部来源、可以翻目录的、只能搜索的、添加
/// 来源。
List<BrowseRailSection> mediaDiscoveryRailSections({
  required List<MediaDiscoverySource> sources,
  required List<DiscoveryMediaKind> kinds,
  required String selectedId,
  required ValueChanged<String> onSelect,
  required Set<String> failedIds,
  required ValueChanged<String> onRetry,
  VoidCallback? onAdd,
}) {
  BrowseRailItem item(MediaDiscoverySource source) {
    final bool failed = failedIds.contains(source.id);
    final List<DiscoveryMediaKind> covered = <DiscoveryMediaKind>[
      for (final DiscoveryMediaKind kind in kinds)
        if (source.capabilities.kinds.contains(kind)) kind,
    ];
    return BrowseRailItem(
      id: source.id,
      title: source.displayName,
      glyph: discoverySourceGlyph(source.displayName),
      subtitle: failed
          ? t.discovery_source_load_failed
          : source.isUserConfigured
          ? t.discovery_source_chip_user_added
          : kinds.length > 1
          ? covered.map(discoveryMediaKindLabel).join(' · ')
          : t.discovery_source_chip_preset,
      selected: source.id == selectedId,
      onSelect: () => onSelect(source.id),
      action: failed
          ? BrowseRailItemAction.text(
              label: t.retry,
              onTap: () => onRetry(source.id),
            )
          : null,
    );
  }

  List<BrowseRailItem> where({required bool browsable}) => <BrowseRailItem>[
    for (final MediaDiscoverySource source in sources)
      if (source.capabilities.supportsBrowse == browsable) item(source),
  ];

  return <BrowseRailSection>[
    BrowseRailSection(
      id: 'all',
      items: <BrowseRailItem>[
        discoveryAllSourcesRailItem(
          selected: selectedId == kDiscoveryAllSourcesId,
          subtitle: t.discovery_rail_search_all_hint,
          onSelect: () => onSelect(kDiscoveryAllSourcesId),
        ),
      ],
    ),
    BrowseRailSection(
      id: 'browsable',
      title: t.discovery_source_chip_browsable,
      items: where(browsable: true),
    ),
    BrowseRailSection(
      id: 'search-only',
      title: t.discovery_source_chip_search_only,
      items: where(browsable: false),
    ),
    ...discoveryAddSourceRailSection(onAdd),
  ];
}
