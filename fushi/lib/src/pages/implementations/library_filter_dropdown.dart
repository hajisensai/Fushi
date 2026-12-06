import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_control_metrics.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingToolbarSurface;
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/apple_sidebar_library_host.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show fushiAppleUsesMacMetrics;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_popup_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 库页搜索栏右侧的单选下拉筛选（书架与漫画库的阅读状态、游戏库的游玩状态共用；
/// 视频库的几个下拉复用 [LibraryFilterChip] 视觉）。
///
/// [value] 为 null = 不筛选。chip 在不筛选时显示维度名 [title]、不描主色；菜单里
/// 同一档位显示 [allLabel]（chip 回答「这个下拉管什么」，菜单项回答「选了会怎
/// 样」）。null 不能直接当菜单值——[PopupMenuButton] 把 null 结果当成「取消」，
/// 「全部」项永远选不中——所以菜单值统一包一层 [_FilterChoice]。
class LibraryFilterDropdown<T extends Object> extends StatelessWidget {
  const LibraryFilterDropdown({
    required this.value,
    required this.options,
    required this.labelOf,
    required this.title,
    required this.allLabel,
    required this.onSelected,
    super.key,
    this.itemKeyOf,
  });

  final T? value;

  /// 菜单项的 key（测试 / 焦点驱动按它找项）；参数 null = 「全部」项。缺省不挂。
  final Key? Function(T? value)? itemKeyOf;

  /// 「全部」之后的菜单项顺序。
  final List<T> options;
  final String Function(T value) labelOf;
  final String title;
  final String allLabel;
  final ValueChanged<T?> onSelected;

  @override
  Widget build(BuildContext context) {
    final T? current = value;
    return FushiPopupMenuButton<_FilterChoice<T>>(
      tooltip: title,
      initialValue: _FilterChoice<T>(current),
      onSelected: (_FilterChoice<T> choice) => onSelected(choice.value),
      itemBuilder: (BuildContext context) => <PopupMenuEntry<_FilterChoice<T>>>[
        PopupMenuItem<_FilterChoice<T>>(
          key: itemKeyOf?.call(null),
          value: _FilterChoice<T>(null),
          child: Text(allLabel),
        ),
        for (final T option in options)
          PopupMenuItem<_FilterChoice<T>>(
            key: itemKeyOf?.call(option),
            value: _FilterChoice<T>(option),
            child: Text(labelOf(option)),
          ),
      ],
      child: LibraryFilterChip(
        label: current == null ? title : labelOf(current),
        active: current != null,
      ),
    );
  }
}

@immutable
class _FilterChoice<T extends Object> {
  const _FilterChoice(this.value);

  final T? value;

  @override
  bool operator ==(Object other) =>
      other is _FilterChoice<T> && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

/// 库页工具行里筛选胶囊的高度：与并排的搜索框同高（[fushiInlineControlHeight]：
/// MD3 40 / Apple 36），同一行中线一致（用户 2026-10-04：并排控件要一样高）。
double libraryFilterChipHeight(BuildContext context) =>
    fushiInlineControlHeight(context);

/// 库页搜索框高度，见 [libraryFilterChipHeight]。
double librarySearchFieldHeight(BuildContext context) =>
    fushiInlineControlHeight(context);

/// 下拉筛选 chip 视觉（书架 / 漫画库 / 视频库 / 游戏库共用）。
///
/// MD3（M3 Expressive filter chip）：与搜索框同高的全胶囊；未激活 = surfaceContainerHigh
/// 填充（与并排的填充式搜索框同一语言）+ onSurfaceVariant 字；激活 =
/// secondaryContainer 填充 + 前置对勾 + onSecondaryContainer 字。
/// Apple：公共 pop-up 按钮外观 [FushiApplePopUpButtonFace]——iOS 27 是
/// `tertiarySystemFill` 灰填充胶囊（无描边、内容自适应宽、15pt + 上下双箭头），
/// macOS 27 宽窗是 `secondarySystemFill` 圆角 7 的 pop-up button（13pt）；高度
/// 与并排搜索框同为 [fushiInlineControlHeight]。激活 = 灰底加深一档 + semibold（不带强调色）。
///
/// @design dual
///
/// eink：primary / outline / onSurfaceVariant 全塌成前景色，激活与未激活逐像素
/// 相同；改反色填充表达激活（chipTheme / segmentedButtonTheme 同一套处理）。
class LibraryFilterChip extends StatelessWidget
    implements FushiShapedMenuTrigger {
  const LibraryFilterChip({
    required this.label,
    required this.active,
    super.key,
  });

  final String label;
  final bool active;

  /// 与下面画出来的胶囊同一个形状：[FushiPopupMenuButton] 用它裁剪悬停 / 按压
  /// 状态层（2026-10-05 用户反馈：灰色反馈范围与高亮 chip 对不上）。
  @override
  ShapeBorder menuTriggerShape(BuildContext context) =>
      _FilterChipFace.of(context).triggerShape(context);

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    if (eink) return _buildEink(context, colors);
    return _FilterChipFace.of(context).face(context, this);
  }

  /// M3E 筛选 chip：激活 = secondaryContainer 选中底 + 对勾，未激活 = 搜索面底。
  Widget _buildMaterial(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final double height = libraryFilterChipHeight(context);
    final Color foreground = active
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;
    final TextStyle? textStyle = Theme.of(context).textTheme.labelLarge
        ?.copyWith(
          color: foreground,
          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
        );
    final Widget row = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (active) ...<Widget>[
          Icon(Icons.check_rounded, size: 18, color: foreground),
          const SizedBox(width: 6),
        ],
        // 长档位名（德语等）在窄窗口里不能把整条工具栏撑溢出。
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 160),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          ),
        ),
        const SizedBox(width: 4),
        Icon(Icons.expand_more_rounded, size: 18, color: foreground),
      ],
    );
    return AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiSpringCurve.effects,
      height: height,
      padding: EdgeInsetsDirectional.only(start: active ? 8 : 12, end: 8),
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        color: active
            ? FushiDesignTokens.of(context).surfaces.selected
            : FushiDesignTokens.of(context).surfaces.search,
        shape: const StadiumBorder(),
      ),
      child: row,
    );
  }

  Widget _buildEink(BuildContext context, ColorScheme colors) {
    // 墨水屏：primary / outline 全塌成前景色，改反色填充表达激活。
    final Color foreground = active ? colors.surface : colors.onSurfaceVariant;
    return Container(
      height: libraryFilterChipHeight(context),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: active ? colors.onSurface : null,
        border: Border.all(color: active ? colors.primary : colors.outline),
        // 与并排的搜索框（`const OutlineInputBorder()`）同一个圆角来源。
        borderRadius: const OutlineInputBorder().borderRadius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // 长档位名（德语等）在窄窗口里不能把整条工具栏撑溢出。
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: foreground),
            ),
          ),
          FushiIcon(Icons.arrow_drop_down, size: 18, color: foreground),
        ],
      ),
    );
  }
}

/// 库页搜索框（书架 / 漫画库 / 视频库 / 游戏库共用一个形态）：共享 M3E 搜索栏
/// [FushiSearchBar]（MD3 填充胶囊、Apple 搜索胶囊），
/// 高度见 [librarySearchFieldHeight]。有搜索词时尾部出清除钮。搜索词只影响本次
/// 会话、不落库，由调用方持有 [controller]。
class LibrarySearchField extends StatelessWidget {
  const LibrarySearchField({
    required this.fieldKey,
    required this.controller,
    required this.hintText,
    required this.onChanged,
    required this.onClear,
    super.key,
  });

  /// 挂在输入框本体上的 key（测试 / 集成测试按它定位）。
  final Key? fieldKey;
  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;

  /// 清除按钮：调用方负责 `controller.clear()` 并清自己的搜索状态。
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    // 共享 M3E 搜索栏（FushiSearchBar）：形态与其它搜索框同一实现（MD3 填充
    // 胶囊 / Apple 搜索胶囊、紧凑清除钮），行为上补齐 IME 组字期间不过滤、
    // Esc 清空。高度仍按库页工具条的行内控件高。
    return SizedBox(
      height: librarySearchFieldHeight(context),
      child: FushiSearchBar(
        fieldKey: fieldKey,
        controller: controller,
        hintText: hintText,
        onQueryChanged: onChanged,
        onClear: onClear,
      ),
    );
  }
}

/// 库页工具行：搜索框 + 筛选胶囊组 + 行尾工具（多选 / 排序 / 刮削…）排成
/// **一条**整齐的行（用户 2026-10-04：原来搜索 / 筛选 / 工具分成三行，高度、
/// 对齐、间距各不相同，筛选换行后还居中）。
///
/// - 宽屏（≥ [wideBreakpoint]）：`[搜索 240–420] [筛选胶囊… 横滚] [工具]`——
///   筛选左对齐、放不下时横向滚动而不是换行；工具恒贴右。
/// - 窄屏：第一行 `[搜索(撑满)] [工具]`，第二行筛选胶囊整宽横滚。
///
/// - 窄屏且给了 [compactTrailing]：第一行搜索框**独占**整行（不与工具抢宽），
///   第二行 `[筛选胶囊… 横滚] [compactTrailing]`——行尾工具多的库页（游戏库：
///   刮削 / 排序 / 筛选 / 标签）在窄屏把次要动作收进溢出菜单，交给调用方装配。
///
/// 焦点顺序固定为 搜索 → 筛选 → 工具（[OrderedTraversalPolicy]），与布局无关。
/// 与下方内容的分隔靠留白，不画分隔线。
///
/// 对齐（2026-10-06 用户截图「顶部标签页和搜索栏没对齐」）：左右边距取页面
/// 统一页边（[FushiSpacingTokens.page]），与外壳大标题、浮动页签胶囊、内容卡片
/// 同一条左缘 / 右缘。Material（M3E）下行尾工具收进一枚与搜索框同高的悬浮
/// 按钮组胶囊（[FushiFloatingToolbarSurface]），不再是一排裸图标；Apple 下
/// [FushiToolbar] 自带分组玻璃胶囊，原样放。
/// 标记「这条库页工具行下面挂着 Apple iOS 档筛选行」：行尾的标签动作
/// （`FushiTagFilterBar(part: actions)`）据此不再重复出「筛选」与「管理标签」。
/// 纯数据通道，与设计系统分派无关。
class LibraryAppleFilterRowScope extends InheritedWidget {
  const LibraryAppleFilterRowScope({required super.child, super.key});

  static bool activeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<LibraryAppleFilterRowScope>() !=
      null;

  @override
  bool updateShouldNotify(LibraryAppleFilterRowScope oldWidget) => false;
}

class LibraryToolbar extends StatelessWidget {
  const LibraryToolbar({
    required this.search,
    this.filters = const <Widget>[],
    this.trailing,
    this.compactTrailing,
    this.filtersKey,
    this.compactKey,
    this.wideMiddle,
    this.appleFilterRow,
    super.key,
  });

  /// Apple iOS 档标题下的筛选行（「筛选」pull-down + 标签胶囊，方案 A 第 8
  /// 项，由调用方给 `FushiTagFilterBar(part: appleFilterRow)`）：只在 Apple
  /// 外壳、且侧栏不承载标签时排在工具行下面；M3E 不画。
  final Widget? appleFilterRow;

  static const double wideBreakpoint = 640;
  static const double _gap = 8;

  final Widget search;
  final List<Widget> filters;
  final Widget? trailing;

  /// 窄屏专用行尾工具（见类注释）；为 null 时窄屏沿用 [trailing] 贴在搜索框右侧。
  final Widget? compactTrailing;

  /// 挂在筛选横滚区上的 key。
  final Key? filtersKey;

  /// 窄屏布局时挂在整块工具条上的 key（测试按它判定走了窄屏两行布局）。
  final Key? compactKey;

  /// 宽屏且没有 [filters] 时，搜索框与行尾工具之间那段的内容（书架：横滚标签
  /// chip）。只在宽屏一行布局里出现；窄屏不画——调用方自己把它收到别处（书架
  /// 收进排序菜单），工具条在窄屏仍是 `[搜索][工具]` 一行。
  final Widget? wideMiddle;

  /// 行尾工具的容器：Material 下是与搜索框同高的悬浮按钮组胶囊。
  static Widget _trailingPill(BuildContext context, Widget child) =>
      FushiSkinSwitch(
        apple: (_) => child,
        material: (BuildContext context) => FushiFloatingToolbarSurface(
          height: librarySearchFieldHeight(context),
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: child,
        ),
      );

  Widget _filterStrip({required bool wide, required double hPad}) {
    return HorizontalDragScrollable(
      child: SingleChildScrollView(
        key: filtersKey,
        scrollDirection: Axis.horizontal,
        // 上下各留 4：玻璃胶囊的投影不被横滚区裁掉。
        padding: EdgeInsets.symmetric(horizontal: wide ? 0 : hPad, vertical: 4),
        child: Row(
          children: <Widget>[
            for (int i = 0; i < filters.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: _gap),
              filters[i],
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final bool wide = width >= wideBreakpoint;
        final double hPad = FushiDesignTokens.of(context).spacing.page;
        final Widget searchSlot = FocusTraversalOrder(
          order: const NumericFocusOrder(1),
          child: search,
        );
        final Widget? filterSlot = filters.isEmpty
            ? null
            : FocusTraversalOrder(
                order: const NumericFocusOrder(2),
                child: _filterStrip(wide: wide, hPad: hPad),
              );
        final Widget? trailingWidget = !wide && compactTrailing != null
            ? compactTrailing
            : trailing;
        final Widget? trailingSlot = trailingWidget == null
            ? null
            : FocusTraversalOrder(
                order: const NumericFocusOrder(3),
                child: _trailingPill(context, trailingWidget),
              );
        final Widget body;
        if (wide) {
          final double searchWidth = (width * 0.32).clamp(240.0, 420.0);
          body = Padding(
            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 4),
            child: Row(
              children: <Widget>[
                SizedBox(width: searchWidth, child: searchSlot),
                if (filterSlot != null) ...<Widget>[
                  const SizedBox(width: 12),
                  Expanded(child: filterSlot),
                ] else if (wideMiddle != null) ...<Widget>[
                  const SizedBox(width: 12),
                  Expanded(
                    child: FocusTraversalOrder(
                      order: const NumericFocusOrder(2),
                      child: wideMiddle!,
                    ),
                  ),
                ] else
                  const Spacer(),
                if (trailingSlot != null) ...<Widget>[
                  const SizedBox(width: _gap),
                  trailingSlot,
                ],
              ],
            ),
          );
        } else if (compactTrailing != null) {
          body = Padding(
            key: compactKey,
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: hPad),
                  child: searchSlot,
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: EdgeInsetsDirectional.only(end: hPad),
                  child: Row(
                    children: <Widget>[
                      Expanded(child: filterSlot ?? const SizedBox.shrink()),
                      trailingSlot!,
                    ],
                  ),
                ),
              ],
            ),
          );
        } else {
          body = Padding(
            key: compactKey,
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: hPad),
                  child: Row(
                    children: <Widget>[
                      Expanded(child: searchSlot),
                      if (trailingSlot != null) ...<Widget>[
                        const SizedBox(width: _gap),
                        trailingSlot,
                      ],
                    ],
                  ),
                ),
                if (filterSlot != null) ...<Widget>[
                  const SizedBox(height: 4),
                  filterSlot,
                ],
              ],
            ),
          );
        }
        final Widget? filterRow = appleFilterRow;
        Widget plain() =>
            FocusTraversalGroup(policy: OrderedTraversalPolicy(), child: body);
        // 筛选行只在 Apple 档画（M3E 的筛选在工具条 chip 里）。
        return FushiSkinSwitch(
          material: (_) => plain(),
          apple: (BuildContext context) {
            // macOS 档侧栏承载标签（侧栏标签节）时不画 iOS 档筛选行。
            if (filterRow == null ||
                ((AppleSidebarLibraryScope.maybeOf(context)?.sidebarMode ??
                        false) &&
                    fushiAppleUsesMacMetrics(context))) {
              return FocusTraversalGroup(
                policy: OrderedTraversalPolicy(),
                child: body,
              );
            }
            return LibraryAppleFilterRowScope(
              child: FocusTraversalGroup(
                policy: OrderedTraversalPolicy(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    body,
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(4),
                      child: filterRow,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 筛选 chip 的两套外观（样式契约）：画出来的 chip 与菜单裁剪悬停 / 按压状态层用的
/// 形状出自同一套，不会对不上（2026-10-05 用户反馈）。
sealed class _FilterChipFace implements FushiSkinStyle {
  const _FilterChipFace();

  static _FilterChipFace of(BuildContext context) =>
      fushiStyleBySkin<_FilterChipFace>(
        context,
        material: () => const _FilterChipMaterialFace(),
        apple: () => const _FilterChipAppleFace(),
      );

  /// 菜单裁剪状态层用的形状。
  ShapeBorder triggerShape(BuildContext context);

  /// chip 本体（墨水屏另由 [LibraryFilterChip] 自己画）。
  Widget face(BuildContext context, LibraryFilterChip chip);
}

/// M3E：胶囊（墨水屏是与并排搜索框同一来源的输入框圆角矩形）。
final class _FilterChipMaterialFace extends _FilterChipFace {
  const _FilterChipMaterialFace();

  @override
  ShapeBorder triggerShape(BuildContext context) => isEinkTheme(context)
      ? RoundedRectangleBorder(
          borderRadius: const OutlineInputBorder().borderRadius,
        )
      : const StadiumBorder();

  @override
  Widget face(BuildContext context, LibraryFilterChip chip) =>
      chip._buildMaterial(context);
}

/// Apple：macOS 27 / iOS pop-up 按钮面（[FushiApplePopUpButtonFace]）的圆角矩形。
final class _FilterChipAppleFace extends _FilterChipFace {
  const _FilterChipAppleFace();

  @override
  ShapeBorder triggerShape(BuildContext context) => RoundedRectangleBorder(
    borderRadius: FushiApplePopUpButtonFace.radiusOf(
      context,
      libraryFilterChipHeight(context),
    ),
  );

  @override
  Widget face(BuildContext context, LibraryFilterChip chip) =>
      FushiApplePopUpButtonFace(
        label: chip.label,
        active: chip.active,
        height: libraryFilterChipHeight(context),
        // 长档位名（德语等）在窄窗口里不能把整条工具栏撑溢出。
        maxLabelWidth: 160,
      );
}
