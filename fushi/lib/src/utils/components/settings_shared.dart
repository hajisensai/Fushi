import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_intensity_slider.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_backdrop_frost.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fading_edge_scrollview/fading_edge_scrollview.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton, kTouchSlop;
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin;
import 'package:flutter/services.dart';
import 'package:fushi/src/shortcuts/gamepad_forwarding_action.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_counter_text.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_elastic_press.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show showFushiTextInputDialog;
import 'package:fushi/src/utils/misc/decimal_input.dart';
import 'package:fushi/src/utils/components/fushi_pill_segmented_button.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/settings_section_anchor.dart';
import 'package:fushi/src/settings/settings_kit_core.dart'
    show settingsGlassDetailHorizontalInset;
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_focusable.dart';
import 'package:fushi/src/utils/components/fushi_intrinsic_size.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_option_selection_page.dart';
import 'package:fushi/src/utils/components/apple/apple_text_style.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_popup_button.dart'
    show FushiApplePopUpButtonFace, FushiValueSwitcher;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiIconButtonControl, FushiPlainButton;
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show fushiMenuAnchorPosition, showFushiMenu;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart'
    show FushiAppleSwitch, FushiSegmentedButton;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassBodyMode, GlassDivider, GlassStepper, LiquidGlassSettings;

class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader(this.text, {super.key, this.padding});
  final String text;
  final EdgeInsetsGeometry? padding;

  // 带标题的分组标题即页内分组锚点（settings kit 的分组跳转条自动收录，见
  // settings_section_anchor.dart；不在设置页壳里时原样渲染）。
  @override
  Widget build(BuildContext context) =>
      SettingsSectionAnchor(title: text, child: _build(context));

  Widget _build(BuildContext context) {
    // 内容层（[usesAppleContentLayer]）：Apple 设计系统与 Fushi 设计都是 iOS 分组
    // 标题，只有墨水屏走 M3E sectionLabel（2026-12-15 用户：列表都用 Apple 实现）。
    if (usesAppleContentLayer(context)) {
      // Apple：与 [AdaptiveSettingsSection] 分组外标题同一口径——13 号 semibold
      // secondaryLabel，缩进到分组行文字起点（桌面 10 / 触屏 16）。调用方显式
      // 传的 padding 照旧生效（它们按自己所在容器排过版）。
      final FushiAppleMetrics apple = FushiAppleMetrics.of(context);
      return Padding(
        padding:
            padding ??
            EdgeInsets.fromLTRB(
              apple.desktop ? 10 * apple.scale : 16,
              16,
              16,
              apple.desktop ? 6 * apple.scale : 7,
            ),
        child: Text(text, style: settingsAppleSectionTitleStyle(context)),
      );
    }
    return Padding(
      padding: padding ?? const EdgeInsets.only(top: 16, bottom: 4),
      child: Text(text, style: FushiDesignTokens.of(context).type.sectionLabel),
    );
  }
}

/// Apple 分组外标题样式（13 号 semibold secondaryLabel）。[SettingsSectionHeader]
/// 与 [AdaptiveSettingsSection] 的分组外标题共用这一处。
TextStyle settingsAppleSectionTitleStyle(BuildContext context) =>
    FushiAppleMetrics.of(
      context,
    ).footnoteStyle(context).copyWith(fontWeight: FontWeight.w600);

/// 分组外标题行尾的文字动作（[AdaptiveSettingsSection.titleTrailing]）：与
/// [settingsAppleSectionTitleStyle] 同字号同行高（标题行不因动作变高），常规字重、
/// 强调色（不可用时 tertiaryLabel）。
TextStyle settingsSectionTitleActionStyle(
  BuildContext context, {
  bool enabled = true,
}) {
  final FushiAppleColors colors = appleColorsOf(context);
  return settingsAppleSectionTitleStyle(context).copyWith(
    fontWeight: FontWeight.w400,
    color: enabled ? colors.accent : colors.tertiaryLabel,
  );
}

const kSettingsSegmentedStyle = ButtonStyle(
  visualDensity: VisualDensity.compact,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

const int kSettingsRowTitleMaxLines = 2;

/// 说明文字（subtitle）在**显式要求压缩**时的推荐行数上限。
///
/// BUG-1184 起这不再是默认值：[AdaptiveSettingsRow] 默认不钳说明文字的行数
/// （见 [AdaptiveSettingsRow.subtitleMaxLines]），因为设置行行高本就自由，
/// 硬钳 3 行只会在窄屏上把说明尾部（往往是路径、警告、生效条件）吃掉。
/// 只有密度敏感、确实需要固定行数的列表才显式传这个常量。
const int kSettingsRowSubtitleMaxLines = 3;
const double kSettingsStepperValueWidth = 72;

/// Stepper 按钮的布局与触控边界；内部 XS 图形仍由共享按钮渲染。
const double kSettingsStepperButtonWidth = kMinInteractiveDimension;

/// stepper 行 trailing 的固有宽度：[kSettingsStepperValueWidth] 读数槽 + 两个
/// [kSettingsStepperButtonWidth] 触控区 + 两处 4 间距（墨水屏的排法）。Fushi 的
/// 两颗胶囊排法（[_StepperPills]）与它同宽。读数走 [FittedBox] 缩放，所以这个盒子
/// 不随文字缩放变宽。
///
/// 之所以要写成常量：它是 [AdaptiveSettingsRow] 堆叠判据的输入之一（见
/// [AdaptiveSettingsRow.trailingWidth]）——判「这行还放不放得下标题」必须知道
/// trailing 到底占多宽，靠经验常数猜会把标题削没（BUG-2550）。
const double kSettingsStepperTrailingWidth =
    kSettingsStepperValueWidth + 2 * (kSettingsStepperButtonWidth + 4);

/// 行内布局下，标题至少要拿到的宽度（1x；随文字缩放放大）。
///
/// 标题默认 2 行 + ellipsis（[kSettingsRowTitleMaxLines]），低于这个宽度就只剩
/// 开头一两个字加省略号，配置项等于失效。判据与 BUG-1184 / BUG-1537 对说明文字
/// 的判断同一条：截断即失效，宁可让控件换到下一行（[AdaptiveSettingsRow] 本来就
/// 有这条堆叠退路）。96dp ≈ 7 个 CJK 字（bodyMedium 14）。
const double kSettingsRowLabelMinWidth = 96;

/// [AdaptiveSettingsRow] 回答 intrinsic 宽度时，标题的「舒展」宽度（1x；随文字
/// 缩放放大）。只在父级做 intrinsic 测量时用（对话框的 `IntrinsicWidth`），
/// 普通设置页不问 intrinsic，不受影响（BUG-3501）。
const double kSettingsRowIntrinsicLabelWidth = 280;

/// 同上：没有声明 [AdaptiveSettingsRow.trailingWidth] 的 trailing 按这个宽度估
/// （开关 / 小按钮一类）。
const double kSettingsRowIntrinsicTrailingWidth = 64;
const double kSettingsPickerDefaultWidth = 220;
const double kSettingsPickerMinInlineWidth = 120;

/// An [AdaptiveSettingsPickerRow] with more options than this renders as a
/// chevron navigation row that pushes a bounded full-page selector instead of
/// an inline overlay dropdown / action sheet — the overlay's anchored height
/// would otherwise run a long list (app languages, dozens of Anki decks) off
/// the screen edge. Short option sets keep the inline control.
const int kSettingsPickerInlineLimit = 8;

enum SettingsSectionTitlePlacement {
  outside,
  inside,

  /// 按设计系统：Apple 的不可折叠分组标题在卡片上方（iOS inset grouped / macOS
  /// 系统设置的分组标题），可折叠分组与 MD3 把标题（披露头）放在卡片里。
  adaptive,
}

class AdaptiveSettingsSurface extends StatelessWidget {
  const AdaptiveSettingsSurface({
    required this.child,
    super.key,
    this.title,
    this.color,
    this.contentPadding = EdgeInsets.zero,
    this.titleTrailing,
    this.onTitleTap,
    this.borderRadius,
  });

  final Widget child;
  final String? title;
  final Color? color;
  final EdgeInsetsGeometry contentPadding;

  /// MD3 卡片圆角覆盖；null = `tokens.radii.groupRadius`。分段分组列表
  /// （[AdaptiveSettingsSection] 的 MD3 形态）按行在组里的位置给不同圆角。
  final BorderRadius? borderRadius;

  /// 内嵌标题右侧的尾随控件（如折叠 section 的展开箭头）。仅当 [title] 非空时渲染。
  final Widget? titleTrailing;

  /// 非空时把内嵌标题头变成可点击 + 可焦点驱动（Enter/手柄 A）的整头，用于折叠
  /// section 的展开/收起。为空时标题头是纯装饰文字，行为不变。
  final VoidCallback? onTitleTap;

  @override
  Widget build(BuildContext context) =>
      SettingsSectionAnchor(title: title, child: _build(context));

  Widget _build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (title != null && title!.isNotEmpty)
          _buildContainedTitle(context, tokens),
        Padding(padding: contentPadding, child: child),
      ],
    );

    // 设置分组卡靠「填充分层」表达边界，不再在填充之上再叠一圈 1px
    // outlineVariant 描边：MD3 的 filled card 不描边，填充 + 描边是两套并存的
    // 边界信号。设置页一屏里原本还有输入框与分段控件的 colorScheme.outline
    // 描边（比卡片描边深一档）和 0.5px 行分隔线，三种强度的线叠在一起就是
    // 「描边很怪」的来源。
    //
    // eink 例外由 FushiCard 内部兜住：eink scheme 把所有 surface container 塌
    // 缩成背景色，卡片没有可分层的填充，此时它自己补一圈实描边
    // （fushi_material_components.dart 的 eink 分支），这里不传 borderColor。
    // 内容层（[usesAppleContentLayer]）：Fushi 设计（非墨水屏）也是 iOS 分组卡；
    // grouped 让 FushiCard 按内容层判据画 Apple 实色分组面。
    if (usesAppleContentLayer(context)) {
      // 「玻璃」设计系统：iOS 26 inset grouped 分组——实色
      // secondarySystemGroupedBackground、圆角 iOS 24 / 桌面 12，不是玻璃。
      final FushiAppleMetrics apple = FushiAppleMetrics.of(context);
      if (apple.form) {
        // macOS 27 grouped form：分组框 #2A2A2A / 白底，0.5 px separator 描边、
        // 圆角 10。描边画在前景层，不挤占内容。
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: apple.groupBorderRadius,
            border: Border.all(
              color: appleColorsOf(context).separator,
              width: 0.5,
            ),
          ),
          child: FushiCard(
            padding: EdgeInsets.zero,
            borderRadius: apple.groupBorderRadius,
            color: color ?? apple.formGroupBackground(context),
            grouped: true,
            child: content,
          ),
        );
      }
      return FushiCard(
        padding: EdgeInsets.zero,
        borderRadius: apple.groupBorderRadius,
        color: color,
        grouped: true,
        child: content,
      );
    }
    return FushiCard(
      padding: EdgeInsets.zero,
      borderRadius: borderRadius ?? tokens.radii.groupRadius,
      color: color ?? tokens.surfaces.card,
      child: content,
    );
  }

  Widget _buildContainedTitle(BuildContext context, FushiDesignTokens tokens) {
    // 折叠头（onTitleTap != null）是带尾随箭头的可点整头：箭头在 Row 里按
    // crossAxisAlignment.center 垂直居中，标题必须用上下对称 padding 才能与箭头
    // 在同一垂直中线上（否则上重下轻的标签 padding 会让标题比箭头低几像素）。
    // 静态内嵌小标题（onTitleTap == null）是行上方的标签，保持上重下轻贴住下方
    // 设置行，行为不变。
    final bool interactive = onTitleTap != null;
    final bool appleContent = usesAppleContentLayer(context);
    final Widget label = appleContent
        ? Padding(
            // 「玻璃」设计系统：分组内标题是 13 号 secondaryLabel（iOS 分组
            // 标题口径；中文不做大写变换）。
            padding: interactive
                ? const EdgeInsets.fromLTRB(16, 12, 16, 12)
                : const EdgeInsets.fromLTRB(16, 10, 16, 2),
            child: Text(
              title!,
              style: FushiAppleMetrics.of(context).footnoteStyle(context),
            ),
          )
        : SettingsSectionHeader(
            title!,
            // MD3 分段分组列表：折叠头自己就是一张分段卡，与行同一个左缘（16）、
            // 同一档竖直留白。
            padding: interactive
                ? EdgeInsets.symmetric(
                    horizontal: tokens.spacing.rowHorizontal,
                    vertical: tokens.spacing.rowVertical + 4,
                  )
                : const EdgeInsets.fromLTRB(12, 10, 12, 4),
          );

    if (!interactive) return label;

    // 折叠头：标题 + 尾随箭头拼成整头，整头可点、可焦点驱动展开/收起。焦点驱动走
    // 与设置行一致的 _SettingsRowFocusTarget（Enter/手柄 A 触发 Activate），保证纯
    // 手柄/键盘用户也能展开折叠 section；无焦点根时退回平台原生可点组件。
    // 标题与尾随区（摘要 + 箭头）的分宽规则见 [_CollapsibleHeaderLayout]：尾随区
    // 上限 = max(半宽, 总宽 − 标题天然宽)，摘要在自己的 `Flexible` 里省略。
    final Widget header = _CollapsibleHeaderLayout(
      label: label,
      trailing: titleTrailing == null
          ? const SizedBox.shrink()
          : Padding(
              padding: EdgeInsetsDirectional.only(
                end: appleContent ? 16 : tokens.spacing.rowHorizontal,
              ),
              child: titleTrailing!,
            ),
    );
    final bool hasFocusRoot = FushiFocusRoot.maybeControllerOf(context) != null;
    // 玻璃：iOS 单元格口径的实色行（按下 systemFill）。无焦点根时行自己是 Tab
    // 停靠点（Enter / 手柄 A 展开收起），有焦点根时交给外层焦点目标。
    final Widget tappable = appleContent
        ? FushiAppleRow(
            onTap: onTitleTap,
            focusable: !hasFocusRoot,
            child: header,
          )
        : InkWell(onTap: onTitleTap, child: header);
    if (!hasFocusRoot) return tappable;
    return _SettingsRowFocusTarget(
      onTap: onTitleTap!,
      autoHome: false,
      child: tappable,
    );
  }
}

/// MD3 分段分组列表：组首 / 组尾外侧的大圆角。
const double kSettingsSegmentOuterRadius = 24;

/// MD3 分段分组列表：分段之间（内侧）的小圆角。
const double kSettingsSegmentInnerRadius = 4;

/// MD3 分段分组列表：相邻分段卡之间的缝。
const double kSettingsSegmentGap = 2;

/// 分组列表里第 [index] 行（共 [count] 行）的圆角：Cupertino inset grouped
/// （2026-12-15 用户：全应用的列表都用 Cupertino 列表）——只有组首两上角 / 组尾
/// 两下角是分组大圆角，中间行方角，整组读作一张圆角卡（行间靠发丝分隔线）。
/// 导航列表、搜索结果等自己拼行卡的调用点也走这里，组内圆角规则只有这一处。
BorderRadius settingsSegmentRadius(int index, int count) {
  const Radius outer = Radius.circular(kSettingsSegmentOuterRadius);
  return BorderRadius.vertical(
    top: index <= 0 ? outer : Radius.zero,
    bottom: index >= count - 1 ? outer : Radius.zero,
  );
}

class AdaptiveSettingsSection extends StatefulWidget {
  const AdaptiveSettingsSection({
    required this.children,
    super.key,
    this.title,
    this.titlePlacement = SettingsSectionTitlePlacement.outside,
    this.surfaceColor,
    this.collapsible = false,
    this.initiallyExpanded = true,
    this.expanded,
    this.onExpansionChanged,
    this.summary,
    this.footer,
    this.titleTrailing,
    this.bottomSpacing,
  });

  final String? title;
  final List<Widget> children;

  /// 分组下方留的距离；null = 分组间距（设置页一组接一组）。对话框 / 表单自己排
  /// 间距时给 0，免得末尾多出一段空白。
  final double? bottomSpacing;

  /// 分组外标题行尾的动作（如「编辑」/「完成」），与标题同一行、按基线对齐；
  /// 只在标题画在组外（[SettingsSectionTitlePlacement.outside]）时出现。标题行高度
  /// 仍由标题决定——调用方让动作文字与标题同一行高（见
  /// [settingsSectionTitleActionStyle]），并排两栏的分组卡顶边才严格齐平。
  final Widget? titleTrailing;

  /// 贴在分组卡下方的说明（macOS 27 grouped form：卡下 6、再隔组间距到下一
  /// 组）；null = 没有。
  final Widget? footer;
  final SettingsSectionTitlePlacement titlePlacement;
  final Color? surfaceColor;

  /// 为 true 时内嵌标题头带展开箭头、可点击折叠本 section 的内容。仅在标题内嵌
  /// （[SettingsSectionTitlePlacement.inside]）且 [title] 非空时才成立；否则退回
  /// 普通静态渲染。默认 false，保证所有既有调用点行为不变。
  final bool collapsible;

  /// 折叠 section 的初始展开态；仅 [collapsible] 为 true 时有意义。搜索命中折叠
  /// section 内的项时由上层传 true 强制展开定位。
  final bool initiallyExpanded;

  /// Optional controlled state. Only explicit user toggles call the callback.
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;
  final String? summary;

  @override
  State<AdaptiveSettingsSection> createState() =>
      _AdaptiveSettingsSectionState();
}

class _AdaptiveSettingsSectionState extends State<AdaptiveSettingsSection> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  void didUpdateWidget(AdaptiveSettingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 搜索命中折叠 section 时，上层把 initiallyExpanded 由 false 翻成 true——同一
    // widget 身份下的 rebuild 里据此强制展开定位；用户手动收/展的态在无此翻转时保留。
    if (widget.collapsible &&
        widget.initiallyExpanded &&
        !oldWidget.initiallyExpanded) {
      _expanded = true;
    }
  }

  // 带标题的分组 = 页内分组锚点（见 SettingsSectionHeader 的同名说明）。
  @override
  Widget build(BuildContext context) {
    if (widget.children.isEmpty) return const SizedBox.shrink();
    return SettingsSectionAnchor(
      title: widget.title,
      child: _buildSection(context),
    );
  }

  Widget _buildSection(BuildContext context) {
    // 内容层（[usesAppleContentLayer]）：Apple 设计系统与 Fushi 设计都走下面的 iOS
    // inset grouped 分组（2026-12-15 用户：列表都用 Apple 实现）；墨水屏走
    // [_buildMd3Segmented]。
    final bool appleContent = usesAppleContentLayer(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool titleInside = switch (widget.titlePlacement) {
      SettingsSectionTitlePlacement.inside => true,
      SettingsSectionTitlePlacement.outside => false,
      SettingsSectionTitlePlacement.adaptive =>
        !appleContent || widget.collapsible,
    };
    final bool collapsible =
        widget.collapsible &&
        titleInside &&
        (widget.title?.isNotEmpty ?? false);
    final bool expanded = widget.expanded ?? _expanded;
    // MD3：Android 16「设置」的分段分组列表（每行一张卡）。透明底的调用点
    // （分组只做分段与标题、填充交给外层卡）维持原来的单卡 + 分隔线形态。
    if (!appleContent && widget.surfaceColor != Colors.transparent) {
      return _buildMd3Segmented(
        context,
        tokens,
        collapsible: collapsible,
        expanded: expanded,
      );
    }
    final Widget rowsColumn = SettingsGroupRows(children: widget.children);

    final Widget group;
    if (collapsible) {
      group = AdaptiveSettingsSurface(
        title: widget.title,
        color: widget.surfaceColor,
        onTitleTap: () {
          final bool next = !expanded;
          setState(() => _expanded = next);
          widget.onExpansionChanged?.call(next);
        },
        titleTrailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (widget.summary?.isNotEmpty ?? false)
              Flexible(
                child: Text(
                  widget.summary!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.type.metadata,
                ),
              ),
            FushiDisclosureChevron(
              expanded: expanded,
              // eink 下动画归零（连续重绘=残影），箭头直接跳到目标朝向。
              duration: fushiMotionDuration(context, FushiMotion.short),
              materialIcon: Icons.expand_more,
              materialSize: 22,
              materialColor: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ],
        ),
        // 收起时行不入树（不可聚焦、不参与焦点驱动），只保留标题头；用 AnimatedSize
        // 平滑高度过渡，ClipRect 防过渡帧溢出。eink 下高度过渡同样归零。
        child: ClipRect(
          child: FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: expanded
                ? rowsColumn
                : const SizedBox(width: double.infinity),
          ),
        ),
      );
    } else {
      group = AdaptiveSettingsSurface(
        title: titleInside ? widget.title : null,
        color: widget.surfaceColor,
        child: rowsColumn,
      );
    }

    final FushiAppleMetrics? apple = appleContent
        ? FushiAppleMetrics.of(context)
        : null;
    return Padding(
      // 玻璃：iOS inset grouped 分组之间的大间距（分组标题落在这段间距里）。
      padding: EdgeInsets.only(
        bottom: widget.bottomSpacing ?? apple?.groupSpacing ?? 12,
      ),
      child: Column(
        // 有界高度下也按内容收高（BUG-3501；对话框内容区的滚动外壳给有界高度）。
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (!titleInside && widget.title != null && widget.title!.isNotEmpty)
            _withTitleTrailing(
              apple != null
                  ? Padding(
                      // 分组外标题：13 号 semibold secondaryLabel（macOS 系统设置
                      // 的分组标题口径），与卡片内行文字起点（行内边距）左对齐。
                      padding: EdgeInsets.fromLTRB(
                        apple.rowHorizontal,
                        0,
                        apple.rowHorizontal,
                        apple.desktop ? 6 * apple.scale : 7,
                      ),
                      child: Text(
                        widget.title!,
                        style: settingsAppleSectionTitleStyle(context),
                      ),
                    )
                  : SettingsSectionHeader(
                      widget.title!,
                      padding: const EdgeInsets.only(bottom: 6),
                    ),
            ),
          group,
          if (widget.footer case final Widget footer) ...<Widget>[
            const SizedBox(height: 6),
            footer,
          ],
        ],
      ),
    );
  }

  /// 组外标题行挂 [AdaptiveSettingsSection.titleTrailing]：标题与动作按字母基线
  /// 对齐，标题的内边距（行首对齐行文字、下距卡片）原样保留在外层。
  Widget _withTitleTrailing(Widget header) {
    final Widget? trailing = widget.titleTrailing;
    if (trailing == null) return header;
    final Widget? title = header is Padding ? header.child : null;
    if (header is! Padding || title == null) {
      // M3E 的 SettingsSectionHeader 自带内边距，整块与动作并排、竖直居中。
      return Row(
        children: <Widget>[
          Expanded(child: header),
          trailing,
        ],
      );
    }
    return Padding(
      padding: header.padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: <Widget>[
          Expanded(child: title),
          trailing,
        ],
      ),
    );
  }

  /// MD3 分段分组列表（Android 16 / Material 3 Expressive 的 segmented list）：
  /// 组内每一行各是一张卡，卡与卡之间留 [kSettingsSegmentGap]；首行上圆角
  /// [kSettingsSegmentOuterRadius]、下圆角 [kSettingsSegmentInnerRadius]，中间行
  /// 四角都是小圆角，末行反过来，独行四角都是大圆角。行与行之间不再画分隔线——
  /// 分段的缝本身就是分隔。分组标题（titleSmall、primary、w600）在组上方；可折叠
  /// 分组的折叠头自己是第一张分段卡。墨水屏下卡片底塌缩成背景色，FushiCard 给每张
  /// 分段卡补实描边，分段边界照样可辨。
  ///
  /// 2026-12-15 起 Fushi 设计（非墨水屏）的分组走内容层的 Apple inset grouped
  /// （[usesAppleContentLayer]，见 [_buildSection]），这里只剩墨水屏（与读不到 Fushi
  /// 主题扩展的裸主题）会走到。
  Widget _buildMd3Segmented(
    BuildContext context,
    FushiDesignTokens tokens, {
    required bool collapsible,
    required bool expanded,
  }) {
    final String? title = widget.title;
    final bool hasTitle = title != null && title.isNotEmpty;
    final List<Widget> rows = widget.children;
    const BorderRadius cardRadius = BorderRadius.all(
      Radius.circular(kSettingsSegmentOuterRadius),
    );

    // Fushi 设计（2026-12-15 用户：全应用的列表都用 Cupertino 列表）：整组一张
    // 卡，行由 [CupertinoListSection.insetGrouped] 排——行与行之间是从文字起点
    // 开始的发丝分隔线，不再每行一张分段卡。卡面仍是设置分组卡（Fushi 配色、
    // 行的水波 / 悬停层、墨水屏补描边都由它提供），CupertinoListSection 只管
    // 行的排列与分隔。
    Widget rowList() {
      final bool anyIcon = rows.any(settingsRowHasLeadingIcon);
      return CupertinoListSection.insetGrouped(
        margin: EdgeInsets.zero,
        backgroundColor: Colors.transparent,
        decoration: const BoxDecoration(),
        clipBehavior: Clip.none,
        separatorColor: fushiGroupedSeparatorColor(context),
        dividerMargin: tokens.spacing.rowHorizontal,
        // 有行首图标的组从图标后的文字起点开始画线（图标位 30 + 间距）。
        additionalDividerMargin: anyIcon ? 30 + tokens.spacing.gap + 4 : 0,
        children: rows,
      );
    }

    final Widget group;
    if (collapsible) {
      // 折叠组：标题行与行同在这一张卡里，展开时标题下一条分隔线接着行。
      group = AdaptiveSettingsSurface(
        title: title,
        color: widget.surfaceColor,
        borderRadius: cardRadius,
        onTitleTap: () {
          final bool next = !expanded;
          setState(() => _expanded = next);
          widget.onExpansionChanged?.call(next);
        },
        titleTrailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (widget.summary?.isNotEmpty ?? false)
              Flexible(
                child: Text(
                  widget.summary!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.type.metadata,
                ),
              ),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0.0,
              // eink 下动画归零（连续重绘=残影）。
              duration: fushiMotionDuration(context, FushiMotion.short),
              child: FushiIcon(
                Icons.expand_more,
                size: 22,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        // 收起时行不入树（不可聚焦、不参与焦点驱动）。
        child: ClipRect(
          child: FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: expanded
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Padding(
                        padding: EdgeInsetsDirectional.only(
                          start: tokens.spacing.rowHorizontal,
                        ),
                        child: SizedBox(
                          height: fushiHairline(context),
                          child: ColoredBox(
                            color: fushiGroupedSeparatorColor(context),
                          ),
                        ),
                      ),
                      rowList(),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
        ),
      );
    } else {
      group = AdaptiveSettingsSurface(
        color: widget.surfaceColor,
        borderRadius: cardRadius,
        child: rowList(),
      );
    }

    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(
        bottom: widget.bottomSpacing ?? tokens.spacing.card,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 不可折叠分组的标题一律在组上方（内嵌位置在分段形态下没有「卡内
          // 顶部」可放）。
          if (hasTitle && !collapsible)
            _withTitleTrailing(
              _Md3SegmentedTitle(title: title, tokens: tokens, theme: theme),
            ),
          group,
          // 与玻璃 / 单卡形态同一契约：footer 贴在分组下方（此前分段形态漏画，
          // MD3 下所有调用点的说明文字都不显示）。
          if (widget.footer case final Widget footer) ...<Widget>[
            const SizedBox(height: 6),
            footer,
          ],
        ],
      ),
    );
  }
}

/// 分组卡里的行列：行间分隔线 + 每行的分组 / 表单行作用域，不画卡面。
///
/// [AdaptiveSettingsSection] 的卡里用它；已经自带容器面的块（导入对话框的色块）
/// 直接用它，那块面就是分组卡，不再套一层卡。
class SettingsGroupRows extends StatelessWidget {
  const SettingsGroupRows({
    required this.children,
    super.key,
    this.leadingDivider = false,
  });

  /// 表单资料版：[fields] 按 [SettingsGroupField.row] 排成行（见 [SettingsFieldGroup]）。
  SettingsGroupRows.fields({
    required List<Widget> fields,
    super.key,
    this.leadingDivider = false,
  }) : children = <Widget>[
         for (final Widget field in fields) SettingsGroupField.row(field),
       ];

  final List<Widget> children;

  /// 第一行上方也画分隔线：接在同一张卡的标题行 / 前一段行下面时用。
  final bool leadingDivider;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    // 说明文字等窄内容也从行首排起，不在卡里居中。
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: _withDividers(context, children),
  );

  List<Widget> _withDividers(BuildContext context, List<Widget> rows) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color dividerColor = Theme.of(context).colorScheme.outlineVariant;
    final List<Widget> result = <Widget>[];
    // 分隔线与表单行（无框输入行）都是内容层，Fushi 设计也用。
    final bool appleSeparators = usesAppleContentLayer(context);
    for (int i = 0; i < rows.length; i++) {
      final bool divided = i > 0 || leadingDivider;
      if (divided && appleSeparators) {
        // 「玻璃」设计系统：iOS 27 inset grouped 的行分隔——物理 1px
        // separator，从上一行的文字起点开始缩进（有行首图标时从图标后开始），
        // 右端同样缩进行内边距（在 chevron 之前结束，左右对称）；最后一行之后
        // 没有分隔线。
        final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
        final double iconInset =
            !metrics.form && i > 0 && _settingsRowHasIcon(rows[i - 1])
            ? metrics.iconTileSize + tokens.spacing.gap + 4
            : 0;
        result.add(
          GlassDivider(
            height: fushiHairline(context),
            thickness: fushiHairline(context),
            indent: metrics.rowHorizontal + iconInset,
            endIndent: metrics.rowHorizontal,
            color: appleColorsOf(context).separator,
          ),
        );
      } else if (divided) {
        result.add(
          Divider(
            height: 1,
            thickness: 0.5,
            indent: tokens.spacing.rowHorizontal,
            endIndent: tokens.spacing.rowHorizontal,
            color: dividerColor,
          ),
        );
      }
      // 「玻璃」：每行挂分组行作用域；直接是输入框的行另挂表单行作用域
      // （iOS / macOS 表单行，见 [FushiAppleFormRowScope]）。
      result.add(
        appleSeparators ? FushiAppleFormRowScope.wrapRow(rows[i]) : rows[i],
      );
    }
    return result;
  }

  static bool _settingsRowHasIcon(Widget row) => settingsRowHasLeadingIcon(row);
}

/// 设置行是否画行首图标：声明了 [showIcon] 且有 [icon]，且不在 macOS 27
/// grouped form 里——系统设置的表单行不带行首图标，有的行带、有的行不带会让
/// 文字起点参差（用户 2026-11-24 宽窗截图「界面语言」行）。
bool settingsRowIconShown(BuildContext context, bool showIcon, IconData? icon) {
  if (!showIcon || icon == null) return false;
  return !(isGlassDesign(context) && FushiAppleMetrics.of(context).form);
}

/// 标记接口：自带行内边距与行高的设置行。排进分组时原样当一行，不再加内边距
/// （见 [SettingsGroupField.row]）。
abstract interface class SettingsGroupRow {}

/// 不改变行外观、只在设置行外面套一层的包装（schema 派发、搜索落点等）实现它，
/// 让 [settingsRowHasLeadingIcon] 能看穿包装判断里面那一行有没有行首图标。
abstract interface class SettingsRowIconProbe {
  /// 本包装渲染出来的设置行是否带行首图标。
  bool get settingsRowHasIcon;
}

/// 行是否渲染行首图标（决定 iOS inset grouped 分隔线的缩进起点）。认识共享设置
/// 行族，并看穿 [KeyedSubtree] 与实现了 [SettingsRowIconProbe] 的包装；其它自定义
/// 行按无图标处理（分隔线从文字内边距起）。
bool settingsRowHasLeadingIcon(Widget row) => switch (row) {
  SettingsRowIconProbe(:final bool settingsRowHasIcon) => settingsRowHasIcon,
  KeyedSubtree(:final Widget child) => settingsRowHasLeadingIcon(child),
  AdaptiveSettingsRow(:final bool showIcon, :final IconData? icon) =>
    showIcon && icon != null,
  AdaptiveSettingsSwitchRow(:final bool showIcon, :final IconData? icon) =>
    showIcon && icon != null,
  AdaptiveSettingsSwitchActionRow(
    :final bool showIcon,
    :final IconData? icon,
  ) =>
    showIcon && icon != null,
  AdaptiveSettingsNavigationRow(:final bool showIcon, :final IconData? icon) =>
    showIcon && icon != null,
  AdaptiveSettingsPickerRow(:final bool showIcon, :final IconData? icon) =>
    showIcon && icon != null,
  AdaptiveSettingsStepperRow(:final bool showIcon, :final IconData? icon) =>
    showIcon && icon != null,
  AdaptiveSettingsSliderRow(:final bool showIcon, :final IconData? icon) =>
    showIcon && icon != null,
  _ => false,
};

/// 设置行「紧凑档」作用域：子树里的 [AdaptiveSettingsRow]（及基于它的开关 / 滑条 /
/// 下拉行）收紧上下内边距与最小行高，说明文字只留一行、放不下的整段收进标题旁的
/// ⓘ 提示，下拉行把控件放回标题同一行右侧并去掉与标题重复的浮动标签。
///
/// 只给空间极紧的浮层面板用（视频播放器设置面板的手机档，反馈 nGxUGtYot9：手机上
/// 「文字小点，附加说明简洁点或者塞角落里」）；全局设置页不挂，行为不变。
class SettingsCompactRowsScope extends InheritedWidget {
  const SettingsCompactRowsScope({required super.child, super.key});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsCompactRowsScope>() !=
      null;

  @override
  bool updateShouldNotify(SettingsCompactRowsScope oldWidget) => false;
}

/// 行首图标色调（M3E 三组强调容器）。
enum SettingsTonalIconTone { primary, secondary, tertiary }

/// 设置行「着色图标」作用域：子树里 MD3 行首图标画成 M3E 色调容器上的方圆角
/// 色块（与设置首页分类图标块同一套 container 角色），不再是单色
/// onSurfaceVariant 字形。
///
/// 只给 Expressive 着色的浮层面板用（视频播放器面板，2026-10-14 用户：「很多地方
/// 都是灰色、没有着色」）；全局设置页不挂，行为不变。分组（`SettingsSchemaSection`）
/// 在作用域内按分组 id 再套一层 [tone]，同组同色、相邻分组错开。Apple / Cupertino
/// / 墨水屏不受影响。
class SettingsTonalIconsScope extends InheritedWidget {
  const SettingsTonalIconsScope({
    required super.child,
    this.tone = SettingsTonalIconTone.primary,
    super.key,
  });

  final SettingsTonalIconTone tone;

  static SettingsTonalIconsScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsTonalIconsScope>();

  /// 分组的稳定色调：按分组 id 取（不随可见性 / 顺序变化）。
  static SettingsTonalIconTone toneForSection(String key) {
    int hash = 0;
    for (final int unit in key.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return SettingsTonalIconTone.values[hash %
        SettingsTonalIconTone.values.length];
  }

  @override
  bool updateShouldNotify(SettingsTonalIconsScope oldWidget) =>
      tone != oldWidget.tone;
}

class AdaptiveSettingsRow extends StatelessWidget implements SettingsGroupRow {
  const AdaptiveSettingsRow({
    required this.title,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
    this.trailing,
    this.onTap,
    this.controlBelow = false,
    this.actionBelowOnTouch = false,
    this.trailingFlexible = false,
    this.trailingWidth,
    this.titleMaxLines,
    this.subtitleMaxLines,
    this.horizontalPadding,
    this.leading,
    this.subtitleLeading,
    this.animateSubtitle = false,
    this.titleTrailing,
    this.focusId,
  });

  /// 可点行在焦点导航里的稳定 id（[FushiFocusTarget.id]）；null = 按行实例
  /// 自动生成。调用方要按 id 定位 / 恢复焦点时传入（MD3 与 Apple 两套外观
  /// 同一个焦点目标）。
  final FushiFocusId? focusId;

  /// 标题同一行最右侧的件（例如 Apple 滑块行的当前读数，iOS 27「标题 …… 读数」）。
  /// 标题让出它的宽度后省略；null = 标题独占一行（原行为）。
  final Widget? titleTrailing;

  /// 说明文字随状态变化（例如分段行的说明跟着选中项换）时，旧说明淡出、新说明
  /// 淡入，行高随之弹簧过渡（时长取 [FushiMotion.medium]，减弱动态效果 / 墨水屏
  /// 下瞬间到位）。默认关：静态说明不需要多一层 AnimatedSwitcher。
  final bool animateSubtitle;

  /// 行首的自定义件（例如目标行的进度环）；非空时取代 [icon] 图标位，三套外观
  /// （MD3 / Cupertino / 玻璃）同一位置。宽度由调用方的件决定，堆叠判据按图标位估。
  final Widget? leading;

  /// 说明文字前面的行内件（例如目标行的语言小胶囊）：与 [subtitle] 排成一行，
  /// [subtitle] 为空时单独一行。
  final Widget? subtitleLeading;

  /// 覆盖本行的水平内边距；null = 用标准 `tokens.spacing.rowHorizontal`（16）。
  ///
  /// 存在的理由：这 16px 此前是硬编码、无逃生口的，而它同时是「设置行左边缘」的
  /// 事实标准。于是任何**自带内边距**的嵌入式正文（`SettingsCustomItem` 的 builder、
  /// `SettingsDestination.body` 逃生口）一旦把自己整体缩进 16，里面夹杂的
  /// [AdaptiveSettingsRow] 就变成 32，与同卡片其它行错开——「下载设置左右间距和其他
  /// 设置不一样」正是这一类。给出显式 0 让调用方声明「外层已经缩进过了」。
  final double? horizontalPadding;

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool showIcon;

  /// Overrides how many lines the title may occupy before ellipsizing. When
  /// null the shared [kSettingsRowTitleMaxLines] default (2) is used, so every
  /// existing call site keeps its current behavior. Pass a larger finite value
  /// (never null-as-unbounded) for rows whose title can legitimately be long -
  /// e.g. a table-of-contents chapter name on a narrow phone - so it wraps
  /// instead of being clipped at two lines.
  final int? titleMaxLines;

  /// Overrides how many lines the subtitle (说明文字) may occupy before
  /// ellipsizing. Null = 不限行数：说明文字整段显示。
  ///
  /// BUG-1184：此前说明文字硬钳 [kSettingsRowSubtitleMaxLines]（3 行）+ ellipsis，
  /// 且没有 [titleMaxLines] 那样的逃生口。设置行本身只有 minHeight 约束、行高自由，
  /// 所以这个上限不是为了防溢出，纯粹是自伤——窄屏上 label 被 `Expanded` 压窄，
  /// 一条稍长的说明（尤其带路径/警告拼接的那些）第 4 行起直接被吃掉，用户看不到
  /// 配置项到底在说什么。说明文字的唯一职责就是解释配置项，截断即等于失效，因此
  /// 默认改为不限；需要压缩的场景（列表密度敏感处）显式传一个有限值。
  ///
  /// BUG-1537：上面那次修复只改了 maxLines，说明文字的 `Text` 仍恒传
  /// `TextOverflow.ellipsis`——而 ellipsis 配 `maxLines: null` 在 Flutter 里不是
  /// 「不生效」，是把整段压成**单行**，比原来的 3 行更糟。所以 overflow 必须跟着
  /// 本字段联动（见 [_SettingsLabel]），守卫在
  /// `test/settings/settings_row_subtitle_wrap_test.dart`。
  final int? subtitleMaxLines;

  /// CONTRACT: [trailing] must be self-sizing. With [controlBelow] false it is
  /// placed as a NON-flex child of a Row that also has an `Expanded` label, so
  /// RenderFlex measures it with UNBOUNDED main-axis width. A trailing whose
  /// top-level layout demands width (a bare `Expanded`/`Flexible(tight)`, or a
  /// `DropdownMenu(expandedInsets: …)` without a bounding `SizedBox`) throws
  /// "RenderFlex children have non-zero flex but incoming width constraints are
  /// unbounded". Bound such controls (e.g. `SizedBox(width: …)`, as
  /// [AdaptiveSettingsPickerRow] does), set [trailingFlexible] for a control
  /// that should shrink-and-scroll, or pass them via [controlBelow] instead.
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool controlBelow;

  /// [trailing] 是状态行的动作按钮：iOS「设置」触屏档把它换到标题下方；macOS 系统
  /// 设置（Apple 桌面档）与 MD3（Android 16 设置）留在行右侧（窄到放不下时行照常
  /// 自己堆叠）。按设计系统换位由本组件定，调用方只声明「这是动作按钮」。
  final bool actionBelowOnTouch;

  /// When true (and [controlBelow] is false), [trailing] is hosted as a
  /// `Flexible(fit: loose)` child of the inline Row instead of a non-flex one,
  /// so it receives BOUNDED main-axis constraints. Use this for an intrinsically
  /// wide control wrapped in a horizontal scroll view (e.g. a `SegmentedButton`
  /// in [AdaptiveSettingsSegmentedRow]): with bounded width the scroll view
  /// actually scrolls instead of overflowing the row. Self-sizing controls
  /// (switches, steppers) must leave this false so the label stays greedy.
  final bool trailingFlexible;

  /// [trailing] 的固有宽度（dp），由知道自己多宽的调用方声明（如
  /// [AdaptiveSettingsStepperRow] 传 [kSettingsStepperTrailingWidth]）。
  ///
  /// 只影响**堆叠判据**：给出它，这行就按「padding + 图标 + 标题最低可读宽
  /// （[kSettingsRowLabelMinWidth]）+ 间距 + 本值」判断还放不放得下行内布局，
  /// 而不是套那个与 trailing 无关的经验常数。不给（默认）= 维持原经验值。
  ///
  /// 它**不**参与布局本身：trailing 仍是自尺寸的非 flex 子，本值只是声明，
  /// 写错不会把控件拉宽或压窄，只会让堆叠点偏移。
  final double? trailingWidth;

  @override
  Widget build(BuildContext context) {
    final bool controlBelow =
        this.controlBelow ||
        (actionBelowOnTouch &&
            isGlassDesign(context) &&
            !FushiAppleMetrics.of(context).desktop);
    // 「玻璃」：分组里一行「标题 + 输入框」的设置行就是 iOS / macOS 的表单行——
    // 标题交给字段（iOS 写法① 当占位 / 写法② 左标题；macOS 左标题 + 右输入框），
    // 说明排在行内下方，不再是「标题在上 + 下面一个填充框」的 M3E 表单写法。
    final Widget? field = trailing;
    if (field is FushiAppleFormRowField &&
        onTap == null &&
        usesAppleContentLayer(context) &&
        FushiAppleGroupedRowScope.of(context)) {
      return FushiAppleFormRowScope(
        label: title,
        helper: subtitle,
        leading: switch (leading ??
            (settingsRowIconShown(context, showIcon, icon)
                ? _SettingsIcon(icon: icon!)
                : null)) {
          final Widget lead => Padding(
            padding: EdgeInsetsDirectional.only(
              end: FushiDesignTokens.of(context).spacing.gap + 4,
            ),
            child: lead,
          ),
          null => null,
        },
        child: trailing!,
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // Auto-stack a non-flex trailing under the label only when the row is
    // genuinely too narrow to host both side by side — NOT on every typical
    // phone. The label is already `Expanded` and the trailing is self-sizing,
    // so the inline Row never overflows down to fairly small widths; the column
    // layout is only an improvement when there is no horizontal room left.
    //
    // The threshold must follow text scale: at 1x a label + a switch/stepper
    // fit comfortably below any real phone row width (≈320–380dp), so a
    // fixed 360 wrongly stacked nearly every row — worse at high UI scale, where
    // the app shrinks the logical width and pushed `maxWidth` under 360. Scaling
    // the threshold with the effective text scale keeps it modest at 1x (so
    // normal rows stay horizontal) while still stacking when large text or a
    // wider non-flex trailing, like a stepper with a fixed readout slot,
    // genuinely needs the extra room. Capped so absurd scales don't demand an
    // impossible width.
    //
    // BUG-2550：那个经验值只在 trailing 窄（switch ~60）时成立。trailing 一旦真的
    // 宽——stepper 是 [kSettingsStepperTrailingWidth]——220 就远低于这行真正
    // 需要的宽度：行宽刚好卡在阈值上时，标题拿到的是
    // `220 + 42 − 32(padding) − 42(icon) − 12(gap) − 160(stepper) ≈ 16dp`，
    // 一个汉字都装不下，于是「字体大小 / 字体粗细 / 段落间距」在阅读设置面板里
    // 全被 ellipsis 削成开头一个字。所以**声明了固有宽度的 trailing** 改按真实需求
    // 算阈值（padding + 图标 + 标题最低可读宽 + 间距 + trailing 实宽），没声明的
    // 维持原经验值不动（它们的窄屏行为另有守卫钉着）。
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    final double horizontalInset =
        horizontalPadding ??
        settingsAppleRowInset(context) ??
        tokens.spacing.rowHorizontal;
    final double? declaredTrailingWidth = trailingWidth;
    final double stackThreshold = declaredTrailingWidth == null
        ? (220.0 * textScale).clamp(220.0, 420.0)
        : 2 * horizontalInset +
              (kSettingsRowLabelMinWidth * textScale).clamp(
                kSettingsRowLabelMinWidth,
                2 * kSettingsRowLabelMinWidth,
              ) +
              (tokens.spacing.gap + 4) +
              declaredTrailingWidth;
    // 左栏图标占固定宽（badge ~30 + 间距 gap+4 = 12）：堆叠判断必须把它计入
    // 需求，否则窄 pane（如视频快捷设置侧栏）里带图标的行仍按无图标阈值走
    // 行内布局，label+trailing 少了一个图标位而右溢出。
    final double iconExtra =
        (leading != null || settingsRowIconShown(context, showIcon, icon))
        ? 42.0
        : 0.0;
    final Widget layout = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // BUG-1184：flexible trailing 此前被排除在堆叠判定外（`!trailingFlexible`），
        // 理由是它「会自己 shrink-and-scroll，不会溢出」。不溢出 ≠ 看得清：flexible
        // trailing 与 `Expanded` 标题按 flex 五五分整行宽，360dp 上标题只剩 ~130px，
        // 于是标题被压成两行省略号、控件也缩进一条窄滚动条——两边都读不了。窄到放不下
        // 时同样该让出整行给标题、控件独占下一行，与非 flex trailing 完全同一条规则。
        final bool stackControls =
            controlBelow ||
            (trailing != null &&
                constraints.maxWidth < stackThreshold + iconExtra);
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizontalInset,
            // MD3 分段行（Android 16 设置）：行内布局也取 rowVertical（12），
            // 配合下面的最小高，单行行高 64、带说明的行更舒展。紧凑档
            // （[SettingsCompactRowsScope]）一律收到 gap。
            vertical: SettingsCompactRowsScope.of(context)
                ? tokens.spacing.gap
                : stackControls || !usesAppleContentLayer(context)
                ? tokens.spacing.rowVertical
                : tokens.spacing.gap,
          ),
          child: stackControls
              ? _buildColumnLayout(context)
              : _buildRowLayout(context),
        );
      },
    );
    // BUG-3501：LayoutBuilder 不支持 intrinsic 测量（release 恒答 0、debug 抛错），
    // 而 AlertDialog 把正文包在 IntrinsicWidth 里——由 [settingsRowIntrinsicSize]
    // 替它回答。
    final Widget content = settingsRowIntrinsicSize(
      context,
      horizontalInset: horizontalInset,
      iconExtra: iconExtra,
      hasTrailing: trailing != null,
      trailingWidth: declaredTrailingWidth,
      child: layout,
    );

    if (onTap == null) return content;
    final bool hasFocusRoot = FushiFocusRoot.maybeControllerOf(context) != null;
    // Material：**结构恒定，行为按 hasFocusRoot 门控**。此前按有无焦点根换两棵
    // 不同的树（裸 InkWell vs 目标+ExcludeFocus 包裹），切「键盘/手柄焦点导航」
    // 实验开关时行子树整体重挂载，行里的 Switch 以新状态直接 mount——滑块动画
    // 消失（用户实报 2026-07-22）。恒定结构下两态语义不变：
    // - 有焦点根：目标可聚焦 + ExcludeFocus 生效 → 单停靠点（PR-0 契约）；
    // - 无焦点根：目标 skipTraversal + ExcludeFocus 直通 → InkWell/Switch 照旧
    //   参与原生 Tab 遍历，与旧「裸 InkWell」分支逐字节同语义。
    // 「玻璃」设计系统：行的点击面换成 [FushiAppleRow]（iOS 单元格的按下
    // systemFill 高亮）；焦点目标、ExcludeFocus 与 MD3 同一结构。行与 InkWell
    // 一样自带焦点节点：无焦点根时它是 Tab 停靠点（Enter / 手柄 A → onTap，强调
    // 色焦点描边）；有焦点根时被 ExcludeFocus 排除，由 _SettingsRowFocusTarget
    // 的 ActivateIntent 激活。focusable 恒为 true（只靠 ExcludeFocus 门控），
    // 切实验开关时树结构不变。
    // 内容层（[usesAppleContentLayer]）：Fushi 设计也是 iOS 单元格的按下高亮。
    final Widget tapSurface = usesAppleContentLayer(context)
        ? FushiAppleRow(onTap: onTap, child: content)
        : InkWell(onTap: onTap, child: content);
    return _SettingsRowFocusTarget(
      onTap: onTap!,
      focusId: focusId,
      focusEnabled: hasFocusRoot,
      child: ExcludeFocus(excluding: hasFocusRoot, child: tapSurface),
    );
  }

  Widget _buildRowLayout(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: SettingsCompactRowsScope.of(context)
            // 紧凑档：单行行高 36 + 上下各 gap = 52。
            ? 36
            : usesAppleContentLayer(context)
            // 内容层（Apple 与 Fushi 设计）：iOS 行高（桌面档另取）；外层 Padding
            // 已有竖直 gap。
            ? FushiAppleMetrics.of(context).rowMinHeight -
                  2 * tokens.spacing.gap
            // MD3：40 + 上下各 12 = 单行 64（Android 16 设置行）。
            : tokens.density.controlHeight - tokens.spacing.gap,
      ),
      child: Row(
        children: [
          if (leading case final Widget lead) ...[
            lead,
            SizedBox(width: tokens.spacing.gap + 4),
          ] else if (settingsRowIconShown(context, showIcon, icon)) ...[
            _SettingsIcon(icon: icon!),
            SizedBox(width: tokens.spacing.gap + 4),
          ],
          Expanded(
            child: _SettingsLabel(
              title: title,
              subtitle: subtitle,
              subtitleLeading: subtitleLeading,
              titleMaxLines: titleMaxLines,
              subtitleMaxLines: subtitleMaxLines,
              animateSubtitle: animateSubtitle,
              titleTrailing: titleTrailing,
            ),
          ),
          if (trailing != null) ...[
            SizedBox(width: tokens.spacing.gap + 4),
            // A flexible trailing receives bounded width so an inner horizontal
            // scroll view scrolls instead of overflowing (see [trailingFlexible]).
            _buildInlineTrailing(trailing!, flexible: trailingFlexible),
          ],
        ],
      ),
    );
  }

  Widget _buildInlineTrailing(Widget child, {required bool flexible}) {
    // heightFactor 必须是 1（BUG-3501）：Align 不给 heightFactor 时在有界高度下
    // 撑满最大高度。设置页里行高无界看不出来；行一旦直接放进有界高度的容器（对话框
    // 正文的 Flexible），trailing 就把整行撑到容器那么高，标题孤零零居中。竖直居中
    // 由外层 Row 的 crossAxisAlignment.center 负责。
    final Widget aligned = Align(
      alignment: Alignment.centerRight,
      widthFactor: flexible ? null : 1,
      heightFactor: 1,
      child: child,
    );
    if (!flexible) return aligned;
    return Flexible(fit: FlexFit.loose, child: aligned);
  }

  Widget _buildColumnLayout(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: tokens.density.controlHeight + tokens.spacing.gap + 4,
      ),
      child: Column(
        // 有界高度下也按内容收高（BUG-3501，同 _buildInlineTrailing 的说明）。
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (leading case final Widget lead) ...[
                lead,
                SizedBox(width: tokens.spacing.gap + 4),
              ] else if (settingsRowIconShown(context, showIcon, icon)) ...[
                _SettingsIcon(icon: icon!),
                SizedBox(width: tokens.spacing.gap + 4),
              ],
              Expanded(
                child: _SettingsLabel(
                  title: title,
                  subtitle: subtitle,
                  subtitleLeading: subtitleLeading,
                  titleMaxLines: titleMaxLines,
                  subtitleMaxLines: subtitleMaxLines,
                  animateSubtitle: animateSubtitle,
                  titleTrailing: titleTrailing,
                ),
              ),
            ],
          ),
          if (trailing != null) ...[
            SizedBox(height: tokens.spacing.gap),
            Align(alignment: Alignment.centerLeft, child: trailing!),
          ],
        ],
      ),
    );
  }
}

/// 替 [AdaptiveSettingsRow] 形态的行回答 intrinsic 尺寸（BUG-3501 / BUG-6355）。
///
/// 行内部按约束决定行内 / 堆叠（LayoutBuilder），而 AlertDialog 把正文包在
/// IntrinsicWidth 里量宽：LayoutBuilder 不支持 intrinsic 查询（release 答 0、debug
/// 抛「LayoutBuilder does not support returning intrinsic dimensions」）。这里按
/// 「行内布局舒展时」估宽（[horizontalInset] 两侧 + [iconExtra] + 标题舒展宽 +
/// 间距 + trailing），最小宽按堆叠布局；高度只是给父级算交叉轴用的估值（单行
/// 行高），真正的高度仍由布局决定，所以 dry layout 照旧交给子树。
///
/// [AdaptiveSettingsRow] 本身与外层再按约束挑行形态的行（分段行、Apple 选择行）
/// 共用这一份估值，同一行在两层回答的尺寸一致。
Widget settingsRowIntrinsicSize(
  BuildContext context, {
  required double horizontalInset,
  required double iconExtra,
  required bool hasTrailing,
  required double? trailingWidth,
  required Widget child,
}) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final double textScale = MediaQuery.textScalerOf(context).scale(1);
  final double labelPreferred = (kSettingsRowIntrinsicLabelWidth * textScale)
      .clamp(
        kSettingsRowIntrinsicLabelWidth,
        2 * kSettingsRowIntrinsicLabelWidth,
      );
  final double trailingPreferred = !hasTrailing
      ? 0
      : (tokens.spacing.gap + 4) +
            (trailingWidth ?? kSettingsRowIntrinsicTrailingWidth);
  final double intrinsicMin =
      2 * horizontalInset +
      iconExtra +
      (kSettingsRowLabelMinWidth * textScale).clamp(
        kSettingsRowLabelMinWidth,
        2 * kSettingsRowLabelMinWidth,
      );
  return FushiIntrinsicSize(
    width: 2 * horizontalInset + iconExtra + labelPreferred + trailingPreferred,
    minWidth: intrinsicMin,
    height:
        tokens.density.controlHeight +
        tokens.spacing.gap +
        2 * tokens.spacing.rowVertical,
    answersDryLayout: false,
    child: child,
  );
}

/// 折叠分组头：[label]（标题，自带两侧 padding）+ [trailing]（摘要 + 箭头）横排。
///
/// 分宽规则：trailing 先量，宽度上限
/// `max(总宽 / 2, 总宽 − 标题天然宽)`；label 拿余下全部宽（等同 `Expanded`）。
/// - 标题短：余量大于半宽，长摘要可以占到余量，不被无谓截到半宽；
/// - 标题长：trailing 最多半宽，标题至少保有一半（不然非 flex 的摘要量到无界宽、
///   整句铺开，`Expanded` 的标题只剩几十 dp、手机上折成三行）。
/// 标题与 trailing 之间的间距就是 label 自带的尾侧 padding（量天然宽时已计入）。
///
/// 写成自定义 RenderBox 而不是 `LayoutBuilder` + `Row`：分组可能直接当
/// AlertDialog 正文，对话框把正文包在 `IntrinsicWidth` 里，`LayoutBuilder` 回答
/// 不了 intrinsic（release 恒答 0、debug 抛错，BUG-3501）。这里按同一分宽规则
/// 回答 intrinsic 宽 / 高与 dry layout。
class _CollapsibleHeaderLayout extends MultiChildRenderObjectWidget {
  _CollapsibleHeaderLayout({required Widget label, required Widget trailing})
    : super(children: <Widget>[label, trailing]);

  @override
  _RenderCollapsibleHeader createRenderObject(BuildContext context) =>
      _RenderCollapsibleHeader(textDirection: Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCollapsibleHeader renderObject,
  ) {
    renderObject.textDirection = Directionality.of(context);
  }
}

class _CollapsibleHeaderParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderCollapsibleHeader extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _CollapsibleHeaderParentData>,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          _CollapsibleHeaderParentData
        > {
  _RenderCollapsibleHeader({required TextDirection textDirection})
    : _textDirection = textDirection;

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  RenderBox get _label => firstChild!;
  RenderBox get _trailing => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CollapsibleHeaderParentData) {
      child.parentData = _CollapsibleHeaderParentData();
    }
  }

  /// trailing 在总宽 [width] 下的宽度上限（见类注释）。
  double _trailingCap(double width) {
    final double titleNatural = _label.getMaxIntrinsicWidth(double.infinity);
    final double cap = width / 2 > width - titleNatural
        ? width / 2
        : width - titleNatural;
    return cap > width ? width : cap;
  }

  /// intrinsic 高度查询用：总宽 [width] 下 (label 宽, trailing 宽)。
  (double, double) _splitForIntrinsics(double width) {
    final double trailingNatural = _trailing.getMaxIntrinsicWidth(
      double.infinity,
    );
    if (!width.isFinite) {
      return (_label.getMaxIntrinsicWidth(double.infinity), trailingNatural);
    }
    final double cap = _trailingCap(width);
    final double trailingWidth = trailingNatural < cap ? trailingNatural : cap;
    final double labelWidth = width - trailingWidth;
    return (labelWidth < 0 ? 0 : labelWidth, trailingWidth);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _label.getMinIntrinsicWidth(height) +
      _trailing.getMinIntrinsicWidth(height);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _label.getMaxIntrinsicWidth(height) +
      _trailing.getMaxIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) {
    final (double labelWidth, double trailingWidth) = _splitForIntrinsics(
      width,
    );
    final double a = _label.getMinIntrinsicHeight(labelWidth);
    final double b = _trailing.getMinIntrinsicHeight(trailingWidth);
    return a > b ? a : b;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final (double labelWidth, double trailingWidth) = _splitForIntrinsics(
      width,
    );
    final double a = _label.getMaxIntrinsicHeight(labelWidth);
    final double b = _trailing.getMaxIntrinsicHeight(trailingWidth);
    return a > b ? a : b;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToHighestActualBaseline(baseline);

  /// 两个孩子的约束：先定 trailing（带上限），再把余宽整给 label。
  (BoxConstraints, BoxConstraints Function(Size trailingSize))
  _childConstraints(BoxConstraints constraints) {
    final double width = constraints.maxWidth;
    final BoxConstraints trailing = width.isFinite
        ? BoxConstraints(
            maxWidth: _trailingCap(width),
            maxHeight: constraints.maxHeight,
          )
        : BoxConstraints(maxHeight: constraints.maxHeight);
    BoxConstraints label(Size trailingSize) {
      if (!width.isFinite) {
        return BoxConstraints(maxHeight: constraints.maxHeight);
      }
      final double rest = width - trailingSize.width;
      final double labelWidth = rest < 0 ? 0 : rest;
      return BoxConstraints(
        minWidth: labelWidth,
        maxWidth: labelWidth,
        maxHeight: constraints.maxHeight,
      );
    }

    return (trailing, label);
  }

  Size _sizeFor(BoxConstraints constraints, Size label, Size trailing) {
    final double width = constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : label.width + trailing.width;
    final double height = label.height > trailing.height
        ? label.height
        : trailing.height;
    return constraints.constrain(Size(width, height));
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final (
      BoxConstraints trailingConstraints,
      BoxConstraints Function(Size) labelConstraints,
    ) = _childConstraints(
      constraints,
    );
    final Size trailing = _trailing.getDryLayout(trailingConstraints);
    final Size label = _label.getDryLayout(labelConstraints(trailing));
    return _sizeFor(constraints, label, trailing);
  }

  @override
  void performLayout() {
    final (
      BoxConstraints trailingConstraints,
      BoxConstraints Function(Size) labelConstraints,
    ) = _childConstraints(
      constraints,
    );
    _trailing.layout(trailingConstraints, parentUsesSize: true);
    _label.layout(labelConstraints(_trailing.size), parentUsesSize: true);
    size = _sizeFor(constraints, _label.size, _trailing.size);
    final bool rtl = _textDirection == TextDirection.rtl;
    final double labelX = rtl ? size.width - _label.size.width : 0;
    final double trailingX = rtl ? 0 : size.width - _trailing.size.width;
    (_label.parentData! as _CollapsibleHeaderParentData).offset = Offset(
      labelX,
      (size.height - _label.size.height) / 2,
    );
    (_trailing.parentData! as _CollapsibleHeaderParentData).offset = Offset(
      trailingX,
      (size.height - _trailing.size.height) / 2,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class _SettingsRowFocusTarget extends StatefulWidget {
  const _SettingsRowFocusTarget({
    required this.onTap,
    required this.child,
    this.autoHome = true,
    this.focusEnabled = true,
    this.focusId,
  });

  final VoidCallback onTap;
  final Widget child;

  /// 调用方指定的焦点 id；null = 按实例生成。
  final FushiFocusId? focusId;

  /// False = 目标保持挂载但不参与遍历/注册（无焦点根时的恒定结构模式，
  /// 见调用处注释）。透传 [FushiFocusTarget.enabled]。
  final bool focusEnabled;

  /// False for a collapsible section's fold header: it stays keyboard/gamepad
  /// reachable but passive focus auto-home skips it so the cursor lands on the
  /// first real setting row (see [FushiFocusTargetEntry.autoHome]).
  final bool autoHome;

  @override
  State<_SettingsRowFocusTarget> createState() =>
      _SettingsRowFocusTargetState();
}

class _SettingsRowFocusTargetState extends State<_SettingsRowFocusTarget> {
  late final FushiFocusId _fallbackId = FushiFocusId(
    'settings-row-${identityHashCode(this)}',
  );

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: widget.focusId ?? _fallbackId,
        autoHome: widget.autoHome,
        enabled: widget.focusEnabled,
        child: widget.child,
      ),
    );
  }
}

class AdaptiveSettingsSwitchRow extends StatelessWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsSwitchRow({
    required this.title,
    required this.value,
    required this.onChanged,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
    this.horizontalPadding,
    this.subtitleMaxLines,
    this.trailingWidth,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 透传给 [AdaptiveSettingsRow.trailingWidth]：声明开关的固有宽度，让窄行按真实
  /// 需求判断要不要把开关换到标题下方。默认 null = 维持经验阈值（既有窄屏行为不变）；
  /// 行宽被同排的附加按钮（如「恢复默认」）压窄的调用点传
  /// [kSettingsRowIntrinsicTrailingWidth]，避免开关被无谓地挤到标题下方。
  final double? trailingWidth;

  /// 透传给 [AdaptiveSettingsRow.subtitleMaxLines]：null = 说明完整换行（默认），
  /// 给值时超出部分省略号截断（调用方负责把完整说明放进提示里）。
  final int? subtitleMaxLines;

  /// 与 [AdaptiveSettingsNavigationRow.showIcon] 同款开关：true 且 [icon] 非空
  /// 才渲染左栏图标徽章。schema 层的 `showIcons` 经此透传（此前只转发 icon 不
  /// 转发 showIcon，值控件行声明的图标从不渲染，同卡片左栏对不齐）。
  final bool showIcon;
  final double? horizontalPadding;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      subtitleMaxLines: subtitleMaxLines,
      icon: icon,
      showIcon: showIcon,
      horizontalPadding: horizontalPadding,
      trailingWidth: trailingWidth,
      trailing: adaptiveSettingsSwitch(
        context: context,
        value: value,
        onChanged: onChanged,
      ),
      onTap: onChanged == null ? null : () => onChanged!(!value),
    );
  }
}

/// 设置详情类页面（含手写的设置式子页）正文的水平内边距，两套设计系统：Apple =
/// macOS 详情窗格 / iOS inset grouped 的留白（[settingsGlassDetailHorizontalInset]），
/// M3E = 页面边距 [FushiSpacingTokens.page]。
double settingsDetailHorizontalInset(BuildContext context) =>
    isGlassDesign(context)
    ? settingsGlassDetailHorizontalInset(context)
    : FushiDesignTokens.of(context).spacing.page;

/// 设置式面板里的说明 / 提示小字：Apple 是脚注字阶（[FushiAppleMetrics.footnoteStyle]）；
/// M3E 是 bodySmall + onSurfaceVariant。
TextStyle? settingsHintTextStyle(BuildContext context) {
  // 分组脚注属于内容层（[usesAppleContentLayer]）：Fushi 设计也是 iOS 脚注字阶。
  if (usesAppleContentLayer(context)) {
    return FushiAppleMetrics.of(context).footnoteStyle(context);
  }
  final ThemeData theme = Theme.of(context);
  return theme.textTheme.bodySmall?.copyWith(
    color: theme.colorScheme.onSurfaceVariant,
  );
}

/// 设置行同款开关（两套设计系统）：Apple 是 [glassSettingsSwitch]（iOS 27 设置页开关），
/// M3E 是 [adaptiveSwitch]。设置行以外、要与设置行同一枚开关的地方（行内列表开关）也用它，
/// 不在页面里自己按皮肤挑。
Widget adaptiveSettingsSwitch({
  required BuildContext context,
  required bool value,
  required ValueChanged<bool>? onChanged,
}) => isGlassDesign(context)
    ? glassSettingsSwitch(context: context, value: value, onChanged: onChanged)
    : adaptiveSwitch(context: context, value: value, onChanged: onChanged);

/// 「玻璃」设计系统设置行的开关：与 [FushiSwitch] 的 Apple 分支同一枚
/// [FushiAppleSwitch]（库 `GlassSwitch`，iOS 27 的 63×28 全胶囊轨 + 横向白色
/// 胶囊圆钮，开 = systemGreen、关 = 灰轨，按下 / 拖动浮起玻璃透镜、画质跟随
/// 玻璃档位）。设置页里行内 FushiSwitch 与设置行的开关是同一枚，长得一样。
/// 禁用态与 [adaptiveSwitch] 同语义（不可点、不可聚焦、变淡）。
Widget glassSettingsSwitch({
  required BuildContext context,
  required bool value,
  required ValueChanged<bool>? onChanged,
}) {
  final Widget glassSwitch = FushiAppleSwitch(
    value: value,
    onChanged: onChanged,
  );
  if (onChanged != null) return glassSwitch;
  return IgnorePointer(
    child: ExcludeFocus(child: Opacity(opacity: 0.38, child: glassSwitch)),
  );
}

class AdaptiveSettingsSwitchActionRow extends StatelessWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsSwitchActionRow({
    required this.title,
    required this.value,
    required this.onChanged,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
    this.body,
    this.actions = const <Widget>[],
    this.panel,
    this.controlBelow = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 见 [AdaptiveSettingsSwitchRow.showIcon]。
  final bool showIcon;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget? body;
  final List<Widget> actions;
  final Widget? panel;
  final bool controlBelow;

  @override
  Widget build(BuildContext context) {
    final Widget switchControl = adaptiveSwitch(
      context: context,
      value: value,
      onChanged: onChanged,
    );
    final bool stacked = controlBelow || body != null || panel != null;
    // TODO-977 UX：带展开调色板（panel）时，整行 onTap 不再切换开关——否则用户在
    // 面板/预览区域附近点一下就会误触把配置项关掉（用户反馈「经常点到背景给关了」）。
    // 此时只有 switch 控件本身能切换。无 panel 的普通开关行保持整行可点的旧行为。
    final bool rowTapTogglesSwitch = onChanged != null && panel == null;
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon,
      controlBelow: stacked,
      trailing: stacked
          ? _buildStackedTrailing(switchControl)
          : _buildInlineTrailing(switchControl),
      onTap: rowTapTogglesSwitch ? () => onChanged!(!value) : null,
    );
  }

  Widget _buildInlineTrailing(Widget switchControl) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ..._spacedActions(),
        if (actions.isNotEmpty) const SizedBox(width: 6),
        switchControl,
      ],
    );
  }

  Widget _buildStackedTrailing(Widget switchControl) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (body != null) Expanded(child: body!) else const Spacer(),
            ..._spacedActions(),
            if (actions.isNotEmpty) const SizedBox(width: 6),
            switchControl,
          ],
        ),
        if (panel != null) ...[const SizedBox(height: 8), panel!],
      ],
    );
  }

  List<Widget> _spacedActions() {
    final List<Widget> spaced = <Widget>[];
    for (int i = 0; i < actions.length; i++) {
      spaced.add(
        Padding(
          padding: EdgeInsets.only(left: i == 0 ? 0 : 4),
          child: actions[i],
        ),
      );
    }
    return spaced;
  }
}

/// Per-segment horizontal chrome (padding + border) baked into a Material
/// [SegmentedButton] segment under [kSettingsSegmentedStyle] (compact density,
/// shrink-wrap tap target). Deliberately on the generous side: when estimating
/// whether a strip fits, over-estimating the width makes us fall back to the
/// (non-clipping) horizontal scroll instead of forcing a too-tight full-width
/// layout — i.e. errors land on the safe, BUG-008-preserving side.
const double _kSegmentHorizontalChrome = 28.0;

/// Width reserved for a segment that carries no text label (icon-only segments
/// such as the 深色模式 light/system/dark strip), in logical pixels.
const double _kSegmentIconOnlyWidth = 44.0;

/// 分段条估宽用的几何：每段外框、纯图标段单元宽、文字段前置图标的附加宽、
/// 整条轨道附加宽。
///
/// 估宽必须与 [adaptiveSegmentedButton] 实际渲染的控件同源：MD3 渲染的是
/// [FushiPillSegmentedButton]（[pill]，几何常量直接取自该类），Apple / Cupertino
/// 渲染的是 Material 系分段（[material]，保守估算）。按上下文取用 [of]，
/// 不要在调用点另写数字（2026-10-10 审查：胶囊分段每段比估宽多 4、轨道再多 8，
/// [FushiSegmentedStrip] 把条钉在偏小的估宽上，段被钳窄截断）。
class SegmentedStripMetrics {
  const SegmentedStripMetrics({
    required this.labelChrome,
    required this.iconOnlyCell,
    required this.leadingIconExtra,
    required this.trackExtra,
  });

  /// 文字段：文案宽之外的左右外框合计。
  final double labelChrome;

  /// 纯图标段的整段宽（含外框）。
  final double iconOnlyCell;

  /// 「图标 + 文字」段在文案之外多占的宽（图标 + 间距）；0 表示不计。
  final double leadingIconExtra;

  /// 整条轨道在各段之外多占的宽（左右内边距合计）。
  final double trackExtra;

  /// Material [SegmentedButton] 系（Apple 设计系统下的分段）。
  static const SegmentedStripMetrics material = SegmentedStripMetrics(
    labelChrome: _kSegmentHorizontalChrome,
    iconOnlyCell: _kSegmentIconOnlyWidth + _kSegmentHorizontalChrome,
    leadingIconExtra: 0,
    trackExtra: 0,
  );

  /// MD3 胶囊分段 [FushiPillSegmentedButton]。
  static const SegmentedStripMetrics pill = SegmentedStripMetrics(
    labelChrome: FushiPillSegmentedButton.labelPadding * 2,
    iconOnlyCell:
        FushiPillSegmentedButton.iconSize +
        FushiPillSegmentedButton.iconOnlyPadding * 2,
    leadingIconExtra:
        FushiPillSegmentedButton.iconSize +
        FushiPillSegmentedButton.iconLabelGap,
    trackExtra: FushiPillSegmentedButton.trackPadding * 2,
  );

  /// 当前上下文里 [adaptiveSegmentedButton] 实际渲染的那种分段的几何。
  static SegmentedStripMetrics of(BuildContext context) =>
      adaptiveSegmentedUsesPill(context) ? pill : material;
}

/// 每段是否带图标（与 `segmentLabels` 同序），供 [SegmentedStripMetrics.pill]
/// 计入「图标 + 文字」段的图标宽。
List<bool> segmentedStripIconFlags<T>(List<ButtonSegment<T>> segments) =>
    <bool>[for (final ButtonSegment<T> s in segments) s.icon != null];

/// Average advance width of one label glyph relative to the font size. CJK /
/// fullwidth glyphs are ~1em wide; Latin (and most other narrow scripts) are
/// ~0.55em — estimated at 0.62em so the guess stays conservative (wide) without
/// grossly over-shooting for long Latin labels (which would force strips into
/// the scroll fallback that actually fit).
const double _kSegmentWideGlyphWidthFactor = 1.0;
const double _kSegmentNarrowGlyphWidthFactor = 0.62;

/// Estimated advance width of [label] (logical pixels) at [scaledFont],
/// classifying each rune as wide (CJK/fullwidth, >= U+1100) or narrow.
double _segmentLabelContentWidth(String label, double scaledFont) =>
    estimateLabelAdvanceWidth(
      label: label,
      fontSize: scaledFont,
      textScaleFactor: 1.0,
    );

/// 估算一排 MD3 tab（库页顶栏 [LibrarySectionTabs]）按各自文案取宽时的自然总宽
/// （逻辑像素）。[horizontalPaddingPerTab] 是单侧 label 内边距。
///
/// 逐段求和，不是「段数 × 最宽段」——后者是等宽分段条 [estimateSegmentedStripWidth]
/// 的算法，tab 各自取宽，用错会高估近一倍。
///
/// 字号 / 文字缩放在这里就地取自 tokens 与 [MediaQuery]，调用点不再重复那三行样板，
/// 也不必自己碰 `fontSize`——顶栏字号是共享组件层的决策，页面侧不该重开。
double estimateSectionTabBarWidth(
  BuildContext context,
  List<String> labels, {
  required double horizontalPaddingPerTab,
}) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final double fontSize = tokens.type.controlLabel.fontSize ?? 14.0;
  final double textScaleFactor = MediaQuery.textScalerOf(context).scale(1);
  double total = 0.0;
  for (final String label in labels) {
    total +=
        estimateLabelAdvanceWidth(
          label: label,
          fontSize: fontSize,
          textScaleFactor: textScaleFactor,
        ) +
        horizontalPaddingPerTab * 2;
  }
  return total;
}

/// 一段标签文案的估算横向进距（逻辑像素），CJK / 全角按 1em、其余按 0.62em。
///
/// Build 期可算（只依赖文案 / 字号 / 文字缩放，不依赖布局），供两类顶栏控件共用：
/// [segmentedStripCellWidth]（分段条的等宽单元格）与库页顶栏 [LibrarySectionTabs]
/// 的 tab 自然宽。两者的换行 / 滚动兜底判据必须出自同一张字宽表，否则同一批文案
/// 在两个控件上会得出不同的「摆得下吗」结论。
double estimateLabelAdvanceWidth({
  required String label,
  required double fontSize,
  required double textScaleFactor,
}) {
  final double scaledFont = fontSize * textScaleFactor;
  double width = 0.0;
  for (final int rune in label.runes) {
    width +=
        scaledFont *
        (rune >= 0x1100
            ? _kSegmentWideGlyphWidthFactor
            : _kSegmentNarrowGlyphWidthFactor);
  }
  return width;
}

/// Estimated width (logical pixels) of ONE segment cell of a segmented strip:
/// the widest segment's content, floored at [minSegmentWidth], plus
/// per-segment chrome from [metrics]. Both Material [SegmentedButton]
/// (framework `_calculateHorizontalChildSize`) and [FushiPillSegmentedButton]
/// lay EVERY segment out at the same width — the widest segment's intrinsic
/// width — so this is the building block for the strip's natural width.
///
/// [segmentHasIcon] (same order as [segmentLabels], see
/// [segmentedStripIconFlags]) adds [SegmentedStripMetrics.leadingIconExtra] to
/// labelled segments that also carry an icon.
double segmentedStripCellWidth({
  required List<String?> segmentLabels,
  required double fontSize,
  required double textScaleFactor,
  double minSegmentWidth = 0.0,
  SegmentedStripMetrics metrics = SegmentedStripMetrics.material,
  List<bool>? segmentHasIcon,
}) {
  final double scaledFont = fontSize * textScaleFactor;
  double cell = minSegmentWidth;
  for (int i = 0; i < segmentLabels.length; i++) {
    final String? label = segmentLabels[i];
    final bool hasIcon =
        segmentHasIcon != null &&
        i < segmentHasIcon.length &&
        segmentHasIcon[i];
    final double candidate = (label == null || label.isEmpty)
        ? metrics.iconOnlyCell
        : _segmentLabelContentWidth(label, scaledFont) +
              metrics.labelChrome +
              (hasIcon ? metrics.leadingIconExtra : 0.0);
    if (candidate > cell) cell = candidate;
  }
  return cell;
}

/// Estimates the intrinsic width (logical pixels) a segmented strip would
/// occupy if laid out at its natural size, WITHOUT actually building it.
///
/// Used by [AdaptiveSettingsSegmentedRow] and [FushiSegmentedStrip] to decide,
/// inside a [LayoutBuilder], whether the strip fits (→ bounded equal-width
/// layout) or must fall back to a horizontal scroll view (→ narrow pane, keep
/// every segment reachable per BUG-008). Pass [metrics] =
/// [SegmentedStripMetrics.of] for the control actually rendered; the default
/// [SegmentedStripMetrics.material] is the conservative Material estimate.
///
/// BUG-1719 (顶栏下沉): the estimate MUST model the framework's equal-width
/// layout — `segmentCount × widestCell` — NOT the sum of each segment's own
/// width. The old per-segment sum under-estimated any strip whose labels differ
/// in length, so 「fits」 was declared for widths that could not actually hold
/// the equal-width layout; the framework then clamped every cell below the
/// widest label, which wrapped to two lines and grew the strip 8px taller than
/// its siblings (the game capture-workbench top bar visibly sank on tab
/// switch).
///
/// [segmentLabels] is one entry per segment: the label's text, or `null` for an
/// icon-only segment. [fontSize] is the segment label font size and
/// [textScaleFactor] the active text scaler — both widen the estimate so large
/// text or high UI scale correctly falls back to scrolling.
double estimateSegmentedStripWidth({
  required List<String?> segmentLabels,
  required double fontSize,
  required double textScaleFactor,
  double minSegmentWidth = 0.0,
  SegmentedStripMetrics metrics = SegmentedStripMetrics.material,
  List<bool>? segmentHasIcon,
}) {
  if (segmentLabels.isEmpty) return 0.0;
  return segmentLabels.length *
          segmentedStripCellWidth(
            segmentLabels: segmentLabels,
            fontSize: fontSize,
            textScaleFactor: textScaleFactor,
            minSegmentWidth: minSegmentWidth,
            metrics: metrics,
            segmentHasIcon: segmentHasIcon,
          ) +
      metrics.trackExtra;
}

class AdaptiveSettingsSegmentedRow<T extends Object> extends StatelessWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsSegmentedRow({
    required this.title,
    required this.segments,
    required this.selected,
    required this.onChanged,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 见 [AdaptiveSettingsSwitchRow.showIcon]。
  final bool showIcon;
  final List<ButtonSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return _buildDesignSystemRow(context, apple: usesAppleControls(context));
  }

  /// MD3（Android 16 设置）与「玻璃」（Apple 系统设置）共用的分段行：标题 +
  /// 说明恒在卡片内左侧，分段控件按 [settingsSegmentedPlacement] 三档摆放——
  ///
  /// - [SettingsSegmentedPlacement.inline]：行右侧的紧凑分段（macOS 系统设置的
  ///   外观选择 / Android 16 的分段偏好）；
  /// - [SettingsSegmentedPlacement.below]：标题、说明下方独占一整行、各段撑满
  ///   行宽（iOS 设置里分段控件独占一格的形态）——窄屏、选项多或文字长时用，
  ///   不再出现「分段只占左边一小块、右边空着」；
  /// - [SettingsSegmentedPlacement.menu]：连整行都放不下每段文字时，MD3 退成
  ///   点整行弹菜单的 ListPreference 行，Apple 退成行尾弹出按钮。
  ///
  /// 三档都是一个焦点停靠点：左右键 / 手柄十字键逐项切换；菜单形态另有
  /// Enter / 手柄 A 打开菜单。说明随选中项变化时带切换动效
  /// （[AdaptiveSettingsRow.animateSubtitle]）。
  Widget _buildDesignSystemRow(BuildContext context, {required bool apple}) {
    final int currentIndex = segments.indexWhere(
      (ButtonSegment<T> s) => s.value == selected,
    );
    void selectAt(int index) {
      if (segments.isEmpty) return;
      final int clamped = index.clamp(0, segments.length - 1);
      final T value = segments[clamped].value;
      if (value != selected) onChanged(value);
    }

    final List<String> menuLabels = <String>[
      for (final ButtonSegment<T> s in segments) _segmentMenuLabel(s),
    ];
    final List<String> fitLabels = <String>[
      for (final ButtonSegment<T> s in segments) _segmentFitLabel(s),
    ];
    final List<IconData?> icons = <IconData?>[
      for (final ButtonSegment<T> s in segments) _segmentIcon(s),
    ];
    final List<bool> hasIcon = segmentedStripIconFlags<T>(segments);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double fontSize = apple
        ? _appleSegmentLabelStyle(context).fontSize!
        : (tokens.type.controlLabel.fontSize ?? 14.0);
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    // 行内形态的估宽与绘制同源：Apple 行内是 [AppleSettingsSegmentedControl]
    // （等宽段，按真实字样与字体缩放实测），MD3 行内是胶囊分段
    // （SegmentedStripMetrics.of，等宽段）。
    final double inlineWidth = apple
        ? appleSegmentedControlWidth(context, fitLabels)
        : estimateSegmentedStripWidth(
            segmentLabels: <String?>[
              for (final String l in fitLabels) l.isEmpty ? null : l,
            ],
            segmentHasIcon: hasIcon,
            fontSize: fontSize,
            textScaleFactor: textScale,
            metrics: SegmentedStripMetrics.of(context),
          );
    // 独占一行时控件撑满、各段按内容分宽（[fushiSegmentWidths] 的退让），只要
    // 每段文字在最小内边距下单行放得下就不需要菜单。
    final double minContentWidth = segmentedStripMinContentWidth(
      segmentLabels: fitLabels,
      segmentHasIcon: hasIcon,
      fontSize: fontSize,
      textScaleFactor: textScale,
    );
    final double rowInset =
        settingsAppleRowInset(context) ?? tokens.spacing.rowHorizontal;
    final double iconExtra = settingsRowIconShown(context, showIcon, icon)
        ? 42.0
        : 0.0;
    final bool enabled = segments.any((ButtonSegment<T> s) => s.enabled);

    Widget gamepad(Widget child, String prefix) => _GamepadAdjustableValue(
      focusIdPrefix: prefix,
      onIncrement: () => selectAt(currentIndex + 1),
      onDecrement: () => selectAt(currentIndex - 1),
      child: child,
    );

    return settingsRowIntrinsicSize(
      // 三档摆放都是一行 [AdaptiveSettingsRow]：固有尺寸按行内档（分段在行右侧，
      // 宽 [inlineWidth]）的行估值回答，对话框的 IntrinsicWidth 不再问到
      // LayoutBuilder（BUG-6355）。
      context,
      horizontalInset: rowInset,
      iconExtra: iconExtra,
      hasTrailing: true,
      trailingWidth: inlineWidth,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final SettingsSegmentedPlacement placement =
              settingsSegmentedPlacement(
                labelCount: segments.length,
                inlineWidth: inlineWidth,
                minContentWidth: minContentWidth,
                rowWidth: constraints.maxWidth,
                rowInset: rowInset,
                leadingWidth: iconExtra,
              );
          switch (placement) {
            case SettingsSegmentedPlacement.inline:
              return AdaptiveSettingsRow(
                title: title,
                subtitle: subtitle,
                icon: icon,
                showIcon: showIcon,
                animateSubtitle: true,
                trailingWidth: inlineWidth,
                trailing: apple
                    ? AppleSettingsSegmentedControl(
                        semanticLabel: title,
                        labels: fitLabels,
                        tooltips: menuLabels,
                        icons: icons,
                        selectedIndex: currentIndex < 0 ? null : currentIndex,
                        onChanged: selectAt,
                      )
                    : gamepad(_segmentedButton(context), 'settings-segmented'),
              );
            case SettingsSegmentedPlacement.below:
              return AdaptiveSettingsRow(
                title: title,
                subtitle: subtitle,
                icon: icon,
                showIcon: showIcon,
                animateSubtitle: true,
                controlBelow: true,
                // 有界宽下两套分段都撑满（胶囊 / iOS 分段的 fill），各段等宽或按
                // 内容分宽，永远铺满整行。
                trailing: SizedBox(
                  key: const ValueKey<String>('settings-segmented-below'),
                  width: double.infinity,
                  child: Semantics(
                    container: true,
                    label: title,
                    child: gamepad(
                      _segmentedButton(context),
                      apple ? 'settings-apple-segmented' : 'settings-segmented',
                    ),
                  ),
                ),
              );
            case SettingsSegmentedPlacement.menu:
              if (apple) {
                return AdaptiveSettingsRow(
                  title: title,
                  subtitle: subtitle,
                  icon: icon,
                  showIcon: showIcon,
                  animateSubtitle: true,
                  trailing: GlassSettingsPopUpButton(
                    semanticLabel: title,
                    labels: menuLabels,
                    icons: icons,
                    selectedIndex: currentIndex < 0 ? null : currentIndex,
                    onChanged: selectAt,
                  ),
                );
              }
              return SettingsChoiceMenuRow(
                title: title,
                subtitle: subtitle,
                icon: icon,
                showIcon: showIcon,
                labels: menuLabels,
                selectedIndex: currentIndex < 0 ? null : currentIndex,
                onChanged: selectAt,
                // 分段条整条禁用（每段 enabled=false）时，换成菜单行也要同样置灰。
                enabled: enabled,
              );
          }
        },
      ),
    );
  }

  Widget _segmentedButton(BuildContext context) => adaptiveSegmentedButton<T>(
    context: context,
    segments: segments,
    selected: <T>{selected},
    onSelectionChanged: (Set<T> values) {
      if (values.isEmpty) return;
      onChanged(values.first);
    },
    style: kSettingsSegmentedStyle,
  );

  /// 菜单 / 弹出按钮里显示的文字：文字段取文字，纯图标段取 tooltip。
  static String _segmentMenuLabel(ButtonSegment<Object> segment) {
    final Widget? label = segment.label;
    if (label is Text && (label.data?.isNotEmpty ?? false)) return label.data!;
    return segment.tooltip ?? '';
  }

  /// 判据与分段控件用的文字：纯图标段为空串（按图标宽计），其余同菜单文字。
  static String _segmentFitLabel(ButtonSegment<Object> segment) {
    final Widget? label = segment.label;
    if (label is Text && (label.data?.isNotEmpty ?? false)) return label.data!;
    if (_segmentIcon(segment) != null) return '';
    return segment.tooltip ?? '';
  }

  static IconData? _segmentIcon(ButtonSegment<Object> segment) {
    final Widget? icon = segment.icon;
    if (icon is FushiIcon) return icon.icon;
    if (icon is Icon) return icon.icon;
    return null;
  }
}

/// [AdaptiveSettingsSegmentedRow] 的分段控件摆放（MD3 与 Apple 共用一条判据）。
enum SettingsSegmentedPlacement {
  /// 行右侧的紧凑分段，标题 + 说明在左。
  inline,

  /// 标题 + 说明下方独占一整行，分段撑满行宽。
  below,

  /// 连整行都放不下每段文字：MD3 菜单行 / Apple 弹出按钮。
  menu,
}

/// 分段行摆放的**唯一判据**（纯函数，布局前可算）：
///
/// - 2–4 个选项、行内估宽 [inlineWidth] 不超过行宽 [rowWidth] 的 55%（给标题与
///   说明至少留 45%）→ [SettingsSegmentedPlacement.inline]；
/// - 否则只要每段文字在最小内边距下单行排得下整行内容宽
///   （[minContentWidth] ≤ 行宽 − 两侧 [rowInset]）→
///   [SettingsSegmentedPlacement.below]：控件独占一行并撑满，杜绝「分段只占
///   左边一小块、右边空着」；
/// - 再放不下 → [SettingsSegmentedPlacement.menu]。
///
/// [leadingWidth] 是行首图标占的宽（无图标为 0），只扣在行内形态上：下方形态
/// 的控件从行的左内边距起排，不缩进到图标后。
SettingsSegmentedPlacement settingsSegmentedPlacement({
  required int labelCount,
  required double inlineWidth,
  required double minContentWidth,
  required double rowWidth,
  required double rowInset,
  double leadingWidth = 0,
}) {
  if (labelCount < 2) return SettingsSegmentedPlacement.menu;
  if (!rowWidth.isFinite) {
    return labelCount <= 4
        ? SettingsSegmentedPlacement.inline
        : SettingsSegmentedPlacement.below;
  }
  if (labelCount <= 4 && inlineWidth <= (rowWidth - leadingWidth) * 0.55) {
    return SettingsSegmentedPlacement.inline;
  }
  if (minContentWidth <= rowWidth - 2 * rowInset) {
    return SettingsSegmentedPlacement.below;
  }
  return SettingsSegmentedPlacement.menu;
}

/// 分段控件撑满一行时、每段文字都还读得全所需的最小总宽。分段的退让顺序是
/// 「等宽 → 按内容分宽 → 收内边距 → 折成两行」（[fushiSegmentWidths]、
/// [FushiPillSegmentedButton] 的 `maxLines: 2`），所以每段只需要：
/// 文字折两行后的宽度（整段宽的一半），且不小于其中最长的不可断片段（拉丁词按
/// 整词计，CJK 每个字都可断），再加最小内边距
/// [FushiPillSegmentedButton.minSegmentPadding]、图标、段间缝与轨道内边距。MD3
/// 胶囊分段与 Apple 分段的横排都走 [FushiSegmentRow]，几何同一量级，共用本估算。
///
/// [segmentLabels] 每段一项：空串 = 纯图标段。[segmentHasIcon] 与之同序。
double segmentedStripMinContentWidth({
  required List<String> segmentLabels,
  required List<bool> segmentHasIcon,
  required double fontSize,
  required double textScaleFactor,
}) {
  if (segmentLabels.isEmpty) return 0;
  const double minPad = FushiPillSegmentedButton.minSegmentPadding;
  double width(String text) => estimateLabelAdvanceWidth(
    label: text,
    fontSize: fontSize,
    textScaleFactor: textScaleFactor,
  );
  double total = 0;
  for (int i = 0; i < segmentLabels.length; i++) {
    final String label = segmentLabels[i];
    final bool hasIcon = i < segmentHasIcon.length && segmentHasIcon[i];
    if (label.isEmpty) {
      total += FushiPillSegmentedButton.iconSize + 2 * minPad;
      continue;
    }
    double longestUnbreakable = 0;
    for (final String word in label.split(RegExp(r'\s+'))) {
      // 含 CJK 的片段在字间可断：最长不可断片段按单字计。
      final bool breakable = word.runes.any((int r) => r >= 0x1100);
      final double w = breakable
          ? width(String.fromCharCode(word.runes.first))
          : width(word);
      if (w > longestUnbreakable) longestUnbreakable = w;
    }
    final double text = math.max(width(label) / 2, longestUnbreakable);
    total +=
        text +
        2 * minPad +
        (hasIcon
            ? FushiPillSegmentedButton.iconSize +
                  FushiPillSegmentedButton.iconLabelGap
            : 0);
  }
  return total +
      2.0 * (segmentLabels.length - 1) +
      2 * FushiPillSegmentedButton.trackPadding;
}

/// 单选项文字的「视觉宽度」权重：CJK 等全角字记 2、其余记 1（≈ 4 个汉字 =
/// 8 个拉丁字母）。
int settingsChoiceLabelWeight(String label) {
  int weight = 0;
  for (final int rune in label.runes) {
    weight += rune >= 0x2E80 ? 2 : 1;
  }
  return weight;
}

/// 单选项用「分段控件」还是「菜单 / 弹出按钮」的**唯一判据**，Apple 与 MD3
/// 的设置行（分段行、Apple 选择器行）都只问这里，调用点不各自挑。
///
/// 对齐 macOS 系统设置（外观用分段、长列表用弹出菜单）与 Android 16 设置：
/// - 2–3 个选项、每个不超过 ≈ 6 个汉字 / 12 个字母；或 4 个选项、每个不超过
///   ≈ 4 个汉字 / 8 个字母；纯图标段（[labels] 里为空串）算短；
/// - 且控件估宽 [controlWidth] 不超过行宽 [rowWidth] 的 55%（放不下就退回
///   菜单，不把标题挤成一个字）。
bool settingsChoiceUsesSegments({
  required List<String> labels,
  required double controlWidth,
  required double rowWidth,
}) {
  final int count = labels.length;
  if (count < 2 || count > 4) return false;
  final int limit = count <= 3 ? 12 : 8;
  for (final String label in labels) {
    if (settingsChoiceLabelWeight(label) > limit) return false;
  }
  if (!rowWidth.isFinite) return true;
  return controlWidth <= rowWidth * 0.55;
}

/// iOS 27 分段控件的段文字字样（选中态 w600 最宽，估宽按它量）：与
/// [FushiSegmentedButton] 的 Apple 分支同一组数字（iOS 15、macOS 13 × 缩放）。
TextStyle _appleSegmentLabelStyle(BuildContext context) {
  final double fontSize = FushiAppleMetrics.of(context).desktop
      ? 13.0 * fushiAppleMacScale(context)
      : 15.0;
  return (Theme.of(context).textTheme.labelLarge ?? const TextStyle()).copyWith(
    fontSize: fontSize,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.1,
  );
}

/// [AppleSettingsSegmentedControl] 的宽度（供判据在布局前用）。与
/// [FushiSegmentedButton] 的 Apple 分支同一口径：等宽段，每段 = 最宽文字 + 28，
/// 两侧轨道内边距共 4；纯图标段按 20 宽计。文字按真实字样与系统字体缩放量，不按
/// 字数估——估窄了行会把控件压到比文字还窄，段文字就截成省略号。
double appleSegmentedControlWidth(BuildContext context, List<String> labels) {
  final TextStyle style = _appleSegmentLabelStyle(context);
  final TextScaler textScaler = MediaQuery.textScalerOf(context);
  final TextDirection textDirection = Directionality.of(context);
  double widest = 0;
  for (final String label in labels) {
    double width = 20;
    if (label.isNotEmpty) {
      final TextPainter painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: textDirection,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      width = painter.width;
      painter.dispose();
    }
    widest = math.max(widest, width);
  }
  return labels.length * (widest + 28) + 4;
}

/// 「Apple」设计系统设置行的分段控件：直接用全应用统一的 iOS 27 分段控件
/// （[FushiSegmentedButton] 的 Apple 分支 = [FushiAppleSegmentedControl]，
/// 库 [GlassSegmentedControl]，选中字不着强调色），这里只负责
/// 「行右侧、随内容收宽」的摆放与焦点：整枚控件是一个停靠点
/// （[_GamepadAdjustableValue]），左右键 / 手柄十字键逐段切换。
class AppleSettingsSegmentedControl extends StatelessWidget {
  const AppleSettingsSegmentedControl({
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    super.key,
    this.icons,
    this.tooltips,
    this.semanticLabel,
  });

  /// 段文字；空串 = 纯图标段（取 [icons] 同位图标）。
  final List<String> labels;
  final List<IconData?>? icons;

  /// 每段的读屏 / 悬停文字（纯图标段必须有）。
  final List<String>? tooltips;
  final int? selectedIndex;
  final ValueChanged<int> onChanged;
  final String? semanticLabel;

  void _step(int delta) {
    if (labels.isEmpty) return;
    final int current = selectedIndex ?? (delta > 0 ? -1 : 0);
    final int next = (current + delta).clamp(0, labels.length - 1);
    if (next != selectedIndex) onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final List<ButtonSegment<int>> segments = <ButtonSegment<int>>[
      for (int i = 0; i < labels.length; i++)
        ButtonSegment<int>(
          value: i,
          label: labels[i].isEmpty ? null : Text(labels[i]),
          icon: labels[i].isEmpty && icons != null && i < icons!.length
              ? FushiIcon(icons![i])
              : null,
          tooltip: tooltips != null && i < tooltips!.length
              ? tooltips![i]
              : (labels[i].isEmpty ? null : labels[i]),
        ),
    ];
    return Semantics(
      container: true,
      label: semanticLabel,
      child: _GamepadAdjustableValue(
        focusIdPrefix: 'settings-apple-segmented',
        onIncrement: () => _step(1),
        onDecrement: () => _step(-1),
        // 无界宽宿主（行内非 flex trailing）里 FushiSegmentedButton 按内容取宽。
        child: FushiSegmentedButton<int>(
          segments: segments,
          selected: <int>{if (selectedIndex != null) selectedIndex!},
          emptySelectionAllowed: selectedIndex == null,
          showSelectedIcon: false,
          onSelectionChanged: (Set<int> values) {
            if (values.isEmpty) return;
            if (values.first != selectedIndex) onChanged(values.first);
          },
        ),
      ),
    );
  }
}

/// MD3（Android 16 设置的 ListPreference）单选行：当前值写在说明行第一行
/// （原说明另起一行接在后面），点整行在行上弹出 MD3 菜单（[showFushiMenu]，
/// 当前项打勾）。焦点：整行是一个停靠点，Enter / 手柄 A 打开菜单，菜单里方向键
/// 选项、Enter 确认、Esc 取消。
class SettingsChoiceMenuRow extends StatefulWidget implements SettingsGroupRow {
  const SettingsChoiceMenuRow({
    required this.title,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
    this.placeholder,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool showIcon;
  final List<String> labels;
  final int? selectedIndex;
  final ValueChanged<int> onChanged;
  final String? placeholder;

  /// false = 该偏好在当前设置组合下不生效：整行置灰、点不开菜单（与分段条
  /// 全段 disabled 同一语义，原因写在 [subtitle] 里）。
  final bool enabled;

  @override
  State<SettingsChoiceMenuRow> createState() => _SettingsChoiceMenuRowState();
}

class _SettingsChoiceMenuRowState extends State<SettingsChoiceMenuRow> {
  final GlobalKey _rowKey = GlobalKey();
  bool _open = false;

  Future<void> _openMenu() async {
    if (_open || widget.labels.isEmpty) return;
    final BuildContext? anchor = _rowKey.currentContext;
    if (anchor == null) return;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double inset = tokens.spacing.rowHorizontal;
    _open = true;
    final int? picked = await showFushiMenu<int>(
      context: context,
      // 菜单盖在行的标题位置上展开（Android 设置的 ListPreference 弹出形态）；
      // 换算交给菜单路由的 Overlay。
      positionBuilder: fushiMenuAnchorPosition(
        anchor,
        rect: (Size size) =>
            Rect.fromLTWH(inset, 0, size.width - 2 * inset, size.height),
      ),
      initialValue: widget.selectedIndex,
      semanticLabel: widget.title,
      items: <PopupMenuEntry<int>>[
        for (int i = 0; i < widget.labels.length; i++)
          CheckedPopupMenuItem<int>(
            value: i,
            checked: i == widget.selectedIndex,
            child: Text(widget.labels[i]),
          ),
      ],
    );
    _open = false;
    if (!mounted || picked == null) return;
    if (picked != widget.selectedIndex) widget.onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final int? selected = widget.selectedIndex;
    final String value =
        selected != null && selected >= 0 && selected < widget.labels.length
        ? widget.labels[selected]
        : (widget.placeholder ?? '');
    final String? description = widget.subtitle;
    final String summary = description == null || description.isEmpty
        ? value
        : (value.isEmpty ? description : '$value\n$description');
    final Widget row = AdaptiveSettingsRow(
      title: widget.title,
      subtitle: summary.isEmpty ? null : summary,
      icon: widget.icon,
      showIcon: widget.showIcon,
      onTap: widget.enabled ? _openMenu : null,
    );
    return KeyedSubtree(
      key: _rowKey,
      child: FushiMenuPressHold(
        onOpen: widget.enabled && widget.labels.isNotEmpty ? _openMenu : null,
        child: widget.enabled
            ? row
            : ExcludeFocus(child: Opacity(opacity: 0.38, child: row)),
      ),
    );
  }
}

/// 「玻璃」设计系统的弹出菜单按钮（macOS pop-up button / iOS 26 pull-down）：
/// 当前值 + 小号 `chevron.up.chevron.down`，点开 [showFushiMenu] 的玻璃菜单，
/// 当前项打勾。桌面是带 tertiaryFill 底的紧凑胶囊（macOS 弹出按钮的 bezel），
/// 触屏是无底的 secondaryLabel 文字（iOS 设置行尾的 pull-down 形态）。
///
/// 焦点：有 [FushiFocusRoot] 时整枚按钮是一个焦点目标——左右键逐项切换、
/// Enter / 手柄 A 打开菜单（菜单打开后焦点落在当前项，方向键在项间移动）；
/// 没有焦点根时按钮自身可 Tab、Enter 打开。
class GlassSettingsPopUpButton extends StatefulWidget {
  const GlassSettingsPopUpButton({
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    super.key,
    this.icons,
    this.placeholder,
    this.semanticLabel,
    this.maxLabelWidth = 240,
  });

  final List<String> labels;

  /// 与 [labels] 等长；菜单项行首图标（可空）。
  final List<IconData?>? icons;
  final int? selectedIndex;
  final ValueChanged<int> onChanged;
  final String? placeholder;
  final String? semanticLabel;

  /// 当前值文字的最大宽：超长选项省略，不把行标题挤没。
  final double maxLabelWidth;

  /// 触屏（iOS pull-down）当前值的宽上限：行窄（≈ 360），再收一截给行标题。
  static const double _touchLabelMaxWidth = 150;

  /// 按钮面的水平几何（桌面 / 触屏）：前后内边距、值与箭头的间距、箭头尺寸。
  /// [build] 与 [maxFaceWidth] 共用这一份，宽度判据不另抄一遍数字。
  /// [k] 是 macOS 档放大系数（[fushiAppleMacScale]），iOS 档为 1。
  static double _leadingPadding(bool desktop, double k) => desktop ? 12 * k : 8;
  static double _trailingPadding(bool desktop, double k) =>
      desktop ? 10 * k : 4;
  static double _chevronGap(bool desktop, double k) => desktop ? 6 * k : 5;
  static double _chevronSize(bool desktop, double k) => desktop ? 10 * k : 13;
  static double _labelMaxWidth(bool desktop, double maxLabelWidth) =>
      desktop || maxLabelWidth < _touchLabelMaxWidth
      ? maxLabelWidth
      : _touchLabelMaxWidth;

  /// 当前值顶到 [maxLabelWidth] 时按钮的最大宽度（按当前平台的桌面 / 触屏形态）。
  /// 调用方声明 [AdaptiveSettingsRow.trailingWidth] 时用它，让行的堆叠判据跟着
  /// 按钮的真实宽度走。
  static double maxFaceWidth(
    BuildContext context, {
    double maxLabelWidth = 240,
  }) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final bool desktop = metrics.desktop;
    final double k = metrics.scale;
    return _leadingPadding(desktop, k) +
        _labelMaxWidth(desktop, maxLabelWidth) +
        _chevronGap(desktop, k) +
        _chevronSize(desktop, k) +
        _trailingPadding(desktop, k);
  }

  @override
  State<GlassSettingsPopUpButton> createState() =>
      _GlassSettingsPopUpButtonState();
}

class _GlassSettingsPopUpButtonState extends State<GlassSettingsPopUpButton> {
  final GlobalKey _anchorKey = GlobalKey();
  bool _open = false;

  void _step(int delta) {
    if (widget.labels.isEmpty) return;
    final int current = widget.selectedIndex ?? (delta > 0 ? -1 : 0);
    final int next = (current + delta).clamp(0, widget.labels.length - 1);
    if (next != widget.selectedIndex) widget.onChanged(next);
  }

  Future<void> _openMenu() async {
    if (_open || widget.labels.isEmpty) return;
    final BuildContext? anchor = _anchorKey.currentContext;
    if (anchor == null) return;
    final RenderBox box = anchor.findRenderObject()! as RenderBox;
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final List<IconData?>? icons = widget.icons;
    _open = true;
    final int? picked = await showFushiMenu<int>(
      context: context,
      // 锚就是按钮本身：按钮变形展开成菜单、占住原位（iOS 26 pull-down），打开
      // 期间原按钮不再露出来。
      positionBuilder: fushiMenuAnchorPosition(anchor),
      initialValue: widget.selectedIndex,
      semanticLabel: widget.semanticLabel,
      constraints: BoxConstraints(
        minWidth: box.size.width < 180 ? 180 : box.size.width,
        maxWidth: 360,
      ),
      items: <PopupMenuEntry<int>>[
        for (int i = 0; i < widget.labels.length; i++)
          PopupMenuItem<int>(
            value: i,
            height: metrics.desktop ? 32 * metrics.scale : 44,
            child: Row(
              children: <Widget>[
                if (icons != null && i < icons.length && icons[i] != null) ...[
                  FushiIcon(
                    icons[i],
                    size: metrics.desktop ? 15 * metrics.scale : 18,
                  ),
                  const SizedBox(width: 10),
                ],
                Flexible(
                  child: Text(
                    widget.labels[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    _open = false;
    if (!mounted || picked == null) return;
    if (picked != widget.selectedIndex) widget.onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final bool desktop = metrics.desktop;
    final double k = metrics.scale;
    final double height = desktop ? 22 * k : 34;
    final int? selected = widget.selectedIndex;
    final String value =
        selected != null && selected >= 0 && selected < widget.labels.length
        ? widget.labels[selected]
        : (widget.placeholder ?? '');
    final IconData? valueIcon =
        selected != null &&
            widget.icons != null &&
            selected >= 0 &&
            selected < widget.icons!.length
        ? widget.icons![selected]
        : null;
    final double maxLabelWidth = GlassSettingsPopUpButton._labelMaxWidth(
      desktop,
      widget.maxLabelWidth,
    );
    // 只有图标、没有文字的值（icons 给了而 label 为空）放图标。
    final Widget? iconOnly = valueIcon != null && value.isEmpty
        ? FushiIcon(valueIcon, size: desktop ? 14 * k : 17)
        : null;
    // 按钮底由 [FushiPlainButton]（库的 CupertinoButton）画；这里只排内容。
    // iOS 行尾是无底的「值 ⌃⌄」纯文字。
    final Widget face = desktop
        ? FushiApplePopUpButtonFace(
            label: iconOnly == null ? value : null,
            labelWidget: iconOnly,
            height: height,
            maxLabelWidth: maxLabelWidth,
            paintFill: false,
          )
        : ConstrainedBox(
            constraints: BoxConstraints(minHeight: height),
            child: Padding(
              padding: EdgeInsets.only(
                left: GlassSettingsPopUpButton._leadingPadding(desktop, k),
                right: GlassSettingsPopUpButton._trailingPadding(desktop, k),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (iconOnly != null)
                    IconTheme.merge(
                      data: IconThemeData(color: apple.secondaryLabel),
                      child: iconOnly,
                    )
                  else
                    ConstrainedBox(
                      // 触屏行窄（≈ 360），当前值再收一截，给行标题留出位置。
                      constraints: BoxConstraints(maxWidth: maxLabelWidth),
                      child: FushiValueSwitcher(
                        value: value,
                        child: Text(
                          value,
                          style: metrics
                              .subtitleStyle(context)
                              .copyWith(
                                fontSize: metrics.titleSize,
                                color: apple.secondaryLabel,
                              ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  SizedBox(
                    width: GlassSettingsPopUpButton._chevronGap(desktop, k),
                  ),
                  FushiIcon(
                    CupertinoIcons.chevron_up_chevron_down,
                    size: GlassSettingsPopUpButton._chevronSize(desktop, k),
                    color: apple.tertiaryLabel,
                  ),
                ],
              ),
            ),
          );
    final bool hasFocusRoot = FushiFocusRoot.maybeControllerOf(context) != null;
    final Widget button = FushiMenuPressHold(
      onOpen: widget.labels.isEmpty ? null : _openMenu,
      child: FushiPlainButton(
        onPressed: _openMenu,
        borderRadius: FushiApplePopUpButtonFace.radiusOf(context, height),
        fill: desktop ? FushiApplePopUpButtonFace.fillOf(context) : null,
        semanticLabel: widget.semanticLabel,
        child: KeyedSubtree(key: _anchorKey, child: face),
      ),
    );
    if (!hasFocusRoot) return button;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _openMenu();
            return null;
          },
        ),
      },
      child: _GamepadAdjustableValue(
        focusIdPrefix: 'settings-popup',
        onIncrement: () => _step(1),
        onDecrement: () => _step(-1),
        child: button,
      ),
    );
  }
}

/// 独立分段条：直接放在页面/对话框正文里（**不**经过
/// [AdaptiveSettingsSegmentedRow] 那种设置行）的自适应 [SegmentedButton]。
/// 装得下就按自然宽度铺开，装不下就横向滚动，永不把尾部分段裁到画布外。
///
/// BUG-1184：下载设置等页面直接写了裸 `SegmentedButton`。Material 的分段布局把
/// 每段宽度钳到 `可用宽 / 段数`（framework `segmented_button.dart` 的
/// `_calculateHorizontalChildSize`），所以窄屏上**不会**抛 overflow，而是静默
/// 把标签裁字——`qBittorrent`、`Built-in engine (desktop only)` 这类不可断行的
/// 长标签在 360dp 下只剩几个字符，用户根本认不出选项是什么。设置行里的分段控件
/// （[AdaptiveSettingsSegmentedRow]）自己按 [settingsSegmentedPlacement] 换形态，
/// 不会裁字，但那只服务设置行。本类给设置行之外的任意调用点同一条「不裁字」
/// 契约——而不是在每个调用点各自补一层滚动。
///
/// [alignment] 只在装得下时生效（默认左对齐，与既有裸调用点的外观一致）；装不下
/// 时整条让位给横向滚动视图。
class FushiSegmentedStrip<T extends Object> extends StatelessWidget {
  const FushiSegmentedStrip({
    required this.segments,
    required this.selected,
    required this.onChanged,
    super.key,
    this.style,
    this.alignment = Alignment.centerLeft,
    this.minSegmentWidth,
  });

  final List<ButtonSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  final ButtonStyle? style;
  final AlignmentGeometry alignment;

  /// Uniform per-segment width floor (logical pixels), applied only while the
  /// widened strip still fits its host. Callers that host several strips in one
  /// view pass a shared floor so they read as the same control regardless of
  /// per-strip label lengths; when the floor does not fit, the strip falls back
  /// to its natural width, then to horizontal scrolling -- the floor never
  /// forces a scroll that the natural width would avoid.
  ///
  /// 库页顶栏曾是本参数最大的消费者（TODO-2937 的统一段宽），2026-08-24 起顶栏改走
  /// MD3 tabs（[LibrarySectionTabs]），四页观感一致由「同一个控件」保证，不再需要
  /// 估算出来的等宽下限。
  final double? minSegmentWidth;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double fontSize = tokens.type.controlLabel.fontSize ?? 14.0;
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    // 与设置行（[AdaptiveSettingsSegmentedRow]）同一份估算：只取 Text 段的文案，
    // 图标段按固定宽计。
    final List<String?> segmentLabels = segments
        .map<String?>((ButtonSegment<T> s) {
          final Widget? label = s.label;
          return label is Text ? label.data : null;
        })
        .toList(growable: false);

    final Widget strip = adaptiveSegmentedButton<T>(
      context: context,
      segments: segments,
      selected: <T>{selected},
      onSelectionChanged: (Set<T> values) {
        if (values.isEmpty) return;
        onChanged(values.first);
      },
      style: style,
    );

    // 分段条自然宽是纯 build 期可算量（只依赖标签/字号/缩放，不依赖布局）。
    // 先算出来：页头（[FushiHeaderCrampScope]）用它判定「左边是否摆得下」，
    // LayoutBuilder 里再用同一个值决定滚动兜底。
    // 估宽几何与实际渲染的分段同源（MD3 = 胶囊分段，见 SegmentedStripMetrics）：
    // 下面 fits 时把条钉在这个宽上，估小了段会被钳窄截断。
    final SegmentedStripMetrics metrics = SegmentedStripMetrics.of(context);
    final List<bool> segmentHasIcon = segmentedStripIconFlags<T>(segments);
    final double naturalWidth = estimateSegmentedStripWidth(
      segmentLabels: segmentLabels,
      segmentHasIcon: segmentHasIcon,
      fontSize: fontSize,
      textScaleFactor: textScale,
      metrics: metrics,
    );
    final double preferredWidth = estimateSegmentedStripWidth(
      segmentLabels: segmentLabels,
      segmentHasIcon: segmentHasIcon,
      fontSize: fontSize,
      textScaleFactor: textScale,
      minSegmentWidth: minSegmentWidth ?? 0.0,
      metrics: metrics,
    );
    FushiHeaderCrampScope.maybeOf(
      context,
    )?.reportTitleNaturalWidth(preferredWidth);
    final int selectedIndex = segments.indexWhere(
      (ButtonSegment<T> s) => s.value == selected,
    );

    return FushiIntrinsicSize(
      // 固有尺寸与下面 LayoutBuilder 的取值同源：无界宽按 [preferredWidth]，再窄
      // 也能横向滚动（最小 0）；高度是单行控件高的估值。对话框的 IntrinsicWidth
      // 因此不再问到 LayoutBuilder（BUG-6355）。有界高下 Align 会撑满高度，估值
      // 不足以当 dry layout，dry layout 照旧交给子树。
      width: preferredWidth,
      minWidth: 0,
      height: FushiDesignTokens.of(context).density.controlHeight,
      answersDryLayout: false,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double available = constraints.maxWidth;
          // BUG-1719: fits => pin the strip to the estimated equal-width total
          // (>= its real intrinsic width) with a tight SizedBox instead of
          // handing the framework loose constraints: under a too-tight bounded
          // width the framework clamps every cell BELOW the widest label, the
          // label wraps and the whole strip grows 8px taller than its siblings
          // (the capture-workbench top bar visibly sank on tab switch). Priority:
          // uniform-floor width, then natural width, then horizontal scroll --
          // in every tier a cell is never narrower than the widest label, so the
          // strip's geometry is stable across hosts and window widths.
          final double? target =
              !available.isFinite || preferredWidth <= available
              ? preferredWidth
              : (naturalWidth <= available ? naturalWidth : null);
          if (target != null) {
            // 胶囊分段（MD3）自带 IntrinsicWidth、按最宽段等宽排：给它「至少
            // target、至多可用宽」，估宽与真实文字度量的细小差（字距等）由控件
            // 自己吸收，不会被钉窄截断。Material 系分段仍钉死宽度（BUG-1719）。
            final Widget sized = metrics == SegmentedStripMetrics.pill
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: target,
                      maxWidth: available.isFinite
                          ? available
                          : double.infinity,
                    ),
                    child: strip,
                  )
                : SizedBox(width: target, child: strip);
            return Align(alignment: alignment, child: sized);
          }
          // Apple 分支的库分段放不下时自己横向滚动（选中段自动滚入可视区），外面
          // 再套一层滚动会与它抢横拖。
          if (usesAppleControls(context)) {
            return HorizontalDragScrollable(
              child: SizedBox(width: available, child: strip),
            );
          }
          // 装不下就横向滚动，且桌面端要能用鼠标左键拖着滚（默认 dragDevices 不含
          // mouse，否则只有滚轮能动）。段内只有点击目标、没有横拖手势，不存在竞技场
          // 之争。
          // 滚动兜底带两侧渐隐 + 选中段自动滚入可视区（可发现性：此前被截断的
          // 尾部分段没有任何「还有更多」的提示，用户以为 tab 没了）。
          return HorizontalDragScrollable(
            child: _SegmentedStripScroller(
              strip: strip,
              segmentLabels: segmentLabels,
              segmentHasIcon: segmentHasIcon,
              metrics: metrics,
              selectedIndex: selectedIndex,
              fontSize: fontSize,
              textScale: textScale,
            ),
          );
        },
      ),
    );
  }
}

/// 分段条溢出滚动器：横向滚动 + 两侧渐隐边缘 + 选中段自动滚入可视区。
///
/// 渐隐边缘明示「这排还有更多段」——此前的硬截断没有任何提示，手机窄屏上用户
/// 以为尾部 tab 不存在。选中段偏移用与 [estimateSegmentedStripWidth] 同一套
/// 每段估宽累加（纯 build 期可算，不需要真实测量），误差被余量吸收。
class _SegmentedStripScroller extends StatefulWidget {
  const _SegmentedStripScroller({
    required this.strip,
    required this.segmentLabels,
    required this.segmentHasIcon,
    required this.metrics,
    required this.selectedIndex,
    required this.fontSize,
    required this.textScale,
  });

  final Widget strip;
  final List<String?> segmentLabels;
  final List<bool> segmentHasIcon;
  final SegmentedStripMetrics metrics;
  final int selectedIndex;
  final double fontSize;
  final double textScale;

  @override
  State<_SegmentedStripScroller> createState() =>
      _SegmentedStripScrollerState();
}

class _SegmentedStripScrollerState extends State<_SegmentedStripScroller>
    with StateResourceScope<_SegmentedStripScroller> {
  final ScrollController _controller = ScrollController();

  /// 让相邻段露出一截的余量：既是视觉提示（还有前/后段），也抵消估宽误差。
  static const double _kRevealMargin = 24.0;

  @override
  void initState() {
    super.initState();
    // 首帧后定位（jump 不动画）：打开页面时选中段就在可视区内。
    schedulePostFrame((_) => _ensureSelectedVisible(animate: false));
  }

  @override
  void didUpdateWidget(covariant _SegmentedStripScroller oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      _ensureSelectedVisible(animate: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Material lays every segment out at the SAME width (the widest cell), so
  /// the offset estimate uses the uniform per-cell width too; estimation error
  /// is absorbed by [_kRevealMargin].
  double get _cellWidth => segmentedStripCellWidth(
    segmentLabels: widget.segmentLabels,
    segmentHasIcon: widget.segmentHasIcon,
    fontSize: widget.fontSize,
    textScaleFactor: widget.textScale,
    metrics: widget.metrics,
  );

  void _ensureSelectedVisible({required bool animate}) {
    if (!mounted || !_controller.hasClients) return;
    final int index = widget.selectedIndex;
    if (index < 0 || index >= widget.segmentLabels.length) return;
    final double start = widget.metrics.trackExtra / 2 + index * _cellWidth;
    final double end = start + _cellWidth;
    final ScrollPosition position = _controller.position;
    final double viewport = position.viewportDimension;
    double? target;
    if (start - _kRevealMargin < position.pixels) {
      target = start - _kRevealMargin;
    } else if (end + _kRevealMargin > position.pixels + viewport) {
      target = end + _kRevealMargin - viewport;
    }
    if (target == null) return;
    final double clamped = target.clamp(0.0, position.maxScrollExtent);
    if (animate) {
      _controller.animateTo(
        clamped,
        duration: fushiMotionDuration(context, Durations.short4),
        curve: Curves.easeOutCubic,
      );
    } else {
      _controller.jumpTo(clamped);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FadingEdgeScrollView.fromSingleChildScrollView(
      child: SingleChildScrollView(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        child: widget.strip,
      ),
    );
  }
}

/// Registers a STANDALONE [adaptiveSegmentedButton] (one NOT hosted by an
/// [AdaptiveSettingsSegmentedRow] — e.g. a segmented selector inside a dialog
/// header) as a single gamepad/keyboard focus stop, with D-pad Left/Right
/// cycling the selection in place. Without this the segmented strip is a cluster
/// of native buttons that the directional [FushiFocusController] — which walks
/// only registered targets — skips entirely. Pass the already-built segmented
/// button (or its scroll wrapper) as [child]; it is excluded from inner focus
/// traversal so this is the one stop, while staying mouse/touch-tappable.
class FushiAdjustableSegmented<T extends Object> extends StatelessWidget {
  const FushiAdjustableSegmented({
    required this.values,
    required this.selected,
    required this.onChanged,
    required this.child,
    super.key,
    this.focusIdPrefix = 'segmented',
    this.focusId,
    this.selectedIsCurrent = true,
  });

  /// The segment values in display order; [selected] must be one of them.
  final List<T> values;
  final T selected;
  final ValueChanged<T> onChanged;

  /// false = [selected] 只是视觉锚点（宿主停在不属于任何一段的视图上，如库页的
  /// 导入页高亮「我的」组）：方向键落到它本身也要回调 [onChanged]，否则从首段
  /// 往回按会被夹在原地、回不去（BUG-4706）。默认 true：落到当前段不回调。
  final bool selectedIsCurrent;
  final Widget child;
  final String focusIdPrefix;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final int currentIndex = values.indexOf(selected);
    void selectAt(int index) {
      if (values.isEmpty) return;
      final int clamped = index.clamp(0, values.length - 1);
      final T value = values[clamped];
      if (!selectedIsCurrent || value != selected) onChanged(value);
    }

    return _GamepadAdjustableValue(
      focusIdPrefix: focusIdPrefix,
      focusId: focusId,
      onIncrement: () => selectAt(currentIndex + 1),
      onDecrement: () => selectAt(currentIndex - 1),
      child: child,
    );
  }
}

class AdaptiveSettingsPickerOption<T> {
  const AdaptiveSettingsPickerOption({
    required this.value,
    required this.label,
  });

  final T value;
  final String label;
}

class AdaptiveSettingsPickerRow<T> extends StatelessWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsPickerRow({
    required this.title,
    required this.options,
    required this.selected,
    required this.onChanged,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
    this.placeholder,
    this.materialWidth,
    this.controlBelow = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 见 [AdaptiveSettingsSwitchRow.showIcon]。仅作用于行内 picker 分支；超过
  /// [kSettingsPickerInlineLimit] 的整页选择器分支沿用「有 icon 即显示」旧契约。
  final bool showIcon;
  final List<AdaptiveSettingsPickerOption<T>> options;
  final T selected;
  final ValueChanged<T> onChanged;
  final String? placeholder;
  final double? materialWidth;
  final bool controlBelow;

  @override
  Widget build(BuildContext context) {
    if (options.length > kSettingsPickerInlineLimit) {
      return _buildFullPageRow(context);
    }
    if (usesAppleContentLayer(context)) return _buildGlass(context);
    // 紧凑档：下拉回到标题同一行右侧、去掉与标题重复的浮动标签（像其他设置行一样
    // 值靠右），不再「标题 + 说明 + 带同名标签的整行下拉」三层。
    final bool compact = SettingsCompactRowsScope.of(context);
    final bool below = controlBelow && !compact;
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon,
      controlBelow: below,
      // 紧凑档的「值 ▾」至多 [_kCompactPickerMaxWidth] 宽：声明给行，窄到标题放不下
      // 时照常换到标题下方，而不是把标题挤没。
      trailingWidth: compact ? _kCompactPickerMaxWidth : null,
      // 紧凑档的「值 ▾」是自尺寸控件：不参与 flex 平分，标题照常吃满剩余宽。
      trailingFlexible: !below && !compact,
      trailing: compact
          ? _buildCompactTrailing(context)
          : _buildMaterialDropdown(context),
    );
  }

  /// 「Apple」设计系统：与分段行同一条 [settingsChoiceUsesSegments] 判据——
  /// 少而短的选项是行右侧的 [AppleSettingsSegmentedControl]，否则是
  /// [GlassSettingsPopUpButton]；都恒在行右侧，不撑满、不换行到标题下方。
  Widget _buildGlass(BuildContext context) {
    final List<String> labels = <String>[
      for (final AdaptiveSettingsPickerOption<T> option in options)
        option.label,
    ];
    final double segmentsWidth = appleSegmentedControlWidth(context, labels);
    void pick(int index) => onChanged(options[index].value);
    Widget row({required bool useSegments}) => AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon,
      trailingWidth: useSegments ? segmentsWidth : null,
      trailing: useSegments
          ? AppleSettingsSegmentedControl(
              semanticLabel: title,
              labels: labels,
              selectedIndex: _selectedIndex,
              onChanged: pick,
            )
          : GlassSettingsPopUpButton(
              semanticLabel: title,
              labels: labels,
              selectedIndex: _selectedIndex,
              placeholder: placeholder,
              onChanged: pick,
            ),
    );
    // Fushi 设计一律「当前值 + 上下箭头」，不把少量选项摊成 Apple 分段。
    if (!isGlassDesign(context)) return row(useSegments: false);
    return settingsRowIntrinsicSize(
      // 外层按行宽挑分段 / 弹出按钮，结果总是一行 [AdaptiveSettingsRow]：固有
      // 尺寸按同一份行估值回答，对话框的 IntrinsicWidth 不再问到 LayoutBuilder
      // （BUG-6355）。
      context,
      horizontalInset:
          settingsAppleRowInset(context) ??
          FushiDesignTokens.of(context).spacing.rowHorizontal,
      iconExtra: settingsRowIconShown(context, showIcon, icon) ? 42.0 : 0.0,
      hasTrailing: true,
      trailingWidth: null,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) => row(
          useSegments: settingsChoiceUsesSegments(
            labels: labels,
            controlWidth: segmentsWidth,
            rowWidth: constraints.maxWidth,
          ),
        ),
      ),
    );
  }

  /// Long option sets route to a bounded full-page selector
  /// ([FushiOptionSelectionPage]) instead of an anchored overlay that could
  /// overflow the screen. The chosen entry is reported through [onChanged];
  /// backing out (null result) leaves the selection unchanged. Index-keyed so
  /// the page never needs `==`/hashCode on [T].
  Widget _buildFullPageRow(BuildContext context) {
    return AdaptiveSettingsNavigationRow(
      title: title,
      subtitle: _selectedLabel ?? placeholder,
      icon: icon,
      showIcon: icon != null,
      onTap: () async {
        final int? index = await pickOption<int>(
          context,
          title: title,
          selected: _selectedIndex,
          options: <FushiOptionSelectionOption<int>>[
            for (int i = 0; i < options.length; i++)
              FushiOptionSelectionOption<int>(
                value: i,
                label: options[i].label,
              ),
          ],
        );
        if (index != null) onChanged(options[index].value);
      },
    );
  }

  /// 紧凑档的行尾：当前值 + ▾，像其他设置行一样值靠右（不再是 56 高的整块下拉
  /// 输入框）；点按 / Enter 在原位弹出选项菜单。
  static const double _kCompactPickerMaxWidth = 140;

  Widget _buildCompactTrailing(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String label = _selectedLabel ?? placeholder ?? '';
    return Builder(
      builder: (BuildContext anchorContext) => FushiMenuPressHold(
        onOpen: () => _showCompactMenu(anchorContext),
        child: FushiFocusable(
          key: const ValueKey<String>('settings-picker-compact'),
          onTap: () => _showCompactMenu(anchorContext),
          borderRadius: const BorderRadius.all(Radius.circular(8)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
                  child: ConstrainedBox(
                    // 16 内边距 + 20 箭头之外留给值文字；更窄时随父约束收缩。
                    constraints: const BoxConstraints(
                      maxWidth: _kCompactPickerMaxWidth - 36,
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
                FushiIcon(
                  FushiIcons.dropDown,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showCompactMenu(BuildContext anchorContext) async {
    final PopupMenuPositionBuilder position = fushiMenuAnchorPosition(
      anchorContext,
    );
    final int? picked = await showFushiMenu<int>(
      context: anchorContext,
      positionBuilder: position,
      items: <PopupMenuEntry<int>>[
        for (int i = 0; i < options.length; i++)
          PopupMenuItem<int>(value: i, child: Text(options[i].label)),
      ],
    );
    if (picked != null) onChanged(options[picked].value);
  }

  Widget _buildMaterialDropdown(BuildContext context) {
    // GamepadMenuDropdown renders a stock DropdownMenu on Android (engine
    // delivers real key events) and a gamepad-enterable MenuAnchor on desktop
    // (a polled gamepad's D-pad is focus-traversal, not arrow keys, so it can't
    // enter a stock DropdownMenu's menu). Index-keyed so the Android path stays
    // DropdownMenu<int> — entries map option index → label.
    //
    // 不传浮动 `label`：这一行的 [AdaptiveSettingsRow] 已经把 [title] 画在下拉
    // 左侧 / 上方，DropdownMenu 再带同名浮动标签就是同一行标题重复两次（导入
    // 选项对话框、设置 › 制卡的截图巡检）。无障碍名仍由外层 [Semantics] 给出，
    // 读屏照旧能把下拉与标题对上。
    Widget buildDropdown(double? width) {
      return Semantics(
        label: title,
        child: GamepadMenuDropdown<int>(
          width: width,
          hintText: placeholder,
          selected: _selectedIndex,
          onChanged: (int index) => onChanged(options[index].value),
          entries: <GamepadDropdownEntry<int>>[
            for (int i = 0; i < options.length; i++)
              (value: i, label: options[i].label),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = constraints.maxWidth;
        if (controlBelow || materialWidth == double.infinity) {
          return buildDropdown(
            maxWidth.isFinite ? maxWidth : kSettingsPickerDefaultWidth,
          );
        }

        final double requestedWidth =
            materialWidth ?? kSettingsPickerDefaultWidth;
        if (!maxWidth.isFinite) return buildDropdown(requestedWidth);
        final double minWidth = maxWidth < kSettingsPickerMinInlineWidth
            ? maxWidth
            : kSettingsPickerMinInlineWidth;
        return buildDropdown(
          requestedWidth.clamp(minWidth, maxWidth).toDouble(),
        );
      },
    );
  }

  String? get _selectedLabel {
    for (final option in options) {
      if (option.value == selected) return option.label;
    }
    return null;
  }

  int? get _selectedIndex {
    for (int i = 0; i < options.length; i++) {
      if (options[i].value == selected) return i;
    }
    return null;
  }
}

class AdaptiveSettingsTextField extends StatefulWidget
    implements FushiAppleFormRowField {
  const AdaptiveSettingsTextField({
    super.key,
    this.controller,
    this.focusNode,
    this.initialValue,
    this.hintText,
    this.labelText,
    this.obscureText = false,
    this.keyboardType = TextInputType.text,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
    this.suffixIcon,
    this.focusId,
  }) : assert(controller == null || initialValue == null);

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? initialValue;
  final String? hintText;
  final String? labelText;
  final bool obscureText;
  final TextInputType keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffixIcon;

  /// Explicit geometric-focus id; when null a stable per-instance fallback is
  /// used so the field is always a directional-navigation anchor (see below).
  final FushiFocusId? focusId;

  @override
  State<AdaptiveSettingsTextField> createState() =>
      _AdaptiveSettingsTextFieldState();
}

class _AdaptiveSettingsTextFieldState extends State<AdaptiveSettingsTextField> {
  // A settings text field MUST register with the directional focus controller,
  // otherwise it is invisible to geometric navigation: when an arrow key escapes
  // the focused (single-line) field, [FushiFocusController.move] cannot locate
  // the active entry and dead-reckons to the FIRST registered row — which can
  // sit ABOVE the field, so Down jumps up (BUG-048). [FushiTextField] only
  // registers when given a focusId, so we always supply one. The id is owned by
  // the State (stable across rebuilds), mirroring [_SettingsRowFocusTarget].
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    'settings-textfield-${identityHashCode(this)}',
  );

  // [initialValue] 形态下组件自持控制器，让外部值变化（切换 Profile、异步加载完成）
  // 能反映到输入框里。此前把 initialValue 直接交给 [FushiTextField]，值只在控制器
  // 创建时灌一次：制卡设置切 Profile 后标签框仍显示上一个 Profile 的值，用户在旧值
  // 上继续编辑就写错了新 Profile（反馈 XyTPrbdKSZ）。只在输入框没有焦点时同步，
  // 迟到的异步保存不会冲掉正在输入的内容。
  TextEditingController? _ownController;
  FocusNode? _ownFocusNode;

  FocusNode? get _focusNode => widget.focusNode ?? _ownFocusNode;

  @override
  void initState() {
    super.initState();
    _syncOwnership();
  }

  @override
  void didUpdateWidget(AdaptiveSettingsTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncOwnership();
    final TextEditingController? own = _ownController;
    final String? value = widget.initialValue;
    if (own != null &&
        value != null &&
        value != oldWidget.initialValue &&
        value != own.text &&
        !(_focusNode?.hasFocus ?? false)) {
      own.text = value;
    }
  }

  /// 按当前参数决定是否自持控制器 / 焦点节点（调用方给了就用调用方的）。
  void _syncOwnership() {
    if (widget.controller == null) {
      _ownController ??= TextEditingController(text: widget.initialValue);
    } else {
      _ownController?.dispose();
      _ownController = null;
    }
    if (widget.focusNode == null) {
      _ownFocusNode ??= FocusNode();
    } else {
      _ownFocusNode?.dispose();
      _ownFocusNode = null;
    }
  }

  @override
  void dispose() {
    _ownController?.dispose();
    _ownFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FushiTextField(
      controller: widget.controller ?? _ownController,
      focusNode: _focusNode,
      hintText: widget.hintText,
      labelText: widget.labelText,
      obscureText: widget.obscureText,
      keyboardType: widget.keyboardType,
      textInputAction: widget.textInputAction,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      suffixIcon: widget.suffixIcon,
      focusId: widget.focusId ?? _fallbackFocusId,
    );
  }
}

/// 设置页里**表单式**小节（下载后端配置、在线服务配置这类一列裸排输入框的段落）
/// 的唯一输入框原语。
///
/// 与 [AdaptiveSettingsTextField] 的分工：那个是「一行一设置」的行式设置项（走
/// [AdaptiveSettingsRow]，自带标题/副标题/图标）；本组件是表单段落里裸排的字段，
/// 标签长在输入框自己的 `labelText` 上，并自带字段间距。
///
/// **宽度契约：恒为可用宽度（`double.infinity`）**，左右基线由所在小节承接
/// （`rowHorizontal`，与普通设置行同一条），字段自身绝不再加一层 `maxWidth`。
///
/// BUG-1858：此前设置页并存三种输入框宽度——下载设置的字段自己缩到 480、那两段
/// 正文又收进 560、其余分类的设置行（[AdaptiveSettingsTextField]）撑满 pane。
/// 用户 2026-08-25 实报「这里和别的输入框宽度不一样」并拍板统一成撑满，两层限宽
/// 随之删除。要再引入宽度上限，只能加在这里（全 app 一处），不能各段自设。
class SettingsFormField extends StatelessWidget
    implements FushiAppleFormRowField {
  const SettingsFormField({
    required this.label,
    required this.onChanged,
    super.key,
    this.initialValue,
    this.controller,
    this.focusNode,
    this.hintText,
    this.helperText,
    this.errorText,
    this.obscureText = false,
    this.keyboardType,
    this.suffixIcon,
    this.bottomSpacing = 8,
  }) : assert(
         initialValue == null || controller == null,
         'initialValue 与 controller 二选一',
       );

  /// 浮动标签（`InputDecoration.labelText`）。
  final String label;

  /// 与 [controller] 二选一：一次性初值。
  final String? initialValue;
  final TextEditingController? controller;
  final FocusNode? focusNode;

  /// 输入后即消失的占位提示。
  final String? hintText;

  /// 常驻说明（`helperText`）：讲清输入框自身讲不完的生效边界，最多 3 行。
  final String? helperText;

  /// 非 null 时以错误态渲染并在下方显示该文案。
  final String? errorText;

  /// 遮蔽输入（密码 / API key）。同时关掉输入建议与自动纠错。
  final bool obscureText;
  final TextInputType? keyboardType;

  /// 贴在输入框尾部的操作按钮（`InputDecoration.suffixIcon`）。
  ///
  /// 存在的理由：一个值只能有一个输入控件。字段旁边另起一个下拉去写同一个值，
  /// 两处必然对不上（BUG-2618），所以「从候选里挑一个填进来」这类操作一律挂在
  /// 字段自己身上。
  final Widget? suffixIcon;

  /// 字段之间的垂直间距（落在字段下方）。
  final double bottomSpacing;

  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    // 两套设计系统同一条路：[FushiTextFormFieldControl] 自己分派——M3E 是填充式
    // 字段（浮动标签）；Apple 是实色输入框（标签在框上方），在 inset grouped
    // 分组里是一整行表单行（[FushiAppleFormRowScope]，不再留字段间距）。此前
    // Apple 分支是液态玻璃 GlassTextField + 自画标签，与其它 Apple 输入框两样。
    return Padding(
      padding: EdgeInsets.only(
        bottom: FushiAppleFormRowScope.of(context) ? 0 : bottomSpacing,
      ),
      child: SizedBox(
        width: double.infinity,
        // 共享 M3E 输入框（FushiTextFormFieldControl → fushiMd3FieldDecoration）：
        // 填充底、静止无描边、聚焦 2px 主色、悬停状态层，与其它输入框同一形态；
        // 此前这里是裸 TextFormField + 灰色细描边方框。
        child: FushiTextFormFieldControl(
          initialValue: initialValue,
          controller: controller,
          focusNode: focusNode,
          obscureText: obscureText,
          enableSuggestions: !obscureText,
          autocorrect: !obscureText,
          keyboardType: keyboardType,
          decoration: InputDecoration(
            labelText: label,
            hintText: hintText,
            helperText: helperText,
            helperMaxLines: 3,
            errorText: errorText,
            suffixIcon: suffixIcon,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// 已有自绘标题 / 按钮的卡片正文：成组的设置行（[SettingsGroupRows]、单独的设置行
/// [SettingsGroupRow]）自带行内边距与分隔线，铺到卡片两边；其余内容（标题、说明、按钮、
/// 提示条）按 [inset] 缩进到行文字的同一条基线。卡片自己因此不再给水平内边距——给了
/// 就是行内边距叠两层。与设计系统无关（只排版，行由各自组件分派）。
class SettingsCardBody extends StatelessWidget {
  const SettingsCardBody({required this.children, super.key, this.inset = 16});

  final List<Widget> children;

  /// 非成组内容的左右缩进。
  final double inset;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final Widget child in children)
        switch (child) {
          SettingsGroupRows() ||
          SettingsGroupRow() ||
          SettingsCardBody() => child,
          _ => Padding(
            padding: EdgeInsets.symmetric(horizontal: inset),
            child: child,
          ),
        },
    ],
  );
}

/// 一组表单资料（服务器地址 / 账号 / 密码这类要提交的资料）排成一张分组卡：每个
/// 字段占一行、行间分隔线、没有各自的填充框。设置项走 schema，不走它。
///
/// [fields] 里输入框与带标签的下拉排成表单行，设置行（开关、选择）原样当一行，其余
/// 件（提示、按钮）按行内边距排，见 [SettingsGroupField.row]。
class SettingsFieldGroup extends StatelessWidget {
  const SettingsFieldGroup({
    required this.fields,
    super.key,
    this.title,
    this.footnote,
    this.bottomSpacing,
  });

  final List<Widget> fields;

  /// 分组外标题。
  final String? title;

  /// 整组的说明，排在分组卡下方。
  final String? footnote;

  /// 见 [AdaptiveSettingsSection.bottomSpacing]。
  final double? bottomSpacing;

  @override
  Widget build(BuildContext context) {
    final String? note = footnote;
    return AdaptiveSettingsSection(
      title: title,
      bottomSpacing: bottomSpacing,
      footer: note == null ? null : SettingsGroupFootnote(note),
      children: <Widget>[
        for (final Widget field in fields) SettingsGroupField.row(field),
      ],
    );
  }
}

/// 分组卡下方的说明文字，左缘与行文字对齐。
class SettingsGroupFootnote extends StatelessWidget {
  const SettingsGroupFootnote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: usesAppleContentLayer(context)
            ? FushiAppleMetrics.of(context).rowHorizontal
            : FushiDesignTokens.of(context).spacing.rowHorizontal,
      ),
      child: Text(text, style: settingsHintTextStyle(context)),
    );
  }
}

/// 设置分组里一整行的输入框（字段本身就是分组的一行，不挂行标题）：Apple 内容层
/// （[usesAppleContentLayer]）下不加内边距——直接作分组一行时由分组排成表单行（[FushiAppleFormRowScope]，无填充框、
/// 行间分隔线）；墨水屏按设置行内边距排。
class SettingsGroupField extends StatelessWidget
    implements FushiAppleFormRowField {
  const SettingsGroupField({
    required this.field,
    this.padding = _defaultPadding,
    this.trailing,
    super.key,
  });

  static const EdgeInsets _defaultPadding = EdgeInsets.fromLTRB(16, 8, 16, 8);

  /// 输入框（通常是 [FushiTextField]）。
  final Widget field;

  /// M3E 下的行内边距。
  final EdgeInsets padding;

  /// 与输入框同一行、排在输入框外的行尾按钮（粘贴 / 删除…）。放进输入框自己的
  /// `suffixIcon` 会顶掉它的内建按钮（口令的显隐眼睛）时用；整行仍是一个表单行，
  /// 输入框照样不画自己的填充框。
  final Widget? trailing;

  /// 分组里自成一行的任意子节点：文本输入 / 下拉组件（[FushiAppleFormRowField]）
  /// 交给 [SettingsGroupField]（Apple 排成表单行）；自带行内边距的设置行
  /// （[SettingsGroupRow]）原样；其余组合行（带删除钮、提示、按钮）两套设计系统都按
  /// [padding] 排在自己的一行里。分组只认**直接**子节点的类型，所以这里按子节点
  /// 类型分派，页面不各写一遍。
  static Widget row(Widget child, {EdgeInsets padding = _defaultPadding}) =>
      switch (child) {
        SettingsGroupField() || SettingsGroupRow() => child,
        FushiAppleFormRowField() => SettingsGroupField(
          padding: padding,
          field: child,
        ),
        _ => Padding(padding: padding, child: child),
      };

  @override
  Widget build(BuildContext context) {
    final bool apple = usesAppleContentLayer(context);
    final Widget? action = trailing;
    final Widget content = action == null
        ? field
        : Row(
            children: <Widget>[
              Expanded(child: field),
              action,
              if (apple) const SizedBox(width: 8),
            ],
          );
    return apple ? content : Padding(padding: padding, child: content);
  }
}

class AdaptiveSettingsStepperRow extends StatelessWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsStepperRow({
    required this.title,
    required this.value,
    required this.step,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
    this.inputDecimals,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 见 [AdaptiveSettingsSwitchRow.showIcon]。
  final bool showIcon;

  /// 非 null 时读数可点（键盘 / 手柄在本行按确认键同效），弹出输入框直接填数值，
  /// 保留这么多位小数，范围仍是 [min]..[max]；小数分隔符逗号 / 点都认
  /// （[parseDecimalInput]）。这时 [min] 可以远小于一档，所以「−」只在减得下完整一档
  /// 时可用，不会一步跳到 [min]。null = 只有 −/+（既有行为不变）。
  final int? inputDecimals;
  final double value;
  final double step;
  final double min;
  final double max;
  final String Function(double) format;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon,
      // BUG-2550：stepper 是最宽的自尺寸 trailing，把实宽报给行，让「窄到标题
      // 放不下」时真的堆叠，而不是把标题削成一个字。
      trailingWidth: kSettingsStepperTrailingWidth,
      trailing: _KeyboardStepper(
        value: value,
        step: step,
        min: min,
        max: max,
        format: format,
        onChanged: onChanged,
        onEditValue: inputDecimals == null
            ? null
            : () => unawaited(_editValue(context, inputDecimals!)),
      ),
    );
  }

  Future<void> _editValue(BuildContext context, int decimals) async {
    String text(double v) => formatDecimalInput(v, decimals: decimals);
    double? parse(String raw) {
      final double? parsed = parseDecimalInput(raw);
      if (parsed == null) return null;
      final double rounded = double.parse(parsed.toStringAsFixed(decimals));
      return rounded < min || rounded > max ? null : rounded;
    }

    final String range = t.settings_number_input_range(
      min: text(min),
      max: text(max),
    );
    final String? entered = await showFushiTextInputDialog(
      context: context,
      title: title,
      message: range,
      initialValue: text(value),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      validator: (String raw) => parse(raw) == null ? range : null,
    );
    if (entered == null || !context.mounted) return;
    final double? next = parse(entered);
    if (next != null && next != value) onChanged(next);
  }
}

/// [AdaptiveSettingsStepperGridRow] 的一格。
class SettingsStepperCell {
  const SettingsStepperCell({
    required this.id,
    required this.label,
    required this.semanticLabel,
    required this.value,
    required this.step,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
  });

  /// 格子的稳定身份（Widget key）。
  final String id;

  /// 格内短标题（「上」）。
  final String label;

  /// 读屏用的完整名字（「上边距」）。
  final String semanticLabel;
  final double value;
  final double step;
  final double min;
  final double max;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
}

/// 几个同类数值并成一行（阅读设置的四边距）：短标题 + 窄步进器，两列排开；标题
/// 或字号大到半宽放不下时退成一列。控件外观（Fushi 胶囊 / Apple 玻璃步进器 /
/// 墨水屏按钮）由 [_KeyboardStepper] 按设计系统给出。
///
/// 左右键留给调值，所以格与格之间的上下移动按格子顺序走（上 → 下 → 左 → 右），
/// 否则手柄按几何找落点时永远到不了右列。
class AdaptiveSettingsStepperGridRow extends StatefulWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsStepperGridRow({required this.cells, super.key});

  final List<SettingsStepperCell> cells;

  @override
  State<AdaptiveSettingsStepperGridRow> createState() =>
      _AdaptiveSettingsStepperGridRowState();
}

class _AdaptiveSettingsStepperGridRowState
    extends State<AdaptiveSettingsStepperGridRow> {
  FushiFocusId _focusIdOf(SettingsStepperCell cell) => FushiFocusId(
    'settings-stepper-grid-${identityHashCode(this)}-${cell.id}',
  );

  Widget _cell(BuildContext context, int index, TextStyle? labelStyle) {
    final List<SettingsStepperCell> cells = widget.cells;
    final SettingsStepperCell cell = cells[index];
    final FushiFocusId focusId = _focusIdOf(cell);
    return FushiFocusDirectionalAnchor(
      key: ValueKey<String>('stepper-cell-${cell.id}'),
      source: focusId,
      anchors: <FushiFocusDirection, FushiFocusId>{
        if (index > 0) FushiFocusDirection.up: _focusIdOf(cells[index - 1]),
        if (index < cells.length - 1)
          FushiFocusDirection.down: _focusIdOf(cells[index + 1]),
      },
      child: Row(
        children: <Widget>[
          Expanded(
            child: ExcludeSemantics(
              child: Text(
                cell.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: labelStyle,
              ),
            ),
          ),
          _KeyboardStepper(
            compact: true,
            focusId: focusId,
            semanticLabel: cell.semanticLabel,
            value: cell.value,
            step: cell.step,
            min: cell.min,
            max: cell.max,
            format: cell.format,
            onChanged: cell.onChanged,
          ),
        ],
      ),
    );
  }

  double _widestLabel(BuildContext context, TextStyle? style) {
    double widest = 0;
    for (final SettingsStepperCell cell in widget.cells) {
      final TextPainter painter = TextPainter(
        text: TextSpan(text: cell.label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return widest;
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TextStyle? labelStyle = isGlassDesign(context)
        ? appleTextStyle(context, size: FushiAppleMetrics.of(context).titleSize)
        : Theme.of(context).textTheme.bodyLarge;
    final double columnGap = tokens.spacing.gap * 2;
    final EdgeInsets padding = EdgeInsets.symmetric(
      horizontal:
          settingsAppleRowInset(context) ?? tokens.spacing.rowHorizontal,
      vertical: tokens.spacing.gap / 2,
    );
    final double cellNeed =
        _widestLabel(
          context,
          DefaultTextStyle.of(context).style.merge(labelStyle),
        ) +
        4 +
        _KeyboardStepper.widthOf(context, compact: true);
    // 列数按约束选（LayoutBuilder），固有尺寸在外层替它回答：舒展 = 两列，最窄 = 一列。
    return FushiIntrinsicSize(
      width: padding.horizontal + 2 * cellNeed + columnGap,
      minWidth: padding.horizontal + cellNeed,
      height:
          padding.vertical +
          ((widget.cells.length + 1) ~/ 2) * tokens.density.controlHeight,
      answersDryLayout: false,
      child: Padding(
        padding: padding,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final int columns = constraints.maxWidth >= 2 * cellNeed + columnGap
                ? 2
                : 1;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (int i = 0; i < widget.cells.length; i += columns)
                  Row(
                    children: <Widget>[
                      Expanded(child: _cell(context, i, labelStyle)),
                      if (columns == 2) ...<Widget>[
                        SizedBox(width: columnGap),
                        Expanded(
                          child: i + 1 < widget.cells.length
                              ? _cell(context, i + 1, labelStyle)
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 步进行里可点开输入的读数：带填充底的小胶囊，看得出能点。M3E 用
/// surfaceContainerHighest 圆角块，Apple 用 tertiaryFill 胶囊。
class _StepperValueButton extends StatelessWidget {
  const _StepperValueButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool glass = isGlassDesign(context);
    return FushiTooltip(
      message: t.settings_number_input_edit,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: FushiPressScale(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: glass
                    ? appleColorsOf(context).tertiaryFill
                    : Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(glass ? 999 : 8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: _StepperValueText(label),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StepperValueText extends StatelessWidget {
  const _StepperValueText(
    this.label, {
    this.style,
    this.alignment = Alignment.center,
  });

  final String label;
  final AlignmentGeometry alignment;

  /// null = 正文大号。
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: alignment,
    child: FushiCounterText(
      label,
      style: style ?? Theme.of(context).textTheme.bodyLarge,
    ),
  );
}

class _AdjustUpIntent extends Intent {
  const _AdjustUpIntent();
}

class _AdjustDownIntent extends Intent {
  const _AdjustDownIntent();
}

/// Wraps a value control (stepper / slider / seek bar) as a SINGLE keyboard &
/// gamepad focus stop whose Left/Right adjust the value in place instead of
/// moving focus. The control's own descendants are removed from focus traversal
/// ([ExcludeFocus]) so this wrapper is the one stop; they stay mouse-clickable.
///
/// Up/Down deliberately do NOT adjust the value — they fall through so the user
/// can move focus to the next/previous row. Binding Up/Down to adjust would trap
/// vertical navigation and silently change the focused control's value while the
/// user is only trying to scroll past it.
///
/// On desktop/Apple the gamepad D-pad arrives as a [GamepadButtonIntent] (not
/// arrow keys): Left/Right adjust + consume (return true) so focus does NOT
/// move; Up/Down (and others) are NOT consumed (return false) so the press
/// falls through to directional focus traversal between rows. On Android the
/// engine delivers the D-pad as arrow keys, handled by the [Shortcuts] below —
/// which mirror that contract: only Left/Right are bound.
class _GamepadAdjustableValue extends StatefulWidget {
  const _GamepadAdjustableValue({
    required this.focusIdPrefix,
    required this.onIncrement,
    required this.onDecrement,
    required this.child,
    this.onActivate,
    this.focusId,
    this.autofocus = false,
  });

  /// 确认键（Enter / 手柄 A）：打开数值输入。null = 不接，按键照旧上传给祖先。
  final VoidCallback? onActivate;

  final String focusIdPrefix;
  final FushiFocusId? focusId;

  /// 挂载即抢焦点（弹出面板里唯一的调值控件用）。
  final bool autofocus;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;
  final Widget child;

  @override
  State<_GamepadAdjustableValue> createState() =>
      _GamepadAdjustableValueState();
}

class _GamepadAdjustableValueState extends State<_GamepadAdjustableValue> {
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    '${widget.focusIdPrefix}-${identityHashCode(this)}',
  );

  @override
  Widget build(BuildContext context) {
    final VoidCallback? onActivate = widget.onActivate;
    return Actions(
      actions: <Type, Action<Intent>>{
        if (onActivate != null)
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              onActivate();
              return null;
            },
          ),
        _AdjustUpIntent: CallbackAction<_AdjustUpIntent>(
          onInvoke: (_) {
            widget.onIncrement();
            return null;
          },
        ),
        _AdjustDownIntent: CallbackAction<_AdjustDownIntent>(
          onInvoke: (_) {
            widget.onDecrement();
            return null;
          },
        ),
        // 只消费 D-pad 左/右（调值），其余按键**显式转发**给祖先，让它们真的到得了
        // 页面（Y 聚焦搜索、LT/RT 换 tab、D-pad 上下在行间移焦）。原先那句「Flutter
        // 停在第一个 ENABLED 的 action」不成立：Actions.maybeInvoke 上溯停在第一个
        // **注册了该 Intent 类型**的层，enabled 只决定要不要 invoke，所以靠 isEnabled
        // 让位实际是把这些按键静默吞掉。见 [GamepadButtonForwardingAction]。
        GamepadButtonIntent: GamepadButtonForwardingAction(
          ancestorContext: context,
          handle: (GamepadButton button) {
            if (button == GamepadButton.dpadRight) {
              widget.onIncrement();
              return true;
            }
            if (button == GamepadButton.dpadLeft) {
              widget.onDecrement();
              return true;
            }
            return false;
          },
        ),
      },
      child: Shortcuts(
        // Left/Right only — Up/Down are left unbound so they bubble to
        // directional focus traversal (move between rows). See class doc.
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.arrowRight): _AdjustUpIntent(),
          SingleActivator(LogicalKeyboardKey.arrowLeft): _AdjustDownIntent(),
        },
        child: FushiFocusTarget(
          id: widget.focusId ?? _fallbackFocusId,
          autofocus: widget.autofocus,
          child: ExcludeFocus(child: widget.child),
        ),
      ),
    );
  }
}

/// The +/- controls of a stepper row, wrapped as a SINGLE keyboard/gamepad
/// focus stop. Tab lands here once (not once per button), and Left/Right
/// (D-pad or arrow keys) adjust the value in place (Right increment, Left
/// decrement) instead of leaking into directional focus traversal; Up/Down stay
/// free for row-to-row navigation. The inner buttons stay
/// mouse-clickable but are removed from focus traversal so they never become
/// separate, value-less tab stops.
///
/// The focus highlight comes from the app-wide [FushiFocusRing] (drawn around
/// whichever widget holds primary focus in keyboard/gamepad mode), so no local
/// border is reserved here — the control's layout is unchanged.
class _KeyboardStepper extends StatelessWidget {
  const _KeyboardStepper({
    required this.value,
    required this.step,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
    this.onEditValue,
    this.compact = false,
    this.focusId,
    this.semanticLabel,
  });

  final double value;
  final double step;
  final double min;
  final double max;
  final String Function(double) format;
  final ValueChanged<double> onChanged;

  /// 并排网格（[AdaptiveSettingsStepperGridRow]）里的窄档：读数槽与按钮都收窄，
  /// 总宽见 [widthOf]。
  final bool compact;

  /// 焦点目标的 id；null = 按实例生成。
  final FushiFocusId? focusId;

  /// 读屏名字：单行步进的标题由行给出，网格里的短标题（「上」）要靠它补全。
  final String? semanticLabel;

  static const double _compactValueWidth = 36;
  static const double _compactPillWidth = 34;

  /// 控件占宽（读数走 FittedBox，不随文字缩放变宽）。
  static double widthOf(BuildContext context, {required bool compact}) {
    if (!compact) return kSettingsStepperTrailingWidth;
    if (!isGlassDesign(context) && isEinkTheme(context)) {
      return _compactValueWidth + 2 * (kSettingsStepperButtonWidth + 4);
    }
    return _compactValueWidth + 4 + 2 * _compactPillWidth + 2;
  }

  /// 点读数 / 按确认键打开数值输入；null = 读数只读。
  final VoidCallback? onEditValue;

  bool get _canIncrement => value < max;

  /// 可输入时「−」只在减得下完整一档时可用（见
  /// [AdaptiveSettingsStepperRow.inputDecimals]）。
  bool get _canDecrement =>
      onEditValue == null ? value > min : value - step >= min;

  void _increment() => onChanged((value + step).clamp(min, max));

  void _decrement() {
    if (onEditValue != null && !_canDecrement) return;
    onChanged((value - step).clamp(min, max));
  }

  Widget _valueSlot({
    TextStyle? style,
    AlignmentGeometry alignment = Alignment.center,
  }) {
    final VoidCallback? edit = onEditValue;
    return SizedBox(
      width: compact ? _compactValueWidth : kSettingsStepperValueWidth,
      child: edit == null
          ? _StepperValueText(format(value), style: style, alignment: alignment)
          : Align(
              alignment: alignment,
              heightFactor: 1,
              child: _StepperValueButton(label: format(value), onTap: edit),
            ),
    );
  }

  /// macOS 27 宽窗的步进器高 22：库的 [GlassStepper] 按 iOS 尺寸（34 高、图标固定
  /// 20）画，整体等比缩下来；触屏与桌面窄窗原样。
  static Widget _fitStepper(BuildContext context, Widget stepper) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    if (!metrics.desktop) return stepper;
    return SizedBox(
      height: 22 * metrics.scale,
      child: FittedBox(child: stepper),
    );
  }

  /// iOS `UIStepper` 是压在分组卡片上的一枚平灰胶囊（tertiaryFill），没有描边、
  /// 高光与折射。
  static LiquidGlassSettings _stepperFill(BuildContext context) =>
      LiquidGlassSettings(
        bodyMode: GlassBodyMode.clear,
        glassColor: appleColorsOf(context).tertiaryFill,
        blur: 0,
        thickness: 0,
        lightIntensity: 0,
        ambientStrength: 0,
        fresnelStrength: 0,
        chromaticAberration: 0,
        rimLight: 0,
        rimShade: 0,
        shadowElevation: 0,
      );

  @override
  Widget build(BuildContext context) {
    final double clampedUp = (value + step).clamp(min, max);
    final double clampedDown = _canDecrement
        ? (value - step).clamp(min, max)
        : value;
    if (isGlassDesign(context)) {
      // 「玻璃」设计系统：读数 + [GlassStepper]（胶囊玻璃 −/+）。总宽与 MD3
      // 版同为 [kSettingsStepperTrailingWidth]，行的堆叠判据不变；单焦点停靠点、
      // 左右调值与读屏语义仍由同一个 _GamepadAdjustableValue + Semantics 提供。
      return _GamepadAdjustableValue(
        focusIdPrefix: 'settings-stepper',
        focusId: focusId,
        onIncrement: _increment,
        onDecrement: _decrement,
        onActivate: onEditValue,
        child: Semantics(
          container: true,
          slider: true,
          label: semanticLabel,
          value: format(value),
          onTap: onEditValue,
          onTapHint: onEditValue == null ? null : t.settings_number_input_edit,
          increasedValue: format(clampedUp),
          decreasedValue: format(clampedDown),
          onIncrease: _canIncrement ? _increment : null,
          onDecrease: _canDecrement ? _decrement : null,
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _valueSlot(
                // 读数与行标题同号、次要灰（iOS 行尾读数）。
                style: appleTextStyle(
                  context,
                  size: FushiAppleMetrics.of(context).titleSize,
                  color: appleColorsOf(context).secondaryLabel,
                ),
              ),
              const SizedBox(width: 4),
              _fitStepper(
                context,
                GlassStepper(
                  value: value,
                  // 减不下一整档时把下限抬到当前值，让库自己把「−」置灰。
                  min: _canDecrement ? min : value,
                  max: max,
                  step: step,
                  width: compact
                      ? 2 * _compactPillWidth + 2
                      : kSettingsStepperTrailingWidth -
                            kSettingsStepperValueWidth -
                            4,
                  quality: fushiGlassQuality(context),
                  settings: _stepperFill(context),
                  onChanged: (double next) => onChanged(next.clamp(min, max)),
                ),
              ),
            ],
          ),
        ),
      );
    }
    // Expose a single "adjustable" node so screen readers (TalkBack / VoiceOver
    // / Narrator) can raise and lower the value via the platform increment /
    // decrement actions — the keyboard arrow shortcuts below are invisible to
    // assistive tech, and the +/- buttons are no longer separate focus stops.
    // excludeSemantics collapses the inner buttons/label into this one node.
    return _GamepadAdjustableValue(
      focusIdPrefix: 'settings-stepper',
      focusId: focusId,
      onIncrement: _increment,
      onDecrement: _decrement,
      onActivate: onEditValue,
      child: Semantics(
        container: true,
        slider: true,
        label: semanticLabel,
        value: format(value),
        onTap: onEditValue,
        onTapHint: onEditValue == null ? null : t.settings_number_input_edit,
        increasedValue: format(clampedUp),
        decreasedValue: format(clampedDown),
        onIncrease: _canIncrement ? _increment : null,
        onDecrease: _canDecrement ? _decrement : null,
        excludeSemantics: true,
        child: !isEinkTheme(context)
            // 行里放不下时读数和按钮各占一行（与墨水屏同样靠 [Wrap] 折行）。
            ? Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: compact ? 4 : 10,
                children: <Widget>[
                  _valueSlot(alignment: AlignmentDirectional.centerEnd),
                  _StepperPills(
                    width: compact ? _compactPillWidth : null,
                    onDecrement: _canDecrement ? _decrement : null,
                    onIncrement: _canIncrement ? _increment : null,
                  ),
                ],
              )
            : Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                runSpacing: 4,
                children: [
                  _SettingsStepButton(
                    icon: Icons.remove,
                    // 只读步进行沿用「到底了也能点」的旧样子；可输入时减不下一档就置灰。
                    onPressed: onEditValue == null || _canDecrement
                        ? _decrement
                        : null,
                    tooltip: t.decrease,
                  ),
                  _valueSlot(),
                  _SettingsStepButton(
                    icon: Icons.add,
                    onPressed: _increment,
                    tooltip: t.increase,
                  ),
                ],
              ),
      ),
    );
  }
}

/// Fushi 步进器的「−」「＋」：两颗分开的浅主题色胶囊，到头的一侧变灰。按住半秒后
/// 连续加减，越来越快。
///
/// 尺寸与连发节奏取自 mochi-compose（Apache-2.0）的 basic/MochiStepper.kt。只属于
/// Fushi 设计：Apple 用 [GlassStepper]，墨水屏用 [_SettingsStepButton]。
class _StepperPills extends StatelessWidget {
  const _StepperPills({
    required this.onDecrement,
    required this.onIncrement,
    this.width,
  });

  /// 每颗胶囊的宽；null = 标准宽。
  final double? width;

  final VoidCallback? onDecrement;
  final VoidCallback? onIncrement;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      _StepperPill(
        icon: FushiIcons.remove,
        tooltip: t.decrease,
        width: width,
        onStep: onDecrement,
      ),
      const SizedBox(width: 2),
      _StepperPill(
        icon: FushiIcons.add,
        tooltip: t.increase,
        width: width,
        onStep: onIncrement,
      ),
    ],
  );
}

class _StepperPill extends StatefulWidget {
  const _StepperPill({
    required this.icon,
    required this.tooltip,
    required this.onStep,
    this.width,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onStep;
  final double? width;

  @override
  State<_StepperPill> createState() => _StepperPillState();
}

class _StepperPillState extends State<_StepperPill>
    with StateResourceScope<_StepperPill> {
  static const Size _size = Size(46, 34);
  static const Duration _holdDelay = Duration(milliseconds: 500);
  static const double _firstGapMs = 180;
  static const double _shortestGapMs = 40;
  static const double _gapDecay = 0.86;

  final Object _repeatSlot = Object();
  Offset? _down;
  double _gap = _firstGapMs;

  /// 这一次按下已经连发过：松手那一下不再多加。
  bool _repeated = false;

  void _onDown(PointerDownEvent event) {
    if (event.buttons & kPrimaryButton == 0) return;
    _down = event.position;
    _repeated = false;
    _gap = _firstGapMs;
    ownTimer(Timer(_holdDelay, _repeat), slot: _repeatSlot);
  }

  void _repeat() {
    final VoidCallback? step = widget.onStep;
    if (step == null || _down == null) return;
    _repeated = true;
    step();
    ownTimer(
      Timer(Duration(microseconds: (_gap * 1000).round()), _repeat),
      slot: _repeatSlot,
    );
    _gap = math.max(_shortestGapMs, _gap * _gapDecay);
  }

  void _stop() {
    _down = null;
    releaseSlot(_repeatSlot);
  }

  void _onMove(PointerMoveEvent event) {
    final Offset? down = _down;
    if (down != null && (event.position - down).distance > kTouchSlop) _stop();
  }

  @override
  void dispose() {
    releaseResources();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool enabled = widget.onStep != null;
    return FushiTooltip(
      message: widget.tooltip,
      // 长按归连发：默认触发方式也是按住半秒，会一边连加一边弹提示。鼠标悬停照旧出。
      triggerMode: TooltipTriggerMode.manual,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        child: Listener(
          onPointerDown: _onDown,
          onPointerMove: _onMove,
          onPointerUp: (_) => _stop(),
          onPointerCancel: (_) => _stop(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled
                ? () {
                    if (!_repeated) widget.onStep?.call();
                  }
                : null,
            // 胶囊高 34，上下各让出 7 凑满 48 的命中区。
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: (kMinInteractiveDimension - _size.height) / 2,
              ),
              child: FushiElasticPress(
                enabled: enabled,
                maxGrow: 3,
                child: AnimatedContainer(
                  duration: fushiMotionDuration(context, FushiMotion.short),
                  width: widget.width ?? _size.width,
                  height: _size.height,
                  decoration: ShapeDecoration(
                    shape: const StadiumBorder(),
                    color: enabled
                        ? cs.secondaryContainer
                        : cs.onSurface.withValues(alpha: 0.12),
                  ),
                  child: FushiIcon(
                    widget.icon,
                    size: 20,
                    color: enabled
                        ? cs.onSecondaryContainer
                        : cs.onSurface.withValues(alpha: 0.38),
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

/// The slider equivalent of [_KeyboardStepper]: a single keyboard/gamepad focus
/// stop whose Left/Right (D-pad or arrow keys) nudge the slider by one step,
/// while the slider stays draggable by mouse/touch. Up/Down are left free for
/// row-to-row focus navigation.
///
/// 拖动跟手（2026-10-09 Android 用户反馈「设置里的数值拉条松手才变」）：拖动
/// 中的值放在本 State 里直接画，不等调用方把新值写回 [value]——不少滑条拖动中
/// 只做预览、松手才落库（字幕外观），或写库是异步的，旧实现下滑块在整段拖动里
/// 钉在原地。松手后保留最后的拖动值，直到调用方**下一次重建本控件**再交还
/// [value]，避免提交在途时滑块先弹回旧值再跳过去。调用方那次重建给出的 [value]
/// 就是它的裁决：接受则等于新值，拒绝 / 钳制则是旧值或钳后的值——不能只在
/// [value] 变了时才交还，否则被拒绝的拖动值会一直挂在滑块上（2026-10-10 审查，
/// BUG-3238）。
class _KeyboardSlider extends StatefulWidget {
  const _KeyboardSlider({
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.step,
    this.autofocus = false,
    this.stepButtonsTitle,
    this.intensity = false,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String? label;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final double? step;
  final bool autofocus;

  /// 非 null 时滑块两端加「−」「＋」步进钮（iOS 27 设置的滑块行），读屏标签是
  /// 「减小 / 增大 <本值>」。点按与方向键同一步长、同一提交节奏（onChanged +
  /// onChangeEnd 各一次）。
  final String? stepButtonsTitle;

  /// 换成强度滑条（[FushiIntensitySlider]）的外观，调值方式不变。
  final bool intensity;

  @override
  State<_KeyboardSlider> createState() => _KeyboardSliderState();
}

class _KeyboardSliderState extends State<_KeyboardSlider> {
  /// 指针拖动中 / 刚松手、调用方还没把新值写回时显示的值；null = 显示 [value]。
  double? _local;

  double get _shown =>
      (_local ?? widget.value).clamp(widget.min, widget.max).toDouble();

  @override
  void didUpdateWidget(covariant _KeyboardSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_local == null || _dragging) return;
    // 松手 / 键盘微调之后调用方第一次重建本控件：它给的 value 就是提交结果
    // （接受 = 新值；拒绝 = 旧值），一律交还，不再用本地值盖住它。
    _local = null;
  }

  bool _dragging = false;

  /// One D-pad/arrow nudge: an explicit [step], else one division, else 1/20 of
  /// the range (a sensible default for continuous sliders).
  double get _step =>
      widget.step ??
      (widget.divisions != null
          ? (widget.max - widget.min) / widget.divisions!
          : (widget.max - widget.min) / 20);

  void _adjust(double delta) {
    final double next = (_shown + delta).clamp(widget.min, widget.max);
    setState(() => _local = next);
    widget.onChanged(next);
    widget.onChangeEnd?.call(next);
  }

  void _handleChanged(double next) {
    setState(() {
      _dragging = true;
      _local = next;
    });
    widget.onChanged(next);
  }

  void _handleChangeEnd(double next) {
    setState(() {
      _dragging = false;
      _local = next == widget.value ? null : next;
    });
    widget.onChangeEnd?.call(next);
  }

  /// iOS 27 滑块行两端的步进钮：secondaryLabel 色图标、44×44 命中区、自带焦点
  /// （Enter / 手柄 A 触发），到端点时禁用。
  Widget _stepButton(
    BuildContext context, {
    required IconData icon,
    required String semanticLabel,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return FushiIconButton(
      icon: icon,
      tooltip: semanticLabel,
      enabled: enabled,
      onTap: onTap,
      size: 18,
      enabledColor: isGlassDesign(context)
          ? appleColorsOf(context).secondaryLabel
          : Theme.of(context).colorScheme.onSurfaceVariant,
      // 18 图标 + 四周 13 = 44×44 命中区（Apple 路径的点按面就是这块）。
      padding: const EdgeInsets.all(13),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget slider = _buildSlider(context);
    final String? title = widget.stepButtonsTitle;
    if (title == null) return slider;
    final double value = _shown;
    return Row(
      children: <Widget>[
        _stepButton(
          context,
          icon: FushiIcons.remove,
          semanticLabel: t.settings_slider_decrease(title: title),
          enabled: value > widget.min,
          onTap: () => _adjust(-_step),
        ),
        Expanded(child: slider),
        _stepButton(
          context,
          icon: FushiIcons.add,
          semanticLabel: t.settings_slider_increase(title: title),
          enabled: value < widget.max,
          onTap: () => _adjust(_step),
        ),
      ],
    );
  }

  Widget _buildSlider(BuildContext context) {
    final double value = _shown;
    return _GamepadAdjustableValue(
      focusIdPrefix: 'settings-slider',
      autofocus: widget.autofocus,
      onIncrement: () => _adjust(_step),
      onDecrement: () => _adjust(-_step),
      child: Semantics(
        container: true,
        slider: true,
        onIncrease: value < widget.max ? () => _adjust(_step) : null,
        onDecrease: value > widget.min ? () => _adjust(-_step) : null,
        excludeSemantics: true,
        child: widget.intensity
            ? _buildIntensity(value)
            : adaptiveSlider(
                context: context,
                value: value,
                min: widget.min,
                max: widget.max,
                divisions: widget.divisions,
                label: widget.label,
                onChanged: _handleChanged,
                onChangeEnd: _handleChangeEnd,
              ),
      ),
    );
  }

  Widget _buildIntensity(double value) {
    final double range = widget.max - widget.min;
    double at(double fraction) => widget.min + fraction * range;
    return FushiIntensitySlider(
      value: range <= 0 ? 0 : (value - widget.min) / range,
      divisions: widget.divisions,
      onChanged: (double f) => _handleChanged(at(f)),
      onChangeEnd: (double f) => _handleChangeEnd(at(f)),
    );
  }
}

/// A gamepad/keyboard-adjustable slider for BARE slider sites that are not full
/// settings rows (audio seek bars, playback speed). Same single-focus-stop +
/// D-pad Left/Right (and arrows) nudge-by-[step] behaviour as a slider row,
/// while drag still works for mouse/touch. [step] is the per-press increment
/// (e.g. 5000ms for a seek bar); falls back to one division / 1/20 range.
Widget gamepadSeekableSlider({
  required double value,
  required double max,
  required ValueChanged<double> onChanged,
  double min = 0,
  int? divisions,
  String? label,
  ValueChanged<double>? onChangeEnd,
  double? step,
  bool autofocus = false,
  bool intensity = false,
}) {
  return _KeyboardSlider(
    value: value,
    min: min,
    max: max,
    divisions: divisions,
    label: label,
    onChanged: onChanged,
    onChangeEnd: onChangeEnd,
    step: step,
    autofocus: autofocus,
    intensity: intensity,
  );
}

class AdaptiveSettingsSliderRow extends StatelessWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsSliderRow({
    required this.title,
    required this.value,
    required this.onChanged,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.step,
    this.readout,
    this.stepButtons = false,
    this.intensity = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 见 [AdaptiveSettingsSwitchRow.showIcon]。
  final bool showIcon;

  /// 为 true 时滑块两端带「−」「＋」步进钮（一次一个 [step] / 一档，到端点置灰）。
  /// 玻璃触屏形态本来就带；MD3 与玻璃桌面形态默认不带，由本开关显式打开——给在
  /// 大缩放下难以精确落点的滑条（界面大小）用，不另立一行步进项。
  final bool stepButtons;

  /// 用强度滑条（过半后带流光）。只给「越往右越强」的设置，普通数值别开。
  final bool intensity;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String? label;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;

  /// Optional explicit gamepad/keyboard nudge step (overrides the
  /// division/default-based step) — for sliders whose natural increment differs
  /// from one division.
  final double? step;

  /// Optional live value readout appended to the displayed title as
  /// `Title (readout)` — fine-grained steps are pointless without a visible
  /// readout. Kept separate from [title] so the bare title remains the row's
  /// stable identity for focus-driven coverage tests and finders.
  final String? readout;

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) {
      // 判据与 [FushiAppleMetrics] 的 iOS / 桌面分档同一个：桌面宽窗是 macOS
      // 系统设置形态，触屏与桌面窄窗（< 600）是 iOS 27 设置形态。
      return FushiAppleMetrics.of(context).desktop
          ? _buildGlassDesktop(context)
          : _buildGlassStacked(context);
    }
    return _buildMd3(context);
  }

  /// MD3（Android 16 设置）：标题与说明在上，滑块在下方横跨整行，当前读数
  /// 在滑块右侧（labelLarge、等宽数字）。标题不再拼「(读数)」——读数已经
  /// 常驻在滑块旁。
  Widget _buildMd3(BuildContext context) {
    final String? valueText = readout ?? label;
    final ThemeData theme = Theme.of(context);
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon,
      controlBelow: true,
      trailing: Row(
        children: <Widget>[
          Expanded(
            child: _KeyboardSlider(
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              label: label,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
              step: step,
              stepButtonsTitle: stepButtons ? title : null,
              intensity: intensity,
            ),
          ),
          if (valueText != null && valueText.isNotEmpty)
            // 读数槽定宽（不是 minWidth）：读数长短不一（「28」与「1.0x」），
            // 槽宽随字变时同一页各行滑条的右端就参差不齐；超长读数在槽内
            // 等比缩小而不是把滑条挤短。
            Container(
              width: 56,
              // 文字读数（「medium」）会占满整个槽，留一道缝不贴着滑轨。
              padding: const EdgeInsetsDirectional.only(start: 8),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: FushiCounterText(
                  valueText,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 「玻璃」触屏 / 桌面窄窗（iOS 27 设置）：第一行「标题 …… 读数」（读数靠右、
  /// label 色、与标题同字号），说明在其下；第二行「− 滑块 ＋」，两端
  /// secondaryLabel 色步进钮按一个 step 增减。
  Widget _buildGlassStacked(BuildContext context) {
    final String? valueText = readout ?? label;
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon,
      controlBelow: true,
      titleTrailing: valueText == null || valueText.isEmpty
          ? null
          : Text(
              valueText,
              textAlign: TextAlign.end,
              maxLines: 1,
              style: const TextStyle(
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
      trailing: SizedBox(
        width: double.infinity,
        child: _KeyboardSlider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          label: label,
          onChanged: onChanged,
          onChangeEnd: onChangeEnd,
          step: step,
          stepButtonsTitle: title,
          intensity: intensity,
        ),
      ),
    );
  }

  /// 「玻璃」桌面（macOS 系统设置）：标题与说明在左，滑块占行的右半边、
  /// 读数跟在滑块右侧（等宽数字，secondaryLabel），不再把滑块铺到标题下面
  /// 整行宽。trailingFlexible 让滑块拿到有界的「另一半」宽度，随列宽伸缩
  /// （设置页全宽，用户 2026-10-04）。窄到放不下时行照常把控件堆到标题下方。
  Widget _buildGlassDesktop(BuildContext context) {
    final String? valueText = readout ?? label;
    final FushiAppleColors apple = appleColorsOf(context);
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon,
      trailingFlexible: true,
      trailing: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 280;
          return SizedBox(
            width: width,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: _KeyboardSlider(
                    value: value,
                    min: min,
                    max: max,
                    divisions: divisions,
                    label: label,
                    onChanged: onChanged,
                    onChangeEnd: onChangeEnd,
                    step: step,
                    stepButtonsTitle: stepButtons ? title : null,
                    intensity: intensity,
                  ),
                ),
                if (valueText != null && valueText.isNotEmpty) ...<Widget>[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 40),
                    child: Text(
                      valueText,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      style: FushiAppleMetrics.of(context)
                          .subtitleStyle(context)
                          .copyWith(
                            color: apple.secondaryLabel,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class AdaptiveSettingsNavigationRow extends StatelessWidget
    implements SettingsGroupRow {
  const AdaptiveSettingsNavigationRow({
    required this.title,
    required this.onTap,
    super.key,
    this.subtitle,
    this.icon,
    this.showIcon = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool showIcon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 内容层（[usesAppleContentLayer]）：Fushi 设计也是 iOS chevron。
    if (usesAppleContentLayer(context)) {
      // 玻璃：iOS 可导航行的行尾 chevron（chevron_forward，tertiaryLabel）。
      return AdaptiveSettingsRow(
        title: title,
        subtitle: subtitle,
        icon: icon,
        showIcon: showIcon && icon != null,
        onTap: onTap,
        trailing: const FushiAppleChevron(),
      );
    }
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      showIcon: showIcon && icon != null,
      onTap: onTap,
      trailing: FushiIcon(
        Icons.chevron_right,
        size: 20,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class _SettingsLabel extends StatelessWidget {
  const _SettingsLabel({
    required this.title,
    this.subtitle,
    this.subtitleLeading,
    this.titleMaxLines,
    this.subtitleMaxLines,
    this.animateSubtitle = false,
    this.titleTrailing,
  });

  final String title;
  final String? subtitle;

  /// 见 [AdaptiveSettingsRow.titleTrailing]。
  final Widget? titleTrailing;

  /// 说明前的行内件（[AdaptiveSettingsRow.subtitleLeading]）。
  final Widget? subtitleLeading;
  final int? titleMaxLines;
  final int? subtitleMaxLines;

  /// 见 [AdaptiveSettingsRow.animateSubtitle]。
  final bool animateSubtitle;

  @override
  Widget build(BuildContext context) {
    // 玻璃：iOS 行文字——标题 17 label、说明 15 secondaryLabel（桌面 15 / 13）。
    // 内容层（[usesAppleContentLayer]）：Fushi 设计也是 iOS 行字阶。
    final FushiAppleMetrics? apple = usesAppleContentLayer(context)
        ? FushiAppleMetrics.of(context)
        : null;
    // MD3（Android 16 设置）：标题 bodyLarge onSurface、说明 bodyMedium
    // onSurfaceVariant。
    final ThemeData theme = Theme.of(context);
    final TextStyle? titleStyle = apple != null
        ? apple.titleStyle(context)
        : theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurface,
          );
    final Color subtitleColor = theme.colorScheme.onSurfaceVariant;
    final TextStyle? subtitleStyle = apple != null
        ? apple.subtitleStyle(context)
        : theme.textTheme.bodyMedium?.copyWith(color: subtitleColor);
    final String? description = subtitle;
    if (subtitleLeading == null &&
        SettingsCompactRowsScope.of(context) &&
        description != null &&
        description.isNotEmpty) {
      return _CompactSettingsLabel(
        title: title,
        subtitle: description,
        titleStyle: titleStyle,
        subtitleStyle: subtitleStyle,
      );
    }
    final Widget? subtitleText = description == null || description.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              description,
              style: subtitleStyle,
              // BUG-1184：null = 不钳行数，说明文字整段显示（见
              // [AdaptiveSettingsRow.subtitleMaxLines]）。
              //
              // overflow 必须跟着 maxLines 走，不能恒为 ellipsis：Flutter 的
              // ellipsis 在 maxLines 缺省时并不是「不生效」，而是把整段压成
              // **单行** + 省略号（RenderParagraph 实测：同一段文字 clip 排 8 行、
              // ellipsis 只排 1 行且 didExceedMaxLines=true）。BUG-1184 把默认从
              // 3 行改成 null 却留着 ellipsis，等于把说明文字从 3 行钳到 1 行——
              // 比修复前更糟。null 时交回 DefaultTextStyle（clip），换行显示整段。
              overflow: subtitleMaxLines == null ? null : TextOverflow.ellipsis,
              maxLines: subtitleMaxLines,
            ),
          );
    return Column(
      // BUG-3501：必须收高。mainAxisSize 缺省 max，在有界高度（对话框正文的
      // Flexible）里标题列撑满、整行被撑高；设置页行高无界看不出来。竖直居中由
      // 外层 Row 的 crossAxisAlignment.center 负责。
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (titleTrailing case final Widget end)
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  title,
                  style: titleStyle,
                  overflow: TextOverflow.ellipsis,
                  maxLines: titleMaxLines ?? kSettingsRowTitleMaxLines,
                ),
              ),
              const SizedBox(width: 8),
              DefaultTextStyle.merge(style: titleStyle, child: end),
            ],
          )
        else
          Text(
            title,
            style: titleStyle,
            overflow: TextOverflow.ellipsis,
            maxLines: titleMaxLines ?? kSettingsRowTitleMaxLines,
          ),
        if (subtitleLeading case final Widget lead)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              children: <Widget>[
                Flexible(flex: 0, child: lead),
                if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
                  const SizedBox(width: 6),
                  // 与下面的纯说明同一套行数 / 溢出规则（BUG-1184）。
                  Flexible(
                    child: Text(
                      subtitle!,
                      style: subtitleStyle,
                      overflow: subtitleMaxLines == null
                          ? null
                          : TextOverflow.ellipsis,
                      maxLines: subtitleMaxLines,
                    ),
                  ),
                ],
              ],
            ),
          )
        else if (animateSubtitle)
          _AnimatedSettingsSubtitle(
            text: description ?? '',
            child: subtitleText ?? const SizedBox(width: double.infinity),
          )
        else if (subtitleText != null)
          subtitleText,
      ],
    );
  }
}

/// 说明文字切换动效（[AdaptiveSettingsRow.animateSubtitle]）：按文字内容换 key，
/// 旧说明淡出、新说明淡入并从上方轻移入位，外层 [FushiAnimatedSize] 让行高
/// 跟着过渡。时长取 [FushiMotion.medium]，经 [fushiMotionDuration] 在减弱
/// 动态效果 / 墨水屏下归零。
class _AnimatedSettingsSubtitle extends StatelessWidget {
  const _AnimatedSettingsSubtitle({required this.text, required this.child});

  final String text;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    return FushiAnimatedSize(
      duration: duration,
      curve: FushiMotion.standard,
      alignment: AlignmentDirectional.topStart,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: FushiMotion.enter,
        switchOutCurve: FushiMotion.exit,
        // 左上对齐叠放：长短不一的两段说明交叉淡化时都贴着标题左缘，不居中漂移。
        layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
          alignment: AlignmentDirectional.topStart,
          children: <Widget>[...previous, ?current],
        ),
        transitionBuilder: (Widget child, Animation<double> animation) =>
            FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, -0.15),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
        child: KeyedSubtree(key: ValueKey<String>(text), child: child),
      ),
    );
  }
}

/// 紧凑档的行标签：标题 + 一行说明。说明一行放不下时截断，并在标题旁挂一枚 ⓘ，
/// 点按 / 悬停弹出整段说明（「附加说明塞角落里」）。
class _CompactSettingsLabel extends StatelessWidget {
  const _CompactSettingsLabel({
    required this.title,
    required this.subtitle,
    required this.titleStyle,
    required this.subtitleStyle,
  });

  final String title;
  final String subtitle;
  final TextStyle? titleStyle;
  final TextStyle? subtitleStyle;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: subtitle, style: subtitleStyle),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final bool overflows = painter.didExceedMaxLines;
        painter.dispose();
        final Widget titleText = Text(
          title,
          style: titleStyle,
          overflow: TextOverflow.ellipsis,
          maxLines: kSettingsRowTitleMaxLines,
        );
        return Column(
          mainAxisSize: MainAxisSize.min, // 同 _SettingsLabel（BUG-3501）。
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            // ⓘ 跟在标题后（标题可换行收缩）；极窄时（放不下 ⓘ）只留标题。
            if (!overflows || constraints.maxWidth < 64)
              titleText
            else
              Row(
                children: <Widget>[
                  Flexible(child: titleText),
                  FushiTooltip(
                    key: const ValueKey<String>('settings-row-info'),
                    message: subtitle,
                    triggerMode: TooltipTriggerMode.tap,
                    showDuration: const Duration(seconds: 6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: FushiIcon(
                        FushiIcons.info,
                        size: 16,
                        color: subtitleStyle?.color,
                      ),
                    ),
                  ),
                ],
              ),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                subtitle,
                style: subtitleStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SettingsIcon extends StatelessWidget {
  const _SettingsIcon({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 内容层（[usesAppleContentLayer]）：Fushi 设计也是 iOS 行首强调色图标。
    if (usesAppleContentLayer(context)) {
      // 玻璃：行首只是一枚强调色图标，不画底色方块（用户 2026-10-04：图标
      // 不要填充底）。占位宽度沿用 iOS 图标位，保证各行文字左缘对齐。
      final double side = FushiAppleMetrics.of(context).iconTileSize;
      return SizedBox(
        width: side,
        height: side,
        child: FushiIcon(
          icon,
          size: side * 0.78,
          color: appleColorsOf(context).accent,
        ),
      );
    }
    final SettingsTonalIconsScope? tonal = isEinkTheme(context)
        ? null
        : SettingsTonalIconsScope.maybeOf(context);
    if (tonal != null) {
      // 着色面板（视频播放器）：M3E 色调容器上的方圆角色块，色调随分组。
      final (Color fill, Color glyph) = switch (tonal.tone) {
        SettingsTonalIconTone.primary => (
          scheme.primaryContainer,
          scheme.onPrimaryContainer,
        ),
        SettingsTonalIconTone.secondary => (
          scheme.secondaryContainer,
          scheme.onSecondaryContainer,
        ),
        SettingsTonalIconTone.tertiary => (
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer,
        ),
      };
      return SizedBox(
        width: 32,
        height: 32,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: const BorderRadius.all(Radius.circular(10)),
          ),
          child: Center(child: FushiIcon(icon, size: 18, color: glyph)),
        ),
      );
    }
    // MD3（Android 16 设置）：行首是一枚 24 的单色 onSurfaceVariant 图标，
    // 不再垫 secondaryContainer 色块；外框宽 30 与旧徽章同，各行文字左缘
    // 位置不变。
    return SizedBox(
      width: 30,
      child: Center(
        heightFactor: 1,
        child: FushiBadge(
          icon: icon,
          background: Colors.transparent,
          foreground: scheme.onSurfaceVariant,
          padding: EdgeInsets.zero,
          size: 24,
        ),
      ),
    );
  }
}

class _SettingsStepButton extends StatelessWidget {
  const _SettingsStepButton({
    required this.icon,
    required this.onPressed,
    required this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: kSettingsStepperButtonWidth,
      child: FushiIconButtonControl(
        icon: FushiIcon(icon, size: 18),
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        onPressed: onPressed,
      ),
    );
  }
}

/// MD3 分段分组上方的分组标题（titleSmall、primary、w600）。
///
/// 页底是用户的自定义图片时，标题直接压在图上、对比度随图片明暗忽高忽低
/// （2026-11-20 用户截图：樱花壁纸上的橙色小标题发糊），这时给它垫一枚毛玻璃
/// 胶囊（[FushiBackdropFrost]，全应用统一的那一层，只画不占位，文字左缘不变）。
class _Md3SegmentedTitle extends StatelessWidget {
  const _Md3SegmentedTitle({
    required this.title,
    required this.tokens,
    required this.theme,
  });

  final String title;
  final FushiDesignTokens tokens;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final Widget text = Text(
      title,
      style: theme.textTheme.titleSmall?.copyWith(
        color: theme.colorScheme.primary,
        fontWeight: FontWeight.w600,
      ),
    );
    final double inset = tokens.spacing.rowHorizontal;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 0, inset, tokens.spacing.gap),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: 1,
        heightFactor: 1,
        child: FushiBackdropFrost(child: text),
      ),
    );
  }
}
