/// 漫画发现页的来源快照（[MangaSourceCatalog]）与它的左栏条目
/// （[mangaDiscoveryRailSections]）。
///
/// 快照是页面与左栏之间**唯一**的数据契约：页面负责按平台发现来源（或在测试里直接
/// 注入），左栏只负责渲染。这样 widget 测试不用架起真实扩展宿主，也不用碰
/// `AppModel`。
///
/// 平台差异只体现在**内容**上，不体现在结构上：Mihon 仅桌面 / 安卓有宿主，没有宿主
/// 的平台（iOS）左栏照画，只列用户填了地址的 Mokuro 目录与服务器。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_source_rail.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/language_names.dart';

/// 发现页当前认识的「可浏览来源」快照（三类来源的**已启用**子集）。
///
/// id 口径与 `manga_discovery_source_feeds.dart` 的 feed id 一致，来源热门行因此
/// 可以直接按 id 与下拉选中项对齐，不需要第二张映射表。
@immutable
class MangaSourceCatalog {
  const MangaSourceCatalog({
    this.mokuroEnabled = false,
    this.mihonSources = const <MangaOnlineSourceRow>[],
    this.opdsServers = const <OpdsServerConfig>[],
  });

  /// Mokuro 目录的来源 id。
  static const String mokuroSourceId = 'mokuro';

  /// Mihon 在线源的来源 id（与 `mihonDiscoverySourceFeeds` 生成的 feed id 同式）。
  static String mihonSourceId(MangaOnlineSourceRow source) =>
      'mihon:${source.extensionPackage}:${source.sourceId}';

  /// Mokuro 目录是否参与浏览（「来源」视图里的开关）。
  final bool mokuroEnabled;

  /// 已启用、且提供它的扩展也启用的 Mihon 在线源。
  final List<MangaOnlineSourceRow> mihonSources;

  /// 已启用的、用户自配的 OPDS 书目服务器（供漫画的那一面）。
  ///
  /// 与 Mihon 来源的差别：OPDS **没有「热门 feed」的概念**——它的根就是一棵可浏览的
  /// 目录树，所以在左栏里点它是直接打开目录（mokuro 同理），不是选中。
  final List<OpdsServerConfig> opdsServers;

  bool get isEmpty =>
      !mokuroEnabled && mihonSources.isEmpty && opdsServers.isEmpty;

  /// 全部来源的展示顺序：**置顶在前**，其余按现有顺序（mokuro → Mihon 的
  /// `sortOrder` → OPDS）。稳定排序；没有「最近使用」排序（所有者拍板 DI17：
  /// [MangaOnlineSourceRow] 没有这个字段，不为它新增持久化）。
  List<MangaCatalogSourceEntry> get entries {
    final List<MangaCatalogSourceEntry> all = <MangaCatalogSourceEntry>[
      if (mokuroEnabled)
        MangaCatalogSourceEntry(
          id: mokuroSourceId,
          name: t.mihon_source_browse_mokuro,
          typeLabel: t.discovery_source_chip_user_added,
          pinned: false,
          kind: MangaCatalogSourceKind.mokuro,
        ),
      for (final MangaOnlineSourceRow source in mihonSources)
        MangaCatalogSourceEntry(
          id: mihonSourceId(source),
          name: source.name,
          typeLabel: mangaSourceLanguageLabel(source.language),
          pinned: source.pinned,
          kind: MangaCatalogSourceKind.mihon,
          mihon: source,
        ),
      for (final OpdsServerConfig server in opdsServers)
        MangaCatalogSourceEntry(
          id: 'opds:${server.id}',
          name: server.displayName,
          typeLabel: 'OPDS',
          pinned: false,
          kind: MangaCatalogSourceKind.opds,
          opds: server,
        ),
    ];
    return <MangaCatalogSourceEntry>[
      for (final MangaCatalogSourceEntry e in all)
        if (e.pinned) e,
      for (final MangaCatalogSourceEntry e in all)
        if (!e.pinned) e,
    ];
  }

  /// 收窄到单个来源。[kDiscoveryAllSourcesId] 原样返回（「全部来源」不过滤）。
  ///
  /// 选中具体来源后，聚合搜索的源集合由这一个方法收窄。
  MangaSourceCatalog filterById(String sourceId) {
    if (sourceId == kDiscoveryAllSourcesId) return this;
    return MangaSourceCatalog(
      mokuroEnabled: mokuroEnabled && sourceId == mokuroSourceId,
      mihonSources: mihonSources
          .where(
            (MangaOnlineSourceRow source) => mihonSourceId(source) == sourceId,
          )
          .toList(growable: false),
      // OPDS 点一下是直接打开目录、不会被选中；选中了别的来源就不该再列它。
      opdsServers: const <OpdsServerConfig>[],
    );
  }
}

/// 三类来源。
enum MangaCatalogSourceKind { mokuro, mihon, opds }

/// [MangaSourceCatalog.entries] 的一项：渲染左栏一行所需的全部信息。
@immutable
class MangaCatalogSourceEntry {
  const MangaCatalogSourceEntry({
    required this.id,
    required this.name,
    required this.typeLabel,
    required this.pinned,
    required this.kind,
    this.mihon,
    this.opds,
  });

  /// 来源 id（mokuro / Mihon 与热门 feed id 同式；OPDS 是 `opds:<服务器 id>`）。
  final String id;
  final String name;

  /// 左栏副行：语言 / 用户添加 / 服务器类型。
  final String typeLabel;
  final bool pinned;
  final MangaCatalogSourceKind kind;
  final MangaOnlineSourceRow? mihon;
  final OpdsServerConfig? opds;
}

/// 语言码 → 左栏副行的语言标签：`all` / `multi` 显示「多语言」，空码显示「?」，
/// 其余大写码（`EN` / `JA`）。
String mangaSourceLanguageLabel(String language) {
  final String code = language.trim().toLowerCase();
  if (code.isEmpty) return '?';
  if (code == 'all' || code == 'multi' || code == 'other') {
    return t.discovery_source_language_multi;
  }
  final List<String> parts = code.split(RegExp('[-_]'));
  final String name = languageDisplayName(
    parts.first,
    uiTag: LocaleSettings.currentLocale.languageTag,
  );
  if (name == parts.first) return code.toUpperCase();
  // 同一语言的不同写法（zh-Hans / zh-Hant）仍要分得开。
  final String variant = parts.skip(1).join('-').toUpperCase();
  return variant.isEmpty ? name : '$name ($variant)';
}

/// 漫画「发现」的来源左栏：全部来源、置顶、其他、添加来源。
///
/// Mihon 来源点一下切到它的热门网格；Mokuro 目录与 OPDS 服务器没有热门行、本身就是
/// 一棵目录，点一下直接打开（[onOpen]），不停在一页空白上。置顶是 Mihon 来源自己的
/// 字段：已置顶的行恒有图钉，没置顶的只在选中时出（每行都摆一枚太吵）。连不上的来源
/// 在自己那一行重试。
List<BrowseRailSection> mangaDiscoveryRailSections({
  required MangaSourceCatalog catalog,
  required String selectedId,
  required ValueChanged<String> onSelect,
  required ValueChanged<MangaCatalogSourceEntry> onOpen,
  required Set<String> failedIds,
  required ValueChanged<String> onRetry,
  void Function(MangaOnlineSourceRow source, {required bool pinned})?
  onSetPinned,
  VoidCallback? onAdd,
}) {
  final List<MangaCatalogSourceEntry> entries = catalog.entries;
  BrowseRailItem item(MangaCatalogSourceEntry entry) {
    final bool failed = failedIds.contains(entry.id);
    final bool selected = entry.id == selectedId;
    final MangaOnlineSourceRow? mihon = entry.mihon;
    final BrowseRailItemAction? action;
    if (failed) {
      action = BrowseRailItemAction.text(
        label: t.retry,
        onTap: () => onRetry(entry.id),
      );
    } else if (mihon != null &&
        onSetPinned != null &&
        (entry.pinned || selected)) {
      action = BrowseRailItemAction.icon(
        icon: entry.pinned ? FushiIcons.filled(FushiIcons.pin) : FushiIcons.pin,
        tooltip: entry.pinned ? t.mihon_source_unpin : t.mihon_source_pin,
        onTap: () => onSetPinned(mihon, pinned: !entry.pinned),
      );
    } else {
      action = null;
    }
    return BrowseRailItem(
      id: entry.id,
      title: entry.name,
      glyph: discoverySourceGlyph(entry.name),
      subtitle: failed
          ? t.discovery_source_load_failed
          : mihon == null
          ? '${entry.typeLabel} · ${t.discovery_rail_opens_catalog}'
          : entry.typeLabel,
      selected: selected,
      onSelect: mihon == null ? () => onOpen(entry) : () => onSelect(entry.id),
      action: action,
    );
  }

  final List<BrowseRailItem> pinned = <BrowseRailItem>[
    for (final MangaCatalogSourceEntry e in entries)
      if (e.pinned) item(e),
  ];
  return <BrowseRailSection>[
    BrowseRailSection(
      id: 'all',
      items: <BrowseRailItem>[
        discoveryAllSourcesRailItem(
          selected: selectedId == kDiscoveryAllSourcesId,
          subtitle: t.discovery_rail_source_count(n: entries.length),
          onSelect: () => onSelect(kDiscoveryAllSourcesId),
        ),
      ],
    ),
    BrowseRailSection(id: 'pinned', title: t.mihon_source_pin, items: pinned),
    BrowseRailSection(
      id: 'other',
      title: pinned.isEmpty ? null : t.discovery_rail_other,
      items: <BrowseRailItem>[
        for (final MangaCatalogSourceEntry e in entries)
          if (!e.pinned) item(e),
      ],
    ),
    ...discoveryAddSourceRailSection(onAdd),
  ];
}
