import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/manga/extension_management_tile.dart'
    show ExtensionMonogram;
import 'package:fushi/src/pages/implementations/library_filter_dropdown.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';

import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_sliver_reorderable_list.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';

// 已装在线源列表（「浏览 › 来源」与各库页「来源」子标签）三域共用的 M3E 积木。
//
// 漫画 / 视频（Mihon / Aniyomi，`MihonInstalledSourcesSection`）、小说
// （LNReader，`LnReaderInstalledSourcesSection`）与内置 mokuro.moe 行
// （`MokuroMoeSourceRow`）同一种行形态：
//
// - 独立圆角卡片（拼贴改版 2026-11-16）：行首按源名取色的首字色块、名称、副标题 =
//   语言 tag + 扩展名 / 站点，行尾 M3E 开关；窄行（手机）标题独占一行、动作挪到
//   第二层，名字不被截断；
// - 行尾只留一个主要动作（来源偏好）+ 「⋯」菜单（登录 / 置顶 / 上移下移 / 清数据），
//   宽窄同形——此前宽行把六个图标按钮铺成一排，标题被挤到只剩几个字；
// - 置顶组与其余组各自一组（[InstalledSourcesGroup]），组内可拖拽重排；搜索 /
//   筛选生效时不可拖（筛选后的顺序不是真实顺序）。

/// 「⋯」菜单里的一项。
class OnlineSourceMenuAction {
  const OnlineSourceMenuAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.key,
    this.destructive = false,
  });

  /// 挂在 [PopupMenuItem] 上（测试 / 焦点驱动按它找菜单项）。
  final Key? key;
  final String label;
  final IconData icon;

  /// 为 null 表示当前不可用（组首的「上移」、组尾的「下移」）：菜单里是禁用项，
  /// 不是消失——位置稳定，键盘用户不会摸不着。
  final VoidCallback? onTap;

  /// 破坏性动作（清数据）：菜单里用 error 色。
  final bool destructive;
}

/// 状态筛选（只影响显示，不改数据）。
enum OnlineSourceStatusFilter { all, enabled, disabled }

/// 语言 tag 的显示：语言码（`ja` / `zh-hans`）一律大写；LNReader 一类直接给语言
/// 名（`English`）的原样显示。
String onlineSourceLanguageLabel(String language) {
  final String value = language.trim();
  final bool looksLikeCode =
      value.length <= 3 ||
      RegExp(r'^[A-Za-z]{2,3}([-_][A-Za-z0-9]+)*$').hasMatch(value);
  return looksLikeCode ? value.toUpperCase() : value;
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

/// 搜索框下的一行筛选：状态分段（全部 / 已启用 / 已停用）+ 语言下拉胶囊。
///
/// 拼贴改版（2026-11-16）：此前状态与每一种语言都是并排的 choice chip，语言一多
/// 整行横滚、被页面右缘切掉；现在状态是设计系统分段（[adaptiveSegmentedButton]，
/// MD3 胶囊 / Apple 分段），语言收进下拉（[LibraryFilterDropdown]，少于两种语言时
/// 不出）。两个维度各自独立：切状态不清语言，语言下拉自带「全部语言」。
///
/// key：分段文字 `online_sources_filter_all|enabled|disabled`；语言胶囊
/// `online_sources_filter_language`，菜单项 `online_sources_filter_lang_<小写语言>`
/// （「全部语言」= `_all`）。
class OnlineSourcesFilterBar extends StatelessWidget {
  const OnlineSourcesFilterBar({
    required this.status,
    required this.language,
    required this.languages,
    required this.onChanged,
    super.key,
  });

  final OnlineSourceStatusFilter status;
  final String? language;

  /// 可选语言（[onlineSourceLanguages] 的结果）；少于两种时不出语言下拉。
  final List<String> languages;
  final void Function(OnlineSourceStatusFilter status, String? language)
  onChanged;

  @override
  Widget build(BuildContext context) {
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    // 当前语言按不分大小写对回 [languages] 里的那一项（下拉的选中值要同一实例）。
    String? selectedLanguage;
    for (final String value in languages) {
      if (language != null && value.toLowerCase() == language!.toLowerCase()) {
        selectedLanguage = value;
      }
    }
    ButtonSegment<OnlineSourceStatusFilter> segment(
      OnlineSourceStatusFilter value,
      String label,
    ) => ButtonSegment<OnlineSourceStatusFilter>(
      value: value,
      label: Text(
        label,
        key: ValueKey<String>('online_sources_filter_${value.name}'),
      ),
    );
    return FocusTraversalGroup(
      child: Wrap(
        spacing: gap,
        runSpacing: gap,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          // 分段在有界宽下会撑满（Apple 形态），收成内容宽，与语言胶囊同一行。
          IntrinsicWidth(
            child: adaptiveSegmentedButton<OnlineSourceStatusFilter>(
              context: context,
              segments: <ButtonSegment<OnlineSourceStatusFilter>>[
                segment(
                  OnlineSourceStatusFilter.all,
                  t.online_sources_filter_all,
                ),
                segment(
                  OnlineSourceStatusFilter.enabled,
                  t.online_sources_filter_enabled,
                ),
                segment(
                  OnlineSourceStatusFilter.disabled,
                  t.online_sources_filter_disabled,
                ),
              ],
              selected: <OnlineSourceStatusFilter>{status},
              onSelectionChanged: (Set<OnlineSourceStatusFilter> next) {
                if (next.isEmpty) return;
                onChanged(next.first, language);
              },
            ),
          ),
          // 下拉在 Wrap 的宽松约束下会撑满整行、独占一行（用户 2026-11-16「来源
          // 这个语言也很占位置」）；收成内容宽，与状态分段同一行。
          if (languages.length > 1)
            IntrinsicWidth(
              child: LibraryFilterDropdown<String>(
                key: const ValueKey<String>('online_sources_filter_language'),
                value: selectedLanguage,
                options: languages,
                labelOf: onlineSourceLanguageLabel,
                title: t.mihon_extension_language_filter,
                allLabel: t.mihon_extension_language_all,
                itemKeyOf: (String? value) => ValueKey<String>(
                  'online_sources_filter_lang_${value?.toLowerCase() ?? 'all'}',
                ),
                onSelected: (String? value) => onChanged(status, value),
              ),
            ),
        ],
      ),
    );
  }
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

/// 一个已装在线源的一行（独立圆角卡片）。
///
/// [index] / [count] 是组内位置（「上移 / 下移」的边界由调用方据此判断）；卡与
/// 卡之间的缝由外层 [InstalledSourcesGroup] 统一插（拖拽浮层只包卡片本身）。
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
    this.onOpen,
    this.primaryAction,
    this.menuKey,
    this.menuActions = const <OnlineSourceMenuAction>[],
    this.dragEnabled = false,
  });

  final int index;
  final int count;

  /// 挂在行内 [FushiListItem] 上的 key（测试按它找行）。
  final Key? rowKey;
  final String title;
  final bool enabled;

  /// null = 开关只读（偏好未就绪）。
  final ValueChanged<bool>? onEnabledChanged;
  final String? language;

  /// 副标题 tag 之后的文字：扩展包名 / 站点。
  final String? detail;
  final bool pinned;

  /// 点行进该源；只在已启用时生效（停用的源不可点，与此前同一口径）。
  final VoidCallback? onOpen;

  /// 行尾唯一的常驻动作（来源偏好）。
  final Widget? primaryAction;
  final Key? menuKey;
  final List<OnlineSourceMenuAction> menuActions;

  /// 行尾显示拖拽把手（组内可拖时）。手势由外层 [FushiSliverReorderableList] 负责：
  /// 鼠标按下即拖、触摸长按再拖。
  final bool dragEnabled;

  /// 行宽低于此值（手机竖屏 360–430dp 的卡片宽都在内）改用两层排布。
  ///
  /// 单层时行首开关 + 行尾三个 48dp 动作只给文字列留 ~80dp：「AnimeWorld India」
  /// 被拆成「AnimeWo / rld India」，扩展名「Anime Blkom」被截成「Anim / e Bl…」，
  /// 用户靠这两个名字认源，截断等于没写。两层时标题独占整行宽度（最多两行），
  /// 第二层是语言 tag + 扩展名 / 站点（按需换行）+ 行尾动作；动作命中区不变。
  static const double narrowLayoutBreakpoint = 440;

  @override
  Widget build(BuildContext context) {
    final FushiMotionScheme motion = context.fushiMotion;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? lang = language?.trim();
    final String? detailText = detail?.trim();
    final bool hasLang = lang != null && lang.isNotEmpty;
    final bool hasDetail = detailText != null && detailText.isNotEmpty;
    final double contentOpacity = enabled ? 1 : 0.6;

    Widget fade(Widget child) => AnimatedOpacity(
      opacity: contentOpacity,
      duration: motion.effectsDefault.duration,
      curve: motion.effectsDefault.curve,
      child: child,
    );

    // 启停：标题与副标题的淡出走 effects 弹簧（透明度不过冲）。
    final Widget titleWidget = fade(
      Row(
        children: <Widget>[
          // 置顶：钉子图标随 spatial 弹簧展开 / 收起。
          FushiAnimatedSize(
            duration: motion.spatialFast.duration,
            curve: motion.spatialFast.curve,
            alignment: AlignmentDirectional.centerStart,
            child: pinned
                ? Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: FushiIcon(
                      FushiIcons.filled(FushiIcons.pin),
                      size: 16,
                      color: cs.primary,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          Flexible(
            child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );

    // 语言 tag + 扩展名 / 站点：Wrap 而不是 Row——放不下时扩展名整段折到 tag
    // 下一行拿满宽度，而不是挤在 tag 右边被拆字截断。
    final Widget? metaWidget = !hasLang && !hasDetail
        ? null
        : fade(
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (hasLang)
                  FushiTag(
                    text: onlineSourceLanguageLabel(lang),
                    tone: FushiTagTone.neutral,
                    dense: true,
                  ),
                if (hasDetail)
                  Text(
                    detailText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          );

    final Widget actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (primaryAction != null) primaryAction!,
        if (menuActions.isNotEmpty)
          FushiPopupMenuButton<OnlineSourceMenuAction>(
            key: menuKey,
            tooltip: t.common_more_actions,
            icon: const FushiIcon(FushiIcons.more),
            onSelected: (OnlineSourceMenuAction action) => action.onTap?.call(),
            itemBuilder: (BuildContext context) =>
                <PopupMenuEntry<OnlineSourceMenuAction>>[
                  for (final OnlineSourceMenuAction action in menuActions)
                    PopupMenuItem<OnlineSourceMenuAction>(
                      key: action.key,
                      value: action,
                      enabled: action.onTap != null,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          FushiIcon(
                            action.icon,
                            size: 20,
                            color: action.destructive ? cs.error : null,
                          ),
                          const SizedBox(width: 12),
                          Flexible(
                            child: Text(
                              action.label,
                              style: action.destructive
                                  ? TextStyle(color: cs.error)
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
          ),
      ],
    );

    final bool openable = enabled && onOpen != null;
    // 拼贴改版（2026-11-16）：每个源一张独立圆角卡片，行首是按源名取色的首字
    // 色块（停用时淡出），开关挪到行尾——行首的色块才是「这是哪个源」的视觉锚点，
    // 开关是状态，不该占在最前面。可点（已启用）的卡悬停轻抬、按压下沉。
    return FushiHoverLift(
      enabled: openable,
      scale: 1.01,
      builder: (BuildContext context, bool _) => FushiCard(
        padding: EdgeInsets.zero,
        onTap: openable ? onOpen : null,
        pressScale: openable,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool narrow = constraints.maxWidth < narrowLayoutBreakpoint;
            final Widget switchWidget = FushiSwitch(
              value: enabled,
              onChanged: onEnabledChanged,
            );
            final Widget leading = ExtensionMonogram(
              name: title,
              dimmed: !enabled,
            );
            // 把手自带 32dp 圆形命中框，不再额外垫 4dp。
            final Widget trailingEnd = Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const SizedBox(width: 4),
                switchWidget,
                if (dragEnabled) const FushiDragHandle(),
              ],
            );
            if (!narrow) {
              return FushiListItem(
                key: rowKey,
                titleMaxLines: 2,
                subtitleMaxLines: 2,
                leading: leading,
                title: titleWidget,
                subtitle: metaWidget,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[actions, trailingEnd],
                ),
              );
            }
            // 两层：第一层 = 标题 + 开关 / 把手（仍在行尾）；第二层 = 语言 / 扩展名
            // + 来源偏好 / ⋯。开关不放进 FushiListItem.trailing：那样它会占掉
            // 两层文字列共同的宽度，360dp 上扩展名被挤到逐字折行、截成「Anime B…」，
            // 而用户正是靠扩展名认出源。
            return FushiListItem(
              key: rowKey,
              titleMaxLines: 2,
              subtitleMaxLines: 2,
              leading: leading,
              title: Row(
                children: <Widget>[
                  Expanded(child: titleWidget),
                  trailingEnd,
                ],
              ),
              subtitle: Row(
                children: <Widget>[
                  Expanded(child: metaWidget ?? const SizedBox.shrink()),
                  // 动作图标的字号 / 颜色与单层行尾一致（FushiListItem 只给
                  // trailing 套 metadata 样式，这里在 subtitle 里自己套 IconTheme）。
                  IconTheme.merge(
                    data: IconThemeData(color: cs.onSurfaceVariant),
                    child: actions,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 组内一行的构造器：[dragEnabled] 为 true 时行尾应显示拖拽把手。
typedef InstalledSourceRowBuilder<T> =
    Widget Function(
      BuildContext context,
      T item,
      int index,
      int count,
      bool dragEnabled,
    );

/// 一组已装源（置顶组 / 其余组）：可选小标题 + 分段列表，组内拖拽重排。**是 sliver**，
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
    this.entranceOffset = 0,
  });

  final List<T> items;

  /// 行身份（懒建列表找回元素、拖拽时的稳定 key）。
  final String Function(T item) keyOf;
  final InstalledSourceRowBuilder<T> rowBuilder;
  final bool reorderable;
  final void Function(List<T> reordered) onReorder;

  /// 组小标题；null 不显示。
  final String? header;
  final int entranceOffset;

  @override
  Widget build(BuildContext context) {
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    final int count = items.length;
    final bool drag = reorderable && count > 1;
    Widget row(BuildContext context, int index) => FushiStaggeredEntrance(
      index: entranceOffset + index,
      child: rowBuilder(context, items[index], index, count, drag),
    );
    final Widget body;
    if (drag) {
      body = FushiSliverReorderableList(
        itemCount: count,
        spacing: gap,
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
          child: Padding(
            padding: EdgeInsets.only(top: i > 0 ? gap : 0),
            child: row(context, i),
          ),
        ),
      );
    }
    final String? title = header;
    return SliverMainAxisGroup(
      slivers: <Widget>[
        if (title != null)
          SliverToBoxAdapter(
            child: FushiSectionTitle.group(
              title,
              trailing: Text(
                '$count',
                style: context.fushiType.labelMedium.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        body,
      ],
    );
  }
}

/// 加载中：三行与真实行同轮廓的骨架。
class InstalledSourcesSkeleton extends StatelessWidget {
  const InstalledSourcesSkeleton({super.key, this.rows = 3});

  final int rows;

  @override
  Widget build(BuildContext context) {
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    return FushiSkeletonShimmer(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < rows; i++) ...<Widget>[
            if (i > 0) SizedBox(height: gap),
            FushiSkeleton(height: 72, borderRadius: FushiM3eShape.cardRadius),
          ],
        ],
      ),
    );
  }
}
