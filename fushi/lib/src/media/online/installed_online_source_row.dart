import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_sliver_reorderable_list.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/language_names.dart';

// 已装在线源列表（「浏览 › 来源」与各库页「来源」子标签）三域共用的行与分组。
//
// 漫画 / 视频（Mihon / Aniyomi，`MihonInstalledSourcesSection`）、小说
// （LNReader，`LnReaderInstalledSourcesSection`）与内置 mokuro.moe 行
// （`MokuroMoeSourceRow`）同一种行形态（2026-12-25 重设计，板 s1 / q1 / e7）：
//
// - 平铺的一行：多边形首字标记、名称、一行说明（语言 · 站点；要登录 / 要验证 / 已停用
//   时直接写出来）；
// - 行尾依次是「登录 / 去验证」（需要时才有）、设置、「⋯」、开关；窄屏把设置收进「⋯」；
// - 置顶组与其余组各自一组（[InstalledSourcesGroup]），拖整行重排（鼠标按下即拖、触摸
//   长按），菜单里另有上移 / 下移；搜索 / 筛选生效时不可拖（筛选后的顺序不是真实顺序）。

/// 状态筛选（只影响显示，不改数据）。
enum OnlineSourceStatusFilter { all, enabled, disabled }

/// 来源语言给人看的写法：语言码（`ja` / `pt-BR` / `zh-hans`）按界面语言写成名字，
/// `all` 是「多语言」；LNReader 一类直接给语言名（`English`）的原样显示。
String onlineSourceLanguageLabel(String language) {
  final String value = language.trim();
  final String key = value.toLowerCase().replaceAll('_', '-');
  if (key == 'all' || key == 'multi') return t.discovery_source_language_multi;
  if (key == 'other') return t.online_sources_rest_header;
  if (!RegExp(r'^[a-z]{2,3}(-[a-z0-9]{2,8})*$').hasMatch(key)) return value;
  final List<String> parts = key.split('-');
  final String uiTag = LocaleSettings.currentLocale.languageTag;
  final String base = languageDisplayName(parts.first, uiTag: uiTag);
  // 名字表里没有的码：照旧大写原样。
  if (base == parts.first) return value.toUpperCase();
  if (parts.length == 1) return base;
  if (parts.first == 'zh') {
    if (parts[1] == 'hans' || parts[1] == 'cn' || parts[1] == 'sg') {
      return t.font_library_script_simplified_chinese;
    }
    if (parts[1] == 'hant' || parts[1] == 'tw' || parts[1] == 'hk') {
      return t.font_library_script_traditional_chinese;
    }
  }
  final String region = regionDisplayName(
    parts.last.toUpperCase(),
    uiTag: uiTag,
  );
  return '$base ($region)';
}

/// 一组语言的摘要：不超过 [maxShown] 种就列名字，再多写「多语言 · N 个语言」。
String onlineSourceLanguageSummary(
  Iterable<String> languages, {
  int maxShown = 3,
}) {
  final List<String> values = onlineSourceLanguages(languages);
  if (values.length > maxShown) {
    return t.online_source_language_count(n: values.length);
  }
  return values.map(onlineSourceLanguageLabel).join(' / ');
}

/// [languages] 去重（不分大小写）、去空、按显示名排序后的语言列表（筛选 chip 用）。
List<String> onlineSourceLanguages(Iterable<String> languages) {
  final Map<String, String> byKey = <String, String>{};
  for (final String raw in languages) {
    final String value = raw.trim();
    if (value.isEmpty) continue;
    byKey.putIfAbsent(value.toLowerCase(), () => value);
  }
  final List<String> result = byKey.values.toList()
    ..sort(
      (String a, String b) =>
          onlineSourceLanguageLabel(a).compareTo(onlineSourceLanguageLabel(b)),
    );
  return result;
}

/// 一个源是否通过当前筛选（[languageFilter] 为 null = 不限语言，比较不分大小写）。
bool matchesOnlineSourceFilter({
  required bool enabled,
  required String language,
  required OnlineSourceStatusFilter status,
  required String? languageFilter,
}) {
  final bool statusOk = switch (status) {
    OnlineSourceStatusFilter.all => true,
    OnlineSourceStatusFilter.enabled => enabled,
    OnlineSourceStatusFilter.disabled => !enabled,
  };
  if (!statusOk) return false;
  if (languageFilter == null) return true;
  return language.trim().toLowerCase() == languageFilter.trim().toLowerCase();
}

/// 搜索 / 筛选生效时的一行说明：此刻不能拖拽排序。
class OnlineSourcesReorderDisabledHint extends StatelessWidget {
  const OnlineSourcesReorderDisabledHint({super.key});

  @override
  Widget build(BuildContext context) {
    final Color color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: <Widget>[
          FushiIcon(FushiIcons.info, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              t.font_library_reorder_filtered_hint,
              style: context.fushiType.bodySmall.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// 行里要用户动手的事（登录 / 去验证）：说明换掉副标题，按钮直接放在行上。
@immutable
class InstalledSourceNotice {
  const InstalledSourceNotice({
    required this.message,
    this.actionLabel,
    this.onAction,
    this.actionKey,
  });

  final String message;

  /// null = 只有说明，本机没有能做的事。
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? actionKey;
}

/// 一个已装在线源的一行。
///
/// 与设计系统无关：分外观的部分在 [FushiFlatRow] / [FushiPolygonMark] / [FushiSwitch]。
class InstalledOnlineSourceRow extends StatelessWidget {
  const InstalledOnlineSourceRow({
    required this.index,
    required this.count,
    required this.title,
    required this.enabled,
    required this.onEnabledChanged,
    super.key,
    this.rowKey,
    this.language,
    this.detail,
    this.pinned = false,
    this.notice,
    this.onOpen,
    this.onSettings,
    this.settingsKey,
    this.menuKey,
    this.menuActions = const <FushiFlatMenuAction>[],
  });

  /// 显示位置（[InstalledRowPlace]）。
  final int index;
  final int count;

  /// 挂在 [FushiFlatRow] 上的 key（测试按它找行）。
  final Key? rowKey;
  final String title;
  final bool enabled;

  /// null = 开关只读（偏好未就绪）。
  final ValueChanged<bool>? onEnabledChanged;

  /// 语言（已经是给人看的写法）。
  final String? language;

  /// 语言之后的说明：扩展名 / 站点。
  final String? detail;
  final bool pinned;
  final InstalledSourceNotice? notice;

  /// 点行进该源；只在已启用时生效（停用的源不可点）。
  final VoidCallback? onOpen;

  /// 来源设置；null = 这个源没有设置。
  final VoidCallback? onSettings;
  final Key? settingsKey;
  final Key? menuKey;
  final List<FushiFlatMenuAction> menuActions;

  /// 行宽低于此值时设置收进「⋯」、副标题写出「置顶」（窄屏不画组标题）。
  static const double narrowLayoutBreakpoint = 560;

  @override
  Widget build(BuildContext context) => FushiFlatRow(
    key: rowKey,
    index: index,
    count: count,
    onTap: enabled ? onOpen : null,
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => _buildRow(
        context,
        narrow: constraints.maxWidth < narrowLayoutBreakpoint,
      ),
    ),
  );

  Widget _buildRow(BuildContext context, {required bool narrow}) {
    final FushiMotionScheme motion = context.fushiMotion;
    final InstalledSourceNotice? notice = enabled ? this.notice : null;
    final String subtitle =
        notice?.message ??
        <String>[
          if (language case final String value when value.trim().isNotEmpty)
            value.trim(),
          if (detail case final String value when value.trim().isNotEmpty)
            value.trim(),
          if (!enabled) t.online_sources_filter_disabled,
          if (narrow && pinned) t.mihon_source_pin,
        ].join(' · ');
    Widget fade(Widget child) => AnimatedOpacity(
      opacity: enabled ? 1 : 0.65,
      duration: motion.effectsDefault.duration,
      curve: motion.effectsDefault.curve,
      child: child,
    );
    final VoidCallback? settings = onSettings;
    final List<FushiFlatMenuAction> actions = <FushiFlatMenuAction>[
      if (narrow && settings != null)
        FushiFlatMenuAction(
          key: settingsKey,
          label: t.mihon_source_preferences,
          icon: FushiIcons.settings,
          onTap: settings,
        ),
      ...menuActions,
    ];
    final String? action = notice?.actionLabel;
    return FushiFlatRowLayout(
      mark: fade(FushiPolygonMark(name: title)),
      text: fade(
        FushiFlatRowText(
          title: title,
          subtitle: subtitle,
          // 窄屏放不下时折一行：用户靠扩展名认源，截断等于没写。
          subtitleMaxLines: narrow ? 3 : 1,
        ),
      ),
      trailing: <Widget>[
        if (action != null)
          FushiTextButton(
            key: notice?.actionKey,
            size: FushiButtonSize.s,
            onPressed: notice?.onAction,
            child: Text(
              action,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        if (!narrow && settings != null)
          FushiIconButton(
            key: settingsKey,
            icon: FushiIcons.settings,
            size: 20,
            tooltip: t.mihon_source_preferences,
            onTap: settings,
          ),
        if (actions.isNotEmpty)
          KeyedSubtree(
            key: menuKey,
            child: FushiFlatOverflowMenu(actions: actions),
          ),
        SizedBox(width: narrow ? 4 : 8),
        FushiSwitch(value: enabled, onChanged: onEnabledChanged),
      ],
    );
  }
}

/// 一行在它那张列表里的位置（含内置行）：分隔线与 Apple 卡片的圆角按它画。
typedef InstalledRowPlace = ({int index, int count});

/// 内置行的构造器。
typedef InstalledBuiltinRowBuilder =
    Widget Function(BuildContext context, InstalledRowPlace place);

/// 组内一行的构造器：[index] 是它在可拖排的那些行里的下标，[place] 是显示位置。
typedef InstalledSourceRowBuilder<T> =
    Widget Function(
      BuildContext context,
      T item,
      int index,
      InstalledRowPlace place,
    );

/// 一组已装源（置顶组 / 其余组）：可选标题 + 平铺列表，组内拖拽重排。**是 sliver**，
/// 直接挂进外层 `CustomScrollView` / `SliverMainAxisGroup`。
///
/// 🔴 必须懒建（#E5IZOyVcbm）：批量装完一个完整仓库就有一千多行已装源，此前整组是
/// `SliverToBoxAdapter` 里的一列，视口裁不掉屏外行——每行都布局、绘制、留在合成树里，
/// 浏览页空闲时合成树堆到 PictureLayer×6593 / OpacityLayer×4395 / ClipPathLayer×1098。
/// 现在行走 [SliverList.builder] / [FushiSliverReorderableList]，只建可见的那十几行。
///
/// [reorderable] 为 true 且多于一行时用 [FushiSliverReorderableList]（自实现的懒建
/// 重排 sliver，在 `FushiAppUiScale` 祖先缩放下不漂移，鼠标按下即拖、触摸长按再拖），
/// 只在本组内拖；落点后 [onReorder] 收到整组的新顺序，由调用方批量回写。
///
/// 每行包一层 [FushiStaggeredEntrance]（序号从 [entranceOffset] 起），调用方在外层
/// 挂 [FushiEntranceScope]。
class InstalledSourcesGroup<T> extends StatelessWidget {
  const InstalledSourcesGroup({
    required this.items,
    required this.keyOf,
    required this.rowBuilder,
    required this.reorderable,
    required this.onReorder,
    super.key,
    this.header,
    this.leading = const <InstalledBuiltinRowBuilder>[],
    this.entranceOffset = 0,
  });

  final List<T> items;

  /// 行身份（懒建列表找回元素、拖拽时的稳定 key）。
  final String Function(T item) keyOf;
  final InstalledSourceRowBuilder<T> rowBuilder;
  final bool reorderable;
  final void Function(List<T> reordered) onReorder;

  /// 组标题；null 不画。
  final Widget? header;

  /// 排在 [items] 之前、不参与拖排的内置行（漫画：mokuro.moe），与本组同一张列表。
  final List<InstalledBuiltinRowBuilder> leading;
  final int entranceOffset;

  @override
  Widget build(BuildContext context) {
    final int count = items.length;
    final int offset = leading.length;
    final int total = offset + count;
    final bool drag = reorderable && count > 1;
    Widget row(BuildContext context, int index) => FushiStaggeredEntrance(
      index: entranceOffset + offset + index,
      child: rowBuilder(context, items[index], index, (
        index: offset + index,
        count: total,
      )),
    );
    final Widget body;
    if (drag) {
      body = FushiSliverReorderableList(
        itemCount: count,
        keyForIndex: (int index) =>
            ValueKey<String>('online_source_drag_${keyOf(items[index])}'),
        onReorder: (int from, int to) {
          final List<T> reordered = List<T>.of(items);
          final T moved = reordered.removeAt(from);
          reordered.insert(to, moved);
          onReorder(reordered);
        },
        itemBuilder: row,
      );
    } else {
      final Map<String, int> indexOfKey = <String, int>{
        for (int i = 0; i < count; i++) 'online_source_${keyOf(items[i])}': i,
      };
      body = SliverList.builder(
        itemCount: count,
        findChildIndexCallback: (Key key) =>
            key is ValueKey<String> ? indexOfKey[key.value] : null,
        itemBuilder: (BuildContext context, int i) => KeyedSubtree(
          key: ValueKey<String>('online_source_${keyOf(items[i])}'),
          child: row(context, i),
        ),
      );
    }
    return SliverMainAxisGroup(
      slivers: <Widget>[
        if (header case final Widget header) SliverToBoxAdapter(child: header),
        if (leading.isNotEmpty)
          SliverList.builder(
            itemCount: offset,
            itemBuilder: (BuildContext context, int i) =>
                FushiStaggeredEntrance(
                  index: entranceOffset + i,
                  child: leading[i](context, (index: i, count: total)),
                ),
          ),
        body,
      ],
    );
  }
}

/// 加载中：几行与真实行同轮廓的骨架。
class InstalledSourcesSkeleton extends StatelessWidget {
  const InstalledSourcesSkeleton({super.key, this.rows = 4});

  final int rows;

  @override
  Widget build(BuildContext context) => FushiSkeletonShimmer(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < rows; i++)
          FushiFlatRow(
            index: i,
            count: rows,
            child: const Row(
              children: <Widget>[
                FushiSkeleton(
                  width: kFushiPolygonMarkSize,
                  height: kFushiPolygonMarkSize,
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                ),
                SizedBox(width: 16),
                FushiSkeleton(width: 160, height: 16),
                Spacer(),
                FushiSkeleton(
                  width: 52,
                  height: 28,
                  borderRadius: BorderRadius.all(Radius.circular(14)),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}
