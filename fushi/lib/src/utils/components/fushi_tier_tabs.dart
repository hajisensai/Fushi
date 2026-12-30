import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

/// [FushiTierTabs] 的一段。
@immutable
class FushiTierTab<T extends Object> {
  const FushiTierTab({
    required this.value,
    required this.label,
    this.badge = 0,
    this.badgeLabel,
  });

  final T value;
  final String label;

  /// 角标数字；0 不画，超过 99 写「99+」。
  final int badge;

  /// 角标的完整读法（「4 个未完成任务」），只进语义；null = 只念数字。
  final String? badgeLabel;

  String get badgeText => badge > 99 ? '99+' : '$badge';
}

/// 页头右上角的页签分段（「浏览」的 发现 / 在线源 / 下载）：页面大标题让给内容域
/// 之后，页签收成一枚小分段，可带角标。交给 `FushiFloatingChromeBar.tier`，由顶栏
/// 决定摆在动作组左边（宽窗）还是动作行最左（窄窗，大标题另起一行）。
///
/// 整枚是**一个**焦点停靠点（id `<focusIdPrefix>-sections`，与 `LibrarySectionTabs`
/// 同一约定），左右方向键 / 手柄原地切段，鼠标点击不受影响。
///
/// @design dual
/// Fushi：实色全圆头轨道 + 浮起的选中段；墨水屏：1px 黑边、选中反色、无动效；
/// Apple：设计系统分段（[adaptiveSegmentedButton]），角标并进文案。
class FushiTierTabs<T extends Object> extends StatelessWidget {
  const FushiTierTabs({
    required this.tabs,
    required this.selected,
    required this.onChanged,
    required this.focusIdPrefix,
    super.key,
  });

  final List<FushiTierTab<T>> tabs;
  final T selected;
  final ValueChanged<T> onChanged;
  final String focusIdPrefix;

  /// 轨道内沿到段的留白、段高（命中区由轨道补到 48）。
  static const double _inset = 4;
  static const double _segmentHeight = 40;
  static const double _badgeHeight = 18;

  static double _padding(BuildContext context) =>
      isEinkTheme(context) ? 16 : 18;

  static TextStyle _labelStyle(BuildContext context) =>
      context.fushiType.labelLarge.copyWith(fontWeight: FontWeight.w600);

  static TextStyle _badgeStyle(BuildContext context) => context
      .fushiType
      .labelMedium
      .tabular
      .copyWith(fontWeight: FontWeight.w700, height: 1);

  static double _textWidth(BuildContext context, String text, TextStyle style) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final double width = painter.width;
    painter.dispose();
    return width;
  }

  double _badgeWidth(BuildContext context, FushiTierTab<T> tab) {
    final double text = _textWidth(
      context,
      tab.badgeText,
      _badgeStyle(context),
    );
    return text + 10 < _badgeHeight ? _badgeHeight : text + 10;
  }

  /// 整枚分段的自然宽：顶栏据此决定与大标题同一行还是各占一行。
  double naturalWidth(BuildContext context) {
    double width = _inset * 2;
    for (final FushiTierTab<T> tab in tabs) {
      width +=
          _textWidth(context, tab.label, _labelStyle(context)) +
          _padding(context) * 2;
      if (tab.badge > 0) width += 6 + _badgeWidth(context, tab);
    }
    return width.ceilToDouble();
  }

  void _select(T value) {
    if (value != selected) onChanged(value);
  }

  @override
  Widget build(BuildContext context) => FushiAdjustableSegmented<T>(
    values: <T>[for (final FushiTierTab<T> tab in tabs) tab.value],
    selected: selected,
    onChanged: _select,
    focusIdPrefix: focusIdPrefix,
    focusId: FushiFocusId('$focusIdPrefix-sections'),
    child: FushiSkinSwitch(apple: _buildApple, material: _buildSolid),
  );

  Widget _buildApple(BuildContext context) => IntrinsicWidth(
    child: adaptiveSegmentedButton<T>(
      context: context,
      segments: <ButtonSegment<T>>[
        for (final FushiTierTab<T> tab in tabs)
          ButtonSegment<T>(
            value: tab.value,
            label: Text(
              tab.badge > 0 ? '${tab.label} ${tab.badgeText}' : tab.label,
            ),
          ),
      ],
      selected: <T>{selected},
      onSelectionChanged: (Set<T> next) {
        if (next.isNotEmpty) _select(next.first);
      },
    ),
  );

  Widget _buildSolid(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    return FittedBox(
      // 极窄窗 / 大字号：整枚等比缩小，段不丢、不截字。
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: eink ? scheme.surface : scheme.surfaceContainerHigh,
          shape: StadiumBorder(
            side: eink ? BorderSide(color: scheme.onSurface) : BorderSide.none,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(_inset),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final FushiTierTab<T> tab in tabs)
                _segment(context, tab, scheme: scheme, eink: eink),
            ],
          ),
        ),
      ),
    );
  }

  Widget _segment(
    BuildContext context,
    FushiTierTab<T> tab, {
    required ColorScheme scheme,
    required bool eink,
  }) {
    final bool on = tab.value == selected;
    final bool dark = scheme.brightness == Brightness.dark;
    final Color fill = !on
        ? Colors.transparent
        : eink
        ? scheme.onSurface
        : dark
        ? scheme.surfaceContainerHighest
        : scheme.surface;
    final Color ink = !on
        ? scheme.onSurfaceVariant
        : eink
        ? scheme.surface
        : scheme.onSurface;
    final Color badgeFill = eink
        ? (on ? scheme.surface : scheme.onSurface)
        : scheme.primary;
    final Color badgeInk = eink
        ? (on ? scheme.onSurface : scheme.surface)
        : scheme.onPrimary;
    return Semantics(
      container: true,
      button: true,
      selected: on,
      inMutuallyExclusiveGroup: true,
      label: tab.badge > 0
          ? '${tab.label}, ${tab.badgeLabel ?? tab.badgeText}'
          : tab.label,
      onTap: () => _select(tab.value),
      excludeSemantics: true,
      child: FushiPressScale(
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _select(tab.value),
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              height: _segmentHeight,
              padding: EdgeInsets.symmetric(horizontal: _padding(context)),
              decoration: ShapeDecoration(
                color: fill,
                shape: const StadiumBorder(),
                shadows: on && !eink && !dark
                    ? <BoxShadow>[
                        BoxShadow(
                          color: scheme.shadow.withValues(alpha: 0.12),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ]
                    : const <BoxShadow>[],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    tab.label,
                    maxLines: 1,
                    style: _labelStyle(context).copyWith(color: ink),
                  ),
                  if (tab.badge > 0) ...<Widget>[
                    const SizedBox(width: 6),
                    Container(
                      width: _badgeWidth(context, tab),
                      height: _badgeHeight,
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(
                        color: badgeFill,
                        shape: const StadiumBorder(),
                      ),
                      child: Text(
                        tab.badgeText,
                        maxLines: 1,
                        style: _badgeStyle(context).copyWith(color: badgeInk),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
