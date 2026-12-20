import 'dart:math' as math;

import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 页面底部的动作条：一段可选说明 [message] + 一行 [leading]（占满剩余宽）
/// 与靠尾的 [actions]（之间 8 的间隔）。
///
/// 外观：
/// - MD3：贴底整条 surfaceContainer 底（墨水屏多一条 outlineVariant 上边线），
///   内边距 16 / 12，自带底部安全区；
/// - Apple：离屏幕左右 12、离底 12 的悬浮液态玻璃面（iOS 26 工具条）——只有
///   一行时是全圆角胶囊，带说明文字的多行条是圆角 24 的玻璃面；系统「降低透明度」
///   下由 [fushiGlassSettings] 回落实色。
///
/// 结构恒定：两套设计系统都是 SafeArea → Padding → 背景 → 内容，只换背景槽。
class FushiBottomActionBar extends StatelessWidget {
  const FushiBottomActionBar({
    super.key,
    this.message,
    this.leading,
    this.actions = const <Widget>[],
    this.md3Surface = true,
  });

  /// MD3 下是否铺 surfaceContainer 底。限宽居中摆放的动作条（宽屏下底色只铺
  /// 一截会很怪）给 false，只留内边距与安全区。Apple 不读。
  final bool md3Surface;

  /// 动作行上方的说明（多为一两行 bodySmall 文字）。
  final Widget? message;

  /// 动作行起始端、占满剩余宽度的内容（例如「已选 N 项」）。
  final Widget? leading;

  /// 动作行尾部的按钮，按给出顺序排布。
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool apple = isGlassDesign(context);
    final Widget trailingWrap = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: actions,
    );
    final Widget? lead = leading;
    final Widget row;
    if (lead == null) {
      row = Align(
        alignment: AlignmentDirectional.centerEnd,
        child: trailingWrap,
      );
    } else if (actions.isEmpty) {
      row = lead;
    } else {
      row = _ResponsiveActionBarRow(
        gap: 8,
        textDirection: Directionality.of(context),
        leading: lead,
        trailing: trailingWrap,
      );
    }
    final Widget? note = message;
    Widget content = note == null
        ? row
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              DefaultTextStyle.merge(
                style:
                    theme.textTheme.bodySmall ?? const TextStyle(fontSize: 12),
                child: note,
              ),
              const SizedBox(height: 10),
              row,
            ],
          );

    if (apple) {
      final FushiAppleColors colors = appleColorsOf(context);
      final bool compact = fushiAppleCompact(context);
      final double macScale = fushiAppleMacScale(context);
      final double minHeight = compact ? 44 * macScale : 52;
      final double radius = note == null ? minHeight / 2 : 24;
      content = DefaultTextStyle.merge(
        style: TextStyle(color: colors.label),
        child: content,
      );
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: GlassContainer(
            useOwnLayer: true,
            quality: fushiGlassQuality(context, prominent: true),
            settings: fushiClearGlassSettings(context, bar: true),
            shape: LiquidRoundedSuperellipse(borderRadius: radius),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Padding(
                padding: EdgeInsetsDirectional.only(
                  start: note == null ? 18 : 16,
                  end: 8,
                  top: note == null ? 4 : 12,
                  bottom: note == null ? 4 : 8,
                ),
                child: Center(widthFactor: 1, heightFactor: 1, child: content),
              ),
            ),
          ),
        ),
      );
    }
    final ColorScheme cs = theme.colorScheme;
    // 底色铺进底部安全区（手势条下面也是同一块底）。
    return DecoratedBox(
      decoration: BoxDecoration(
        color: md3Surface ? cs.surfaceContainer : null,
        border: md3Surface && isEinkTheme(context)
            ? Border(top: BorderSide(color: cs.outlineVariant))
            : null,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: content,
        ),
      ),
    );
  }
}

class _ActionBarParentData extends ContainerBoxParentData<RenderBox> {}

/// [FushiBottomActionBar] 的响应式行：放得下时 [leading] 与 [trailing] 同行
/// （[leading] 吃满剩余宽，与旧 `Row(Expanded(leading), ...actions)` 等价）；
/// 窄屏 / 长译文 / 大字号下 [trailing] 会把 [leading] 挤扁或溢出时，自动拆成
/// 两行（上行 [leading] 整宽，下行 [trailing] 右对齐且内部 `Wrap` 换行），不调
/// `getMaxIntrinsicWidth`（兼容含 `LayoutBuilder` 的子控件）。
class _ResponsiveActionBarRow extends MultiChildRenderObjectWidget {
  _ResponsiveActionBarRow({
    required this.gap,
    required this.textDirection,
    required Widget leading,
    required Widget trailing,
  }) : super(children: <Widget>[leading, trailing]);

  final double gap;
  final TextDirection textDirection;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderResponsiveActionBarRow(gap: gap, textDirection: textDirection);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderResponsiveActionBarRow renderObject,
  ) {
    renderObject
      ..gap = gap
      ..textDirection = textDirection;
  }
}

class _RenderResponsiveActionBarRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ActionBarParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ActionBarParentData> {
  _RenderResponsiveActionBarRow({
    required double gap,
    required TextDirection textDirection,
  }) : _gap = gap,
       _textDirection = textDirection;

  double _gap;
  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ActionBarParentData) {
      child.parentData = _ActionBarParentData();
    }
  }

  @override
  void performLayout() {
    final RenderBox? leading = firstChild;
    final RenderBox? trailing = leading != null ? childAfter(leading) : null;
    if (leading == null || trailing == null) {
      size = constraints.smallest;
      return;
    }
    final _ActionBarParentData leadingData =
        leading.parentData! as _ActionBarParentData;
    final _ActionBarParentData trailingData =
        trailing.parentData! as _ActionBarParentData;
    final bool rtl = _textDirection == TextDirection.rtl;

    if (!constraints.hasBoundedWidth) {
      leading.layout(const BoxConstraints(), parentUsesSize: true);
      trailing.layout(const BoxConstraints(), parentUsesSize: true);
      final double totalWidth = leading.size.width + _gap + trailing.size.width;
      final double totalHeight = math.max(
        leading.size.height,
        trailing.size.height,
      );
      leadingData.offset = Offset(
        rtl ? totalWidth - leading.size.width : 0,
        (totalHeight - leading.size.height) / 2,
      );
      trailingData.offset = Offset(
        rtl ? 0 : totalWidth - trailing.size.width,
        (totalHeight - trailing.size.height) / 2,
      );
      size = constraints.constrain(Size(totalWidth, totalHeight));
      return;
    }

    final double maxWidth = constraints.maxWidth;
    trailing.layout(BoxConstraints(maxWidth: maxWidth), parentUsesSize: true);

    final double minLeadingRoom = math.min(maxWidth * 0.35, 140.0);
    final double remaining = maxWidth - trailing.size.width - _gap;
    if (remaining >= minLeadingRoom) {
      leading.layout(
        BoxConstraints(minWidth: remaining, maxWidth: remaining),
        parentUsesSize: true,
      );
      final double rowHeight = math.max(
        leading.size.height,
        trailing.size.height,
      );
      leadingData.offset = Offset(
        rtl ? maxWidth - leading.size.width : 0,
        (rowHeight - leading.size.height) / 2,
      );
      trailingData.offset = Offset(
        rtl ? 0 : maxWidth - trailing.size.width,
        (rowHeight - trailing.size.height) / 2,
      );
      size = constraints.constrain(Size(maxWidth, rowHeight));
      return;
    }

    // 同行会挤压 leading 或溢出：拆成两行（上行 leading 满宽、下行 trailing 靠尾）。
    leading.layout(BoxConstraints(maxWidth: maxWidth), parentUsesSize: true);
    leadingData.offset = Offset(rtl ? maxWidth - leading.size.width : 0, 0);
    trailingData.offset = Offset(
      rtl ? 0 : maxWidth - trailing.size.width,
      leading.size.height + _gap,
    );
    size = constraints.constrain(
      Size(maxWidth, leading.size.height + _gap + trailing.size.height),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
