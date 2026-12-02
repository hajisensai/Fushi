import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema_models.dart';
import 'package:fushi/src/settings/settings_schema_appearance.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi/src/settings/settings_schema_downloads.dart';
import 'package:fushi/src/settings/settings_schema_floating_ball.dart';
import 'package:fushi/src/settings/settings_schema_ai.dart';
import 'package:fushi/src/settings/settings_schema_game.dart';
import 'package:fushi/src/settings/settings_schema_general.dart';
import 'package:fushi/src/settings/settings_schema_listening.dart';
import 'package:fushi/src/settings/settings_schema_navigation.dart';
import 'package:fushi/src/settings/settings_schema_web_browser.dart';
import 'package:fushi/src/settings/settings_schema_music.dart';
import 'package:fushi/src/settings/settings_schema_local_services.dart';
import 'package:fushi/src/settings/settings_schema_lookup.dart';
import 'package:fushi/src/settings/settings_schema_manga.dart';
import 'package:fushi/src/settings/settings_schema_tracking.dart';
import 'package:fushi/src/settings/settings_schema_profiles.dart';
import 'package:fushi/src/settings/settings_schema_reading.dart';
import 'package:fushi/src/settings/settings_schema_services.dart';
import 'package:fushi/src/settings/settings_schema_storage.dart';
import 'package:fushi/src/settings/settings_schema_system.dart';
import 'package:fushi/src/settings/settings_schema_home_widgets.dart';
import 'package:fushi/src/settings/settings_schema_video.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart';
import 'package:fushi_core/fushi_core.dart';

/// 记忆化的 schema 快照：整棵声明树 + 两张按 [ReaderPlacement] / [VideoPlacement]
/// 投影出来的分组表（后两者惰性算，用到才付钱）。
///
/// **为什么可以缓存**：`buildSettingsSchema` 名义上收 [SettingsContext]，但它的形参
/// 在收集路径上根本没被解引用——13 个 `build*Destination()` 全是零参函数，返回的是
/// 纯字面量表达式树：所有对 appModel / 平台 / 同步状态的读取都写在 item 的闭包里
/// （`(SettingsContext ctx) => ...`），求值发生在**渲染时**而非构造时，树里也没有依赖
/// 可变状态的 collection-if。故构造期唯一的动态输入是 i18n——`t.xxx` 在构造那一刻
/// 求值成 title/subtitle 字符串。于是 locale 就是完整的缓存键。
///
/// **为什么必须缓存**：`refresh()` 恒为宿主 `setState`，任何一次开关翻转、滑条 tick、
/// 搜索框击键都会重跑宿主 `build`，而四个消费点（设置主页 / 详情页 / 阅读器快捷面板 /
/// 视频快捷面板）每次都各自把 13 个分类、46 个 section、230 个 item 连同上千个闭包
/// 重新分配一遍。实测（桌面 JIT）单次全量构造 ~1.27ms，reader / video 两张投影因为
/// 内部各自再调一次 `buildSettingsSchema` 又各 ~1.2ms——视频面板每个 group 一次。
/// 拖滑条时这是逐帧的纯浪费，移动端更贵。缓存后这些路径退化成一次 map 查找。
class _SettingsSchemaCache {
  _SettingsSchemaCache(this.locale, this.destinations);

  final AppLocale locale;
  final List<SettingsDestination> destinations;

  Map<ReaderGroup, List<SettingsItem>>? readerItems;
  Map<VideoGroup, List<SettingsItem>>? videoItems;
}

_SettingsSchemaCache? _schemaCache;

/// 取当前 locale 下的 schema 快照；locale 变了（用户切界面语言）自动重建。
@writesSyncKernelTable
_SettingsSchemaCache _schemaSnapshot() {
  final AppLocale locale = LocaleSettings.currentLocale;
  final _SettingsSchemaCache? cached = _schemaCache;
  if (cached != null && cached.locale == locale) return cached;
  final _SettingsSchemaCache fresh = _SettingsSchemaCache(
    locale,
    _buildDestinations(),
  );
  _schemaCache = fresh;
  return fresh;
}

/// 丢弃 schema 缓存。
///
/// 生产路径不需要它（locale 是唯一缓存键，已由 [_schemaSnapshot] 自动比对）；存在
/// 是为两件事：① debug 热重载——改了 `settings_schema_*.dart` 的树结构后，已缓存的
/// 旧树不会自己更新，故 `_FushiReaderAppState.reassemble()` 调它；② 测试里需要观察
/// 「重新构造」而非缓存命中时的显式复位。
void resetSettingsSchemaCache() {
  _schemaCache = null;
}

/// 全部一级分类。返回的是**当前 locale 下共享的同一棵不可变树**（见
/// [_SettingsSchemaCache]）——调用方一律只读遍历，切勿就地改动返回的列表。
///
/// 形参 [context] 保留是为了调用点签名稳定与语义自述（这是「设置 schema」，逻辑上
/// 从属于某个设置宿主），收集路径本身不解引用它。
@writesSyncKernelTable
List<SettingsDestination> buildSettingsSchema(SettingsContext context) =>
    _schemaSnapshot().destinations;

/// 同 [buildSettingsSchema]，给只看**结构**、不求值任何可见性的调用方（控制通道按
/// 「同一配置里有凭据 + 地址」判定哪些项模型不可写，见
/// `ops/ctl_settings_credential_endpoints.dart`；守卫测试同一份枚举）。
@writesSyncKernelTable
List<SettingsDestination> settingsSchemaDestinations() =>
    _schemaSnapshot().destinations;

/// 全部一级分类的声明树。**locale 之外不得依赖任何运行期状态**——见
/// [_SettingsSchemaCache] 的「为什么可以缓存」；新增分类若需要读动态状态，写进 item
/// 闭包，不要写在这里（有源码守卫 `settings_schema_cache_test.dart` 钉零参调用）。
@writesSyncKernelTable
List<SettingsDestination> _buildDestinations() {
  // 导航分组与此处共用固定顺序；平台/模块可见性仍在展示时求值。
  return List<SettingsDestination>.unmodifiable(<SettingsDestination>[
    buildGeneralDestination(),
    buildAppearanceDestination(),
    buildNavigationDestination(),
    buildFloatingBallDestination(),
    buildReadingDestination(),
    buildListeningDestination(),
    buildMangaDestination(),
    buildVideoDestination(),
    buildMusicDestination(),
    buildGameDestination(),
    buildWebBrowserDestination(),
    buildLookupDestination(),
    buildCardCreationDestination(),
    buildAiDestination(),
    buildModelsDestination(),
    buildDownloadsDestination(),
    buildServicesDestination(),
    buildMediaTrackingDestination(),
    buildLocalServicesDestination(),
    buildProfilesDestination(),
    buildSyncBackupDestination(),
    buildInterconnectDestination(),
    buildStorageDestination(),
    buildWidgetsDestination(),
    buildSystemDestination(),
  ]);
}

/// 遍历完整 schema，收集所有带 [ReaderPlacement] 的 item，按 group + order 升序分组。
/// 分组结果与 schema 树同寿命（惰性算一次，见 [_SettingsSchemaCache]）——阅读器快捷
/// 面板每次 setState 都要它，此前每次都连带把整棵树重建一遍。
///
/// 子页最大嵌套层数；与设置搜索 / 控制通道索引同一上限（`child` 是每次现建的闭包，
/// 做不了基于 identical 的环检测，只能靠深度封顶）。
const int _kPlacementSubPageMaxDepth = 3;

/// 按声明顺序遍历一页里的全部 item，并递归进子页
/// （[SettingsNavigationItem.child]）；同一个 id 只访问一次。
///
/// 快捷面板的投影必须看得见子页：一个带 [ReaderPlacement] / [VideoPlacement] 的
/// item 住在一级分类里还是分类的子页里，是设置页自己的排版决定，不该让它从阅读器 /
/// 播放页的快捷面板里消失。
///
/// 与投影的既有纪律一致，这里**不**求值任何 `visible`（子页入口、分区、item 都不）：
/// 它们大量依赖运行期状态，烘进惰性缓存等于冻死首次投影那一刻的状态；item 级
/// 可见性由渲染器每帧求值。
void _forEachItemDeep(
  SettingsDestination page,
  Set<String> seenIds,
  void Function(SettingsItem item) visit, [
  int depth = 0,
]) {
  for (final SettingsSection section in page.sections) {
    for (final SettingsItem item in section.items) {
      if (!seenIds.add(item.id)) continue;
      visit(item);
      final SettingsDestination Function()? child = item.subPage;
      if (child == null || depth >= _kPlacementSubPageMaxDepth) continue;
      _forEachItemDeep(child(), seenIds, visit, depth + 1);
    }
  }
}

/// [context] 用于求值 destination 级 `visible` 谓词（见 [_collectReaderItems]）。
@writesSyncKernelTable
Map<ReaderGroup, List<SettingsItem>> collectReaderItems(
  SettingsContext context,
) {
  final _SettingsSchemaCache snapshot = _schemaSnapshot();
  return snapshot.readerItems ??= _collectReaderItems(
    snapshot.destinations,
    context,
  );
}

/// 投影时**只过滤 destination 级** `visible`：模块被关掉的分类（听书 / 视频 /
/// 漫画 …）连同它声明的快捷面板条目一起消失，不再绕过全部 `visible` 谓词直接
/// 出现在阅读器快捷面板里。
///
/// 刻意**不**走 `destination.visibleSections(context)`：section / item 级的
/// `visible` 大量依赖**运行期**状态（`videoHostVisible` 要求播放页 host 在场，
/// 阅读侧的 `isVertical` / `isPaginated` 随排版模式实时翻转），而这张投影表是
/// 惰性缓存、只在 locale 变化 / `resetSettingsSchemaCache()` 时重算——把它们烘进
/// 缓存等于把「首次投影那一刻的运行期状态」冻死。item 级可见性本来就由渲染器每帧
/// 求值（`SettingsDestination.visibleSections` → `SettingsSection.visibleCopy`），
/// 这里重复过滤既无必要又有害。destination 级则安全：模块开关翻转会调
/// `resetSettingsSchemaCache()`（见 `AppModel.setModuleEnabled`），缓存必然重建。
Map<ReaderGroup, List<SettingsItem>> _collectReaderItems(
  List<SettingsDestination> destinations,
  SettingsContext context,
) {
  final Map<ReaderGroup, List<SettingsItem>> grouped =
      <ReaderGroup, List<SettingsItem>>{};
  final Set<String> seenIds = <String>{};
  for (final SettingsDestination destination in destinations) {
    if (!destination.isVisible(context)) continue;
    _forEachItemDeep(destination, seenIds, (SettingsItem item) {
      final ReaderPlacement? placement = item.reader;
      if (placement == null) return;
      grouped.putIfAbsent(placement.group, () => <SettingsItem>[]).add(item);
    });
  }
  for (final List<SettingsItem> items in grouped.values) {
    items.sort(
      (SettingsItem a, SettingsItem b) =>
          a.reader!.order.compareTo(b.reader!.order),
    );
  }
  return _freezeGroups(grouped);
}

/// 分组表连同各组 item 列表一并冻结：与整棵树同为共享只读数据，防止某个消费点
/// 就地排序 / 增删后污染其它面板。
Map<G, List<SettingsItem>> _freezeGroups<G>(
  Map<G, List<SettingsItem>> grouped,
) {
  return Map<G, List<SettingsItem>>.unmodifiable(
    grouped.map(
      (G group, List<SettingsItem> items) => MapEntry<G, List<SettingsItem>>(
        group,
        List<SettingsItem>.unmodifiable(items),
      ),
    ),
  );
}

/// 把某个 [ReaderGroup] 的 item 包装成一个可被 SettingsRenderer 渲染的 destination。
@writesSyncKernelTable
SettingsDestination buildReaderGroupDestination(
  SettingsContext context,
  ReaderGroup group,
  String title,
) {
  final List<SettingsItem> items =
      collectReaderItems(context)[group] ?? <SettingsItem>[];
  return SettingsDestination(
    id: SettingsDestinationId.readerQuickSettings,
    title: title,
    icon: FushiIcons.settings,
    sections: <SettingsSection>[SettingsSection(items: items)],
  );
}

/// 遍历完整 schema，收集所有带 [VideoPlacement] 的 item，按 group + order 升序
/// 分组（与 [collectReaderItems] 同款；阶段 B 视频面板据此投影渲染）。
@writesSyncKernelTable
Map<VideoGroup, List<SettingsItem>> collectVideoItems(SettingsContext context) {
  final _SettingsSchemaCache snapshot = _schemaSnapshot();
  return snapshot.videoItems ??= _collectVideoItems(
    snapshot.destinations,
    context,
  );
}

/// 与 [_collectReaderItems] 同款：只过滤 destination 级 `visible`，section / item
/// 级留给渲染器每帧求值（理由见那边的注释——`videoHostVisible` 正是不能烘进缓存的
/// 典型：投影发生在没有 host 的那一刻就会把整个面板冻成空）。
Map<VideoGroup, List<SettingsItem>> _collectVideoItems(
  List<SettingsDestination> destinations,
  SettingsContext context,
) {
  final Map<VideoGroup, List<SettingsItem>> grouped =
      <VideoGroup, List<SettingsItem>>{};
  final Set<String> seenIds = <String>{};
  for (final SettingsDestination destination in destinations) {
    if (!destination.isVisible(context)) continue;
    _forEachItemDeep(destination, seenIds, (SettingsItem item) {
      final VideoPlacement? placement = item.video;
      if (placement == null) return;
      grouped.putIfAbsent(placement.group, () => <SettingsItem>[]).add(item);
    });
  }
  for (final List<SettingsItem> items in grouped.values) {
    items.sort(
      (SettingsItem a, SettingsItem b) =>
          a.video!.order.compareTo(b.video!.order),
    );
  }
  return _freezeGroups(grouped);
}

/// 把某个 [VideoGroup] 的 item 包装成一个可被 SettingsRenderer 渲染的 destination。
/// 与 reader 版不同：按 [VideoPlacement.section] 把相邻同名条目并入同一个带标题小节
/// （mpv 组的「画质 / 画面几何 / 色彩均衡」等），复刻旧手写面板的组内分区结构。
@writesSyncKernelTable
SettingsDestination buildVideoGroupDestination(
  SettingsContext context,
  VideoGroup group,
  String title,
) {
  final List<SettingsItem> items =
      collectVideoItems(context)[group] ?? <SettingsItem>[];
  final List<SettingsSection> sections = <SettingsSection>[];
  String? sectionTitle;
  List<SettingsItem> pending = <SettingsItem>[];
  void flush() {
    if (pending.isEmpty) return;
    sections.add(SettingsSection(title: sectionTitle, items: pending));
    pending = <SettingsItem>[];
  }

  for (final SettingsItem item in items) {
    final String? next = item.video!.section;
    if (pending.isNotEmpty && next != sectionTitle) flush();
    sectionTitle = next;
    pending.add(item);
  }
  flush();
  return SettingsDestination(
    id: SettingsDestinationId.videoQuickSettings,
    title: title,
    icon: FushiIcons.settings,
    sections: sections.isEmpty
        ? <SettingsSection>[const SettingsSection(items: <SettingsItem>[])]
        : sections,
  );
}

@writesSyncKernelTable
SettingsDestination buildReaderQuickSettingsDestination(
  SettingsContext context,
) {
  final Map<ReaderGroup, List<SettingsItem>> grouped = collectReaderItems(
    context,
  );
  SettingsSection sectionFor(ReaderGroup group, String title) {
    return SettingsSection(
      title: title,
      items: grouped[group] ?? <SettingsItem>[],
    );
  }

  return SettingsDestination(
    id: SettingsDestinationId.readerQuickSettings,
    title: t.reader_settings_section,
    summary: t.source_description_epub,
    icon: FushiIcons.settings,
    sections: <SettingsSection>[
      sectionFor(ReaderGroup.layout, t.section_layout),
      sectionFor(ReaderGroup.behavior, t.settings_destination_reading_controls),
      sectionFor(ReaderGroup.lookup, t.settings_destination_lookup),
      sectionFor(ReaderGroup.audiobook, t.section_audiobook),
    ].where((SettingsSection s) => s.items.isNotEmpty).toList(growable: false),
  );
}
