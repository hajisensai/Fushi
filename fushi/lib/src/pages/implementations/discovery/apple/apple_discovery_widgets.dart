/// Apple（Cupertino，iOS 27 / macOS 27）发现页的小件（「浏览」页方案 A，设计稿
/// `build/browse_cupertino_design/index.html`）：
///
/// - [AppleDiscoverySourceGlyph]：中性灰圆角方块 glyph（写名字首两个字母），不按来源 id 取色；
/// - [AppleDiscoveryPullDown]：第三层筛选的 pull-down 按钮（按钮上写当前值）；
/// - [AppleShelfViewAllButton]：段标题行尾的「查看全部 ›」。
///
/// 颜色只用 [appleColorsOf] 系统色（label / fill / 唯一强调色 / 状态色）。只在
/// `isGlassDesign` 为真时由各发现页选用；M3E 不经过这里。
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/pages/implementations/library_filter_dropdown.dart'
    show LibraryFilterChip;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart'
    show FushiButtonSize;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiTextButton;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// 中性灰圆角方块 glyph：systemFill 底 + secondaryLabel 首字母。
/// 纯装饰，不进语义树（名称在旁边另有一份）。
class AppleDiscoverySourceGlyph extends StatelessWidget {
  const AppleDiscoverySourceGlyph({
    required this.name,
    required this.size,
    super.key,
  });

  final String name;

  /// 边长。
  final double size;

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors colors = appleColorsOf(context);
    final String initials = fushiGeneratedCoverInitials(name);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(size * 0.26),
          child: ColoredBox(
            color: colors.fill,
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(size * 0.18),
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: Text(
                    initials.isEmpty ? '?' : initials,
                    maxLines: 1,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      height: 1,
                      letterSpacing: 0.3,
                      color: colors.secondaryLabel,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 第三层筛选的 pull-down 按钮（拍板点 4）：按钮上写当前值（「小说 ⌄」），点开
/// 是公共菜单（`showFushiMenu`，当前项打勾）。外观是公共 Apple pop-up 按钮面
/// （[LibraryFilterChip] 的 Apple 分支），焦点 / Enter 由 [FushiOverflowMenu] 给。
class AppleDiscoveryPullDown<T> extends StatelessWidget {
  const AppleDiscoveryPullDown({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
    required this.keyPrefix,
    this.active = false,
    this.tooltip,
    this.chipLabelOf,
    super.key,
  });

  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;

  /// 按钮上显示的文案（null = 同 [labelOf]）：「全部」项在按钮上显示维度名
  /// （「年份 ⌄」）时用。
  final String Function(T value)? chipLabelOf;
  final ValueChanged<T> onSelected;

  /// 菜单项 key 前缀（`<prefix>_<index>`），测试与焦点定位用。
  final String keyPrefix;

  /// 筛选已偏离默认值（灰底加深一档、semibold）。
  final bool active;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return FushiOverflowMenu<T>(
      key: ValueKey<String>('$keyPrefix-pull-down'),
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      onSelected: onSelected,
      items: <PopupMenuEntry<T>>[
        for (int i = 0; i < values.length; i++)
          FushiPopupMenuItem<T>(
            key: ValueKey<String>('${keyPrefix}_$i'),
            value: values[i],
            label: labelOf(values[i]),
            selected: values[i] == selected,
          ),
      ],
      child: LibraryFilterChip(
        label: (chipLabelOf ?? labelOf)(selected),
        active: active,
      ),
    );
  }
}

/// 页边：Apple 档 iOS 16 / macOS 24（设计稿间距表「页边」）。
double appleDiscoveryPageInset(BuildContext context) =>
    fushiAppleUsesMacMetrics(context)
    ? 24
    : FushiDesignTokens.of(context).spacing.page;

/// 段标题行尾的「查看全部 ›」：公共 plain 文字钮，自成焦点停靠点（Enter 激活）。
class AppleShelfViewAllButton extends StatefulWidget {
  const AppleShelfViewAllButton({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  State<AppleShelfViewAllButton> createState() =>
      _AppleShelfViewAllButtonState();
}

class _AppleShelfViewAllButtonState extends State<AppleShelfViewAllButton> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'apple-shelf-view-all');

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FushiFocusRegistration(
    id: FushiFocusId('apple-shelf-view-all-${identityHashCode(this)}'),
    focusNode: _focusNode,
    child: FushiTextButton.icon(
      size: FushiButtonSize.s,
      focusNode: _focusNode,
      onPressed: widget.onPressed,
      iconAlignment: IconAlignment.end,
      icon: const FushiIcon(CupertinoIcons.chevron_forward, size: 13),
      label: Text(t.manga_discovery_view_all),
    ),
  );
}
